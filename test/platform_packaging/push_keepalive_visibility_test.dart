import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The keep-alive never shows a "keep connection" notification. A foreground
/// service cannot hide its entry (the platform raises a MIN/NONE channel to
/// IMPORTANCE_LOW on the first post), so the service is a plain started
/// service: no promotion, no channel, no entry — in any mode, fallback or
/// user-chosen, foreground or background.
void main() {
  String read(String path) => File(path).readAsStringSync();
  String service() => read(
    'android/app/src/main/kotlin/x/empty/mithka/PushKeepAliveService.kt',
  );

  String codeOf(String source) => source
      .replaceAll(RegExp(r'/\*.*?\*/', dotAll: true), '')
      .replaceAll(RegExp(r'//[^\n]*'), '');

  test('the service never enters the foreground or builds a notification', () {
    final code = codeOf(service());
    expect(code, isNot(contains('startForeground(')));
    expect(code, isNot(contains('stopForeground(')));
    expect(code, isNot(contains('NotificationCompat')));
    // deleteNotificationChannel is the cleanup, not a construction.
    expect(code, isNot(contains(RegExp(r'(?<!delete)NotificationChannel\('))));
    expect(code, isNot(contains('IMPORTANCE_')));
    expect(code, isNot(contains('PushServiceStore.resident')));
  });

  test('starts are plain startService deliveries', () {
    final source = service();
    expect(source, contains('context.applicationContext.startService'));
    expect(source, isNot(contains('startForegroundService')));
    // A refused background start falls back to the persisted job instead of
    // crashing the caller.
    expect(source, contains('scheduleRestart(context.applicationContext)'));
  });

  test('every legacy keep-alive channel is deleted', () {
    final source = service();
    for (final id in [
      'mithka_push_keepalive',
      'mithka_push_keepalive_quiet',
      'mithka_push_keepalive_hidden',
      'mithka_push_keepalive_hidden_v2',
      'mithka_push_keepalive_visible_v2',
      'mithka_push_keepalive_hidden_v3',
    ]) {
      expect(
        source,
        contains('deleteNotificationChannel("$id")'),
        reason: '$id must never surface again',
      );
    }
    expect(source, contains('manager.cancel(NOTIFICATION_ID)'));
  });

  test('the window flag survives but no longer re-posts anything', () {
    final activity = read(
      'android/app/src/main/kotlin/x/empty/mithka/MainActivity.kt',
    );
    final resume = activity.substring(
      activity.indexOf('override fun onResume'),
      activity.indexOf('override fun onWindowFocusChanged'),
    );
    expect(resume, contains('PushServiceStore.setForeground(this, true)'));
    final pause = activity.substring(
      activity.indexOf('override fun onPause'),
      activity.indexOf('override fun onStop'),
    );
    expect(pause, contains('PushServiceStore.setForeground(this, false)'));
    expect(activity, isNot(contains('PushKeepAliveService.refresh')));
    expect(service(), isNot(contains('fun refresh')));
  });

  test('the bridge marks the fallback before it starts the service', () {
    final bridge = read(
      'android/app/src/main/kotlin/x/empty/mithka/PushServiceBridge.kt',
    );
    final handler = bridge.indexOf('"setKeepAlive" ->');
    expect(handler, greaterThanOrEqualTo(0));
    final body = bridge.substring(handler, bridge.indexOf('"getPushStatus"'));
    expect(
      body.indexOf('setKeepAliveFallback(context, enabled)'),
      lessThan(body.indexOf('PushKeepAliveService.start(context)')),
    );
  });

  test('a push wake starts the same silent service', () {
    for (final path in [
      'android/app/src/main/kotlin/x/empty/mithka/MithkaMessagingReceiver.kt',
      'android/app/src/main/kotlin/x/empty/mithka/UnifiedPushManager.kt',
    ]) {
      final source = read(path);
      expect(
        source,
        contains('PushKeepAliveService.start('),
        reason: '$path wakes the engine through the keep-alive',
      );
      expect(
        source,
        isNot(contains('quiet = true')),
        reason: 'there is no notification to quiet anymore',
      );
    }
    // A wake in a transport that does not need the service lets go of the
    // process once the engine had time to sync and post.
    expect(
      service(),
      contains('if (!PushServiceStore.keepAliveEnabled(this)) stopSelf()'),
    );
  });

  test('a release tag does not start a second desktop build', () {
    final workflow = read('.github/workflows/mithkax-desktop.yml');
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
      final source = service();
      expect(source, contains('PowerManager.PARTIAL_WAKE_LOCK'));
      expect(source, contains('wakeLock?.release()'));
    },
  );

  test('swiping the app away leaves nothing behind', () {
    final source = service();
    final removed = source.substring(
      source.indexOf('override fun onTaskRemoved'),
      source.indexOf('override fun onDestroy'),
    );
    expect(removed, contains('PushKeepAliveService.stop(this)'));
    expect(removed, contains('stopSelf()'));
    expect(removed, isNot(contains('scheduleRestart')));
    expect(source, isNot(contains('return START_STICKY')));
    final destroy = source.substring(
      source.indexOf('override fun onDestroy'),
      source.indexOf('override fun onBind'),
    );
    expect(destroy, isNot(contains('scheduleRestart')));
  });

  test('an old restart job cannot resurrect the service', () {
    expect(service(), contains('cancelRestart(this)'));
  });

  test(
    'the manifest declares no foreground-service type for the keep-alive',
    () {
      final manifest = read('android/app/src/main/AndroidManifest.xml');
      final start = manifest.indexOf('android:name=".PushKeepAliveService"');
      expect(start, isNonNegative);
      final end = manifest.indexOf('/>', start);
      final declaration = manifest.substring(start, end);
      expect(declaration, isNot(contains('foregroundServiceType')));
      expect(
        manifest,
        isNot(
          contains('android.permission.FOREGROUND_SERVICE_REMOTE_MESSAGING'),
        ),
      );
    },
  );
}
