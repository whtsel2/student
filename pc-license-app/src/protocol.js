'use strict';

const { createHash, createPublicKey, sign, verify } = require('node:crypto');
const forge = require('node-forge');

const CHUNK_SIZE = 1024 * 1024;
const MAX_SLIDE_BYTES = 32 * 1024 * 1024;
const MAX_SLIDES = 511;
const LICENSE_DOMAIN = Buffer.from('STUDENT-LICENSE-V1\n', 'ascii');
const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');
const COURSE_ID_PATTERN = /^[a-z0-9][a-z0-9_-]{0,63}$/;
const ID_PATTERN = /^[A-F0-9]{16}$/;

function encode64(value) {
  return Buffer.from(value).toString('base64url');
}

function decode64(value, label = 'Value') {
  if (typeof value !== 'string' || !/^[A-Za-z0-9_-]+$/.test(value)) {
    throw new Error(`${label} is not unpadded base64url.`);
  }
  const result = Buffer.from(value, 'base64url');
  if (encode64(result) !== value) {
    throw new Error(`${label} is not canonical base64url.`);
  }
  return result;
}

function deviceIdFor(publicKeyDer) {
  return createHash('sha256').update(publicKeyDer).digest().subarray(0, 8).toString('hex').toUpperCase();
}

function parseRegistrationCode(input) {
  if (typeof input !== 'string') throw new Error('Paste the student registration code.');
  const parts = input.trim().split('.');
  if (parts.length !== 3 || parts[0] !== 'STU1' || !ID_PATTERN.test(parts[2])) {
    throw new Error('The registration code format is invalid. Ask the student to copy it again.');
  }
  const publicKeyDer = decode64(parts[1], 'Registration public key');
  if (publicKeyDer.length > 512) throw new Error('The registration public key is too large.');
  const deviceId = deviceIdFor(publicKeyDer);
  if (parts[2] !== deviceId) throw new Error('Registration code checksum does not match.');

  let publicKey;
  try {
    publicKey = createPublicKey({ key: publicKeyDer, format: 'der', type: 'spki' });
  } catch {
    throw new Error('Registration code does not contain a valid public key.');
  }
  const details = publicKey.asymmetricKeyDetails;
  if (publicKey.asymmetricKeyType !== 'rsa' || details?.modulusLength !== 2048 ||
      details.publicExponent !== 65537n ||
      !publicKey.export({ format: 'der', type: 'spki' }).equals(publicKeyDer)) {
    throw new Error('Registration requires a canonical RSA-2048 public key.');
  }
  return { deviceId, publicKeyDer, publicKey };
}

function validateCourseId(courseId) {
  if (typeof courseId !== 'string' || !COURSE_ID_PATTERN.test(courseId)) {
    throw new Error('Course ID must be 1–64 lowercase letters, numbers, dashes or underscores.');
  }
  return courseId;
}

function validateTitle(title) {
  if (typeof title !== 'string' || title.trim().length < 1 || title.trim().length > 120 ||
      /[\u0000-\u001f]/.test(title)) {
    throw new Error('Course title must be 1–120 characters without control characters.');
  }
  return title.trim();
}

function expiryForDate(date) {
  if (date === '' || date == null) return null;
  if (typeof date !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(date)) {
    throw new Error('Expiry must be a calendar date (YYYY-MM-DD).');
  }
  const timestamp = new Date(`${date}T23:59:59.999Z`);
  if (Number.isNaN(timestamp.getTime()) || timestamp.toISOString().slice(0, 10) !== date) {
    throw new Error('Expiry date is not a valid calendar day.');
  }
  if (timestamp.getTime() <= Date.now()) throw new Error('Expiry must be in the future.');
  return timestamp.toISOString();
}

function assetNonce(prefix, index) {
  if (!Buffer.isBuffer(prefix) || prefix.length !== 8 ||
      !Number.isInteger(index) || index < 0 || index > 0xffffffff) {
    throw new Error('Invalid asset nonce or chunk index.');
  }
  const nonce = Buffer.alloc(12);
  prefix.copy(nonce);
  nonce.writeUInt32BE(index, 8);
  return nonce;
}

function assetAad(courseId, assetId, index, length) {
  validateCourseId(courseId);
  if (!/^(video|slide-\d{3})$/.test(assetId) ||
      !Number.isInteger(index) || index < 0 ||
      !Number.isInteger(length) || length < 1 || length > CHUNK_SIZE) {
    throw new Error('Invalid authenticated chunk description.');
  }
  return Buffer.from(`STUDENT-ASSET-V1\n${courseId}\n${assetId}\n${index}\n${length}`, 'utf8');
}

function wrapKey(contentKey, publicKeyDer) {
  if (!Buffer.isBuffer(contentKey) || contentKey.length !== 32) {
    throw new Error('Content key must be 32 bytes.');
  }
  // Android Keystore defaults MGF1 to SHA-1 before API 35 even when the OAEP
  // main digest is SHA-256. Node's publicEncrypt cannot select MGF1 separately.
  const asn1 = forge.asn1.fromDer(forge.util.createBuffer(publicKeyDer.toString('binary')));
  const key = forge.pki.publicKeyFromAsn1(asn1);
  const ciphertext = key.encrypt(contentKey.toString('binary'), 'RSA-OAEP', {
    md: forge.md.sha256.create(),
    mgf1: { md: forge.md.sha1.create() },
  });
  return {
    alg: 'RSA-OAEP-SHA256-MGF1-SHA1',
    wrappedKey: encode64(Buffer.from(ciphertext, 'binary')),
  };
}

function rawEd25519PublicKey(publicKey) {
  const der = publicKey.export({ type: 'spki', format: 'der' });
  if (publicKey.asymmetricKeyType !== 'ed25519' ||
      der.length !== 44 || !der.subarray(0, 12).equals(ED25519_SPKI_PREFIX)) {
    throw new Error('Instructor public key is not Ed25519.');
  }
  return der.subarray(12);
}

function createLicense(payload, privateKey) {
  const payloadBytes = Buffer.from(JSON.stringify(payload), 'utf8');
  const signature = sign(null, Buffer.concat([LICENSE_DOMAIN, payloadBytes]), privateKey);
  return { payload: encode64(payloadBytes), signature: encode64(signature) };
}

function verifyLicense(envelope, rawPublicKey) {
  if (rawPublicKey.length !== 32) throw new Error('Instructor public key must be 32 bytes.');
  const payload = decode64(envelope.payload, 'License payload');
  const signature = decode64(envelope.signature, 'License signature');
  if (signature.length !== 64 || !verify(null, Buffer.concat([LICENSE_DOMAIN, payload]),
      { key: Buffer.concat([ED25519_SPKI_PREFIX, rawPublicKey]), format: 'der', type: 'spki' }, signature)) {
    throw new Error('License signature is invalid.');
  }
  return JSON.parse(payload.toString('utf8'));
}

module.exports = {
  CHUNK_SIZE, MAX_SLIDE_BYTES, MAX_SLIDES, assetAad, assetNonce,
  createLicense, decode64, deviceIdFor, encode64, expiryForDate,
  parseRegistrationCode, rawEd25519PublicKey, validateCourseId,
  validateTitle, verifyLicense, wrapKey,
};
