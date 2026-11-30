# Threat model and release checklist

## Intended protection

A student can forward the `.stcourse` archive or the APK, but another ordinary Android install has a different Keystore private key. A signed license binds the archive to the recipient public-key fingerprint, course, timestamps and encrypted-asset hashes; only the recipient key unwraps the random content key. Copying the app's ordinary files does not copy an Android Keystore private key. A one-tap registration code replaces hardware identifiers and long device setup.

## Limits that must be explained to instructors

- A student can register a different device's public key and claim it is theirs. The code has a checksum, not attestation or proof of identity. Verify the student's identity out of band.
- A device with root, modified APK or hooking can capture keys/plaintext in memory or record the screen. Keystore hardware backing is device-dependent. The release build command enables Dart obfuscation, but that is only friction. Root/emulator checks are not implemented in this MVP and would not be a security boundary.
- Fully offline expiry can be bypassed by changing the device clock or restoring a snapshot. There is no offline revocation. Do not sell expiry as a hard guarantee.
- Reinstalling the app or clearing its storage invalidates the Keystore key. Instructors must issue a new device license after a fresh registration.
- The PC must retain both `issuer-private.pem` (encrypted) and `issuer-public.txt` plus the passphrase. If the private key is lost, deployed APKs trusting that public key cannot accept a replacement issuer without an app update.
- The student can photograph a screen or copy unencrypted source files if an instructor distributes them. This scheme protects the bundle, not the instructor's original media.

## Attack surfaces and mitigations

| Surface | Mitigation |
| --- | --- |
| Tampered license | Verify Ed25519 over raw payload bytes against a public key pinned in the APK before parsing. |
| Modified/truncated encrypted asset | Signed whole-file SHA-256 on import; per-chunk AES-GCM with course/asset/index/length AAD during playback. |
| ZIP path traversal / ZIP bomb | Strict fixed entry names, count and size limits; stream signed entries only to app-private staging. |
| Nonce reuse | New random content key per bundle, unique random 8-byte prefix per asset, monotonic 32-bit indices. |
| Other local apps reading loopback stream | Bind only 127.0.0.1, require unpredictable session token, close server after playback. This cannot protect against root. |
| Hostile course title/paths in Electron | Text-only DOM rendering, IPC allowlist, disabled Node integration, strict CSP, filesystem paths selected through native dialogs. |
| PC signing-key theft | Encrypted PKCS#8 PEM, passphrase required for each issuance, local backup; no private key in git/APK. |
| Clock tampering | No reliable offline mitigation. UI labels expiry as a local-clock check. |

## Before a real deployment

1. Node and Flutter tests pass (including loopback video Range/seek tests), and OpenSSL independently decrypted the PC's RSA OAEP SHA-256 + MGF1 SHA-1 output. The Kotlin bridge compiled in a debug APK; an ARM64 release APK built with disposable test signing/issuer keys and passed APK signature inspection. Still run an **on-device Android Keystore interoperability test** on each supported Android version/device family: no emulator or physical device was available to exercise the native path.
2. Build the Flutter APK with your own release signing keystore and the correct pinned issuer public key. Do not use the temporary test identity from the build check. Test a bundle from the matching PC identity, a different phone and a tampered asset.
3. Test large ZIP64 videos, MP4 seek/Ranges, low-storage import failures, supported codecs, long filenames, and slides over 32 MiB (which should be rejected).
4. Back up the issuer's encrypted private key separately and verify recovery on another instructor PC before distribution.
5. Review local distribution policy, privacy policy, media rights, and device-compatibility requirements. Consider professional crypto/security review before paid deployment.
