import 'package:flutter/material.dart';

abstract final class Palette {
  static const background = Color(0xff0c1827);
  static const surface = Color(0xff16283a);
  static const raised = Color(0xff1b3244);
  static const divider = Color(0xff294356);
  static const text = Color(0xffedf6f3);
  static const muted = Color(0xff94abae);
  static const mint = Color(0xff7cdec0);
  static const amber = Color(0xffffc289);
  static const error = Color(0xffffaa98);
}

String friendlyError(Object error) {
  final text = error.toString();
  return text.replaceFirst(
    RegExp(r'^(FormatException|PlatformException|Bad state):\s*'),
    '',
  );
}
