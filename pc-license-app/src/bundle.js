'use strict';

const fs = require('node:fs');
const fsp = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const { createCipheriv, createHash, randomBytes } = require('node:crypto');
const { pipeline } = require('node:stream/promises');
const yazl = require('yazl');
const {
  CHUNK_SIZE, MAX_SLIDE_BYTES, MAX_SLIDES, assetAad, assetNonce,
  createLicense, encode64, expiryForDate, parseRegistrationCode,
  validateCourseId, validateTitle, wrapKey,
} = require('./protocol');

const IMAGE_MIME = { '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp' };

async function prepareInput(filePath, kind) {
  if (typeof filePath !== 'string') throw new Error(`Choose a ${kind} file.`);
  const extension = path.extname(filePath).toLowerCase();
  const mime = kind === 'video' ? (extension === '.mp4' ? 'video/mp4' : null) : IMAGE_MIME[extension];
  if (!mime) throw new Error(kind === 'video' ? 'Video must be an MP4 file.' : 'Slides must be PNG, JPEG or WebP images.');
  const stat = await fsp.stat(filePath);
  if (!stat.isFile() || !Number.isSafeInteger(stat.size) || stat.size <= 0) {
    throw new Error(`${kind === 'video' ? 'Video' : 'Slide'} file must be nonempty and readable.`);
  }
  if (kind === 'slide' && stat.size > MAX_SLIDE_BYTES) throw new Error('Each slide must be at most 32 MiB.');
  if (Math.ceil(stat.size / CHUNK_SIZE) > 0x100000000) throw new Error('Asset has too many chunks.');
  return { filePath, mime, plainSize: stat.size };
}

function validateSlides(slides) {
  if (!Array.isArray(slides) || slides.length < 1 || slides.length > MAX_SLIDES) {
    throw new Error('Choose 1–511 slide images.');
  }
  const paths = new Set();
  let previous = -1;
  for (const [index, slide] of slides.entries()) {
    if (!slide || typeof slide.path !== 'string' || !Number.isSafeInteger(slide.atMs) ||
        slide.atMs < 0 || slide.atMs <= previous) {
      throw new Error('Slide times must start at 0 and increase without duplicates.');
    }
    if (index === 0 && slide.atMs !== 0) throw new Error('The first slide must start at 0:00.');
    if (paths.has(slide.path)) throw new Error('Each slide file must be selected only once.');
    paths.add(slide.path);
    previous = slide.atMs;
  }
}

async function encryptAsset({ input, outputPath, id, kind, archivePath, atMs, courseId, key, noncePrefix, onProgress }) {
  const source = await fsp.open(input.filePath, 'r');
  let destination;
  try {
    destination = await fsp.open(outputPath, 'wx', 0o600);
    const hasher = createHash('sha256');
    const block = Buffer.allocUnsafe(CHUNK_SIZE);
    let bytesDone = 0;
    let cipherSize = 0;
    let index = 0;
    while (bytesDone < input.plainSize) {
      const wanted = Math.min(CHUNK_SIZE, input.plainSize - bytesDone);
      let filled = 0;
      while (filled < wanted) {
        const { bytesRead } = await source.read(block, filled, wanted - filled, bytesDone + filled);
        if (bytesRead === 0) throw new Error('Source file changed while encrypting. Please retry.');
        filled += bytesRead;
      }
      const cipher = createCipheriv('aes-256-gcm', key, assetNonce(noncePrefix, index));
      cipher.setAAD(assetAad(courseId, id, index, wanted));
      const encrypted = Buffer.concat([cipher.update(block.subarray(0, wanted)), cipher.final(), cipher.getAuthTag()]);
      let written = 0;
      while (written < encrypted.length) {
        const result = await destination.write(encrypted, written, encrypted.length - written);
        written += result.bytesWritten;
      }
      hasher.update(encrypted);
      cipherSize += encrypted.length;
      bytesDone += wanted;
      index += 1;
      onProgress?.(wanted);
    }
    if (cipherSize !== input.plainSize + 16 * index) throw new Error('Encrypted asset size mismatch.');
    return {
      id, kind, path: archivePath, mime: input.mime,
      ...(kind === 'slide' ? { atMs } : {}),
      plainSize: input.plainSize, cipherSize, chunkSize: CHUNK_SIZE,
      noncePrefix: encode64(noncePrefix), sha256: hasher.digest('hex'),
    };
  } finally {
    await destination?.close();
    await source.close();
  }
}

async function packArchive({ destinationPath, license, files }) {
  const archive = new yazl.ZipFile();
  archive.addBuffer(Buffer.from(JSON.stringify(license), 'utf8'), 'license.json', { compress: false });
  for (const file of files) archive.addFile(file.diskPath, file.archivePath, { compress: false });
  archive.end();
  const partialPath = path.join(path.dirname(destinationPath), `.${path.basename(destinationPath)}.${randomBytes(6).toString('hex')}.partial`);
  try {
    await pipeline(archive.outputStream, fs.createWriteStream(partialPath, { flags: 'wx', mode: 0o600 }));
    // Prefer atomic no-overwrite publication. USB filesystems such as exFAT
    // may not support hard links; exclusive copy is the portable fallback.
    try {
      await fsp.link(partialPath, destinationPath);
    } catch (error) {
      if (!['EPERM', 'EOPNOTSUPP', 'ENOTSUP', 'ENOSYS'].includes(error.code)) throw error;
      try {
        await fsp.copyFile(partialPath, destinationPath, fs.constants.COPYFILE_EXCL);
      } catch (copyError) {
        if (copyError.code !== 'EEXIST') await fsp.rm(destinationPath, { force: true });
        throw copyError;
      }
    }
  } finally {
    await fsp.rm(partialPath, { force: true });
  }
}

async function issueBundle(request, privateKey, onProgress = () => {}) {
  const registration = parseRegistrationCode(request.registrationCode);
  const courseId = validateCourseId(request.courseId);
  const title = validateTitle(request.title);
  const expiresAt = expiryForDate(request.expiryDate);
  validateSlides(request.slides);
  if (typeof request.destinationPath !== 'string' || !/\.stcourse$/i.test(request.destinationPath)) {
    throw new Error('Choose a new .stcourse destination file.');
  }
  try {
    await fsp.access(request.destinationPath);
    throw new Error('That course file already exists. Choose a new filename; existing bundles are never overwritten.');
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }

  const video = await prepareInput(request.videoPath, 'video');
  const slides = [];
  for (const slide of request.slides) slides.push({ ...(await prepareInput(slide.path, 'slide')), atMs: slide.atMs });
  const inputs = [video, ...slides];
  const totalBytes = inputs.reduce((sum, entry) => sum + entry.plainSize, 0);
  if (!Number.isSafeInteger(totalBytes)) throw new Error('Course is too large.');

  const key = randomBytes(32);
  const usedPrefixes = new Set();
  const tempDir = await fsp.mkdtemp(path.join(os.tmpdir(), 'student-course-'));
  const files = [];
  let encryptedBytes = 0;
  try {
    const assets = [];
    for (const [index, input] of inputs.entries()) {
      const id = index === 0 ? 'video' : `slide-${String(index).padStart(3, '0')}`;
      const archivePath = `assets/${id}.enc`;
      let noncePrefix;
      do { noncePrefix = randomBytes(8); } while (usedPrefixes.has(encode64(noncePrefix)));
      usedPrefixes.add(encode64(noncePrefix));
      onProgress({ stage: `Encrypting ${index === 0 ? 'video' : `slide ${index}/${slides.length}`}`, fraction: encryptedBytes / totalBytes });
      const diskPath = path.join(tempDir, `${id}.enc`);
      const asset = await encryptAsset({
        input, outputPath: diskPath, id, kind: index === 0 ? 'video' : 'slide',
        archivePath, atMs: input.atMs, courseId, key, noncePrefix,
        onProgress: (bytes) => {
          encryptedBytes += bytes;
          onProgress({ stage: 'Encrypting course', fraction: encryptedBytes / totalBytes });
        },
      });
      assets.push(asset);
      files.push({ diskPath, archivePath });
    }
    const payload = {
      version: 1, courseId, title, deviceId: registration.deviceId,
      issuedAt: new Date().toISOString(), expiresAt,
      keyWrap: wrapKey(key, registration.publicKeyDer), assets,
    };
    const license = createLicense(payload, privateKey);
    onProgress({ stage: 'Packaging encrypted course', fraction: 1 });
    await packArchive({ destinationPath: request.destinationPath, license, files });
    return { destinationPath: request.destinationPath, deviceId: registration.deviceId, assets: assets.length };
  } finally {
    key.fill(0);
    await fsp.rm(tempDir, { recursive: true, force: true });
  }
}

module.exports = { encryptAsset, issueBundle, packArchive, prepareInput, validateSlides };
