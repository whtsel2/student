'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { createDecipheriv, createHash, generateKeyPairSync, randomBytes } = require('node:crypto');
const forge = require('node-forge');
const yauzl = require('yauzl');
const { issueBundle } = require('../src/bundle');
const {
  CHUNK_SIZE, assetAad, assetNonce, decode64, deviceIdFor, encode64,
  rawEd25519PublicKey, verifyLicense,
} = require('../src/protocol');

function readZip(filePath) {
  return new Promise((resolve, reject) => {
    yauzl.open(filePath, { lazyEntries: true, strictFileNames: true }, (error, zip) => {
      if (error) return reject(error);
      const files = new Map();
      zip.on('error', reject);
      zip.on('end', () => resolve(files));
      zip.on('entry', (entry) => {
        zip.openReadStream(entry, (streamError, stream) => {
          if (streamError) return reject(streamError);
          const chunks = [];
          stream.on('error', reject);
          stream.on('data', (chunk) => chunks.push(chunk));
          stream.on('end', () => {
            files.set(entry.fileName, Buffer.concat(chunks));
            zip.readEntry();
          });
        });
      });
      zip.readEntry();
    });
  });
}

function unwrapKey(wrapped, privateKey) {
  const rsa = forge.pki.privateKeyFromPem(privateKey.export({ type: 'pkcs1', format: 'pem' }));
  return Buffer.from(rsa.decrypt(decode64(wrapped).toString('binary'), 'RSA-OAEP', {
    md: forge.md.sha256.create(), mgf1: { md: forge.md.sha1.create() },
  }), 'binary');
}

function decryptAsset(asset, encrypted, courseId, key) {
  const pieces = [];
  const chunks = Math.ceil(asset.plainSize / CHUNK_SIZE);
  const prefix = decode64(asset.noncePrefix);
  for (let index = 0; index < chunks; index += 1) {
    const length = Math.min(CHUNK_SIZE, asset.plainSize - index * CHUNK_SIZE);
    const offset = index * (CHUNK_SIZE + 16);
    const block = encrypted.subarray(offset, offset + length + 16);
    const decipher = createDecipheriv('aes-256-gcm', key, assetNonce(prefix, index));
    decipher.setAAD(assetAad(courseId, asset.id, index, length));
    decipher.setAuthTag(block.subarray(-16));
    pieces.push(Buffer.concat([decipher.update(block.subarray(0, -16)), decipher.final()]));
  }
  return Buffer.concat(pieces);
}

test('issues one ZIP for a device, signs the manifest, authenticates two video chunks and slide sync', async () => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'student-course-test-'));
  try {
    const video = randomBytes(CHUNK_SIZE + 91);
    const slideA = randomBytes(218);
    const slideB = randomBytes(370);
    const videoPath = path.join(dir, 'lesson.mp4');
    const slideAPath = path.join(dir, 'page-1.png');
    const slideBPath = path.join(dir, 'page-2.jpg');
    await Promise.all([
      fs.writeFile(videoPath, video), fs.writeFile(slideAPath, slideA), fs.writeFile(slideBPath, slideB),
    ]);
    const device = generateKeyPairSync('rsa', { modulusLength: 2048 });
    const issuer = generateKeyPairSync('ed25519');
    const deviceDer = device.publicKey.export({ format: 'der', type: 'spki' });
    const code = `STU1.${encode64(deviceDer)}.${deviceIdFor(deviceDer)}`;
    const destinationPath = path.join(dir, 'lesson.stcourse');
    const progress = [];
    const result = await issueBundle({
      registrationCode: code, courseId: 'lesson-01', title: 'Test lesson',
      videoPath, slides: [{ path: slideAPath, atMs: 0 }, { path: slideBPath, atMs: 15000 }],
      expiryDate: '', destinationPath,
    }, issuer.privateKey, (value) => progress.push(value));
    assert.equal(result.deviceId, deviceIdFor(deviceDer));
    assert.equal(result.assets, 3);
    assert.ok(progress.some((item) => item.fraction >= 1));
    const files = await readZip(destinationPath);
    assert.deepEqual([...files.keys()].sort(), [
      'assets/slide-001.enc', 'assets/slide-002.enc', 'assets/video.enc', 'license.json',
    ]);
    const license = JSON.parse(files.get('license.json').toString('utf8'));
    const payload = verifyLicense(license, rawEd25519PublicKey(issuer.publicKey));
    assert.equal(payload.version, 1);
    assert.equal(payload.deviceId, result.deviceId);
    assert.deepEqual(payload.assets.filter((asset) => asset.kind === 'slide').map((asset) => asset.atMs), [0, 15000]);
    const key = unwrapKey(payload.keyWrap.wrappedKey, device.privateKey);
    const originals = [video, slideA, slideB];
    for (const [index, asset] of payload.assets.entries()) {
      const encrypted = files.get(asset.path);
      assert.equal(encrypted.length, asset.cipherSize);
      assert.equal(createHash('sha256').update(encrypted).digest('hex'), asset.sha256);
      assert.deepEqual(decryptAsset(asset, encrypted, payload.courseId, key), originals[index]);
    }
    const tampered = Buffer.from(files.get(payload.assets[0].path));
    tampered[12] ^= 0x01;
    assert.throws(() => decryptAsset(payload.assets[0], tampered, payload.courseId, key), /authenticat/);
    await assert.rejects(issueBundle({
      registrationCode: code, courseId: 'lesson-01', title: 'Test lesson', videoPath,
      slides: [{ path: slideAPath, atMs: 0 }], expiryDate: '', destinationPath,
    }, issuer.privateKey), /already exists/);
  } finally {
    await fs.rm(dir, { recursive: true, force: true });
  }
});
