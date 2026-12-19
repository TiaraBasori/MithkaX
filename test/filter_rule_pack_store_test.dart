import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/settings/privacy_security/filter_rule_channel_source.dart';
import 'package:mithka/settings/privacy_security/filter_rule_pack_store.dart';
import 'package:mithka/settings/privacy_security/keyword_blocker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory temporary;
  late SharedPreferences prefs;
  late _FakeSource source;
  late FilterRulePackStore store;
  late Map<int, String> rules;
  late List<FilterRulePack> packs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    // Reset the global sink so each test starts with no manual or pack rules.
    KeywordBlocker.shared.initialize(prefs);
    KeywordBlocker.shared.setPackRules(const []);

    temporary = await Directory.systemTemp.createTemp('filter_rule_store');
    messenger.setMockMethodCallHandler(paths, (call) async => temporary.path);

    const pack1Body = '# pack1\nre:vpn\nre:airport\n';
    const pack2Body = '# pack2\nre:casino\nre:vpn\n';
    rules = {64: pack1Body, 68: pack2Body};
    packs = const [
      FilterRulePack(
        id: 'pack1',
        name: '规则包1',
        edition: 'targeted',
        risk: 'low',
        count: 2,
        recommended: true,
        channelMessageId: 64,
        sizeBytes: pack1Body.length,
        chatId: -100,
      ),
      FilterRulePack(
        id: 'pack2',
        name: '规则包2',
        edition: 'broad',
        risk: 'medium',
        count: 2,
        recommended: false,
        channelMessageId: 68,
        sizeBytes: pack2Body.length,
        chatId: -100,
      ),
    ];
    source = _FakeSource(packs, rules);
    store = FilterRulePackStore()..debugChannelSource = source;
    store.initialize(prefs);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    try {
      await temporary.delete(recursive: true);
    } catch (_) {}
  });

  test('defaults to no enabled packs and no pack rules', () async {
    store.initialize(prefs);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(store.enabledCount, 0);
    expect(store.isEnabled('pack1'), isFalse);
    expect(KeywordBlocker.shared.packRules, isEmpty);
    expect(KeywordBlocker.shared.hasTextRules, isFalse);
  });

  test('enable merges and dedups rules; disable removes them', () async {
    await store.loadCatalog();
    expect(store.packs.length, 2);

    expect(await store.setPackEnabled('pack1', true), isTrue);
    expect(store.isEnabled('pack1'), isTrue);
    expect(source.downloads, [64]);
    expect(
      KeywordBlocker.shared.packRules,
      containsAll(['re:vpn', 're:airport']),
    );

    expect(await store.setPackEnabled('pack2', true), isTrue);
    final union = KeywordBlocker.shared.packRules;
    expect(union, containsAll(['re:vpn', 're:airport', 're:casino']));
    expect(
      union.where((r) => r == 're:vpn').length,
      1,
      reason: 'the shared rule must be deduped across packs',
    );

    expect(await store.setPackEnabled('pack1', false), isTrue);
    expect(store.isEnabled('pack1'), isFalse);
    final remaining = KeywordBlocker.shared.packRules;
    expect(remaining, contains('re:casino'));
    expect(remaining, isNot(contains('re:airport')));
  });

  test('manual keywords stay separate from pack rules', () async {
    KeywordBlocker.shared.add('manualword');
    await store.loadCatalog();
    await store.setPackEnabled('pack1', true);

    expect(KeywordBlocker.shared.keywords, ['manualword']);
    expect(
      prefs.getStringList('spamBlockKeywords'),
      ['manualword'],
      reason: 'pack rules must never be written into the manual keyword pref',
    );
    expect(KeywordBlocker.shared.packRules, contains('re:vpn'));
    expect(KeywordBlocker.shared.packRules, isNot(contains('manualword')));
    expect(KeywordBlocker.shared.matches('a manualword here'), isTrue);
    expect(KeywordBlocker.shared.matches('cheap VPN offer'), isTrue);
    expect(KeywordBlocker.shared.matches('nothing relevant'), isFalse);
  });

  test('initialize re-derives pack rules from cached files', () async {
    await store.loadCatalog();
    await store.setPackEnabled('pack1', true);
    final downloadsBefore = source.downloads.length;

    // A fresh process: clear the sink, then initialize from prefs + cache.
    KeywordBlocker.shared.setPackRules(const []);
    final restarted = FilterRulePackStore()..debugChannelSource = source;
    restarted.initialize(prefs);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(restarted.isEnabled('pack1'), isTrue);
    expect(KeywordBlocker.shared.packRules, contains('re:vpn'));
    expect(
      source.downloads.length,
      downloadsBefore,
      reason: 'initialize reads the cached file, it does not re-download',
    );
  });

  test('offline falls back to the cached catalog', () async {
    await store.loadCatalog();
    expect(store.packs.length, 2);
    source.online = false;
    final offline = FilterRulePackStore()..debugChannelSource = source;
    await offline.loadCatalog(forceRefresh: true);
    expect(offline.packs.length, 2);
    expect(offline.hasCatalogError, isFalse);
  });

  test('parseRules skips comments and blank lines', () {
    expect(FilterRulePackStore.parseRules('# c\n\nre:a\n// x\nre:b\n'), [
      're:a',
      're:b',
    ]);
  });

  test('legacy enabled ids migrate to the two consolidated packs', () async {
    await prefs.setStringList('filterRulePacks.enabled', [
      'targeted-vpn',
      'targeted-gambling',
      'broad-ads',
      'pack2',
    ]);
    final migrated = FilterRulePackStore()..debugChannelSource = source;
    migrated.initialize(prefs);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(migrated.enabledPackIds, {'pack1', 'pack2'});
    expect(
      prefs.getStringList('filterRulePacks.enabled'),
      ['pack1', 'pack2'],
      reason: 'the migrated choice must be persisted once',
    );
  });

  test('migration unions with an existing pack choice and dedupes', () async {
    await prefs.setStringList('filterRulePacks.enabled', [
      'targeted-vpn',
      'pack1',
    ]);
    final migrated = FilterRulePackStore()..debugChannelSource = source;
    migrated.initialize(prefs);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(migrated.enabledPackIds, {'pack1'});
    expect(prefs.getStringList('filterRulePacks.enabled'), ['pack1']);
  });

  test('a fresh install enables nothing and writes no migration', () async {
    final fresh = FilterRulePackStore()..debugChannelSource = source;
    fresh.initialize(prefs);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(fresh.enabledPackIds, isEmpty);
    expect(prefs.getStringList('filterRulePacks.enabled'), isNull);
  });

  test('migrated enabled packs restore their rules without a toggle', () async {
    await prefs.setStringList('filterRulePacks.enabled', ['targeted-vpn']);
    final migrated = FilterRulePackStore()..debugChannelSource = source;
    migrated.initialize(prefs);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(migrated.enabledPackIds, {'pack1'});
    expect(
      KeywordBlocker.shared.packRules,
      isEmpty,
      reason: 'the fresh v2 cache holds no pack1 rule file yet',
    );

    await migrated.loadCatalog();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(migrated.isEnabled('pack1'), isTrue);
    expect(source.downloads, [64]);
    expect(
      KeywordBlocker.shared.packRules,
      containsAll(['re:vpn', 're:airport']),
      reason: 'the silent auto-download restored the migrated pack rules',
    );
    expect(KeywordBlocker.shared.matches('cheap VPN offer'), isTrue);

    // A second catalog adoption must not re-download a verified file.
    await migrated.loadCatalog(forceRefresh: true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(source.downloads, [64]);
  });

  test(
    'a failed restore keeps the pack enabled and retries on the next load',
    () async {
      await prefs.setStringList('filterRulePacks.enabled', ['targeted-vpn']);
      source.failOnce.add(64);
      final migrated = FilterRulePackStore()..debugChannelSource = source;
      migrated.initialize(prefs);
      await migrated.loadCatalog();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(source.downloads, [64], reason: 'the restore attempt happened');
      expect(migrated.isEnabled('pack1'), isTrue);
      expect(KeywordBlocker.shared.packRules, isEmpty);

      await migrated.loadCatalog(forceRefresh: true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(source.downloads, [64, 64]);
      expect(
        KeywordBlocker.shared.packRules,
        containsAll(['re:vpn', 're:airport']),
      );
    },
  );

  test('cache dir is v2; a stale v1 catalog is never adopted', () async {
    expect(FilterRulePackStore.cacheDirectoryName, 'filter_rule_packs_v2');
    // A leftover 15-pack-era catalog from the old cache directory.
    final staleDir = Directory('${temporary.path}/filter_rule_packs_v1');
    await staleDir.create(recursive: true);
    await File('${staleDir.path}/catalog.json').writeAsString(
      jsonEncode({
        'chat_id': -100,
        'packs': [for (final pack in packs) pack.toCatalogJson()],
      }),
    );
    source.online = false;
    await store.loadCatalog();
    expect(
      store.packs,
      isEmpty,
      reason: 'the v1 cache must not be adopted by the v2 store',
    );
    expect(store.hasCatalogError, isTrue);

    // Online: the fresh catalog lands in the v2 directory and is re-read
    // offline by a restarted store.
    source.online = true;
    await store.loadCatalog(forceRefresh: true);
    expect(store.packs.length, 2);
    final v2Cache = File('${temporary.path}/filter_rule_packs_v2/catalog.json');
    expect(await v2Cache.exists(), isTrue);
    source.online = false;
    final restarted = FilterRulePackStore()..debugChannelSource = source;
    await restarted.loadCatalog();
    expect(restarted.packs.length, 2);
    expect(restarted.hasCatalogError, isFalse);
  });

  test('concurrent enables of both packs both succeed', () async {
    await store.loadCatalog();
    final gate1 = Completer<void>();
    final gate2 = Completer<void>();
    source.gates[64] = gate1;
    source.gates[68] = gate2;

    final enable1 = store.setPackEnabled('pack1', true);
    final enable2 = store.setPackEnabled('pack2', true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      source.downloads,
      containsAll([64, 68]),
      reason: 'both downloads run at once; neither enable blocks the other',
    );

    gate1.complete();
    gate2.complete();
    expect(await enable1, isTrue);
    expect(await enable2, isTrue);
    expect(store.enabledPackIds, {'pack1', 'pack2'});
    expect(
      KeywordBlocker.shared.packRules,
      containsAll(['re:vpn', 're:airport', 're:casino']),
    );
  });

  test('the two-pack catalog parses risk codes and recommendations', () {
    const body =
        '#filtersv1\n{"packs":['
        '{"id":"pack1","name":"规则包1","edition":"targeted",'
        '"risk":"low","count":228,"recommended":true,"file":70,"size":4096},'
        '{"id":"pack2","name":"规则包2","edition":"broad",'
        '"risk":"medium","count":813,"recommended":false,"file":71,"size":16384}'
        ']}';
    final parsed = FilterRuleChannelSource.parseCatalogBody(body);
    expect(parsed, isNotNull);
    expect(parsed!.length, 2);
    expect(parsed[0].id, 'pack1');
    expect(parsed[0].risk, 'low');
    expect(parsed[0].edition, 'targeted');
    expect(parsed[0].isTargeted, isTrue);
    expect(parsed[0].recommended, isTrue);
    expect(parsed[0].count, 228);
    expect(parsed[0].channelMessageId, 70);
    expect(parsed[0].sizeBytes, 4096);
    expect(parsed[1].id, 'pack2');
    expect(parsed[1].risk, 'medium');
    expect(parsed[1].edition, 'broad');
    expect(parsed[1].recommended, isFalse);
    expect(parsed[1].count, 813);
  });
}

/// Scripted channel source: serves a fixed catalog and rule documents from an
/// in-memory map, recording every download by message id.
class _FakeSource implements FilterRuleChannelSource {
  _FakeSource(this.packs, this.rules);

  final List<FilterRulePack> packs;
  final Map<int, String> rules;
  final List<int> downloads = [];
  final Map<int, Completer<void>> gates = {};

  /// Message ids whose next download attempt fails once (then succeeds).
  final Set<int> failOnce = {};
  bool online = true;

  @override
  Future<List<FilterRulePack>?> fetchCatalog() async => online ? packs : null;

  @override
  Future<int?> downloadPack({
    required int chatId,
    required int messageId,
    required String destPath,
    void Function(double progress)? onProgress,
  }) async {
    final body = rules[messageId];
    if (body == null) return null;
    downloads.add(messageId);
    if (failOnce.remove(messageId)) return null;
    final gate = gates[messageId];
    if (gate != null) await gate.future;
    final file = File(destPath);
    await file.parent.create(recursive: true);
    await file.writeAsString(body, flush: true);
    onProgress?.call(1);
    return file.lengthSync();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
