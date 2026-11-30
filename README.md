# Student — offline course player + license desk

Two local apps: **Student Player** (Flutter on Android, landscape) and **License Desk** (Electron on PC). A student copies one registration code and sends it to the instructor. The instructor pastes it, selects an MP4 and slide images, and exports one encrypted `.stcourse` file. The student opens that file in the app and plays video alongside synchronized slides. No account or server is involved.

> This is a source-code MVP, not unbreakable DRM. Electron crypto/ZIP tests and Flutter analysis/tests pass. Debug and obfuscated ARM64 release **test APKs built successfully** with disposable test credentials; the release signature and landscape manifest were checked. **On-device Keystore and playback have not been tested.** Read the [build verification snapshot](docs/BUILD_VERIFICATION.md) and [threat model](docs/THREAT_MODEL.md) before distribution.

## Quick start for instructors (PC)

Install Node.js 22 or newer, then:

```sh
cd pc-license-app
npm install
npm test
npm start
```

1. Select **Create instructor identity** and choose a strong passphrase. The encrypted `issuer-private.pem` and matching `issuer-public.txt` are stored in Electron's local user-data directory. **Back up both files together**, along with the passphrase; their paths are shown in the app. To restore on another PC, place both files in that app's user-data directory before opening it.
2. Copy the displayed **issuer public key** and use it when building the Android app. The Android app accepts **only** licenses signed by this identity.
3. Ask the student to tap **Copy registration code** in their Android app and send that one string to you. Paste it into License Desk.
4. Enter a course ID/title, choose an MP4 video and slide images exported as PNG/JPEG/WebP. Enter the time (mm:ss or hh:mm:ss) at which each slide should appear; the first slide must be at 0:00 and later times strictly increase. Optional expiry is end of the chosen UTC day.
5. Choose a new `.stcourse` output path and issue it. Send the **encrypted** file to the student using USB, Drive, or another ordinary file transfer. The app runs offline after transfer.

The PC does not need Android tools. The encrypted issuer key is not in this repo. An issue operation does not store a plaintext media copy; the source media you select remains your responsibility.

## Quick start for students (Android)

Install a recent Flutter SDK, Java 17 and Android development toolchain (compile SDK 36 for current Flutter). The complete Android/Gradle scaffold is included:

```sh
cd android-app
flutter pub get
flutter analyze
flutter test
```

Create an Android signing keystore. Copy `android/key.properties.example` to `android/key.properties`, fill in your keystore path/credentials and keep that file private (it is gitignored). Release builds refuse to use debug signing. Build with the **issuer public key displayed by the PC app**, not a generated test key:

```sh
flutter build apk --release --obfuscate --split-debug-info=build/symbols --dart-define=ISSUER_PUBLIC_KEY_BASE64URL=PASTE_BASE64URL_PUBLIC_KEY_HERE
```

Run on Android 7.0+ (API 24+) with the app installed from the resulting build. On first launch, tap **Copy registration code** and send it to the instructor. Then tap **Open course file** and choose the `.stcourse` bundle they returned. The import verifies the license and copies encrypted assets to app-private storage. Video and slides are decrypted only in memory while playing.

**Important:** The registration code is long because it carries a device public key; students use **Copy**, never type it. This workspace compiled the Kotlin bridge and an obfuscated ARM64 release APK using a **disposable, two-day test signing key and test-only issuer public key**. That APK is **not** a distributable student build and is not included in the source archive. Build with *your own* issuer and Android signing keys, then test a real signed bundle end-to-end on supported Android devices before distribution.

## Repository map

- `pc-license-app/`: Electron GUI, issuance pipeline, signing/encryption and Node tests.
- `android-app/`: Flutter UI, Android Keystore bridge, encrypted ZIP import and on-demand playback.
- `shared-crypto/PROTOCOL.md`: enrollment string, signed license, AES-GCM chunk layout and ZIP format.
- `docs/THREAT_MODEL.md`: limitations and pre-release validation.
- `docs/BUILD_VERIFICATION.md`: exact tests, APK checks and remaining device/PC validation.

No backend, cloud key service or online activation is required. A new Android installation needs a new registration/license. Fully offline expiry is **not resistant to clock rollback**; do not use it as a security guarantee.
