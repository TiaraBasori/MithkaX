import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/notifications/push_device_registrar.dart';
import 'package:mithka/notifications/push_fallback_policy.dart';
import 'package:mithka/notifications/push_service_settings.dart';
import 'package:mithka/tdlib/td_bindings.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The fallback used to be a one-way door: three failed registration round
/// trips exhausted a finite retry budget, and nothing re-armed it — not even
/// the network coming back — so the status sat on "fallen back" forever.
/// These tests pin the recovery paths with a fake clock.
class _FakeBindings implements TdBindings {
  int _nextClientId = 900;

  @override
  int createClientId() => _nextClientId++;

  @override
  void send(int clientId, String request) {}

  @override
  String? receive(double timeout) => throw UnimplementedError();

  @override
  Object? receiveJson(double timeout) => throw UnimplementedError();

  @override
  String? execute(String request) => throw UnimplementedError();

  @override
  String exportSessionString(
    String sourcePath, {
    required int apiId,
    required bool testMode,
    required int userId,
  }) => throw UnimplementedError();

  @override
  void importSessionString(String sessionString, String destinationPath) {
    File(destinationPath).writeAsBytesSync(Uint8List.fromList(const [1]));
  }

  @override
  bool get supportsSessionStringBackup => true;

  @override
  bool get supportsTransferBoost => false;

  @override
  void configureTransferBoost({
    required int downloadChunkSize,
    required int downloadParallelism,
    required int uploadChunkSize,
    required int uploadParallelism,
  }) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;
  late SharedPreferences prefs;
  late List<Map<String, dynamic>> requests;
  late List<bool> keepAliveCalls;
  late bool registerFails;
  late bool readyProbeFails;
  late int registerAttempts;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'mithka.push.kind.v1': 'fcm'});
    prefs = await SharedPreferences.getInstance();
    supportDir = Directory.systemTemp.createTempSync('mithka_push_recovery');
    requests = [];
    keepAliveCalls = [];
    registerFails = true;
    readyProbeFails = false;
    registerAttempts = 0;
    TdClient.shared.prepareForTesting(
      prefs: prefs,
      supportDir: supportDir.path,
      bindings: _FakeBindings(),
      queryOverride: (request, clientId) async {
        requests.add(request);
        switch (request['@type']) {
          case 'getAuthorizationState':
            if (readyProbeFails) throw TimeoutException('probe');
            return {'@type': 'authorizationStateReady'};
          case 'getMe':
            return {'@type': 'user', 'id': '7041948142'};
          case 'registerDevice':
            registerAttempts++;
            if (registerFails) throw TimeoutException('registerDevice');
            return {'@type': 'pushReceiverId', 'id': '1'};
          default:
            return {'@type': 'ok'};
        }
      },
    );
    final slot = TdClient.shared.addSlot();
    TdClient.shared.setActive(slot);
    PushServiceSettings.shared.initialize(prefs);
    PushServiceStatus.shared.update(
      clearError: true,
      clearEndpoint: true,
      registered: false,
      keepAlive: false,
    );
    final registrar = PushDeviceRegistrar.shared;
    registrar.debugPlatformName = () => 'android';
    registrar.debugNativeCall = (method, [arguments]) async {
      if (method == 'setKeepAlive') {
        keepAliveCalls.add(arguments?['enabled'] as bool? ?? false);
      }
      return null;
    };
    registrar.debugFCMBootstrap = () async => const FCMBootstrap(
      initialToken: 'fcm-token',
      tokenRefresh: Stream.empty(),
      foregroundMessages: Stream.empty(),
    );
    registrar.fallbackPolicy = PushFallbackPolicy(
      failureThreshold: 1,
      gracePeriod: Duration.zero,
    );
  });

  tearDown(() async {
    await PushDeviceRegistrar.shared.stop();
    PushDeviceRegistrar.shared.debugFCMBootstrap = null;
    PushDeviceRegistrar.shared.debugNativeCall = null;
    if (supportDir.existsSync()) supportDir.deleteSync(recursive: true);
  });

  test('registration retries outlive the old three-attempt budget', () {
    fakeAsync((async) {
      unawaited(PushDeviceRegistrar.shared.start());
      async.flushMicrotasks();
      // The first pass fails and engages the fallback.
      expect(registerAttempts, greaterThanOrEqualTo(1));
      expect(PushServiceStatus.shared.error, 'registration_failed');
      expect(keepAliveCalls, contains(true));

      // The old budget died after 30s + 2m + 10m. Walk past it.
      async.elapse(const Duration(seconds: 30));
      async.elapse(const Duration(minutes: 2));
      async.elapse(const Duration(minutes: 10));
      final attemptsAfterOldBudget = registerAttempts;
      expect(attemptsAfterOldBudget, greaterThanOrEqualTo(3));

      // The network recovers; the next scheduled retry must still exist.
      registerFails = false;
      async.elapse(const Duration(minutes: 5));
      expect(registerAttempts, greaterThan(attemptsAfterOldBudget));
      expect(PushServiceStatus.shared.registered, isTrue);
      expect(PushServiceStatus.shared.error, isNull);
      expect(PushServiceStatus.shared.keepAlive, isFalse);
      expect(keepAliveCalls.last, isFalse);
      unawaited(PushDeviceRegistrar.shared.stop());
      async.flushMicrotasks();
    });
  });

  test('a recovered connection retries a failed registration at once', () {
    fakeAsync((async) {
      unawaited(PushDeviceRegistrar.shared.start());
      async.flushMicrotasks();
      expect(PushServiceStatus.shared.error, 'registration_failed');
      final attemptsBefore = registerAttempts;

      // The next retry is 30s away; the connection coming back must not
      // wait it out.
      registerFails = false;
      TdClient.shared.routeUpdateForTesting({
        '@type': 'updateConnectionState',
        'state': {'@type': 'connectionStateReady'},
      });
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 1));
      expect(registerAttempts, greaterThan(attemptsBefore));
      expect(PushServiceStatus.shared.registered, isTrue);
      expect(PushServiceStatus.shared.keepAlive, isFalse);
      unawaited(PushDeviceRegistrar.shared.stop());
      async.flushMicrotasks();
    });
  });

  test('an empty ready probe retries instead of dead-ending', () {
    fakeAsync((async) {
      readyProbeFails = true;
      unawaited(PushDeviceRegistrar.shared.start());
      async.flushMicrotasks();
      expect(PushServiceStatus.shared.registered, isFalse);

      // The probes keep failing while the backoff ladder runs; the old code
      // scheduled nothing here and never came back.
      async.elapse(const Duration(seconds: 30));
      async.elapse(const Duration(minutes: 2));
      expect(PushServiceStatus.shared.registered, isFalse);

      // The probe recovers; one of the scheduled retries must pick it up.
      readyProbeFails = false;
      registerFails = false;
      async.elapse(const Duration(minutes: 10));
      expect(PushServiceStatus.shared.registered, isTrue);
      unawaited(PushDeviceRegistrar.shared.stop());
      async.flushMicrotasks();
    });
  });
}
