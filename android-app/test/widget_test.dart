import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:student_player/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final size in [
    const Size(1280, 720),
    const Size(800, 360),
    const Size(640, 360),
  ]) {
    testWidgets('one-code home fits landscape ${size.width}×${size.height}', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      const channel = MethodChannel('com.student.student_player/native');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getRegistration') {
              return {
                'code': 'STU1.sample.AABBCCDDEEFF0011',
                'deviceId': 'AABBCCDDEEFF0011',
              };
            }
            if (call.method == 'listBundles') return <Map<String, Object>>[];
            throw PlatformException(code: 'unsupported');
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      await tester.pumpWidget(const StudentApp());
      await tester.pumpAndSettle();
      expect(find.text('Copy registration code'), findsOneWidget);
      expect(find.textContaining('AABBCCDDEEFF0011'), findsWidgets);
      expect(find.text('Open course file'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
