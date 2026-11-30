'use strict';

const fs = require('node:fs/promises');
const path = require('node:path');
const { createPrivateKey, createPublicKey, generateKeyPairSync } = require('node:crypto');
const { encode64, rawEd25519PublicKey } = require('./protocol');

const KEY_FILE = 'issuer-private.pem';
const PUBLIC_FILE = 'issuer-public.txt';

function keyPath(userDataPath) {
  return path.join(userDataPath, KEY_FILE);
}

function publicPath(userDataPath) {
  return path.join(userDataPath, PUBLIC_FILE);
}

async function issuerStatus(userDataPath) {
  try {
    const encryptedPem = await fs.readFile(keyPath(userDataPath), 'utf8');
    // The public key is saved alongside the encrypted PEM at setup, because
    // retrieving it from PKCS#8 requires the instructor's passphrase.
    const publicKey = (await fs.readFile(publicPath(userDataPath), 'utf8')).trim();
    if (!/^[A-Za-z0-9_-]{43}$/.test(publicKey)) throw new Error('Invalid public key file.');
    if (!encryptedPem.includes('ENCRYPTED PRIVATE KEY')) throw new Error('Unencrypted issuer key is not accepted.');
    return { hasIdentity: true, publicKey, keyFile: keyPath(userDataPath), publicFile: publicPath(userDataPath) };
  } catch (error) {
    if (error.code === 'ENOENT') {
      const present = await Promise.all([keyPath(userDataPath), publicPath(userDataPath)].map(
        (file) => fs.access(file).then(() => true, () => false),
      ));
      if (present.some(Boolean)) {
        throw new Error('Instructor identity is incomplete. Restore both issuer files from your backup.');
      }
      return { hasIdentity: false, publicKey: null, keyFile: keyPath(userDataPath), publicFile: publicPath(userDataPath) };
    }
    throw error;
  }
}

async function createIdentity(userDataPath, passphrase) {
  if (typeof passphrase !== 'string' || passphrase.length < 12) {
    throw new Error('Use an instructor passphrase of at least 12 characters.');
  }
  await fs.mkdir(userDataPath, { recursive: true, mode: 0o700 });
  const status = await issuerStatus(userDataPath);
  if (status.hasIdentity) throw new Error('An instructor identity already exists. It will not be overwritten.');

  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  const pem = privateKey.export({ type: 'pkcs8', format: 'pem', cipher: 'aes-256-cbc', passphrase });
  const publicText = encode64(rawEd25519PublicKey(publicKey));
  const privateFile = keyPath(userDataPath);
  const publicFile = publicPath(userDataPath);
  await fs.writeFile(privateFile, pem, { flag: 'wx', mode: 0o600 });
  try {
    await fs.writeFile(publicFile, `${publicText}\n`, { flag: 'wx', mode: 0o600 });
  } catch (error) {
    await fs.rm(privateFile, { force: true });
    throw error;
  }
  return { hasIdentity: true, publicKey: publicText, keyFile: privateFile, publicFile };
}

async function unlockIdentity(userDataPath, passphrase) {
  if (typeof passphrase !== 'string' || !passphrase) throw new Error('Enter the instructor passphrase.');
  const pem = await fs.readFile(keyPath(userDataPath), 'utf8');
  let privateKey;
  try {
    privateKey = createPrivateKey({ key: pem, format: 'pem', passphrase });
  } catch {
    throw new Error('Could not unlock instructor identity. Check the passphrase.');
  }
  const publicKey = encode64(rawEd25519PublicKey(createPublicKey(privateKey)));
  const storedKey = (await fs.readFile(publicPath(userDataPath), 'utf8')).trim();
  if (publicKey !== storedKey) throw new Error('Instructor public key does not match the private key.');
  return privateKey;
}

module.exports = { createIdentity, issuerStatus, unlockIdentity };
