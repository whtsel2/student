import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/native_bridge.dart';
import '../core/protocol.dart';
import 'palette.dart';
import 'player_screen.dart';

class _LibraryCourse {
  const _LibraryCourse(this.folder, this.license);
  final String folder;
  final CourseLicense license;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final NativeBridge _bridge = const NativeBridge();
  final LicenseVerifier _verifier = const LicenseVerifier(issuerPublicKey);
  DeviceRegistration? _registration;
  List<_LibraryCourse> _courses = [];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    if (mounted) {
      setState(() {
        _busy = true;
        _error = null;
      });
    }
    try {
      final registration = await _bridge.registration();
      final saved = await _bridge.listBundles();
      final courses = <_LibraryCourse>[];
      for (final item in saved) {
        try {
          final license = await _verifier.verify(
            item.licenseBytes,
            registration.deviceId,
            allowExpired: true,
          );
          courses.add(_LibraryCourse(item.path, license));
        } catch (_) {
          // Untrusted or incomplete course folders never appear in the library.
        }
      }
      if (!mounted) return;
      setState(() {
        _registration = registration;
        _courses = courses;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = friendlyError(error);
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<void> _import() async {
    if (_busy || _registration == null) return;
    final selected = await FilePicker.pickFiles(
      type: FileType.any,
      withData: false,
    );
    if (selected == null) return;
    final picked = selected.files.single;
    if (!picked.name.toLowerCase().endsWith('.stcourse') ||
        picked.path == null) {
      _show('Select a .stcourse file saved on this device.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final licenseBytes = await _bridge.inspectBundle(picked.path!);
      final license = await _verifier.verify(
        licenseBytes,
        _registration!.deviceId,
      );
      await _bridge.importBundle(picked.path!, license);
      await _refresh();
      _show('${license.title} is ready to play.');
    } catch (error) {
      if (mounted) {
        final message = friendlyError(error);
        setState(() {
          _error = message;
        });
        if (message.contains('License does not match this device')) {
          await showDialog<void>(
            context: context,
            builder:
                (context) => AlertDialog(
                  icon: const Icon(
                    Icons.phonelink_erase_rounded,
                    color: Palette.error,
                  ),
                  title: const Text('License does not match this device'),
                  content: const Text(
                    'This course was made for another phone. Copy your registration code and send it to your instructor for a file made for this device.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Got it'),
                    ),
                  ],
                ),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
      try {
        await FilePicker.clearTemporaryFiles();
      } catch (_) {
        /* Keep only encrypted cache if unsupported. */
      }
    }
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _copyCode() async {
    final code = _registration?.code;
    if (code == null) return;
    await Clipboard.setData(ClipboardData(text: code));
    _show('Registration code copied. Send it to your instructor.');
  }

  void _openCourse(_LibraryCourse course) {
    if (course.license.isExpired) {
      _show('This course has expired according to this device clock.');
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => PlayerScreen(
              license: course.license,
              directory: Directory(course.folder),
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final registration = _registration;
    final compact = MediaQuery.sizeOf(context).height < 500;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding:
              compact
                  ? const EdgeInsets.fromLTRB(13, 7, 13, 7)
                  : const EdgeInsets.fromLTRB(24, 17, 24, 15),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  _brand(),
                  const Spacer(),
                  const Icon(
                    Icons.wifi_off_rounded,
                    size: 15,
                    color: Palette.mint,
                  ),
                  const SizedBox(width: 7),
                  const Text(
                    'WORKS OFFLINE',
                    style: TextStyle(
                      fontSize: 10,
                      letterSpacing: 1.4,
                      fontWeight: FontWeight.w800,
                      color: Palette.mint,
                    ),
                  ),
                  const SizedBox(width: 18),
                  IconButton(
                    onPressed: _busy ? null : _refresh,
                    tooltip: 'Refresh library',
                    icon: const Icon(
                      Icons.refresh_rounded,
                      color: Palette.muted,
                    ),
                  ),
                ],
              ),
              SizedBox(height: compact ? 7 : 18),
              Expanded(
                child: LayoutBuilder(
                  builder:
                      (context, constraints) => Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: constraints.maxWidth * (compact ? .42 : .39),
                            child:
                                compact
                                    ? _compactRegistration(registration)
                                    : _registrationCard(registration),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: compact ? _compactLibrary() : _libraryCard(),
                          ),
                        ],
                      ),
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: Palette.error, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _brand() => Row(
    children: [
      Container(
        width: 33,
        height: 33,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Palette.mint,
          borderRadius: BorderRadius.circular(9),
        ),
        child: const Text(
          'S·',
          style: TextStyle(
            color: Palette.background,
            fontSize: 19,
            fontWeight: FontWeight.w900,
          ),
        ),
      ),
      const SizedBox(width: 10),
      const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Student',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 17,
              letterSpacing: -.5,
            ),
          ),
          Text(
            'PRESENTATION PLAYER',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 8,
              letterSpacing: 2,
              color: Palette.muted,
            ),
          ),
        ],
      ),
    ],
  );

  Widget _registrationCard(DeviceRegistration? registration) => Container(
    decoration: BoxDecoration(
      color: Palette.surface,
      borderRadius: BorderRadius.circular(19),
      border: Border.all(color: Palette.divider),
    ),
    padding: const EdgeInsets.all(22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '01 / YOUR DEVICE',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 10,
            letterSpacing: 1.6,
            color: Palette.mint,
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'One code.\nYour courses.',
          style: TextStyle(
            fontSize: 27,
            height: 1.12,
            fontWeight: FontWeight.w800,
            letterSpacing: -1,
          ),
        ),
        const SizedBox(height: 9),
        const Text(
          'Copy the registration code and send it to your instructor. That is the only setup step.',
          style: TextStyle(color: Palette.muted, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 17),
        if (registration == null)
          const Expanded(
            child: Center(
              child: CircularProgressIndicator(color: Palette.mint),
            ),
          )
        else ...[
          Text(
            'DEVICE ID  ${registration.deviceId}',
            style: const TextStyle(
              color: Palette.mint,
              fontSize: 10,
              letterSpacing: 1.2,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: Palette.background,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: Palette.divider),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  registration.code,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    color: Palette.muted,
                    fontSize: 10,
                    height: 1.65,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            height: 43,
            child: FilledButton.icon(
              onPressed: _copyCode,
              icon: const Icon(Icons.copy_rounded, size: 17),
              label: const Text('Copy registration code'),
              style: FilledButton.styleFrom(
                backgroundColor: Palette.mint,
                foregroundColor: Palette.background,
              ),
            ),
          ),
        ],
      ],
    ),
  );

  Widget _libraryCard() => Container(
    decoration: BoxDecoration(
      color: Palette.surface,
      borderRadius: BorderRadius.circular(19),
      border: Border.all(color: Palette.divider),
    ),
    padding: const EdgeInsets.fromLTRB(21, 19, 21, 15),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '02 / YOUR LIBRARY',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 10,
                      letterSpacing: 1.6,
                      color: Palette.mint,
                    ),
                  ),
                  SizedBox(height: 6),
                  Text(
                    'Ready to learn',
                    style: TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -.7,
                    ),
                  ),
                ],
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: _busy || issuerPublicKey.isEmpty ? null : _import,
              icon:
                  _busy
                      ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                      : const Icon(Icons.add_rounded, size: 18),
              label: Text(_busy ? 'Importing…' : 'Open course file'),
              style: FilledButton.styleFrom(
                backgroundColor: Palette.raised,
                foregroundColor: Palette.text,
              ),
            ),
          ],
        ),
        const SizedBox(height: 13),
        const Divider(color: Palette.divider, height: 1),
        if (issuerPublicKey.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text(
              'This build needs your instructor’s public key before it can open courses.',
              style: TextStyle(color: Palette.amber, fontSize: 11),
            ),
          ),
        Expanded(
          child:
              _courses.isEmpty
                  ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.video_library_outlined,
                          color: Palette.muted,
                          size: 39,
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          'No courses yet',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 5),
                        const Text(
                          'Open the .stcourse file your instructor sent you.',
                          style: TextStyle(color: Palette.muted, fontSize: 11),
                        ),
                      ],
                    ),
                  )
                  : ListView.separated(
                    padding: const EdgeInsets.only(top: 11, bottom: 5),
                    itemCount: _courses.length,
                    separatorBuilder:
                        (context, index) => const SizedBox(height: 9),
                    itemBuilder: (_, index) {
                      final course = _courses[index];
                      final expired = course.license.isExpired;
                      return InkWell(
                        onTap: () => _openCourse(course),
                        borderRadius: BorderRadius.circular(11),
                        child: Container(
                          padding: const EdgeInsets.all(13),
                          decoration: BoxDecoration(
                            color: Palette.raised,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(color: Palette.divider),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 45,
                                height: 45,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: Palette.background,
                                  borderRadius: BorderRadius.circular(9),
                                ),
                                child: const Icon(
                                  Icons.play_circle_outline_rounded,
                                  color: Palette.mint,
                                  size: 25,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      course.license.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${course.license.courseId}   ·   ${course.license.slides.length} slides',
                                      style: const TextStyle(
                                        color: Palette.muted,
                                        fontSize: 10,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                expired ? 'EXPIRED' : 'VERIFIED',
                                style: TextStyle(
                                  color: expired ? Palette.error : Palette.mint,
                                  fontSize: 9,
                                  letterSpacing: 1,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(width: 8),
                              const Icon(
                                Icons.chevron_right_rounded,
                                color: Palette.muted,
                                size: 18,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
        ),
      ],
    ),
  );

  Widget _compactRegistration(DeviceRegistration? registration) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Palette.surface,
      borderRadius: BorderRadius.circular(15),
      border: Border.all(color: Palette.divider),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '01 / YOUR DEVICE',
          style: TextStyle(
            color: Palette.mint,
            fontSize: 9,
            letterSpacing: 1.3,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Send one code',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 3),
        const Text(
          'Copy it and send it to your instructor.',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: Palette.muted, fontSize: 10),
        ),
        const SizedBox(height: 9),
        if (registration == null)
          const Expanded(
            child: Center(
              child: CircularProgressIndicator(color: Palette.mint),
            ),
          )
        else ...[
          Text(
            'ID  ${registration.deviceId}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Palette.mint,
              fontSize: 10,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 7),
          Expanded(
            child: Container(
              width: double.infinity,
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: Palette.background,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                registration.code,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  color: Palette.muted,
                  fontSize: 9,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: 40,
            child: FilledButton.icon(
              onPressed: _copyCode,
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text(
                'Copy registration code',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              style: FilledButton.styleFrom(
                backgroundColor: Palette.mint,
                foregroundColor: Palette.background,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ),
          ),
        ],
      ],
    ),
  );

  Widget _compactLibrary() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Palette.surface,
      borderRadius: BorderRadius.circular(15),
      border: Border.all(color: Palette.divider),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '02 / COURSES',
                style: TextStyle(
                  color: Palette.mint,
                  fontSize: 9,
                  letterSpacing: 1.1,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: _busy || issuerPublicKey.isEmpty ? null : _import,
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('Open course file'),
              style: FilledButton.styleFrom(
                backgroundColor: Palette.raised,
                foregroundColor: Palette.text,
                padding: const EdgeInsets.symmetric(horizontal: 9),
              ),
            ),
          ],
        ),
        if (issuerPublicKey.isEmpty)
          const Text(
            'Instructor key not configured in this build.',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Palette.amber, fontSize: 10),
          ),
        const Divider(height: 14, color: Palette.divider),
        Expanded(
          child:
              _courses.isEmpty
                  ? const Center(
                    child: Text(
                      'No courses yet. Open the file your instructor sent.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Palette.muted, fontSize: 11),
                    ),
                  )
                  : ListView.builder(
                    itemCount: _courses.length,
                    itemBuilder: (context, index) {
                      final course = _courses[index];
                      return ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        onTap: () => _openCourse(course),
                        leading: const Icon(
                          Icons.play_circle_outline_rounded,
                          color: Palette.mint,
                        ),
                        title: Text(
                          course.license.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          course.license.courseId,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Icon(
                          course.license.isExpired
                              ? Icons.lock_clock_outlined
                              : Icons.chevron_right_rounded,
                          color:
                              course.license.isExpired
                                  ? Palette.error
                                  : Palette.mint,
                        ),
                      );
                    },
                  ),
        ),
      ],
    ),
  );
}
