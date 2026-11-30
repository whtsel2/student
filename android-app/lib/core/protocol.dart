import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';

const chunkSize = 1024 * 1024;
const maxSlideBytes = 32 * 1024 * 1024;
const maxLicenseBytes = 1024 * 1024;
const issuerPublicKey = String.fromEnvironment('ISSUER_PUBLIC_KEY_BASE64URL');

final _courseIdPattern = RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$');
final _deviceIdPattern = RegExp(r'^[A-F0-9]{16}$');
final _hashPattern = RegExp(r'^[a-f0-9]{64}$');
final _base64Pattern = RegExp(r'^[A-Za-z0-9_-]+$');
final _isoPattern = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$');

Uint8List decode64(String encoded) {
  if (!_base64Pattern.hasMatch(encoded)) {
    throw const FormatException('Invalid course encoding');
  }
  final decoded = base64Url.decode(base64Url.normalize(encoded));
  if (encode64(decoded) != encoded) {
    throw const FormatException('Invalid course encoding');
  }
  return Uint8List.fromList(decoded);
}

String encode64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
String hexBytes(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

Map<String, dynamic> _object(dynamic value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('Invalid license structure');
  }
  return value;
}

String _text(Map<String, dynamic> value, String field) {
  final result = value[field];
  if (result is! String) throw const FormatException('Invalid license field');
  return result;
}

int _integer(Map<String, dynamic> value, String field) {
  final result = value[field];
  if (result is! int) throw const FormatException('Invalid license number');
  return result;
}

class CourseAsset {
  const CourseAsset({
    required this.id,
    required this.kind,
    required this.path,
    required this.mime,
    required this.plainSize,
    required this.cipherSize,
    required this.noncePrefix,
    required this.sha256,
    this.atMs,
  });

  final String id;
  final String kind;
  final String path;
  final String mime;
  final int plainSize;
  final int cipherSize;
  final Uint8List noncePrefix;
  final String sha256;
  final int? atMs;

  int get chunks => (plainSize + chunkSize - 1) ~/ chunkSize;

  int lengthAt(int index) {
    if (index < 0 || index >= chunks) {
      throw RangeError.index(index, this, 'index');
    }
    final remaining = plainSize - index * chunkSize;
    return remaining < chunkSize ? remaining : chunkSize;
  }

  int offsetAt(int index) => index * (chunkSize + 16);

  Uint8List nonceAt(int index) {
    if (index < 0 || index >= chunks) {
      throw RangeError.index(index, this, 'index');
    }
    final nonce = Uint8List(12)..setRange(0, 8, noncePrefix);
    ByteData.sublistView(nonce).setUint32(8, index, Endian.big);
    return nonce;
  }

  Uint8List aadAt(String courseId, int index) => Uint8List.fromList(
    utf8.encode('STUDENT-ASSET-V1\n$courseId\n$id\n$index\n${lengthAt(index)}'),
  );

  static CourseAsset parse(Map<String, dynamic> data, int index) {
    final expectedId =
        index == 0 ? 'video' : 'slide-${index.toString().padLeft(3, '0')}';
    final kind = index == 0 ? 'video' : 'slide';
    final id = _text(data, 'id');
    final path = _text(data, 'path');
    final mime = _text(data, 'mime');
    final plainSize = _integer(data, 'plainSize');
    final cipherSize = _integer(data, 'cipherSize');
    final declaredChunkSize = _integer(data, 'chunkSize');
    final prefix = decode64(_text(data, 'noncePrefix'));
    final sha256 = _text(data, 'sha256');
    if (id != expectedId ||
        _text(data, 'kind') != kind ||
        path != 'assets/$id.enc' ||
        declaredChunkSize != chunkSize ||
        plainSize <= 0 ||
        plainSize > 0x1fffffffffffff ||
        (kind == 'slide' && plainSize > maxSlideBytes) ||
        prefix.length != 8 ||
        !_hashPattern.hasMatch(sha256) ||
        (kind == 'video'
            ? mime != 'video/mp4'
            : !const {
              'image/png',
              'image/jpeg',
              'image/webp',
            }.contains(mime))) {
      throw const FormatException('Invalid signed asset');
    }
    final chunks = (plainSize + chunkSize - 1) ~/ chunkSize;
    if (chunks > 0x100000000 || cipherSize != plainSize + 16 * chunks) {
      throw const FormatException('Invalid encrypted asset size');
    }
    final atMs = kind == 'slide' ? _integer(data, 'atMs') : null;
    if (atMs != null && atMs < 0) {
      throw const FormatException('Invalid slide time');
    }
    return CourseAsset(
      id: id,
      kind: kind,
      path: path,
      mime: mime,
      plainSize: plainSize,
      cipherSize: cipherSize,
      noncePrefix: prefix,
      sha256: sha256,
      atMs: atMs,
    );
  }
}

class CourseLicense {
  const CourseLicense({
    required this.courseId,
    required this.title,
    required this.deviceId,
    required this.expiresAt,
    required this.wrappedKey,
    required this.assets,
    required this.rawLicense,
    required this.folderName,
  });

  final String courseId;
  final String title;
  final String deviceId;
  final DateTime? expiresAt;
  final String wrappedKey;
  final List<CourseAsset> assets;
  final Uint8List rawLicense;
  final String folderName;

  CourseAsset get video => assets.first;
  List<CourseAsset> get slides => assets.skip(1).toList(growable: false);
  bool get isExpired =>
      expiresAt != null && DateTime.now().toUtc().isAfter(expiresAt!);

  Map<String, Object> get nativeAssetManifest => {
    'assets': assets
        .map(
          (asset) => {
            'path': asset.path,
            'cipherSize': asset.cipherSize,
            'sha256': asset.sha256,
          },
        )
        .toList(growable: false),
  };
}

class LicenseVerifier {
  const LicenseVerifier(this.trustedPublicKey);

  final String trustedPublicKey;

  Future<CourseLicense> verify(
    Uint8List licenseBytes,
    String actualDeviceId, {
    bool allowExpired = false,
  }) async {
    if (trustedPublicKey.isEmpty) {
      throw const FormatException(
        'This app was not built with an instructor public key',
      );
    }
    if (licenseBytes.isEmpty || licenseBytes.length > maxLicenseBytes) {
      throw const FormatException('Course license is too large or missing');
    }
    final publicKeyBytes = decode64(trustedPublicKey);
    if (publicKeyBytes.length != 32) {
      throw const FormatException('Invalid pinned instructor key');
    }
    final envelope = _object(jsonDecode(utf8.decode(licenseBytes)));
    if (envelope.length != 2) {
      throw const FormatException('Invalid license envelope');
    }
    final payloadBytes = decode64(_text(envelope, 'payload'));
    final signatureBytes = decode64(_text(envelope, 'signature'));
    if (signatureBytes.length != 64 || payloadBytes.length > maxLicenseBytes) {
      throw const FormatException('Invalid license signature');
    }
    final message = Uint8List.fromList([
      ...ascii.encode('STUDENT-LICENSE-V1\n'),
      ...payloadBytes,
    ]);
    final trustedKey = SimplePublicKey(
      publicKeyBytes,
      type: KeyPairType.ed25519,
    );
    final valid = await Ed25519().verify(
      message,
      signature: Signature(signatureBytes, publicKey: trustedKey),
    );
    if (!valid) {
      throw const FormatException(
        'Course license signature does not match this instructor',
      );
    }

    final data = _object(jsonDecode(utf8.decode(payloadBytes)));
    final courseId = _text(data, 'courseId');
    final title = _text(data, 'title');
    final deviceId = _text(data, 'deviceId');
    if (data['version'] != 1 ||
        !_courseIdPattern.hasMatch(courseId) ||
        title.isEmpty ||
        title.length > 120 ||
        title.contains(RegExp(r'[\x00-\x1f]')) ||
        !_deviceIdPattern.hasMatch(deviceId)) {
      throw const FormatException('Invalid course license');
    }
    if (deviceId != actualDeviceId) {
      throw const FormatException('License does not match this device');
    }
    final issuedAt = _text(data, 'issuedAt');
    if (!_isoPattern.hasMatch(issuedAt) ||
        DateTime.tryParse(issuedAt) == null) {
      throw const FormatException('Invalid license issue date');
    }
    final expiryText = data['expiresAt'];
    if (expiryText != null &&
        (expiryText is! String ||
            !_isoPattern.hasMatch(expiryText) ||
            DateTime.tryParse(expiryText) == null)) {
      throw const FormatException('Invalid license expiry');
    }
    final expiresAt =
        expiryText == null
            ? null
            : DateTime.parse(expiryText as String).toUtc();
    if (!allowExpired &&
        expiresAt != null &&
        DateTime.now().toUtc().isAfter(expiresAt)) {
      throw const FormatException(
        'License has expired according to this device clock',
      );
    }
    final keyWrap = _object(data['keyWrap']);
    if (_text(keyWrap, 'alg') != 'RSA-OAEP-SHA256-MGF1-SHA1') {
      throw const FormatException('Unsupported course key wrapping');
    }
    final wrappedKey = _text(keyWrap, 'wrappedKey');
    if (decode64(wrappedKey).length != 256) {
      throw const FormatException('Invalid wrapped course key');
    }
    final rawAssets = data['assets'];
    if (rawAssets is! List || rawAssets.length < 2 || rawAssets.length > 512) {
      throw const FormatException('Course needs a video and 1–511 slides');
    }
    final assets = <CourseAsset>[];
    final prefixes = <String>{};
    var lastSlideTime = -1;
    for (var index = 0; index < rawAssets.length; index++) {
      final asset = CourseAsset.parse(_object(rawAssets[index]), index);
      if (!prefixes.add(encode64(asset.noncePrefix))) {
        throw const FormatException('Repeated encryption nonce prefix');
      }
      if (index > 0) {
        if (asset.atMs! <= lastSlideTime || (index == 1 && asset.atMs != 0)) {
          throw const FormatException('Invalid slide order');
        }
        lastSlideTime = asset.atMs!;
      }
      assets.add(asset);
    }
    final licenseId = hexBytes(
      hashes.sha256.convert(payloadBytes).bytes.take(8).toList(),
    );
    return CourseLicense(
      courseId: courseId,
      title: title,
      deviceId: deviceId,
      expiresAt: expiresAt,
      wrappedKey: wrappedKey,
      assets: assets,
      rawLicense: licenseBytes,
      folderName: '$courseId-$licenseId',
    );
  }
}
