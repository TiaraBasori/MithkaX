import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The keep-alive entry lives exactly while the app is in the background, and
/// is only *seen* when the user asked for it. A fallback keep-alive — one that
/// runs only because FCM failed — never surfaces the resident notification,
/// even with that switch on.
void main() {
  test('the entry exists only while no window is resumed', () {
    final service = File(
      'android/app/src/main/kotlin/x/empty/mithka/PushKeepAliveService.kt',
    ).readAsStringSync();

    // The service drops out of the foreground while a window is resumed (which
    // removes the entry) and re-promotes itself in the background.
    expect(service, contains('PushServiceStore.foreground(this)'));
    expect(service, contains('stopForegroundCompat()'));
    expect(service, contains('NotificationManager.IMPORTANCE_LOW'));
    expect(service, contains('buildNotification(channelId, resident)'));
  });

  test('the resident switch decides whether the entry is seen', () {
    final service = File(
      'android/app/src/main/kotlin/x/empty/mithka/PushKeepAliveService.kt',
    ).readAsStringSync();

    // Android never allows a foreground service without a notification. The
    // switch is about seeing it: off means a channel created at
    // IMPORTANCE_NONE, which the platform accepts but never renders.
    expect(service, contains('PushServiceStore.resident(this)'));
    expect(
      service,
      contains('if (resident) CHANNEL_VISIBLE else CHANNEL_HIDDEN'),
    );
    expect(service, contains('NotificationManager.IMPORTANCE_NONE'));
  });

  test('a fallback keep-alive never renders the resident notification', () {
    final service = File(
      'android/app/src/main/kotlin/x/empty/mithka/PushKeepAliveService.kt',
    ).readAsStringSync();

    expect(service, contains('!PushServiceStore.keepAliveFallback(this)'));
    expect(service, contains('CHANNEL_HIDDEN'));
    expect(service, contains('NotificationManager.IMPORTANCE_NONE'));
  });

  test('resume and pause re-post the entry', () {
    final activity = File(
      'android/app/src/main/kotlin/x/empty/mithka/MainActivity.kt',
    ).readAsStringSync();
    final resume = activity.substring(
      activity.indexOf('override fun onResume'),
      activity.indexOf('override fun onWindowFocusChanged'),
    );
    expect(resume, contains('PushKeepAliveService.refresh(this)'));
    final pause = activity.substring(
      activity.indexOf('override fun onPause'),
      activity.indexOf('override fun onStop'),
    );
    expect(pause, contains('PushKeepAliveService.refresh(this)'));
  });

  test('the bridge marks the fallback before it starts the service', () {
    final bridge = File(
      'android/app/src/main/kotlin/x/empty/mithka/PushServiceBridge.kt',
    ).readAsStringSync();

    final handler = bridge.indexOf('"setKeepAlive" ->');
    expect(handler, greaterThanOrEqualTo(0));
    final body = bridge.substring(handler, bridge.indexOf('"getPushStatus"'));
    expect(
      body.indexOf('setKeepAliveFallback(context, enabled)'),
      lessThan(body.indexOf('PushKeepAliveService.start(context)')),
    );
  });

  test('a push wake never paints the keep-alive notification', () {
    final service = File(
      'android/app/src/main/kotlin/x/empty/mithka/PushKeepAliveService.kt',
    ).readAsStringSync();
    // A push wake keeps the process just long enough to post the message and
    // never leaves the connection entry behind.
    expect(service, contains('if (quiet) {'));
    expect(service, contains('stopForegroundCompat()'));
    // Channel importance is immutable once created: the old ids are deleted so
    // they can never surface again, and the live ones are fresh.
    expect(
      service,
      contains('deleteNotificationChannel("mithka_push_keepalive")'),
    );
    expect(
      service,
      contains('CHANNEL_VISIBLE = "mithka_push_keepalive_visible_v2"'),
    );
    expect(
      service,
      contains('CHANNEL_HIDDEN = "mithka_push_keepalive_hidden_v3"'),
    );
    expect(service, contains('cancel(NOTIFICATION_ID)'));

    for (final path in [
      'android/app/src/main/kotlin/x/empty/mithka/MithkaMessagingReceiver.kt',
      'android/app/src/main/kotlin/x/empty/mithka/UnifiedPushManager.kt',
    ]) {
      expect(
        File(path).readAsStringSync(),
        contains('quiet = true'),
        reason: '$path wakes the engine for a push, not for a keep-alive',
      );
    }
  });

  test('a release tag does not start a second desktop build', () {
    final workflow = File(
      '.github/workflows/mithkax-desktop.yml',
    ).readAsStringSync();
    expect(
      workflow.contains('tags:'),
      isFalse,
      reason:
          'a tag-triggered build has to be cancelled, and the cancelled jobs '
          'stay on the released commit as red X marks',
    );
  });

  test(
    'the keep-alive holds the CPU so the socket is read in the background',
    () {
      final service = File(
        'android/app/src/main/kotlin/x/empty/mithka/PushKeepAliveService.kt',
      ).readAsStringSync();
      expect(service, contains('PowerManager.PARTIAL_WAKE_LOCK'));
      expect(service, contains('wakeLock?.release()'));
    },
  );

  test('swiping the app away leaves nothing behind', () {
    final service = File(
      'android/app/src/main/kotlin/x/empty/mithka/PushKeepAliveService.kt',
    ).readAsStringSync();
    final removed = service.substring(
      service.indexOf('override fun onTaskRemoved'),
      service.indexOf('override fun onDestroy'),
    );
    expect(removed, contains('PushKeepAliveService.stop(this)'));
    expect(removed, contains('stopSelf()'));
    expect(removed, isNot(contains('scheduleRestart')));
    expect(service, isNot(contains('return START_STICKY')));
    final destroy = service.substring(
      service.indexOf('override fun onDestroy'),
      service.indexOf('override fun onBind'),
    );
    expect(destroy, isNot(contains('scheduleRestart')));
  });

  test('an old restart job cannot resurrect the service', () {
    final service = File(
      'android/app/src/main/kotlin/x/empty/mithka/PushKeepAliveService.kt',
    ).readAsStringSync();
    expect(service, contains('cancelRestart(this)'));
  });
}
