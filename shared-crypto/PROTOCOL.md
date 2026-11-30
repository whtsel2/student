# Student course bundle protocol (v1)

This document is the wire contract between the Electron issuer and the Flutter/Android player. It is not a promise of unbreakable DRM. Both applications operate completely offline.

## Student enrollment: one copyable code

On first launch, Android Keystore creates a 2048-bit RSA key pair (`RSA_OAEP`, SHA-256 digest; MGF1 SHA-1). The private key stays in Keystore; the app displays one **Copy registration code** button. The student sends that one string to the instructor. No Android serial, Android ID, account, QR scan or second secret is needed.

```
STU1.<base64url(X.509 SubjectPublicKeyInfo DER)>.<DEVICE_ID>
```

`DEVICE_ID` is the first eight bytes of SHA-256 over the DER public key, rendered as 16 uppercase hex digits. Base64url is unpadded. The code is approximately 415 characters; it is meant to be copied, **not typed by hand**. The PC app checks the checksum, canonical DER, RSA-2048 and public exponent 65537. The short ID is a visual cross-check, not a secret. A fresh app install creates a new key and therefore needs a new license. The code does **not** prove that the person sending it owns a particular physical phone; the instructor must authenticate their student separately.

A key derived from a public short code would be recoverable by anyone with the code. Instead, the issuer generates a random 32-byte content key and encrypts it to the student's Keystore public key. RSA wrapping uses OAEP with **main SHA-256 / MGF1 SHA-1**, explicitly on both platforms. This MGF1 choice is necessary for Android Keystore interoperability on pre-API-35 devices; it is not a SHA-1 signature or content hash. Never silently change either OAEP parameter. See Android's [1](https://developer.android.com/guide/topics/security/cryptography#oaep-mgf1-message-digest) OAEP MGF1 guidance.

## Signed license

The ZIP contains `license.json` (UTF-8, max 1 MiB) with exactly two fields:

```json
{
  "payload": "<base64url(UTF8 JSON below)>",
  "signature": "<base64url(64-byte Ed25519 signature)>"
}
```

The signature is Ed25519 over `ASCII("STUDENT-LICENSE-V1\n") || raw UTF8 payload bytes`. Verify this signature with the instructor public key **pinned when building the Android app**, *before* trusting or parsing payload fields. Never trust a public key found in the bundle. No canonical JSON re-serialization is needed: the signed bytes are the payload bytes in the envelope.

Payload example (field order is not security-relevant):

```json
{
  "version": 1,
  "courseId": "algebra-101",
  "title": "Algebra / Unit 1",
  "deviceId": "AABBCCDDEEFF0011",
  "issuedAt": "2026-11-29T09:00:00.000Z",
  "expiresAt": "2027-06-30T23:59:59.999Z",
  "keyWrap": {
    "alg": "RSA-OAEP-SHA256-MGF1-SHA1",
    "wrappedKey": "<base64url(256-byte ciphertext)>"
  },
  "assets": [
    {
      "id": "video",
      "kind": "video",
      "path": "assets/video.enc",
      "mime": "video/mp4",
      "plainSize": 123456789,
      "cipherSize": 123458677,
      "chunkSize": 1048576,
      "noncePrefix": "<base64url(8 random bytes)>",
      "sha256": "<lowercase hex SHA-256 of entire ciphertext file>"
    },
    {
      "id": "slide-001",
      "kind": "slide",
      "path": "assets/slide-001.enc",
      "mime": "image/png",
      "atMs": 0,
      "plainSize": 12345,
      "cipherSize": 12361,
      "chunkSize": 1048576,
      "noncePrefix": "<different base64url(8 random bytes)>",
      "sha256": "<lowercase hex SHA-256 of entire ciphertext file>"
    }
  ]
}
```

The payload has exactly one video and one or more slides; slide timestamps are strictly increasing, starting at 0 milliseconds. Slides are PNG, JPEG or WebP exported from a presentation. Video is MP4 (H.264/AAC recommended). `courseId` is `[a-z0-9][a-z0-9_-]{0,63}`. Assets are ordered video then slides and paths are fixed as above, not user-controlled paths. All sizes are nonnegative integers; files must be nonempty. `expiresAt` may be `null` for no expiry. A date selected in the PC app expires at 23:59:59.999 **UTC** on that date.

The issuer's Ed25519 private key is created locally and stored as an encrypted PKCS#8 PEM, protected by a passphrase. Its raw 32-byte Ed25519 public key is supplied to the Flutter build with `--dart-define=ISSUER_PUBLIC_KEY_BASE64URL=...`. The player fails closed if the key is missing. Back up both `issuer-private.pem` and `issuer-public.txt` together: losing the private key prevents issuing licenses accepted by deployed apps.

## Authenticated asset format

Each asset is a sequence of independent AES-256-GCM chunks. There is no plaintext header; the signed manifest defines the layout. One 32-byte content key is randomly generated per bundle, wrapped once, and used for all assets. `chunkSize` is exactly 1,048,576 plaintext bytes (last chunk may be shorter). For a zero-based chunk index `i`, its 12-byte nonce is `noncePrefix (8 random bytes) || uint32_be(i)`. Nonce prefixes **must be unique across assets in the same bundle**, and indices must not exceed `2^32 - 1`. Each stored chunk is `ciphertext || 16-byte GCM tag`. Its offset is `i * (chunkSize + 16)`; the final chunk is shorter.

AAD is UTF-8, with no trailing newline:

```
STUDENT-ASSET-V1\n<courseId>\n<assetId>\n<decimal chunk index>\n<decimal plaintext chunk length>
```

For an asset with `plainSize > 0`, `n = ceil(plainSize / chunkSize)` and `cipherSize = plainSize + 16*n`. The issuer hashes the complete encrypted file with SHA-256 and signs that hash in the license. Android checks every hash on import, and GCM checks every chunk on read. Only decrypted chunks in memory are sent to an authenticated, loopback-only HTTP Range endpoint for the local Android video player; **no plaintext file is written to storage**. A random per-session token guards the loopback endpoint. This endpoint is not a defense against a rooted device.

## Bundle container

A `.stcourse` file is a ZIP/ZIP64 archive containing exactly `license.json` and each signed `assets/*.enc` entry. No absolute paths, `..`, duplicate or unexpected entries. Asset entries use ZIP STORE (encryption output does not compress). Import checks the signature and device ID first, then streams each encrypted entry into an app-private staging directory while checking size and SHA-256, and atomically installs the directory on success. The ZIP and extracted files are encrypted at rest. A copied bundle on a different device will fail the device-ID check and cannot unwrap the content key.

## Interoperability fixture

`fixtures/interop-v1.json` is a **test-only** Node-generated signed license with sample AES-GCM chunks and disposable keys. The Flutter tests verify the Node signature and decrypt both chunks using the exact AAD and nonces above. `pc-license-app/tools/create_fixture.js` can regenerate it (with new disposable key pairs). Do not pin the fixture issuer key in an app or distribute the fixture as a course.

## Security limits

The Android clock is user-controlled when fully offline; expiry is a convenience rule, **not a reliable revocation mechanism**. Device keys can be software-backed on some phones, and root/instrumentation/screen capture can bypass software playback protection. The instructor must verify who submits a registration code. Hardware-backed Keystore improves resistance to copying the key but is not available on every device. This design targets casual file/app copying, not a determined owner of a compromised phone.
