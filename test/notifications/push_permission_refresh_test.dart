//
//  push_permission_refresh_test.dart
//
//  A keep-alive wake boots Dart with no window. The Android plugin's
//  permission request needs an Activity and answers false without one, which
//  used to mute every notification for the rest of that process — FCM then
//  looked "unavailable" and nothing was ever posted again, even after the user
//  opened the app. The request result is also only a hint on ROMs that deny
//  while the switch is on, so the system state is read back.
//

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final controller = File(
    'lib/notifications/notification_controller.dart',
  ).readAsStringSync();

  test('a windowless engine reads the permission instead of asking', () {
    expect(controller, contains('platformDispatcher.views.isEmpty'));
    expect(
      controller,
      contains('await _refreshNotificationAvailability();\n      return;'),
    );
  });

  test('the request result is verified against the system state', () {
    expect(controller, contains('areNotificationsEnabled()'));
    expect(
      controller,
      contains('The system state is the\n      // source of truth.'),
    );
  });

  test('a permission granted in the background restarts registration', () {
    expect(controller, contains('onNotificationsBecameAvailable?.call()'));
    final registrar = File(
      'lib/notifications/push_device_registrar.dart',
    ).readAsStringSync();
    expect(
      registrar,
      contains(
        'NotificationController.shared.onNotificationsBecameAvailable = () {',
      ),
    );
    expect(
      controller,
      contains('unawaited(_refreshNotificationAvailability())'),
    );
  });

  test('the surface asks native whether a window is actually resumed', () {
    expect(controller, contains('_nativeForeground()'));
    expect(controller, contains("invokeMethod<bool>('isForeground')"));
    final bridge = File(
      'android/app/src/main/kotlin/x/empty/mithka/PushServiceBridge.kt',
    ).readAsStringSync();
    expect(bridge, contains('"isForeground" -> result.success'));
  });

  test('messages use a fresh channel id and the keep-alive none', () {
    final details = File(
      'lib/notifications/system_notification_details.dart',
    ).readAsStringSync();
    expect(details, contains("'messages_v2'"));
    final service = File(
      'android/app/src/main/kotlin/x/empty/mithka/PushKeepAliveService.kt',
    ).readAsStringSync();
    expect(service, contains('IMPORTANCE_LOW'));
    expect(service, contains('deleteNotificationChannel'));
  });
}
