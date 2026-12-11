import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A process with no Flutter engine cannot decrypt a status-receipt push, but
/// the ones Telegram sends in the clear must never be rendered as a "new
/// message" notification — that is the contentless notification a read on
/// another device used to pop.
void main() {
  String read(String path) => File(path).readAsStringSync();

  test('service pushes are never posted as a new message', () {
    final notifier = read(
      'android/app/src/main/kotlin/x/empty/mithka/PushFallbackNotifier.kt',
    );

    expect(notifier, contains('"READ_HISTORY"'));
    expect(notifier, contains('SERVICE_LOC_KEYS'));
    final guard = notifier.indexOf('if (parsed.locKey in SERVICE_LOC_KEYS)');
    final notification = notifier.indexOf('NotificationCompat.Builder');
    expect(guard, greaterThanOrEqualTo(0));
    expect(
      guard,
      lessThan(notification),
      reason: 'the guard must run before the notification is built',
    );
    // A read on another device also retires what this device already showed.
    expect(notifier, contains('parsed.chatId?.let { cancelChat(app, it) }'));
  });

  test('an opaque push wakes the app instead of posting a placeholder', () {
    final notifier = read(
      'android/app/src/main/kotlin/x/empty/mithka/PushFallbackNotifier.kt',
    );
    // The caller needs to know whether anything was shown: false means wake.
    expect(
      notifier,
      contains('fun post(context: Context, payload: String?): Boolean'),
    );
    // An encrypted push (or a message key without args) has no content to
    // show and must not become a "新消息" entry nobody sent.
    expect(
      notifier,
      contains('parsed.locKey.isEmpty() || !parsed.hasArguments'),
    );

    final receiver = read(
      'android/app/src/main/kotlin/x/empty/mithka/MithkaMessagingReceiver.kt',
    );
    expect(receiver, contains('PushKeepAliveService.start(app, quiet = true)'));

    final unified = read(
      'android/app/src/main/kotlin/x/empty/mithka/UnifiedPushManager.kt',
    );
    expect(
      unified,
      contains(
        'if (!PushFallbackNotifier.post(context, payload)) wake(context)',
      ),
    );
  });

  test('the bridge exposes the autostart row and the fallback cancel', () {
    final bridge = read(
      'android/app/src/main/kotlin/x/empty/mithka/PushServiceBridge.kt',
    );

    expect(bridge, contains('"autoStartState"'));
    expect(bridge, contains('"openAutoStartSettings"'));
    expect(bridge, contains('"cancelFallbackNotification"'));
  });

  test('MIUI autostart is read through its hidden app-op', () {
    final helper = read(
      'android/app/src/main/kotlin/x/empty/mithka/AutoStartSettings.kt',
    );

    expect(helper, contains('OP_AUTO_START = 10008'));
    expect(helper, contains('checkOpNoThrow'));
    expect(helper, contains('MODE_ALLOWED'));
    // The dumped state carries the three facts the row decides on.
    expect(helper, contains('"granted" to'));
    expect(helper, contains('"requested" to'));
    expect(helper, contains('"canOpen" to'));
  });
}
