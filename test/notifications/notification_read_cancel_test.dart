//
//  notification_read_cancel_test.dart
//
//  A read boundary retires this device's local notification for that chat and
//  the native fallback a cold process posted before the engine existed. A
//  boundary that does not cover the shown message leaves it alone.
//

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/notifications/notification_controller.dart';
import 'package:mithka/notifications/system_notification_details.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LinuxNotifications extends FlutterLocalNotificationsPlatform
    implements LinuxFlutterLocalNotificationsPlugin {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<NotificationAppLaunchDetails?>
  getNotificationAppLaunchDetails() async => null;

  @override
  Future<void> show({
    required int id,
    String? title,
    String? body,
    LinuxNotificationDetails? notificationDetails,
    String? payload,
  }) async {}

  LinuxInitializationSettings? received;

  @override
  Future<bool?> initialize({
    required LinuxInitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
  }) async {
    received = settings;
    return true;
  }
}

const _notifications = MethodChannel(
  'dexterous.com/flutter/local_notifications',
);
const _push = MethodChannel('mithka/push');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Linux startup supplies a default action and respects silent messages',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final previous = FlutterLocalNotificationsPlatform.instance;
      final plugin = _LinuxNotifications();
      FlutterLocalNotificationsPlatform.instance = plugin;
      addTearDown(() => FlutterLocalNotificationsPlatform.instance = previous);
      addTearDown(NotificationController.shared.stop);
      await NotificationController.shared.start(
        await SharedPreferences.getInstance(),
      );
      expect(plugin.received?.defaultActionName, isNotEmpty);
      expect(
        systemNotificationDetailsForChatIcon(
          null,
          playSound: false,
        ).linux?.suppressSound,
        isTrue,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  late List<String> calls;
  late List<Object?> arguments;

  setUp(() {
    // `NotificationController.start()` normally registers the platform
    // implementation; the cancel path needs one in a unit test too.
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    calls = [];
    arguments = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_notifications, (call) async {
          calls.add(call.method);
          arguments.add(call.arguments);
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_push, (call) async {
          calls.add(call.method);
          arguments.add(call.arguments);
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_notifications, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_push, null);
      NotificationController.shared.resetSyncStateForTesting();
    });
  });

  Future<void> settle() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  test('the read boundary covers the message shown in the shade', () {
    expect(
      notificationReadCovers(notifiedMessageId: 900, lastReadMessageId: 900),
      isTrue,
    );
    expect(
      notificationReadCovers(notifiedMessageId: 900, lastReadMessageId: 901),
      isTrue,
    );
    expect(
      notificationReadCovers(notifiedMessageId: 900, lastReadMessageId: 899),
      isFalse,
    );
  });

  test('a read on another client cancels the chat notification', () async {
    const chatId = 4242;
    const clientId = 7;
    final expectedId = NotificationController.shared.notificationIdForTesting(
      clientId,
      chatId,
    );
    NotificationController.shared.markChatNotificationForTesting(
      chatId: chatId,
      messageId: 900,
      clientId: clientId,
    );

    NotificationController.shared.applyChatReadInboxUpdateForTesting({
      '@client_id': clientId + 1,
      'chat_id': chatId,
      'last_read_inbox_message_id': 1000,
    });
    await settle();
    expect(calls, isNot(contains('cancel')));

    NotificationController.shared.applyChatReadInboxUpdateForTesting({
      '@client_id': clientId,
      'chat_id': chatId,
      'last_read_inbox_message_id': 900,
      'unread_count': 0,
    });
    await settle();

    expect(calls, contains('cancel'));
    expect(
      arguments.whereType<Map>().any((map) => map['id'] == expectedId),
      isTrue,
    );
    // The native fallback is keyed by chat id, not by the Dart notification id.
    expect(calls, contains('cancelFallbackNotification'));
    expect(
      arguments.whereType<Map>().any((map) => map['chat_id'] == chatId),
      isTrue,
    );
  });

  test('a boundary below the shown message keeps the notification', () async {
    const chatId = 4343;
    const clientId = 8;
    NotificationController.shared.markChatNotificationForTesting(
      chatId: chatId,
      messageId: 1200,
      clientId: clientId,
    );

    NotificationController.shared.applyChatReadInboxUpdateForTesting({
      '@client_id': clientId,
      'chat_id': chatId,
      'last_read_inbox_message_id': 1199,
      'unread_count': 1,
    });
    await settle();

    expect(calls, isNot(contains('cancel')));
    expect(calls, isNot(contains('cancelFallbackNotification')));
  });
}
