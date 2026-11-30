import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ui/home_screen.dart';
import 'ui/palette.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const StudentApp());
}

class StudentApp extends StatelessWidget {
  const StudentApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Student Player',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: Palette.background,
      colorScheme: ColorScheme.fromSeed(
        seedColor: Palette.mint,
        brightness: Brightness.dark,
        surface: Palette.surface,
      ),
      textTheme: Theme.of(
        context,
      ).textTheme.apply(bodyColor: Palette.text, displayColor: Palette.text),
    ),
    home: const HomeScreen(),
  );
}
