import 'package:flutter/services.dart';

import 'protocol.dart';

class DeviceRegistration {
  const DeviceRegistration(this.code, this.deviceId);
  final String code;
  final String deviceId;
}

class SavedBundle {
  const SavedBundle(this.path, this.licenseBytes);
  final String path;
  final Uint8List licenseBytes;
}

class NativeBridge {
  const NativeBridge();

  static const _channel = MethodChannel('com.student.student_player/native');

  Future<DeviceRegistration> registration() async {
    final data = await _channel.invokeMapMethod<String, dynamic>(
      'getRegistration',
    );
    if (data?['code'] is! String || data?['deviceId'] is! String) {
      throw StateError('Could not create device registration');
    }
    return DeviceRegistration(
      data!['code'] as String,
      data['deviceId'] as String,
    );
  }

  Future<Uint8List> inspectBundle(String path) async {
    final result = await _channel.invokeMethod<Uint8List>('inspectBundle', {
      'path': path,
    });
    if (result == null) throw StateError('Could not read course license');
    return result;
  }

  Future<String> importBundle(String path, CourseLicense license) async {
    final result = await _channel.invokeMethod<String>('importBundle', {
      'path': path,
      'folder': license.folderName,
      'license': license.rawLicense,
      ...license.nativeAssetManifest,
    });
    if (result == null) throw StateError('Course import did not finish');
    return result;
  }

  Future<List<SavedBundle>> listBundles() async {
    final items =
        await _channel.invokeMethod<List<dynamic>>('listBundles') ?? [];
    return items
        .map((item) {
          final data = Map<String, dynamic>.from(item as Map);
          return SavedBundle(
            data['path'] as String,
            data['license'] as Uint8List,
          );
        })
        .toList(growable: false);
  }

  Future<String> openSession(CourseLicense license) async {
    final result = await _channel.invokeMethod<String>('openSession', {
      'deviceId': license.deviceId,
      'wrappedKey': license.wrappedKey,
    });
    if (result == null) {
      throw StateError('Could not unlock course on this device');
    }
    return result;
  }

  Future<Uint8List> decryptChunk({
    required String session,
    required Uint8List nonce,
    required Uint8List aad,
    required Uint8List data,
  }) async {
    final result = await _channel.invokeMethod<Uint8List>('decryptChunk', {
      'session': session,
      'nonce': nonce,
      'aad': aad,
      'data': data,
    });
    if (result == null) throw StateError('Could not decrypt course data');
    return result;
  }

  Future<void> closeSession(String session) =>
      _channel.invokeMethod<void>('closeSession', {'session': session});
}
