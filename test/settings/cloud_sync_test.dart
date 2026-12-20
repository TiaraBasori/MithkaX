//
//  cloud_sync_test.dart
//
//  Settings cloud sync over a fake TDLib transport (no live network): the
//  chunked commit-marker-last payload, restore validation, the structural
//  secret exclusion, scoped delete, debounced auto-sync (default off), and
//  slot-pinned routing. The fake answers searchPublicChat and the four
//  reserved sendWebAppCustomRequest methods from an in-memory KV per client.
//

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chat/messages/quick_reaction_choice.dart';
import 'package:mithka/settings/cloud_sync/cloud_storage_client.dart';
import 'package:mithka/settings/cloud_sync/settings_cloud_sync.dart';
import 'package:mithka/tdlib/td_bindings.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;

  setUpAll(() async {
    supportDir = await Directory.systemTemp.createTemp('mithka-cloud-sync');
  });

  tearDownAll(() {
    if (supportDir.existsSync()) supportDir.deleteSync(recursive: true);
  });

  /// A private TDLib client with one signed-in account and a fake
  /// CloudStorage transport. Every test owns its instance, so slots and
  /// stored keys never leak between tests.
  Future<
    ({
      TdClient client,
      _CloudStorageFake fake,
      SharedPreferences prefs,
      int slot,
      int clientId,
    })
  >
  openAccount({Map<String, Object> initialPrefs = const {}}) async {
    SharedPreferences.setMockInitialValues(initialPrefs);
    final prefs = await SharedPreferences.getInstance();
    final client = TdClient.forTesting();
    final fake = _CloudStorageFake();
    client.prepareForTesting(
      prefs: prefs,
      supportDir: supportDir.path,
      bindings: _FakeBindings(),
      queryOverride: fake.respond,
    );
    final slot = client.addSlot();
    final clientId = client.clientId(slot)!;
    client.debugSetActiveAccountForTesting(slot, clientId);
    return (
      client: client,
      fake: fake,
      prefs: prefs,
      slot: slot,
      clientId: clientId,
    );
  }

  SettingsCloudSync openController(
    TdClient client,
    SharedPreferences prefs,
    ThemeController theme, {
    Duration debounce = const Duration(milliseconds: 60),
  }) {
    final controller = SettingsCloudSync(
      client: client,
      autoSyncDebounce: debounce,
    );
    controller.initialize(prefs);
    controller.attachTheme(theme);
    addTearDown(controller.dispose);
    return controller;
  }

  ThemeController openTheme(SharedPreferences prefs) {
    final theme = ThemeController(prefs);
    addTearDown(theme.dispose);
    return theme;
  }

  /// Writes a committed backup straight into the fake store: chunks first
  /// (in reverse insertion order, so restore must concatenate by index),
  /// then the metadata with the count key last.
  void seedBackup(
    _CloudStorageFake fake,
    int clientId,
    Map<String, Object?> settings, {
    int? updatedAt,
    String encoding = kSettingsSyncEncoding,
    bool omitCount = false,
    int? dropChunk,
  }) {
    final encoded = encodeSettingsPayload(settings);
    final chunks = chunkSettingsPayload(encoded);
    final store = fake.storeFor(clientId);
    for (var index = chunks.length - 1; index >= 0; index--) {
      if (index == dropChunk) continue;
      store[settingsSyncChunkKey(index)] = chunks[index];
    }
    store[kSettingsSyncEncodingKey] = encoding;
    store[kSettingsSyncUpdatedAtKey] =
        '${updatedAt ?? DateTime.now().millisecondsSinceEpoch}';
    if (!omitCount) store[kSettingsSyncCountKey] = '${chunks.length}';
  }

  /// Reads the committed payload back out of the fake store the way a
  /// reader would: count → chunks in index order → decode.
  Map<String, Object?> readStoredPayload(_CloudStorageFake fake, int clientId) {
    final store = fake.storeFor(clientId);
    final count = int.parse(store[kSettingsSyncCountKey]!);
    final buffer = StringBuffer();
    for (var index = 0; index < count; index++) {
      buffer.write(store[settingsSyncChunkKey(index)]!);
    }
    return decodeSettingsPayload(buffer.toString())!;
  }

  group('payload chunking and commit order', () {
    test('a payload over 3000 chars splits into bounded chunks', () {
      final encoded = 'A' * 7500;
      final chunks = chunkSettingsPayload(encoded);
      expect(chunks.length, 3);
      expect(chunks[0].length, kSettingsSyncChunkSize);
      expect(chunks[1].length, kSettingsSyncChunkSize);
      expect(chunks[2].length, 1500);
      expect(chunks.every((c) => c.length <= kSettingsSyncChunkSize), isTrue);
      expect(chunks.join(), encoded);
      // Every chunk key is a legal CloudStorage key.
      for (var index = 0; index < chunks.length; index++) {
        expect(
          CloudStorageClient.isValidKey(settingsSyncChunkKey(index)),
          isTrue,
        );
      }
    });

    test('upload writes every chunk before the metadata, count last', () async {
      final env = await openAccount();
      final theme = openTheme(env.prefs);
      theme.enterToSend = true;
      final controller = openController(env.client, env.prefs, theme);

      await controller.syncToCloud();

      final saves = env.fake.calls
          .where((c) => c.method == 'saveStorageValue')
          .map((c) => c.params['key'] as String)
          .toList();
      expect(saves, isNotEmpty);
      final chunkSaves = saves
          .where((k) => RegExp(r'^mithkax_settings_\d+$').hasMatch(k))
          .toList();
      final metaSaves = saves
          .where((k) => !RegExp(r'^mithkax_settings_\d+$').hasMatch(k))
          .toList();
      expect(chunkSaves, isNotEmpty);
      expect(metaSaves, [
        kSettingsSyncEncodingKey,
        kSettingsSyncUpdatedAtKey,
        kSettingsSyncCountKey,
      ]);
      // Every chunk landed before any metadata key; the count is the commit
      // marker and must be the very last write.
      final lastChunk = saves.lastIndexOf(chunkSaves.last);
      final firstMeta = saves.indexOf(metaSaves.first);
      expect(lastChunk, lessThan(firstMeta));
      expect(saves.last, kSettingsSyncCountKey);
      // The bot resolved once and was cached for the whole upload.
      expect(
        env.fake.requests.where((r) => r['@type'] == 'searchPublicChat').length,
        1,
      );
      expect(controller.localSyncedDate, isNotNull);
      expect(controller.hasCloudBackup, isTrue);
    });

    test('multi-chunk restore concatenates by index and round-trips', () async {
      final env = await openAccount();
      final theme = openTheme(env.prefs);
      final controller = openController(env.client, env.prefs, theme);
      final settings = controller.collectSettings();
      settings['enterToSend'] = true;
      settings['openChatsAtLatest'] = true;
      settings['fontScale'] = 1.3;
      settings['appearanceMode'] = 'dark';
      // Random padding defeats gzip so the encoded payload spans several
      // chunks; restore must skip the unknown key and apply the rest.
      final random = Random(7);
      settings['unknown_padding'] = List.generate(
        6000,
        (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[random.nextInt(36)],
      ).join();
      final encoded = encodeSettingsPayload(settings);
      expect(encoded.length, greaterThan(kSettingsSyncChunkSize));
      expect(chunkSettingsPayload(encoded).length, greaterThan(1));

      // A fresh device: a separate preference store with nothing chosen.
      SharedPreferences.setMockInitialValues({});
      final freshPrefs = await SharedPreferences.getInstance();
      final freshTheme = ThemeController(freshPrefs);
      addTearDown(freshTheme.dispose);
      expect(freshTheme.enterToSend, isFalse);
      final restoreController = SettingsCloudSync(client: env.client);
      restoreController.initialize(freshPrefs);
      restoreController.attachTheme(freshTheme);
      addTearDown(restoreController.dispose);

      seedBackup(env.fake, env.clientId, settings, updatedAt: 1234567890123);
      await restoreController.restoreFromCloud();

      expect(freshTheme.enterToSend, isTrue);
      expect(freshTheme.openChatsAtLatest, isTrue);
      expect(freshTheme.fontScale, closeTo(1.3, 1e-9));
      expect(freshTheme.mode, AppearanceMode.dark);
      expect(
        restoreController.cloudSyncedDate,
        DateTime.fromMillisecondsSinceEpoch(1234567890123),
      );
      // Reads rode getStorageValues batches of at most 50 keys.
      final reads = env.fake.calls
          .where((c) => c.method == 'getStorageValues')
          .toList();
      expect(reads, isNotEmpty);
      for (final read in reads) {
        expect(
          (read.params['keys'] as List).length,
          lessThanOrEqualTo(CloudStorageClient.readBatchSize),
        );
      }
    });
  });

  group('interrupted and corrupt backups', () {
    test('chunks without the commit marker read as no backup', () async {
      final env = await openAccount();
      final theme = openTheme(env.prefs);
      theme.enterToSend = true;
      final controller = openController(env.client, env.prefs, theme);
      seedBackup(
        env.fake,
        env.clientId,
        controller.collectSettings(),
        omitCount: true,
      );

      await expectLater(
        controller.restoreFromCloud(),
        throwsA(
          isA<CloudStorageException>().having(
            (e) => e.messageKey,
            'messageKey',
            'cloudSyncErrorNoBackup',
          ),
        ),
      );
      // Nothing was applied and no chunk was even fetched.
      expect(theme.enterToSend, isTrue);
      expect(
        env.fake.calls.where((c) => c.method == 'getStorageValues').length,
        1, // only the metadata probe
      );
      expect(controller.hasCloudBackup, isNot(true));
    });

    test('a missing chunk is corrupt, never a partial restore', () async {
      final env = await openAccount();
      final theme = openTheme(env.prefs);
      final controller = openController(env.client, env.prefs, theme);
      final settings = controller.collectSettings();
      final random = Random(11);
      settings['unknown_padding'] = List.generate(
        6000,
        (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[random.nextInt(36)],
      ).join();
      seedBackup(env.fake, env.clientId, settings, dropChunk: 1);

      await expectLater(
        controller.restoreFromCloud(),
        throwsA(
          isA<CloudStorageException>().having(
            (e) => e.messageKey,
            'messageKey',
            'cloudSyncErrorCorrupt',
          ),
        ),
      );
    });

    test('an unknown encoding is rejected', () async {
      final env = await openAccount();
      final theme = openTheme(env.prefs);
      final controller = openController(env.client, env.prefs, theme);
      seedBackup(
        env.fake,
        env.clientId,
        controller.collectSettings(),
        encoding: 'rot13_v9',
      );

      await expectLater(
        controller.restoreFromCloud(),
        throwsA(
          isA<CloudStorageException>().having(
            (e) => e.messageKey,
            'messageKey',
            'cloudSyncErrorCorrupt',
          ),
        ),
      );
    });

    test(
      'fetchCloudSyncedDate reports absent without a commit marker',
      () async {
        final env = await openAccount();
        final theme = openTheme(env.prefs);
        final controller = openController(env.client, env.prefs, theme);
        seedBackup(
          env.fake,
          env.clientId,
          controller.collectSettings(),
          omitCount: true,
        );

        await controller.fetchCloudSyncedDate();
        expect(controller.hasCloudBackup, isFalse);
        expect(controller.cloudSyncedDate, isNull);

        // A committed backup flips the state and carries its timestamp.
        env.fake.storeFor(env.clientId)[kSettingsSyncCountKey] = '1';
        env.fake.storeFor(env.clientId)[kSettingsSyncUpdatedAtKey] = '42';
        await controller.fetchCloudSyncedDate();
        expect(controller.hasCloudBackup, isTrue);
        expect(
          controller.cloudSyncedDate,
          DateTime.fromMillisecondsSinceEpoch(42),
        );
      },
    );
  });

  group('restore type validation', () {
    test(
      'wrong-typed and unknown keys are skipped, valid ones apply',
      () async {
        final env = await openAccount();
        final theme = openTheme(env.prefs);
        final controller = openController(env.client, env.prefs, theme);
        final settings = controller.collectSettings();
        // Plant wrong types: a bool as a string, a double as a string, an int
        // as a bool, a stringList as a string, an invalid enum spelling, and
        // an unknown key. Only the correctly-typed sibling may apply.
        settings['enterToSend'] = 'true';
        settings['fontScale'] = '1.5';
        settings['brandColor'] = true;
        settings['quickReactions'] = 'emoji:👍';
        settings['appearanceMode'] = 'neon';
        settings['totallyUnknownKey'] = 'value';
        settings['openChatsAtLatest'] = true;
        seedBackup(env.fake, env.clientId, settings);

        final before = theme.fontScale;
        await controller.restoreFromCloud();

        expect(theme.enterToSend, isFalse, reason: 'bool restored as string');
        expect(theme.fontScale, before, reason: 'double restored as string');
        expect(theme.quickReactions.length, defaultQuickReactions.length);
        expect(theme.mode, AppearanceMode.system, reason: 'invalid enum name');
        expect(
          theme.openChatsAtLatest,
          isTrue,
          reason: 'valid sibling applies',
        );
        expect(env.prefs.containsKey('totallyUnknownKey'), isFalse);
      },
    );
  });

  group('secret exclusion', () {
    test('planted secrets never ride in the uploaded payload', () async {
      final env = await openAccount(
        initialPrefs: {
          'aiApiKey': 'sk-live-secret',
          'passcodeHash': 'deadbeef',
          'proxyPassword': 'hunter2',
          'sessionToken': 'tok-secret',
          'enterToSend': true,
        },
      );
      final theme = openTheme(env.prefs);
      final controller = openController(env.client, env.prefs, theme);

      final collected = controller.collectSettings();
      for (final secret in const [
        'aiApiKey',
        'passcodeHash',
        'proxyPassword',
        'sessionToken',
      ]) {
        expect(collected.containsKey(secret), isFalse);
      }

      await controller.syncToCloud();
      final uploaded = readStoredPayload(env.fake, env.clientId);
      for (final secret in const [
        'aiApiKey',
        'passcodeHash',
        'proxyPassword',
        'sessionToken',
      ]) {
        expect(uploaded.containsKey(secret), isFalse);
      }
      final raw = env.fake.storeFor(env.clientId).values.join();
      expect(raw.contains('sk-live-secret'), isFalse);
      expect(raw.contains('hunter2'), isFalse);
      expect(raw.contains('tok-secret'), isFalse);
      // The whitelisted preference did ride.
      expect(uploaded['enterToSend'], isTrue);
    });
  });

  group('delete', () {
    test('removes only mithkax_settings* keys', () async {
      final env = await openAccount();
      final theme = openTheme(env.prefs);
      final controller = openController(env.client, env.prefs, theme);
      await controller.syncToCloud();
      final store = env.fake.storeFor(env.clientId);
      store['unrelated_key'] = 'keep me';
      store['mithkax_other_feature'] = 'keep me too';
      expect(
        store.keys.where((k) => k.startsWith(kSettingsSyncKeyPrefix)).length,
        greaterThan(0),
      );

      await controller.deleteCloudBackup();

      expect(store.containsKey('unrelated_key'), isTrue);
      expect(store.containsKey('mithkax_other_feature'), isTrue);
      expect(
        store.keys.where((k) => k.startsWith(kSettingsSyncKeyPrefix)),
        isEmpty,
      );
      // Every deleted key carried the prefix — nothing else was touched.
      for (final call in env.fake.calls.where(
        (c) => c.method == 'deleteStorageValues',
      )) {
        for (final key in (call.params['keys'] as List).cast<String>()) {
          expect(key.startsWith(kSettingsSyncKeyPrefix), isTrue);
        }
      }
      expect(controller.hasCloudBackup, isFalse);
      expect(controller.cloudSyncedDate, isNull);
    });
  });

  group('auto-sync', () {
    test('defaults to off and stays inert through a burst', () async {
      final env = await openAccount();
      final theme = openTheme(env.prefs);
      final controller = openController(env.client, env.prefs, theme);
      expect(controller.autoSync, isFalse);

      theme.enterToSend = true;
      theme.openChatsAtLatest = true;
      theme.hideSidebarPhone = true;
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(
        env.fake.calls.where((c) => c.method == 'saveStorageValue'),
        isEmpty,
      );
    });

    test('a burst of changes debounces into one upload', () async {
      final env = await openAccount();
      final theme = openTheme(env.prefs);
      final controller = openController(env.client, env.prefs, theme);
      await controller.setAutoSync(true);
      expect(
        env.prefs.getBool(SettingsCloudSync.autoSyncPreferenceKey),
        isTrue,
      );

      // Changes spaced across the debounce window: each one must reset the
      // timer, so a zero-debounce implementation uploads several times
      // while the real one coalesces the whole burst into a single upload.
      theme.enterToSend = true;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      theme.openChatsAtLatest = true;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      theme.hideSidebarPhone = true;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      theme.showMemberTags = true;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      theme.simpleMode = true;
      // Still inside the window after the last change: nothing has fired.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(env.fake.requests, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300));

      final commits = env.fake.calls
          .where(
            (c) =>
                c.method == 'saveStorageValue' &&
                c.params['key'] == kSettingsSyncCountKey,
          )
          .length;
      expect(commits, 1, reason: 'one upload after the burst, not five');
      final uploaded = readStoredPayload(env.fake, env.clientId);
      expect(uploaded['enterToSend'], isTrue);
      expect(uploaded['simpleMode'], isTrue);
      expect(controller.localSyncedDate, isNotNull);
    });

    test('turning auto-sync off cancels a pending upload', () async {
      final env = await openAccount();
      final theme = openTheme(env.prefs);
      final controller = openController(env.client, env.prefs, theme);
      await controller.setAutoSync(true);
      theme.enterToSend = true;
      await controller.setAutoSync(false);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(
        env.fake.calls.where((c) => c.method == 'saveStorageValue'),
        isEmpty,
      );
    });
  });

  group('slot-aware routing', () {
    test(
      'every request rides the owning account, even after a switch',
      () async {
        final env = await openAccount();
        // A second signed-in account; the first one owns this sync.
        final otherSlot = env.client.addSlot();
        final otherClient = env.client.clientId(otherSlot)!;
        expect(otherClient, isNot(env.clientId));
        final theme = openTheme(env.prefs);
        final controller = openController(env.client, env.prefs, theme);

        // Flip the foreground account mid-upload: the in-flight sync must
        // stay pinned to the account it started on.
        var switched = false;
        env.fake.onRequest = (request, clientId) {
          if (!switched && request['@type'] == 'sendWebAppCustomRequest') {
            switched = true;
            env.client.debugSetActiveAccountForTesting(otherSlot, otherClient);
          }
        };

        await controller.syncToCloud();
        expect(switched, isTrue);
        expect(env.fake.requests, isNotEmpty);
        for (final request in env.fake.requests) {
          final clientId = request['@client_id'] as int?;
          // The fake records the routed client id on every request.
          expect(clientId, env.clientId);
        }
        // The other account's storage stayed empty.
        expect(env.fake.storeFor(otherClient), isEmpty);

        // Storage is per (bot, account): while the other account is in
        // front, its own fetch sees no backup at all.
        env.fake.requests.clear();
        await controller.fetchCloudSyncedDate();
        expect(controller.hasCloudBackup, isFalse);
        for (final request in env.fake.requests) {
          expect(request['@client_id'], otherClient);
        }

        // Back on the owning account, restore and delete pin to it again.
        env.client.debugSetActiveAccountForTesting(env.slot, env.clientId);
        env.fake.requests.clear();
        await controller.restoreFromCloud();
        await controller.deleteCloudBackup();
        for (final request in env.fake.requests) {
          expect(request['@client_id'], env.clientId);
        }
      },
    );

    test(
      'each slot warms the bot user before its first custom request',
      () async {
        final env = await openAccount();
        final otherSlot = env.client.addSlot();
        final otherClient = env.client.clientId(otherSlot)!;
        expect(otherClient, isNot(env.clientId));
        // One shared client: the numeric bot id is cached across slots, but
        // every slot's own TDLib user cache must be warmed separately.
        final storage = CloudStorageClient(client: env.client);

        await storage.saveValue('key_a', 'v', accountSlot: env.slot);
        await storage.saveValue('key_b', 'v', accountSlot: otherSlot);

        // searchPublicChat ran on BOTH clients, in order, before each one's
        // first sendWebAppCustomRequest.
        final resolves = env.fake.requests
            .where((r) => r['@type'] == 'searchPublicChat')
            .map((r) => r['@client_id'])
            .toList();
        expect(resolves, [env.clientId, otherClient]);
        expect(env.fake.storeFor(env.clientId)['key_a'], 'v');
        expect(env.fake.storeFor(otherClient)['key_b'], 'v');

        // A warmed slot reuses the cached id without resolving again.
        env.fake.requests.clear();
        await storage.saveValue('key_c', 'v', accountSlot: env.slot);
        expect(
          env.fake.requests.where((r) => r['@type'] == 'searchPublicChat'),
          isEmpty,
        );
        expect(env.fake.storeFor(env.clientId)['key_c'], 'v');
      },
    );
  });

  group('transport limits', () {
    test('getValues splits reads into batches of 50', () async {
      final env = await openAccount();
      final storage = CloudStorageClient(client: env.client);
      final store = env.fake.storeFor(env.clientId);
      final keys = [for (var i = 0; i < 120; i++) 'key_$i'];
      for (final key in keys) {
        store[key] = 'v';
      }

      final values = await storage.getValues(keys, accountSlot: env.slot);
      expect(values.length, 120);
      final reads = env.fake.calls
          .where((c) => c.method == 'getStorageValues')
          .toList();
      expect(reads.length, 3);
      expect((reads[0].params['keys'] as List).length, 50);
      expect((reads[1].params['keys'] as List).length, 50);
      expect((reads[2].params['keys'] as List).length, 20);
    });

    test('illegal keys and oversized values fail before the network', () async {
      final env = await openAccount();
      final storage = CloudStorageClient(client: env.client);
      await expectLater(
        storage.saveValue('bad key!', 'v', accountSlot: env.slot),
        throwsA(isA<CloudStorageException>()),
      );
      await expectLater(
        storage.saveValue('ok_key', 'x' * 4097, accountSlot: env.slot),
        throwsA(
          isA<CloudStorageException>().having(
            (e) => e.messageKey,
            'messageKey',
            'cloudSyncErrorTooLarge',
          ),
        ),
      );
      expect(env.fake.calls, isEmpty);
    });
  });
}

/// In-memory CloudStorage KV keyed by the routed TDLib client id, answering
/// the four reserved custom methods exactly as the bot would.
class _CloudStorageFake {
  final Map<int, Map<String, String>> stores = {};
  final List<({int clientId, String method, Map<String, Object?> params})>
  calls = [];
  final List<Map<String, dynamic>> requests = [];
  void Function(Map<String, dynamic> request, int clientId)? onRequest;

  /// Clients that have loaded the bot user via searchPublicChat. Each TDLib
  /// client keeps its own user cache, and sendWebAppCustomRequest resolves
  /// the bot with get_input_user — a client that never loaded the user
  /// answers "User not found", exactly like the real transport.
  final Set<int> _botResolvedClients = {};

  Map<String, String> storeFor(int clientId) =>
      stores.putIfAbsent(clientId, () => {});

  Future<Map<String, dynamic>> respond(
    Map<String, dynamic> request,
    int clientId,
  ) async {
    requests.add({...request, '@client_id': clientId});
    onRequest?.call(request, clientId);
    final type = request['@type'];
    if (type == 'searchPublicChat') {
      _botResolvedClients.add(clientId);
      return {
        '@type': 'chat',
        'id': CloudStorageClient.botUserId,
        'type': {
          '@type': 'chatTypePrivate',
          'user_id': CloudStorageClient.botUserId,
        },
      };
    }
    if (type == 'sendWebAppCustomRequest') {
      expect(request['bot_user_id'], CloudStorageClient.botUserId);
      if (!_botResolvedClients.contains(clientId)) {
        return {'@type': 'error', 'code': 400, 'message': 'User not found'};
      }
      final method = request['method'] as String;
      final params =
          jsonDecode(request['parameters'] as String) as Map<String, Object?>;
      calls.add((clientId: clientId, method: method, params: params));
      final store = storeFor(clientId);
      switch (method) {
        case 'saveStorageValue':
          store[params['key'] as String] = params['value'] as String;
          return {'@type': 'customRequestResult', 'result': ''};
        case 'getStorageValues':
          final keys = (params['keys'] as List).cast<String>();
          final out = <String, String>{
            for (final key in keys)
              if (store.containsKey(key)) key: store[key]!,
          };
          return {'@type': 'customRequestResult', 'result': jsonEncode(out)};
        case 'deleteStorageValues':
          for (final key in (params['keys'] as List).cast<String>()) {
            store.remove(key);
          }
          return {'@type': 'customRequestResult', 'result': ''};
        case 'getStorageKeys':
          return {
            '@type': 'customRequestResult',
            'result': jsonEncode(store.keys.toList()),
          };
        default:
          throw StateError('unexpected custom method $method');
      }
    }
    return {'@type': 'ok'};
  }
}

class _FakeBindings implements TdBindings {
  int _nextClientId = 100;

  @override
  int createClientId() => _nextClientId++;

  @override
  void send(int clientId, String request) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
