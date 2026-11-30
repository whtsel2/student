import 'dart:io';
import 'dart:typed_data';

import 'native_bridge.dart';
import 'protocol.dart';

class AssetReader {
  const AssetReader(this.directory, this.license, this.session, this.bridge);

  final Directory directory;
  final CourseLicense license;
  final String session;
  final NativeBridge bridge;

  Future<Uint8List> readChunk(
    CourseAsset asset,
    int index, {
    RandomAccessFile? file,
  }) async {
    final source = file ?? await File('${directory.path}/${asset.path}').open();
    try {
      await source.setPosition(asset.offsetAt(index));
      final length = asset.lengthAt(index) + 16;
      final encrypted = Uint8List(length);
      var filled = 0;
      while (filled < length) {
        final part = await source.read(length - filled);
        if (part.isEmpty) {
          throw const FormatException('Encrypted course file is incomplete');
        }
        encrypted.setRange(filled, filled + part.length, part);
        filled += part.length;
      }
      final plain = await bridge.decryptChunk(
        session: session,
        nonce: asset.nonceAt(index),
        aad: asset.aadAt(license.courseId, index),
        data: encrypted,
      );
      if (plain.length != asset.lengthAt(index)) {
        throw const FormatException(
          'Decrypted course chunk has an invalid length',
        );
      }
      return plain;
    } finally {
      if (file == null) await source.close();
    }
  }

  Future<Uint8List> readSlide(CourseAsset asset) async {
    if (asset.kind != 'slide' || asset.plainSize > maxSlideBytes) {
      throw const FormatException('Invalid slide');
    }
    final file = await File('${directory.path}/${asset.path}').open();
    try {
      final result = BytesBuilder(copy: false);
      for (var index = 0; index < asset.chunks; index++) {
        result.add(await readChunk(asset, index, file: file));
      }
      return result.takeBytes();
    } finally {
      await file.close();
    }
  }
}
