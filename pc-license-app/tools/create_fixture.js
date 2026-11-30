'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { createCipheriv, createHash, generateKeyPairSync } = require('node:crypto');
const {
  CHUNK_SIZE, assetAad, assetNonce, createLicense, deviceIdFor, encode64,
  rawEd25519PublicKey, wrapKey,
} = require('../src/protocol');

// All keys and media in this fixture are disposable test material. They must
// never be used as the production issuer identity or content key.
const issuer = generateKeyPairSync('ed25519');
const device = generateKeyPairSync('rsa', { modulusLength: 2048 });
const deviceDer = device.publicKey.export({ type: 'spki', format: 'der' });
const deviceId = deviceIdFor(deviceDer);
const contentKey = Buffer.from('6e29b9e7c4f2119b056149cd0d687e11189e619f8d137ff8e46c723621e93a7a', 'hex');
const courseId = 'interop-101';

function encryptedAsset(id, kind, mime, plain, prefix, atMs) {
  const cipher = createCipheriv('aes-256-gcm', contentKey, assetNonce(prefix, 0));
  cipher.setAAD(assetAad(courseId, id, 0, plain.length));
  const encrypted = Buffer.concat([cipher.update(plain), cipher.final(), cipher.getAuthTag()]);
  return {
    descriptor: {
      id, kind, path: `assets/${id}.enc`, mime,
      ...(atMs == null ? {} : { atMs }),
      plainSize: plain.length, cipherSize: encrypted.length,
      chunkSize: CHUNK_SIZE, noncePrefix: encode64(prefix),
      sha256: createHash('sha256').update(encrypted).digest('hex'),
    },
    plain: encode64(plain), encrypted: encode64(encrypted),
  };
}

const video = encryptedAsset('video', 'video', 'video/mp4',
  Buffer.from('Fixture media bytes from the Electron issuer', 'utf8'), Buffer.from('0102030405060708', 'hex'));
const slide = encryptedAsset('slide-001', 'slide', 'image/png',
  Buffer.from('Fixture slide image bytes', 'utf8'), Buffer.from('1112131415161718', 'hex'), 0);
const license = createLicense({
  version: 1, courseId, title: 'Interoperability test course', deviceId,
  issuedAt: '2026-11-29T09:00:00.000Z', expiresAt: null,
  keyWrap: wrapKey(contentKey, deviceDer), assets: [video.descriptor, slide.descriptor],
}, issuer.privateKey);

const fixture = {
  note: 'TEST KEYS ONLY. Do not distribute this as a real course.',
  issuerPublicKey: encode64(rawEd25519PublicKey(issuer.publicKey)),
  deviceId, contentKey: encode64(contentKey),
  videoPlain: video.plain, videoCipher: video.encrypted,
  slidePlain: slide.plain, slideCipher: slide.encrypted,
  license,
};
fs.writeFileSync(path.join(__dirname, '../../shared-crypto/fixtures/interop-v1.json'),
  `${JSON.stringify(fixture, null, 2)}\n`, { mode: 0o600 });
