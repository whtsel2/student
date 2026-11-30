import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../core/asset_reader.dart';
import '../core/local_video_server.dart';
import '../core/native_bridge.dart';
import '../core/protocol.dart';
import 'palette.dart';

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.license,
    required this.directory,
  });

  final CourseLicense license;
  final Directory directory;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final NativeBridge _bridge = const NativeBridge();
  final LinkedHashMap<int, Uint8List> _slideCache = LinkedHashMap();
  final Map<int, Future<Uint8List>> _loadingSlides = {};
  AssetReader? _reader;
  LocalVideoServer? _server;
  VideoPlayerController? _controller;
  String? _session;
  String? _error;
  bool _loading = true;
  bool _disposed = false;
  bool _playing = false;
  bool _buffering = false;
  int _slideIndex = 0;
  int _cacheBytes = 0;
  Duration _position = Duration.zero;
  double? _scrub;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      if (widget.license.isExpired) {
        throw const FormatException(
          'License has expired according to this device clock',
        );
      }
      final session = await _bridge.openSession(widget.license);
      if (_disposed) {
        await _bridge.closeSession(session);
        return;
      }
      _session = session;
      _reader = AssetReader(widget.directory, widget.license, session, _bridge);
      _server = LocalVideoServer(_reader!, widget.license);
      final url = await _server!.start();
      if (_disposed) {
        await _cleanup();
        return;
      }
      final player = VideoPlayerController.networkUrl(url);
      _controller = player;
      player.addListener(_tick);
      await player.initialize();
      if (_disposed) {
        await _cleanup();
        return;
      }
      setState(() {
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = friendlyError(error);
          _loading = false;
        });
      }
      await _cleanup();
    }
  }

  void _tick() {
    final value = _controller?.value;
    if (!mounted || value == null) return;
    if (value.hasError) {
      if (_error == null) {
        setState(() {
          _error =
              'Video could not be played. Check the encrypted course file and video format.';
        });
      }
      return;
    }
    if (!value.isInitialized) return;
    final index = _slideForTime(value.position.inMilliseconds);
    if (index != _slideIndex ||
        value.position.inSeconds != _position.inSeconds ||
        value.isPlaying != _playing ||
        value.isBuffering != _buffering) {
      setState(() {
        _slideIndex = index;
        _position = value.position;
        _playing = value.isPlaying;
        _buffering = value.isBuffering;
      });
    }
  }

  int _slideForTime(int milliseconds) {
    final slides = widget.license.slides;
    var index = 0;
    while (index + 1 < slides.length &&
        slides[index + 1].atMs! <= milliseconds) {
      index++;
    }
    return index;
  }

  Future<void> _cleanup() async {
    final player = _controller;
    _controller = null;
    if (player != null) {
      player.removeListener(_tick);
      await player.dispose();
    }
    final server = _server;
    _server = null;
    if (server != null) await server.close();
    final session = _session;
    _session = null;
    if (session != null) await _bridge.closeSession(session);
    _slideCache.clear();
    _loadingSlides.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_cleanup());
    super.dispose();
  }

  Future<Uint8List> _loadSlide(int index) {
    final cached = _slideCache[index];
    if (cached != null) return Future.value(cached);
    return _loadingSlides.putIfAbsent(index, () async {
      try {
        final bytes = await _reader!.readSlide(widget.license.slides[index]);
        if (!_disposed) {
          _slideCache[index] = bytes;
          _cacheBytes += bytes.length;
          while (_slideCache.length > 5 || _cacheBytes > 64 * 1024 * 1024) {
            final oldest = _slideCache.keys.first;
            if (oldest == _slideIndex && _slideCache.length > 1) {
              final active = _slideCache.remove(oldest)!;
              _slideCache[oldest] = active;
              continue;
            }
            _cacheBytes -= _slideCache.remove(oldest)!.length;
            if (_slideCache.isEmpty) break;
          }
          if (mounted) setState(() {});
        }
        return bytes;
      } finally {
        _loadingSlides.remove(index);
      }
    });
  }

  Widget _slideImage(int index, {bool thumbnail = false}) {
    final cached = _slideCache[index];
    if (cached != null) {
      return Image.memory(
        cached,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        cacheWidth: thumbnail ? 220 : 1440,
        errorBuilder:
            (context, error, stackTrace) => const Center(
              child: Icon(Icons.broken_image_outlined, color: Palette.error),
            ),
      );
    }
    return FutureBuilder<Uint8List>(
      future: _loadSlide(index),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(
            child: Icon(Icons.broken_image_outlined, color: Palette.error),
          );
        }
        if (snapshot.hasData) {
          return Image.memory(
            snapshot.data!,
            fit: BoxFit.contain,
            cacheWidth: thumbnail ? 220 : 1440,
          );
        }
        return const Center(
          child: SizedBox(
            width: 19,
            height: 19,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: Palette.mint,
            ),
          ),
        );
      },
    );
  }

  Future<void> _seekTo(int milliseconds) async {
    final player = _controller;
    if (player == null || !player.value.isInitialized) return;
    final maxMs = player.value.duration.inMilliseconds;
    await player.seekTo(Duration(milliseconds: milliseconds.clamp(0, maxMs)));
  }

  void _togglePlayback() {
    final player = _controller;
    if (player == null || !player.value.isInitialized) return;
    if (player.value.isPlaying) {
      player.pause();
    } else {
      player.play();
    }
  }

  @override
  Widget build(BuildContext context) {
    final license = widget.license;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 13),
          child: Column(
            children: [
              Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    tooltip: 'Back to library',
                    icon: const Icon(
                      Icons.arrow_back_rounded,
                      color: Palette.mint,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          license.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -.4,
                          ),
                        ),
                        Text(
                          license.courseId.toUpperCase(),
                          style: const TextStyle(
                            color: Palette.muted,
                            fontSize: 9,
                            letterSpacing: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.verified_user_outlined,
                    size: 16,
                    color: Palette.mint,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'LICENSE VERIFIED · ${license.deviceId}',
                    style: const TextStyle(
                      color: Palette.mint,
                      fontSize: 9,
                      letterSpacing: .6,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_loading)
                const Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(color: Palette.mint),
                        SizedBox(height: 15),
                        Text(
                          'Opening your course…',
                          style: TextStyle(color: Palette.muted),
                        ),
                      ],
                    ),
                  ),
                )
              else if (_error != null)
                Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.shield_outlined,
                          color: Palette.error,
                          size: 38,
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Could not open this course',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 9),
                        Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Palette.muted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else ...[
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _slideRail(),
                      const SizedBox(width: 11),
                      Expanded(flex: 6, child: _videoPane()),
                      const SizedBox(width: 11),
                      Expanded(flex: 5, child: _presentationPane()),
                    ],
                  ),
                ),
                const SizedBox(height: 11),
                _controls(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _slideRail() => Container(
    width: 126,
    decoration: BoxDecoration(
      color: Palette.surface,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: Palette.divider),
    ),
    child: Column(
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Text(
            'SLIDES',
            style: TextStyle(
              color: Palette.muted,
              fontSize: 9,
              letterSpacing: 1.6,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const Divider(height: 1, color: Palette.divider),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.all(7),
            itemCount: widget.license.slides.length,
            itemBuilder: (context, index) {
              final active = index == _slideIndex;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: InkWell(
                  onTap: () => _seekTo(widget.license.slides[index].atMs!),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: active ? Palette.raised : Palette.background,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: active ? Palette.mint : Palette.divider,
                        width: active ? 1.5 : 1,
                      ),
                    ),
                    child: Column(
                      children: [
                        SizedBox(
                          height: 60,
                          width: 105,
                          child: _slideImage(index, thumbnail: true),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '${index + 1}'.padLeft(2, '0'),
                              style: TextStyle(
                                color: active ? Palette.mint : Palette.muted,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              _clock(
                                Duration(
                                  milliseconds:
                                      widget.license.slides[index].atMs!,
                                ),
                              ),
                              style: const TextStyle(
                                color: Palette.muted,
                                fontSize: 9,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    ),
  );

  Widget _videoPane() => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: Colors.black,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: Palette.divider),
    ),
    child: Stack(
      children: [
        Center(
          child: AspectRatio(
            aspectRatio:
                _controller!.value.aspectRatio > 0
                    ? _controller!.value.aspectRatio
                    : 16 / 9,
            child: VideoPlayer(_controller!),
          ),
        ),
        if (_buffering)
          const Center(child: CircularProgressIndicator(color: Palette.mint)),
        Positioned(
          left: 12,
          bottom: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Palette.background.withValues(alpha: .8),
              borderRadius: BorderRadius.circular(7),
            ),
            child: const Text(
              'LESSON VIDEO',
              style: TextStyle(
                fontSize: 9,
                letterSpacing: 1.3,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _presentationPane() => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Palette.surface,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: Palette.divider),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(
              Icons.auto_awesome_motion_rounded,
              size: 14,
              color: Palette.mint,
            ),
            const SizedBox(width: 7),
            const Text(
              'PRESENTATION',
              style: TextStyle(
                color: Palette.mint,
                fontSize: 9,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.4,
              ),
            ),
            const Spacer(),
            Text(
              '${_slideIndex + 1} / ${widget.license.slides.length}',
              style: const TextStyle(color: Palette.muted, fontSize: 10),
            ),
          ],
        ),
        const SizedBox(height: 9),
        Expanded(
          child: Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(7),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: _slideImage(_slideIndex),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Slide ${_slideIndex + 1} · begins at ${_clock(Duration(milliseconds: widget.license.slides[_slideIndex].atMs!))}',
          style: const TextStyle(color: Palette.muted, fontSize: 10),
        ),
      ],
    ),
  );

  Widget _controls() {
    final duration = _controller?.value.duration ?? Duration.zero;
    final total = max(1, duration.inMilliseconds).toDouble();
    return Container(
      height: 61,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: Palette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Palette.divider),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () => _seekTo(_position.inMilliseconds - 10000),
            tooltip: 'Back 10 seconds',
            icon: const Icon(Icons.replay_10_rounded, color: Palette.text),
          ),
          IconButton(
            onPressed: _togglePlayback,
            tooltip: _playing ? 'Pause' : 'Play',
            icon: Icon(
              _playing
                  ? Icons.pause_circle_filled_rounded
                  : Icons.play_circle_fill_rounded,
              color: Palette.mint,
              size: 34,
            ),
          ),
          IconButton(
            onPressed: () => _seekTo(_position.inMilliseconds + 10000),
            tooltip: 'Forward 10 seconds',
            icon: const Icon(Icons.forward_10_rounded, color: Palette.text),
          ),
          const SizedBox(width: 4),
          Text(
            _clock(_position),
            style: const TextStyle(
              color: Palette.text,
              fontSize: 11,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: Palette.mint,
                inactiveTrackColor: Palette.divider,
                thumbColor: Palette.mint,
                overlayColor: Palette.mint.withValues(alpha: .13),
                trackHeight: 3,
              ),
              child: Slider(
                value: (_scrub ?? _position.inMilliseconds.toDouble()).clamp(
                  0.0,
                  total,
                ),
                min: 0,
                max: total,
                onChanged:
                    (value) => setState(() {
                      _scrub = value;
                    }),
                onChangeEnd: (value) {
                  _seekTo(value.round());
                  setState(() {
                    _scrub = null;
                  });
                },
              ),
            ),
          ),
          const SizedBox(width: 9),
          Text(
            _clock(duration),
            style: const TextStyle(
              color: Palette.muted,
              fontSize: 11,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 7),
        ],
      ),
    );
  }

  String _clock(Duration value) {
    final seconds = max(0, value.inSeconds);
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final remainder = seconds % 60;
    return hours > 0
        ? '$hours:${minutes.toString().padLeft(2, '0')}:${remainder.toString().padLeft(2, '0')}'
        : '${minutes.toString().padLeft(2, '0')}:${remainder.toString().padLeft(2, '0')}';
  }
}
