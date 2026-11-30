import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:student_player/core/asset_reader.dart';
import 'package:student_player/core/local_video_server.dart';
import 'package:student_player/core/native_bridge.dart';
import 'package:student_player/core/protocol.dart';

class _FixtureBridge extends NativeBridge {
  const _FixtureBridge(this.contentKey);

  final Uint8List contentKey;

  @override
  Future<Uint8List> decryptChunk({
    required String session,
    required Uint8List nonce,
    required Uint8List aad,
    required Uint8List data,
  }) async {
    if (session != 'test' || data.length < 17) {
      throw const FormatException('Invalid test chunk');
    }
    final box = SecretBox(
      data.sublist(0, data.length - 16),
      nonce: nonce,
      mac: Mac(data.sublist(data.length - 16)),
    );
    return Uint8List.fromList(
      await AesGcm.with256bits().decrypt(
        box,
        secretKey: SecretKey(contentKey),
        aad: aad,
      ),
    );
  }
}

Future<(HttpClientResponse, Uint8List)> _request(
  HttpClient client,
  String method,
  Uri uri, {
  String? range,
}) async {
  final request = await client.openUrl(method, uri);
  if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
  final response = await request.close();
  final bytes = <int>[];
  await for (final piece in response) {
    bytes.addAll(piece);
  }
  return (response, Uint8List.fromList(bytes));
}

void main() {
  test(
    'serves Node-encrypted video through authenticated loopback Ranges',
    () async {
      final fixture =
          jsonDecode(
                await File(
                  '../shared-crypto/fixtures/interop-v1.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      final license = await LicenseVerifier(
        fixture['issuerPublicKey'] as String,
      ).verify(
        Uint8List.fromList(utf8.encode(jsonEncode(fixture['license']))),
        fixture['deviceId'] as String,
      );
      final contentKey = decode64(fixture['contentKey'] as String);
      final plain = decode64(fixture['videoPlain'] as String);
      final folder = await Directory.systemTemp.createTemp(
        'student-range-test-',
      );
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      LocalVideoServer? server;
      try {
        await Directory('${folder.path}/assets').create();
        final videoPath = '${folder.path}/${license.video.path}';
        await File(
          videoPath,
        ).writeAsBytes(decode64(fixture['videoCipher'] as String));
        final reader = AssetReader(
          folder,
          license,
          'test',
          _FixtureBridge(contentKey),
        );
        server = LocalVideoServer(reader, license);
        final url = await server.start();
        expect(url.host, '127.0.0.1');
        expect(url.queryParameters['t'], hasLength(greaterThan(24)));

        final (full, fullBytes) = await _request(client, 'GET', url);
        expect(full.statusCode, HttpStatus.ok);
        expect(fullBytes, plain);
        expect(full.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
        expect(full.headers.value(HttpHeaders.cacheControlHeader), 'no-store');

        final (partial, partialBytes) = await _request(
          client,
          'GET',
          url,
          range: 'bytes=6-19',
        );
        expect(partial.statusCode, HttpStatus.partialContent);
        expect(
          partial.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 6-19/${plain.length}',
        );
        expect(partialBytes, plain.sublist(6, 20));

        final (suffix, suffixBytes) = await _request(
          client,
          'GET',
          url,
          range: 'bytes=-5',
        );
        expect(suffix.statusCode, HttpStatus.partialContent);
        expect(suffixBytes, plain.sublist(plain.length - 5));

        final (head, headBytes) = await _request(client, 'HEAD', url);
        expect(head.statusCode, HttpStatus.ok);
        expect(head.headers.contentLength, plain.length);
        expect(headBytes, isEmpty);

        final (badRange, _) = await _request(
          client,
          'GET',
          url,
          range: 'bytes=99999-',
        );
        expect(badRange.statusCode, HttpStatus.requestedRangeNotSatisfiable);
        final (wrongToken, _) = await _request(
          client,
          'GET',
          url.replace(queryParameters: {'t': 'wrong'}),
        );
        expect(wrongToken.statusCode, HttpStatus.notFound);

        final encrypted = await File(videoPath).readAsBytes();
        encrypted[0] ^= 1;
        await File(videoPath).writeAsBytes(encrypted);
        await expectLater(
          reader.readChunk(license.video, 0),
          throwsA(isA<Exception>()),
        );
      } finally {
        client.close(force: true);
        await server?.close();
        await folder.delete(recursive: true);
      }
    },
  );

  test(
    'a Range spanning two AES-GCM chunks returns exactly the requested bytes',
    () async {
      final key = Uint8List.fromList(
        List<int>.generate(32, (index) => index + 1),
      );
      final prefix = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
      final plain = Uint8List.fromList(
        List<int>.generate(chunkSize + 33, (index) => index % 251),
      );
      final asset = CourseAsset(
        id: 'video',
        kind: 'video',
        path: 'assets/video.enc',
        mime: 'video/mp4',
        plainSize: plain.length,
        cipherSize: plain.length + 32,
        noncePrefix: prefix,
        sha256: '',
      );
      final encrypted = BytesBuilder(copy: false);
      for (var index = 0; index < asset.chunks; index++) {
        final left = index * chunkSize;
        final right = left + asset.lengthAt(index);
        final box = await AesGcm.with256bits().encrypt(
          plain.sublist(left, right),
          secretKey: SecretKey(key),
          nonce: asset.nonceAt(index),
          aad: asset.aadAt('seek-test', index),
        );
        encrypted.add(box.cipherText);
        encrypted.add(box.mac.bytes);
      }
      final folder = await Directory.systemTemp.createTemp(
        'student-seek-test-',
      );
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      LocalVideoServer? server;
      try {
        await Directory('${folder.path}/assets').create();
        final ciphertext = encrypted.takeBytes();
        expect(ciphertext.length, asset.cipherSize);
        await File('${folder.path}/${asset.path}').writeAsBytes(ciphertext);
        final video = CourseAsset(
          id: asset.id,
          kind: asset.kind,
          path: asset.path,
          mime: asset.mime,
          plainSize: asset.plainSize,
          cipherSize: asset.cipherSize,
          noncePrefix: asset.noncePrefix,
          sha256: hashes.sha256.convert(ciphertext).toString(),
        );
        final license = CourseLicense(
          courseId: 'seek-test',
          title: 'Seek test',
          deviceId: 'AABBCCDDEEFF0011',
          expiresAt: null,
          wrappedKey: '',
          assets: [video],
          rawLicense: Uint8List(0),
          folderName: 'seek-test',
        );
        server = LocalVideoServer(
          AssetReader(folder, license, 'test', _FixtureBridge(key)),
          license,
        );
        final url = await server.start();
        final start = chunkSize - 10;
        final end = chunkSize + 16;
        final (response, bytes) = await _request(
          client,
          'GET',
          url,
          range: 'bytes=$start-$end',
        );
        expect(response.statusCode, HttpStatus.partialContent);
        expect(bytes, plain.sublist(start, end + 1));
      } finally {
        client.close(force: true);
        await server?.close();
        await folder.delete(recursive: true);
      }
    },
  );
}
