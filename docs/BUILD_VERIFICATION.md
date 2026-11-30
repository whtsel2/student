# Build verification snapshot

This project is a source-code MVP. The checks below were run in the authoring sandbox; they do not replace testing on the actual student phones and instructor PC.

## Passed here

- **PC:** `npm test` (7 tests) and `npm run check` passed. Node tests issue a real encrypted ZIP, verify Ed25519, unwrap the test content key, decrypt AES-GCM chunks, test tampering and check the shared Node/Flutter fixture. OpenSSL independently decrypted a PC-wrapped RSA-OAEP-SHA-256/MGF1-SHA-1 test key.
- **Flutter:** `dart analyze lib test` reported no issues. `flutter test --no-pub` passed 9 tests: signed-license validation and expiry, landscape layouts at three sizes, and a loopback video server reading Node-encrypted data. The server tests cover full playback, HTTP byte Ranges, a seek crossing two AES-GCM chunks, bad tokens/ranges, and tampered ciphertext. The test decryption bridge is Dart-based; it is **not** a substitute for Android Keystore testing.
- **Android compilation:** Flutter 3.50.1, Java 17, Android SDK/compile API 36, AGP 9.3.1 and Gradle 9.5 compiled a debug APK. An obfuscated ARM64 release APK also built using a **temporary two-day test signing keystore and test-only issuer public key**. Android Lint passed after explicitly limiting cleartext to loopback domains. `apksigner` verified the test release APK signature. The release manifest declares API 24 minimum, API 36 target, landscape orientation and disabled app backup.
- **Fail-closed release configuration:** Trying to build release without `android/key.properties` fails with a clear signing-key error. The disposable test signing files and test release APK were removed; neither is part of the source archive.

## Not yet verified

- On a real Android device: hardware/software Keystore RSA-OAEP unwrap, registration-code stability, `.stcourse` import from Drive/USB, ZIP64 files, ExoPlayer codecs and seeking, slide display, low-storage errors, and copying a bundle to a second phone.
- A packaged Electron GUI running on the instructor's target PC. The sandbox lacks desktop GUI libraries; Node crypto/ZIP tests and JS syntax checks pass, but that is not a full GUI launch test.
- The `file_picker` version used here builds with AGP 9's built-in Kotlin, but current Flutter prints a future Kotlin-plugin compatibility warning. Recheck it when upgrading Flutter/plugins.

Before distributing, create an instructor identity in License Desk, build and sign the APK with **that identity's** public key and your own long-term Android signing keystore, then test an issued bundle end to end on the devices you will support. Do not treat the temporary build check as a production release.
