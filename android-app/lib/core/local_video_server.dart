import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'asset_reader.dart';
import 'protocol.dart';

class LocalVideoServer {
  LocalVideoServer(this.reader, this.license);

  final AssetReader reader;
  final CourseLicense license;
  final String _token = _freshToken();
  HttpServer? _server;

  static String _freshToken() {
    final random = Random.secure();
    return base64Url
        .encode(List<int>.generate(24, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }

  Future<Uri> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((request) {
      _serve(request);
    });
    return Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: _server!.port,
      path: '/video',
      queryParameters: {'t': _token},
    );
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.uri.path != '/video' ||
          request.uri.queryParameters['t'] != _token) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      if (license.isExpired) {
        response.statusCode = HttpStatus.forbidden;
        await response.close();
        return;
      }
      final video = license.video;
      final size = video.plainSize;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      var start = 0;
      var end = size - 1;
      if (range != null) {
        final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
        if (match == null || (match[1]!.isEmpty && match[2]!.isEmpty)) {
          await _badRange(response, size);
          return;
        }
        if (match[1]!.isEmpty) {
          final suffix = int.tryParse(match[2]!);
          if (suffix == null || suffix <= 0) {
            await _badRange(response, size);
            return;
          }
          start = suffix >= size ? 0 : size - suffix;
        } else {
          final parsedStart = int.tryParse(match[1]!);
          final parsedEnd =
              match[2]!.isEmpty ? size - 1 : int.tryParse(match[2]!);
          if (parsedStart == null ||
              parsedEnd == null ||
              parsedStart >= size ||
              parsedStart < 0 ||
              parsedEnd < parsedStart) {
            await _badRange(response, size);
            return;
          }
          start = parsedStart;
          end = parsedEnd < size ? parsedEnd : size - 1;
        }
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$size',
        );
      }
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      response.headers.contentType = ContentType('video', 'mp4');
      response.contentLength = end - start + 1;
      if (request.method == 'HEAD') {
        await response.close();
        return;
      }
      response.bufferOutput = false;
      final file = await File('${reader.directory.path}/${video.path}').open();
      try {
        for (
          var index = start ~/ chunkSize;
          index <= end ~/ chunkSize;
          index++
        ) {
          final plain = await reader.readChunk(video, index, file: file);
          final chunkStart = index * chunkSize;
          final left = (start - chunkStart).clamp(0, plain.length);
          final right = (end - chunkStart + 1).clamp(0, plain.length);
          response.add(plain.sublist(left, right));
          await response.flush();
        }
      } finally {
        await file.close();
      }
      await response.close();
    } catch (_) {
      try {
        response.statusCode = HttpStatus.internalServerError;
      } catch (_) {
        /* Headers were already sent. */
      }
      try {
        await response.close();
      } catch (_) {
        // A player seek closes the old HTTP request before its decrypt completes.
      }
    }
  }

  Future<void> _badRange(HttpResponse response, int size) async {
    response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
    response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
    await response.close();
  }
}
