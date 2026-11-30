import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:student_player/core/protocol.dart';

const deviceId = 'AABBCCDDEEFF0011';

Map<String, Object?> examplePayload() => {
  'version': 1,
  'courseId': 'algebra-101',
  'title': 'Algebra / Unit 1',
  'deviceId': deviceId,
  'issuedAt': '2026-11-29T09:00:00.000Z',
  'expiresAt': null,
  'keyWrap': {
    'alg': 'RSA-OAEP-SHA256-MGF1-SHA1',
    'wrappedKey': encode64(List<int>.filled(256, 1)),
  },
  'assets': [
    {
      'id': 'video',
      'kind': 'video',
      'path': 'assets/video.enc',
      'mime': 'video/mp4',
      'plainSize': 3,
      'cipherSize': 19,
      'chunkSize': chunkSize,
      'noncePrefix': encode64(List<int>.filled(8, 2)),
      'sha256': 'a' * 64,
    },
    {
      'id': 'slide-001',
      'kind': 'slide',
      'path': 'assets/slide-001.enc',
      'mime': 'image/png',
      'atMs': 0,
      'plainSize': 5,
      'cipherSize': 21,
      'chunkSize': chunkSize,
      'noncePrefix': encode64(List<int>.filled(8, 3)),
      'sha256': 'b' * 64,
    },
  ],
};

Future<Uint8List> signedLicense(
  Map<String, Object?> payload,
  KeyPair pair,
) async {
  final bytes = utf8.encode(jsonEncode(payload));
  final signature = await Ed25519().sign([
    ...ascii.encode('STUDENT-LICENSE-V1\n'),
    ...bytes,
  ], keyPair: pair);
  return Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'payload': encode64(bytes),
        'signature': encode64(signature.bytes),
      }),
    ),
  );
}

void main() {
  test(
    'verifies the signed raw payload, device and exact authenticated chunk layout',
    () async {
      final pair = await Ed25519().newKeyPair();
      final key = await pair.extractPublicKey();
      final verifier = LicenseVerifier(encode64(key.bytes));
      final licenseBytes = await signedLicense(examplePayload(), pair);
      final course = await verifier.verify(licenseBytes, deviceId);
      expect(course.courseId, 'algebra-101');
      expect(course.folderName, startsWith('algebra-101-'));
      expect(
        course.video.nonceAt(0),
        Uint8List.fromList([2, 2, 2, 2, 2, 2, 2, 2, 0, 0, 0, 0]),
      );
      expect(
        utf8.decode(course.video.aadAt(course.courseId, 0)),
        'STUDENT-ASSET-V1\nalgebra-101\nvideo\n0\n3',
      );
      expect(course.slides.single.atMs, 0);
      await expectLater(
        verifier.verify(licenseBytes, '0000000000000000'),
        throwsA(
          isA<FormatException>().having(
            (value) => value.message,
            'message',
            contains('device'),
          ),
        ),
      );
    },
  );

  test(
    'rejects a modified payload and a nonce repeated across assets',
    () async {
      final pair = await Ed25519().newKeyPair();
      final key = await pair.extractPublicKey();
      final verifier = LicenseVerifier(encode64(key.bytes));
      final payload = examplePayload();
      final licenseBytes = await signedLicense(payload, pair);
      final envelope =
          jsonDecode(utf8.decode(licenseBytes)) as Map<String, dynamic>;
      envelope['payload'] = encode64(
        utf8.encode(jsonEncode({...payload, 'title': 'Changed'})),
      );
      await expectLater(
        verifier.verify(
          Uint8List.fromList(utf8.encode(jsonEncode(envelope))),
          deviceId,
        ),
        throwsA(isA<FormatException>()),
      );

      final assets = List<Map<String, Object?>>.from(
        (payload['assets'] as List).map(
          (item) => Map<String, Object?>.from(item as Map),
        ),
      );
      assets[1]['noncePrefix'] = assets[0]['noncePrefix'];
      final repeated = await signedLicense({
        ...payload,
        'assets': assets,
      }, pair);
      await expectLater(
        verifier.verify(repeated, deviceId),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test(
    'expiry is checked on import and can still be shown in the library',
    () async {
      final pair = await Ed25519().newKeyPair();
      final key = await pair.extractPublicKey();
      final verifier = LicenseVerifier(encode64(key.bytes));
      final expired = await signedLicense({
        ...examplePayload(),
        'expiresAt': '2020-01-01T00:00:00.000Z',
      }, pair);
      await expectLater(
        verifier.verify(expired, deviceId),
        throwsA(isA<FormatException>()),
      );
      expect(
        (await verifier.verify(
          expired,
          deviceId,
          allowExpired: true,
        )).isExpired,
        isTrue,
      );
    },
  );

  test(
    'accepts a Node-signed license and decrypts Node-encrypted chunks',
    () async {
      final fixture =
          jsonDecode(
                await File(
                  '../shared-crypto/fixtures/interop-v1.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      final licenseBytes = Uint8List.fromList(
        utf8.encode(jsonEncode(fixture['license'])),
      );
      final verifier = LicenseVerifier(fixture['issuerPublicKey'] as String);
      final course = await verifier.verify(
        licenseBytes,
        fixture['deviceId'] as String,
      );
      final key = SecretKey(decode64(fixture['contentKey'] as String));
      for (final (asset, label) in [
        (course.video, 'video'),
        (course.slides.single, 'slide'),
      ]) {
        final cipher = decode64(fixture['${label}Cipher'] as String);
        expect(hashes.sha256.convert(cipher).toString(), asset.sha256);
        final box = SecretBox(
          cipher.sublist(0, cipher.length - 16),
          nonce: asset.nonceAt(0),
          mac: Mac(cipher.sublist(cipher.length - 16)),
        );
        final plain = await AesGcm.with256bits().decrypt(
          box,
          secretKey: key,
          aad: asset.aadAt(course.courseId, 0),
        );
        expect(plain, decode64(fixture['${label}Plain'] as String));
      }
    },
  );
}
