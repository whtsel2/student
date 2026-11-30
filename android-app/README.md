# Student Player (Flutter / Android)

Landscape, fully offline player for signed `.stcourse` files. The student taps **Copy registration code**, sends that one string to their instructor, then opens the encrypted file the instructor returns. The code contains a public key; the Android Keystore private key never leaves the device.

The complete Flutter/Gradle scaffold is included. Install Flutter and the Android SDK (compile SDK 36 with current Flutter), then from this directory:

```sh
flutter pub get
flutter analyze
flutter test
```

Create an Android app-signing keystore and copy `android/key.properties.example` to `android/key.properties` with your actual signing values. This file is gitignored. Obtain the raw Ed25519 **issuer public key** from the Electron app and build:

```sh
flutter build apk --release --obfuscate --split-debug-info=build/symbols --dart-define=ISSUER_PUBLIC_KEY_BASE64URL=YOUR_INSTRUCTOR_PUBLIC_KEY
```

Release builds refuse to use a debug signing key. Back up the Android signing keystore, the encrypted `issuer-private.pem`, the matching `issuer-public.txt`, and Flutter's `build/symbols` from the obfuscated build. See the repository [README](../README.md), [protocol](../shared-crypto/PROTOCOL.md), [build verification](../docs/BUILD_VERIFICATION.md) and [release checks](../docs/THREAT_MODEL.md).

Flutter analysis/tests and an APK debug build passed in the authoring workspace. An obfuscated ARM64 release build also passed with **disposable test signing/issuer keys**; it must not be distributed. The APK has **not** been installed on a device, so Keystore unwrap, bundle import and video playback must still be tested on supported Android devices.
