import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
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
    packs = [
      const FilterRulePack(
        id: 'targeted-vpn',
        name: '机场类',
        edition: 'targeted',
        risk: '低',
        riskCode: 'low',
        count: 2,
        recommended: true,
        channelMessageId: 64,
        sizeBytes: vpnBody.length,
        chatId: -100,
      ),
      const FilterRulePack(
        id: 'targeted-gambling',
        name: '黑产赌博类',
        edition: 'targeted',
        risk: '低',
        riskCode: 'low',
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
    // Dispose cancels the deferred startup sync so it cannot leak into the
    // next test; then let any in-flight real I/O drain.
    store.dispose();
    messenger.setMockMethodCallHandler(paths, null);
    try {
      await temporary.delete(recursive: true);
    } catch (_) {}
  });

  /// The startup sync is deferred past the first frame (a short timer plus
  /// a frame gate). Plain tests never pump a frame, so the gate stays closed
  /// forever and the timer alone decides — exactly the old shape. Tests that
  /// want the device shape drive one frame with [pumpOneFrame].
  Future<void> settleStartup() =>
      Future<void>.delayed(const Duration(milliseconds: 300));

  /// Drives one real scheduler frame (schedule/begin/draw) so the frame gate
  /// in `initialize` opens the way it does on a device.
  Future<void> pumpOneFrame() async {
    final binding = SchedulerBinding.instance;
    binding.scheduleFrame();
    binding.handleBeginFrame(const Duration(milliseconds: 16));
    binding.handleDrawFrame();
    // endOfFrame hangs in a plain test after the first manual frame was
    // consumed (it re-arms scheduleFrame); waiting it out is not needed —
    // the postFrameCallbacks have already run synchronously in
    // handleDrawFrame.
  }

  test('defaults to no enabled packs and no pack rules', () async {
    await settleStartup();
    expect(store.enabledCount, 0);
    expect(store.isEnabled('targeted-vpn'), isFalse);
    expect(KeywordBlocker.shared.packRules, isEmpty);
    expect(KeywordBlocker.shared.hasTextRules, isFalse);
  });

  test('enabling before download is fail-closed and never downloads', () async {
    await store.loadCatalog();
    expect(store.isDownloaded('targeted-vpn'), isFalse);
    expect(await store.setPackEnabled('targeted-vpn', true), isFalse);
    expect(store.isEnabled('targeted-vpn'), isFalse);
    expect(source.downloads, isEmpty);
    expect(KeywordBlocker.shared.packRules, isEmpty);
  });

  test('download-all caches every pack; toggles then hit no network', () async {
    await store.loadCatalog();
    expect(await store.downloadAllPacks(), isTrue);
    expect(source.downloads, containsAll([64, 68]));
    expect(store.isDownloaded('targeted-vpn'), isTrue);
    expect(store.isDownloaded('targeted-gambling'), isTrue);
    expect(store.allPacksDownloaded, isTrue);
    final downloadsAfterDownloadAll = source.downloads.length;

    expect(await store.setPackEnabled('targeted-vpn', true), isTrue);
    expect(store.isEnabled('targeted-vpn'), isTrue);
    expect(
      source.downloads.length,
      downloadsAfterDownloadAll,
      reason: 'a toggle after download must not hit the channel source',
    );
    expect(
      KeywordBlocker.shared.packRules,
      containsAll(['re:vpn', 're:airport']),
    );

    expect(await store.setPackEnabled('targeted-gambling', true), isTrue);
    expect(source.downloads.length, downloadsAfterDownloadAll);
    final union = KeywordBlocker.shared.packRules;
    expect(union, containsAll(['re:vpn', 're:airport', 're:casino']));
    expect(
      union.where((r) => r == 're:vpn').length,
      1,
      reason: 'the shared rule must be deduped across packs',
    );

    expect(await store.setPackEnabled('targeted-vpn', false), isTrue);
    expect(store.isEnabled('targeted-vpn'), isFalse);
    expect(source.downloads.length, downloadsAfterDownloadAll);
    final remaining = KeywordBlocker.shared.packRules;
    expect(remaining, contains('re:casino'));
    expect(remaining, isNot(contains('re:airport')));
  });

  test('the enabled choice persists as the per-category ids', () async {
    await store.loadCatalog();
    await store.downloadAllPacks();
    await store.setPackEnabled('targeted-vpn', true);
    await store.setPackEnabled('targeted-gambling', true);
    expect(
      prefs.getStringList('filterRulePacks.enabled'),
      ['targeted-gambling', 'targeted-vpn'],
      reason: 'the exact per-category ids are persisted, sorted',
    );

    await store.setPackEnabled('targeted-vpn', false);
    expect(prefs.getStringList('filterRulePacks.enabled'), [
      'targeted-gambling',
    ]);
  });

  test('initialize reads stored ids as-is, without any migration', () async {
    await prefs.setStringList('filterRulePacks.enabled', [
      'targeted-vpn',
      'broad-ads',
    ]);
    final restarted = FilterRulePackStore()..debugChannelSource = source;
    restarted.initialize(prefs);
    await settleStartup();

    expect(restarted.enabledPackIds, {'targeted-vpn', 'broad-ads'});
    expect(
      prefs.getStringList('filterRulePacks.enabled'),
      ['targeted-vpn', 'broad-ads'],
      reason: 'initialize must not rewrite the stored choice',
    );
    restarted.dispose();
  });

  test('manual keywords stay separate from pack rules', () async {
    KeywordBlocker.shared.add('manualword');
    await store.loadCatalog();
    await store.downloadAllPacks();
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

  test('initialize defers the cached-file sync past startup', () async {
    await store.loadCatalog();
    await store.downloadAllPacks();
    await store.setPackEnabled('targeted-vpn', true);

    // A fresh process: clear the sink, then initialize from prefs + cache.
    KeywordBlocker.shared.setPackRules(const []);
    final restarted = FilterRulePackStore()..debugChannelSource = source;
    restarted.initialize(prefs);
    expect(
      KeywordBlocker.shared.packRules,
      isEmpty,
      reason: 'initialize must not read/compile on the startup path',
    );
    await pumpOneFrame();
    await settleStartup();
    expect(restarted.isEnabled('targeted-vpn'), isTrue);
    expect(KeywordBlocker.shared.packRules, contains('re:vpn'));
    restarted.dispose();
  });

  test(
    'the startup union does not notify before the first frame has passed',
    () async {
      await store.loadCatalog();
      await store.downloadAllPacks();
      await store.setPackEnabled('targeted-vpn', true);

      // A fresh process: the union's notify fans out to every preview
      // listener at once. It must not land while the first chat-list frame
      // is still pending — only after the frame has completed.
      KeywordBlocker.shared.setPackRules(const []);
      var notified = false;
      void onNotify() => notified = true;
      KeywordBlocker.shared.addListener(onNotify);
      addTearDown(() => KeywordBlocker.shared.removeListener(onNotify));

      final restarted = FilterRulePackStore()..debugChannelSource = source;
      restarted.initialize(prefs);

      // The deferred timer fires (the 200 ms startup delay elapses) while
      // the FIRST FRAME is still pending — the exact overlap a cold start
      // has when the chat list is still painting its first rows. The union
      // must hold until the frame has completed.
      final binding = SchedulerBinding.instance;
      var frameDone = false;
      binding.addPostFrameCallback((_) => frameDone = true);
      binding.scheduleFrame();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(
        KeywordBlocker.shared.packRules,
        isEmpty,
        reason:
            'the startup timer elapsed but the first frame is still '
            'pending; the union must hold until the frame completes',
      );
      expect(frameDone, isFalse);

      // Completing the frame opens the gate; the owed sync then lands.
      binding.handleBeginFrame(const Duration(milliseconds: 16));
      binding.handleDrawFrame();
      expect(frameDone, isTrue);
      await settleStartup();
      expect(KeywordBlocker.shared.packRules, contains('re:vpn'));
      expect(notified, isTrue);
      restarted.dispose();
    },
  );

  test('initialize re-derives pack rules from cached files', () async {
    await store.loadCatalog();
    await store.downloadAllPacks();
    await store.setPackEnabled('targeted-vpn', true);
    final downloadsBefore = source.downloads.length;

    // A fresh process: clear the sink, then initialize from prefs + cache.
    KeywordBlocker.shared.setPackRules(const []);
    final restarted = FilterRulePackStore()..debugChannelSource = source;
    restarted.initialize(prefs);
    await pumpOneFrame();
    await settleStartup();

    expect(restarted.isEnabled('targeted-vpn'), isTrue);
    expect(restarted.isDownloaded('targeted-vpn'), isTrue);
    expect(KeywordBlocker.shared.packRules, contains('re:vpn'));
    expect(
      source.downloads.length,
      downloadsBefore,
      reason: 'initialize reads the cached file, it does not re-download',
    );
    restarted.dispose();
  });

  test(
    'update re-downloads only size-mismatched packs, enabled set intact',
    () async {
      await store.loadCatalog();
      await store.downloadAllPacks();
      await store.setPackEnabled('targeted-vpn', true);
      await store.setPackEnabled('targeted-gambling', true);
      final downloadsBefore = source.downloads.length;

      // The channel republishes the gambling pack with a new body/size.
      const newGamblingBody =
          '# targeted-gambling\nre:casino\nre:vpn\nre:bet\n';
      source.rules[68] = newGamblingBody;
      source.packs[1] = const FilterRulePack(
        id: 'targeted-gambling',
        name: '黑产赌博类',
        edition: 'targeted',
        risk: '低',
        riskCode: 'low',
        count: 3,
        recommended: true,
        channelMessageId: 68,
        sizeBytes: newGamblingBody.length,
        chatId: -100,
      );

      expect(await store.downloadAllPacks(forceRefresh: true), isTrue);
      expect(
        source.downloads.sublist(downloadsBefore),
        [68],
        reason: 'a pack already current is not re-downloaded',
      );
      expect(store.enabledPackIds, {'targeted-vpn', 'targeted-gambling'});
      expect(store.allPacksDownloaded, isTrue);
      expect(KeywordBlocker.shared.packRules, contains('re:bet'));
    },
  );

  test(
    'a downloaded pack toggles while another pack is still downloading',
    () async {
      await store.loadCatalog();
      final gate = Completer<void>();
      source.gates[68] = gate;
      final downloadAll = store.downloadAllPacks();

      // Wait for the vpn pack (first in the catalog) to land while the
      // gambling pack is held in flight. Poll the STORE, not the fake's
      // request log: the log records the request before the copy/parse
      // completes, and on a slow shared runner that gap is real (this test
      // flaked there exactly that way while passing dozens of local runs).
      var waited = 0;
      while (!store.isDownloaded('targeted-vpn') && waited < 300) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        waited++;
      }
      expect(source.downloads, contains(64));
      expect(store.isDownloaded('targeted-vpn'), isTrue);
      expect(await store.setPackEnabled('targeted-vpn', true), isTrue);
      expect(KeywordBlocker.shared.packRules, contains('re:vpn'));

      gate.complete();
      expect(await downloadAll, isTrue);
      expect(store.allPacksDownloaded, isTrue);
    },
  );

  test('offline falls back to the cached catalog', () async {
    await store.loadCatalog();
    expect(store.packs.length, 2);
    source.online = false;
    final offline = FilterRulePackStore()..debugChannelSource = source;
    await offline.loadCatalog(forceRefresh: true);
    expect(offline.packs.length, 2);
    expect(offline.hasCatalogError, isFalse);
    expect(
      offline.packs.first.riskCode,
      'low',
      reason: 'the cached catalog round-trip must keep the risk code',
    );
    expect(offline.packs.first.risk, '低');
    offline.dispose();
  });

  test('parseRules skips comments and blank lines', () {
    expect(FilterRulePackStore.parseRules('# c\n\nre:a\n// x\nre:b\n'), [
      're:a',
      're:b',
    ]);
  });

  test('the catalog parses risk codes alongside the verbatim risk label', () {
    const body =
        '#filtersv1\n{"packs":['
        '{"id":"targeted-vpn","name":"机场类","edition":"targeted",'
        '"risk":"低","riskCode":"low","count":228,"recommended":true,'
        '"file":70,"size":4096},'
        '{"id":"broad-ads","name":"广告推广类","edition":"broad",'
        '"risk":"中","riskCode":"medium","count":813,"recommended":false,'
        '"file":71,"size":16384}'
        ']}';
    final parsed = FilterRuleChannelSource.parseCatalogBody(body);
    expect(parsed, isNotNull);
    expect(parsed!.length, 2);
    expect(parsed[0].id, 'targeted-vpn');
    expect(parsed[0].riskCode, 'low');
    expect(parsed[0].risk, '低');
    expect(parsed[0].edition, 'targeted');
    expect(parsed[0].isTargeted, isTrue);
    expect(parsed[0].recommended, isTrue);
    expect(parsed[0].count, 228);
    expect(parsed[0].channelMessageId, 70);
    expect(parsed[0].sizeBytes, 4096);
    expect(parsed[1].id, 'broad-ads');
    expect(parsed[1].riskCode, 'medium');
    expect(parsed[1].risk, '中');
    expect(parsed[1].edition, 'broad');
    expect(parsed[1].isTargeted, isFalse);
    expect(parsed[1].recommended, isFalse);
    expect(parsed[1].count, 813);

    // An older catalog without riskCode still parses; risk stays verbatim.
    const legacy =
        '#filtersv1\n{"packs":[{"id":"targeted-vpn","name":"机场类",'
        '"edition":"targeted","risk":"低","count":228,"recommended":true,'
        '"file":70,"size":4096}]}';
    final old = FilterRuleChannelSource.parseCatalogBody(legacy);
    expect(old, isNotNull);
    expect(old!.single.riskCode, isNull);
    expect(old.single.risk, '低');
  });

  test(
    'a transient per-pack failure is retried and the batch still completes',
    () async {
      await store.loadCatalog();
      // The gambling pack fails the first pass (a transient network blip),
      // then lands on the retry round: the batch must report success.
      source.failFirstAttempts.add(68);
      final progressed = <double>[];
      expect(await store.downloadAllPacks(onProgress: progressed.add), isTrue);
      expect(
        source.downloads,
        [64, 68, 68],
        reason: 'the failing pack is re-requested once, not just dropped',
      );
      expect(store.allPacksDownloaded, isTrue);
      expect(store.isDownloaded('targeted-gambling'), isTrue);
      expect(progressed, isNotEmpty);
    },
  );

  test('a permanently failing pack is bounded, other packs still succeed, '
      'and the result distinguishes partial from total failure', () async {
    await store.loadCatalog();
    // The gambling pack fails every attempt; vpn downloads fine.
    source.rules.remove(68);
    final result = await store.downloadAllPacks();
    expect(result, isFalse);
    // The surviving pack stays cached and toggleable — no blanket failure
    // that strands the packs that did land.
    expect(store.isDownloaded('targeted-vpn'), isTrue);
    expect(store.isDownloaded('targeted-gambling'), isFalse);
    expect(await store.setPackEnabled('targeted-vpn', true), isTrue);
    expect(KeywordBlocker.shared.packRules, contains('re:vpn'));
    expect(KeywordBlocker.shared.packRules, isNot(contains('re:casino')));
    // Bounded: the failing pack is attempted once in the sweep plus once
    // in the batch retry round — never an unbounded loop.
    expect(source.downloads, [64, 68, 68]);
  });

  test('a pack frozen at full byte progress never fills the ring and the '
      'batch moves on', () async {
    // Regression (report C): a pack whose byte progress hits 1.0 while
    // its copy never lands must not paint a full ring, and must not hold
    // the batch hostage — the next pack still downloads, the batch ends
    // with a partial-failure report, and only a fully cached batch ever
    // reaches overall 1.0.
    await store.loadCatalog();
    source.stuckFullPrefix.add(68);
    final progressed = <double>[];
    final result = await store.downloadAllPacks(onProgress: progressed.add);
    expect(result, isFalse, reason: 'the frozen pack never lands');
    // The batch moved on: the pack after the stuck one still downloaded
    // (and the stuck one was re-requested in the batch retry round).
    expect(source.downloads, [64, 68, 68]);
    expect(store.isDownloaded('targeted-vpn'), isTrue);
    expect(store.isDownloaded('targeted-gambling'), isFalse);
    // The ring never reaches a full circle: the stuck pack's byte
    // progress is capped below a full slice, its pack step reports the
    // (done/total) fraction — never 1.0 — and the final retry-round step
    // reports the cached fraction 1/2.
    expect(
      progressed.where((p) => p >= 1.0),
      isEmpty,
      reason:
          'overall progress must stay below 1.0 while a pack is '
          'frozen and unfetched',
    );
    expect(progressed, isNotEmpty);
    expect(progressed.last, 0.5, reason: 'the final cached fraction');
    expect(store.downloadProgress, isNull, reason: 'cleared after batch');
  });

  test('a recovered retry round fills the ring to exactly 1.0', () async {
    // The complement of the frozen-pack case: when the retry round DOES
    // recover every pack, the ring closes to 1.0 — via the final cached
    // step, never via byte progress alone.
    await store.loadCatalog();
    source.failFirstAttempts.add(64);
    source.failFirstAttempts.add(68);
    final progressed = <double>[];
    expect(await store.downloadAllPacks(onProgress: progressed.add), isTrue);
    expect(store.allPacksDownloaded, isTrue);
    expect(
      progressed.where((p) => p >= 1.0),
      hasLength(1),
      reason: 'exactly one full-circle report — the batch-complete step',
    );
    expect(progressed.last, 1.0);
  });
}

/// Scripted channel source: serves a fixed catalog and rule documents from an
/// in-memory map, recording every download by message id. The catalog and
/// rule bodies are mutable so a test can republish a pack with a new size.
class _FakeSource implements FilterRuleChannelSource {
  _FakeSource(this.packs, this.rules);

  List<FilterRulePack> packs;
  final Map<int, String> rules;
  final List<int> downloads = [];
  final Map<int, Completer<void>> gates = {};

  /// Message ids that fail exactly the first download attempt (transient
  /// network blip): the retry round must recover them.
  final Set<int> failFirstAttempts = {};
  final Map<int, int> attempts = {};

  /// Message ids that freeze at full byte progress without ever landing a
  /// file (the stuck shape from report C): every poll reports prefix ==
  /// total, the pack never completes.
  final Set<int> stuckFullPrefix = {};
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
    // A missing body is a permanent failure (the fake answers null for
    // every attempt), but the ATTEMPT is still recorded below — real TDLib
    // sees the request even when it answers an error.
    final attempt = (attempts[messageId] ?? 0) + 1;
    attempts[messageId] = attempt;
    // Record EVERY attempt — even the failing one — the way real TDLib sees
    // the requests, so a bounded-retry assertion counts real round trips.
    downloads.add(messageId);
    if (body == null) return null;
    if (failFirstAttempts.contains(messageId) && attempt == 1) return null;
    if (stuckFullPrefix.contains(messageId)) {
      // The stuck shape: byte progress reports full forever, but the copy
      // never lands and the attempt (correctly) fails.
      onProgress?.call(0.98);
      return null;
    }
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
