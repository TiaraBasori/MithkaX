import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/app/desktop/desktop_hotkey_host.dart';
import 'package:mithka/settings/desktop_hotkey_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Android host never touches the native hotkey event channel', (
    tester,
  ) async {
    final calls = <String>[];
    const channel = MethodChannel(
      'dev.leanflutter.plugins/hotkey_manager_event',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final prefs = await SharedPreferences.getInstance();
    final controller = DesktopHotkeyController(
      prefs,
      platform: TargetPlatform.android,
    );
    addTearDown(controller.dispose);
    final registry = DesktopHotkeyRegistry();
    addTearDown(registry.dispose);
    final registration = registry.register(
      DesktopHotkeyAction.screenshot,
      () {},
    );
    addTearDown(registration.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: DesktopHotkeyHost(
          controller: controller,
          registry: registry,
          child: const SizedBox.expand(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(calls, isEmpty);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
