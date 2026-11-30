'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { createDecipheriv, createHash, generateKeyPairSync, randomBytes, sign } = require('node:crypto');
const forge = require('node-forge');
const { createIdentity, issuerStatus, unlockIdentity } = require('../src/issuer');
const {
  assetAad, assetNonce, createLicense, decode64, deviceIdFor, encode64,
  expiryForDate, parseRegistrationCode, rawEd25519PublicKey, verifyLicense, wrapKey,
} = require('../src/protocol');

function registration(publicKey) {
  const der = publicKey.export({ type: 'spki', format: 'der' });
  return `STU1.${encode64(der)}.${deviceIdFor(der)}`;
}

test('a single copied code contains a checked Keystore-compatible public key', () => {
  const { publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048, publicExponent: 0x10001 });
  const code = registration(publicKey);
  const parsed = parseRegistrationCode(`  ${code}\n`);
  assert.equal(parsed.deviceId, code.split('.')[2]);
  assert.deepEqual(parsed.publicKeyDer, publicKey.export({ type: 'spki', format: 'der' }));
  const changed = `${code.slice(0, -1)}${code.endsWith('0') ? '1' : '0'}`;
  assert.throws(() => parseRegistrationCode(changed), /checksum|format/);
  assert.throws(() => parseRegistrationCode(code.replace('STU1', 'STU2')), /format/);
  assert.throws(() => decode64('YWJj='), /base64url/);

  const weakKey = generateKeyPairSync('rsa', { modulusLength: 1024 });
  assert.throws(() => parseRegistrationCode(registration(weakKey.publicKey)), /RSA-2048/);
});

test('RSA wrapping interoperates with OAEP SHA-256 / MGF1 SHA-1', () => {
  const { publicKey, privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  const key = randomBytes(32);
  const wrapped = wrapKey(key, publicKey.export({ type: 'spki', format: 'der' }));
  assert.equal(wrapped.alg, 'RSA-OAEP-SHA256-MGF1-SHA1');
  assert.equal(decode64(wrapped.wrappedKey).length, 256);
  const rsa = forge.pki.privateKeyFromPem(privateKey.export({ format: 'pem', type: 'pkcs1' }));
  const recovered = rsa.decrypt(decode64(wrapped.wrappedKey).toString('binary'), 'RSA-OAEP', {
    md: forge.md.sha256.create(), mgf1: { md: forge.md.sha1.create() },
  });
  assert.deepEqual(Buffer.from(recovered, 'binary'), key);
});

test('Ed25519 license verifies only signed raw bytes against the pinned key', () => {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const raw = rawEd25519PublicKey(publicKey);
  const payload = { version: 1, courseId: 'algebra-101', title: 'Lesson one' };
  const license = createLicense(payload, privateKey);
  assert.deepEqual(verifyLicense(license, raw), payload);
  const altered = { ...license, payload: encode64(Buffer.from(JSON.stringify({ ...payload, title: 'Other' }))) };
  assert.throws(() => verifyLicense(altered, raw), /signature/);
  const other = generateKeyPairSync('ed25519');
  assert.throws(() => verifyLicense(license, rawEd25519PublicKey(other.publicKey)), /signature/);
  assert.equal(sign(null, decode64(license.payload), privateKey).equals(decode64(license.signature)), false);
});

test('chunk nonce, AAD and expiry rules are unambiguous', () => {
  const prefix = Buffer.from('0102030405060708', 'hex');
  assert.equal(assetNonce(prefix, 5).toString('hex'), '010203040506070800000005');
  assert.equal(assetAad('a-1', 'slide-001', 5, 12).toString(), 'STUDENT-ASSET-V1\na-1\nslide-001\n5\n12');
  assert.throws(() => assetNonce(prefix, 0x100000000), /nonce/);
  assert.throws(() => expiryForDate('2027-02-29'), /valid calendar/);
  assert.equal(expiryForDate(''), null);
});

test('the instructor key is encrypted, survives relaunch, and refuses a wrong passphrase', async () => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'student-identity-test-'));
  try {
    assert.equal((await issuerStatus(dir)).hasIdentity, false);
    const status = await createIdentity(dir, 'test passphrase definitely long');
    assert.equal(status.hasIdentity, true);
    assert.match(await fs.readFile(status.keyFile, 'utf8'), /BEGIN ENCRYPTED PRIVATE KEY/);
    assert.equal((await issuerStatus(dir)).publicKey, status.publicKey);
    await assert.rejects(createIdentity(dir, 'another passphrase'), /already exists/);
    await assert.rejects(unlockIdentity(dir, 'incorrect passphrase'), /Could not unlock/);
    const privateKey = await unlockIdentity(dir, 'test passphrase definitely long');
    assert.ok(createLicense({ version: 1 }, privateKey).signature);
  } finally {
    await fs.rm(dir, { recursive: true, force: true });
  }
});

test('shared fixture stays valid for the Flutter verifier and AES-GCM reader', async () => {
  const file = path.join(__dirname, '../../shared-crypto/fixtures/interop-v1.json');
  const fixture = JSON.parse(await fs.readFile(file, 'utf8'));
  const license = verifyLicense(fixture.license, decode64(fixture.issuerPublicKey));
  assert.equal(license.deviceId, fixture.deviceId);
  for (const [index, label] of ['video', 'slide'].entries()) {
    const asset = license.assets[index];
    const cipher = decode64(fixture[`${label}Cipher`]);
    assert.equal(createHash('sha256').update(cipher).digest('hex'), asset.sha256);
    const decipher = createDecipheriv('aes-256-gcm', decode64(fixture.contentKey),
      assetNonce(decode64(asset.noncePrefix), 0));
    decipher.setAAD(assetAad(license.courseId, asset.id, 0, asset.plainSize));
    decipher.setAuthTag(cipher.subarray(-16));
    const plain = Buffer.concat([decipher.update(cipher.subarray(0, -16)), decipher.final()]);
    assert.deepEqual(plain, decode64(fixture[`${label}Plain`]));
  }
});
