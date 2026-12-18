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

    const vpnBody = '# targeted-vpn\nre:vpn\nre:airport\n';
    const gamblingBody = '# targeted-gambling\nre:casino\nre:vpn\n';
    rules = {64: vpnBody, 68: gamblingBody};
    packs = const [
      FilterRulePack(
        id: 'targeted-vpn',
        name: '机场类',
        edition: 'targeted',
        risk: '低',
        count: 2,
        recommended: true,
        channelMessageId: 64,
        sizeBytes: vpnBody.length,
        chatId: -100,
      ),
      FilterRulePack(
        id: 'targeted-gambling',
        name: '黑产赌博类',
        edition: 'targeted',
        risk: '低',
        count: 2,
        recommended: true,
        channelMessageId: 68,
        sizeBytes: gamblingBody.length,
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
    expect(store.isEnabled('targeted-vpn'), isFalse);
    expect(KeywordBlocker.shared.packRules, isEmpty);
    expect(KeywordBlocker.shared.hasTextRules, isFalse);
  });

  test('enable merges and dedups rules; disable removes them', () async {
    await store.loadCatalog();
    expect(store.packs.length, 2);

    expect(await store.setPackEnabled('targeted-vpn', true), isTrue);
    expect(store.isEnabled('targeted-vpn'), isTrue);
    expect(source.downloads, [64]);
    expect(
      KeywordBlocker.shared.packRules,
      containsAll(['re:vpn', 're:airport']),
    );

    expect(await store.setPackEnabled('targeted-gambling', true), isTrue);
    final union = KeywordBlocker.shared.packRules;
    expect(union, containsAll(['re:vpn', 're:airport', 're:casino']));
    expect(
      union.where((r) => r == 're:vpn').length,
      1,
      reason: 'the shared rule must be deduped across packs',
    );

    expect(await store.setPackEnabled('targeted-vpn', false), isTrue);
    expect(store.isEnabled('targeted-vpn'), isFalse);
    final remaining = KeywordBlocker.shared.packRules;
    expect(remaining, contains('re:casino'));
    expect(remaining, isNot(contains('re:airport')));
  });

  test('manual keywords stay separate from pack rules', () async {
    KeywordBlocker.shared.add('manualword');
    await store.loadCatalog();
    await store.setPackEnabled('targeted-vpn', true);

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
    await store.setPackEnabled('targeted-vpn', true);
    final downloadsBefore = source.downloads.length;

    // A fresh process: clear the sink, then initialize from prefs + cache.
    KeywordBlocker.shared.setPackRules(const []);
    final restarted = FilterRulePackStore()..debugChannelSource = source;
    restarted.initialize(prefs);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(restarted.isEnabled('targeted-vpn'), isTrue);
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
}

/// Scripted channel source: serves a fixed catalog and rule documents from an
/// in-memory map, recording every download by message id.
class _FakeSource implements FilterRuleChannelSource {
  _FakeSource(this.packs, this.rules);

  final List<FilterRulePack> packs;
  final Map<int, String> rules;
  final List<int> downloads = [];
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
    final file = File(destPath);
    await file.parent.create(recursive: true);
    await file.writeAsString(body, flush: true);
    onProgress?.call(1);
    return file.lengthSync();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
