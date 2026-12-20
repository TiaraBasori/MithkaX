//
//  filter_rule_packs_view_test.dart
//
//  The built-in ad-filter page: per-category pack rows in two edition groups
//  (规则包1 targeted first, 规则包2 broad), and download concurrency —
//  toggling one pack while another downloads must work, refresh must stay
//  usable mid-download, and a cached enable must keep its switch row mounted
//  (no progress-row swap, no spinner flash).
//

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/components/ui_components.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/settings/privacy_security/filter_rule_channel_source.dart';
import 'package:mithka/settings/privacy_security/filter_rule_pack_store.dart';
import 'package:mithka/settings/privacy_security/filter_rule_packs_view.dart';
import 'package:mithka/settings/privacy_security/keyword_blocker.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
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

  setUpAll(() {
    temporary = Directory.systemTemp.createTempSync('filter_packs_view');
    messenger.setMockMethodCallHandler(paths, (call) async => temporary.path);
  });

  tearDownAll(() {
    messenger.setMockMethodCallHandler(paths, null);
    if (temporary.existsSync()) temporary.deleteSync(recursive: true);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    KeywordBlocker.shared.initialize(prefs);
    KeywordBlocker.shared.setPackRules(const []);
    // The support dir is shared across tests; a leftover catalog/rule cache
    // would turn every download into a cache hit.
    final cacheDir = Directory(
      '${temporary.path}/${FilterRulePackStore.cacheDirectoryName}',
    );
    if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
    const vpnBody = '# targeted-vpn\nre:vpn\nre:airport\n';
    const gamblingBody = '# targeted-gambling\nre:casino\nre:vpn\n';
    const adsBody = '# broad-ads\nre:shop\nre:deal\n';
    source = _FakeSource(
      const [
        FilterRulePack(
          id: 'targeted-vpn',
          name: '机场类',
          edition: 'targeted',
          risk: '低',
          riskCode: 'low',
          count: 228,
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
          riskCode: 'low',
          count: 156,
          recommended: true,
          channelMessageId: 68,
          sizeBytes: gamblingBody.length,
          chatId: -100,
        ),
        FilterRulePack(
          id: 'broad-ads',
          name: '广告推广类',
          edition: 'broad',
          risk: '中',
          riskCode: 'medium',
          count: 813,
          recommended: false,
          channelMessageId: 72,
          sizeBytes: adsBody.length,
          chatId: -100,
        ),
      ],
      {64: vpnBody, 68: gamblingBody, 72: adsBody},
    );
    store = FilterRulePackStore()..debugChannelSource = source;
    store.initialize(prefs);
    await store.loadCatalog();
  });

  tearDown(() async {
    // The store's rule-file reads are real I/O; let them drain outside the
    // fake-async zone so no continuation lands in the next test.
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });

  Future<void> pumpView(WidgetTester tester) async {
    final theme = ThemeController(prefs);
    addTearDown(theme.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<ThemeController>.value(
        value: theme,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(extensions: [AppColors.light]),
          home: FilterRulePacksView(storeOverride: store),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// Real file I/O (rule-file verify/read) only completes on the real event
  /// loop: alternate runAsync slices with pumps, the emoji-picker pattern.
  Future<void> settleIo(WidgetTester tester, {int rounds = 30}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Finder packRow(String id) => find.byKey(ValueKey('filter-pack-$id'));

  testWidgets('two edition groups with per-category rows, targeted first', (
    tester,
  ) async {
    await pumpView(tester);
    // Group headers are localized; pack names stay the channel's verbatim.
    expect(find.text('Rule Pack 1'), findsOneWidget);
    expect(find.text('Rule Pack 2'), findsOneWidget);
    expect(find.text('机场类 · Recommended'), findsOneWidget);
    expect(find.text('黑产赌博类 · Recommended'), findsOneWidget);
    expect(find.text('广告推广类'), findsOneWidget);
    expect(find.textContaining('risk Low'), findsNWidgets(2));
    expect(find.textContaining('risk Medium'), findsOneWidget);
    expect(find.byType(SettingsSwitchRow), findsNWidgets(3));
    expect(
      tester.getTopLeft(find.text('Rule Pack 1')).dy,
      lessThan(tester.getTopLeft(find.text('Rule Pack 2')).dy),
    );
    expect(
      tester.getTopLeft(find.text('机场类 · Recommended')).dy,
      lessThan(tester.getTopLeft(find.text('广告推广类')).dy),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('toggling one pack while another downloads is not blocked', (
    tester,
  ) async {
    final gate1 = Completer<void>();
    final gate2 = Completer<void>();
    source.gates[64] = gate1;
    source.gates[68] = gate2;
    await pumpView(tester);

    await tester.tap(packRow('targeted-vpn'));
    await tester.pump();
    await settleIo(tester, rounds: 4);
    expect(source.downloads, [64], reason: 'the vpn download is in flight');

    // targeted-vpn is still gated; targeted-gambling's switch must respond.
    await tester.tap(packRow('targeted-gambling'));
    await tester.pump();
    await settleIo(tester, rounds: 4);
    expect(
      source.downloads,
      containsAll([64, 68]),
      reason: 'the gambling pack downloads concurrently with the vpn pack',
    );

    gate1.complete();
    gate2.complete();
    await settleIo(tester);
    expect(store.isEnabled('targeted-vpn'), isTrue);
    expect(store.isEnabled('targeted-gambling'), isTrue);
    expect(
      tester
          .widget<AppSwitch>(
            find.descendant(
              of: packRow('targeted-vpn'),
              matching: find.byType(AppSwitch),
            ),
          )
          .value,
      isTrue,
    );
    expect(
      tester
          .widget<AppSwitch>(
            find.descendant(
              of: packRow('targeted-gambling'),
              matching: find.byType(AppSwitch),
            ),
          )
          .value,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('refresh works while a pack downloads', (tester) async {
    final gate = Completer<void>();
    source.gates[64] = gate;
    await pumpView(tester);
    expect(source.fetchCalls, 1);

    await tester.tap(packRow('targeted-vpn'));
    await tester.pump();
    await settleIo(tester, rounds: 4);
    expect(source.downloads, [64]);

    await tester.tap(find.text('Refresh'));
    await tester.pump();
    await settleIo(tester, rounds: 4);
    expect(
      source.fetchCalls,
      2,
      reason: 'refresh is not blocked by the vpn pack',
    );

    gate.complete();
    await settleIo(tester);
    expect(store.isEnabled('targeted-vpn'), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('cached enable keeps the switch mounted, no spinner flash', (
    tester,
  ) async {
    // Seed the cache, then switch the pack off again: enabling it now is a
    // pure cache hit. Real file I/O needs the real event loop.
    await tester.runAsync(() async {
      await store.setPackEnabled('targeted-vpn', true);
      await store.setPackEnabled('targeted-vpn', false);
    });
    await pumpView(tester);

    final rowElement = tester.element(packRow('targeted-vpn'));
    await tester.tap(packRow('targeted-vpn'));
    // Pump past the 200ms progress debounce in small steps: a cached enable
    // must never show a spinner nor swap the row type.
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 10));
      expect(
        find.byType(CircularProgressIndicator),
        findsNothing,
        reason: 'a cached enable must not flash a spinner (step $i)',
      );
      expect(find.byType(SettingsSwitchRow), findsNWidgets(3));
    }
    expect(store.isEnabled('targeted-vpn'), isTrue);
    expect(
      identical(tester.element(packRow('targeted-vpn')), rowElement),
      isTrue,
      reason: 'the switch row element must stay mounted (smooth animation)',
    );
    expect(
      find.widgetWithText(SettingsRow, '机场类 · Recommended'),
      findsNothing,
      reason: 'the pack row must never swap to a progress SettingsRow',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('real download shows progress only after the debounce', (
    tester,
  ) async {
    final gate = Completer<void>();
    source.gates[64] = gate;
    await pumpView(tester);

    await tester.tap(packRow('targeted-vpn'));
    await tester.pump();
    await settleIo(tester, rounds: 4);
    expect(source.downloads, [64]);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // Past the 200ms debounce the spinner appears — beside the switch, with
    // the switch row still mounted.
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(SettingsSwitchRow), findsNWidgets(3));

    gate.complete();
    await settleIo(tester);
    expect(store.isEnabled('targeted-vpn'), isTrue);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('disabling is instant while another pack downloads', (
    tester,
  ) async {
    await tester.runAsync(() => store.setPackEnabled('targeted-vpn', true));
    final gate = Completer<void>();
    source.gates[68] = gate;
    await pumpView(tester);

    await tester.tap(packRow('targeted-gambling'));
    await tester.pump();
    await settleIo(tester, rounds: 6);
    expect(
      source.downloads,
      contains(68),
      reason: 'the gambling download is in flight (64 was the cache seed)',
    );

    await tester.tap(packRow('targeted-vpn'));
    await tester.pump();
    expect(
      store.isEnabled('targeted-vpn'),
      isFalse,
      reason: 'disabling never waits for an in-flight download',
    );

    gate.complete();
    await settleIo(tester);
    expect(store.isEnabled('targeted-gambling'), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

/// Scripted channel source with per-message download gates so a test can
/// hold one pack in flight while exercising the other switch.
class _FakeSource implements FilterRuleChannelSource {
  _FakeSource(this.packs, this.rules);

  final List<FilterRulePack> packs;
  final Map<int, String> rules;
  final List<int> downloads = [];
  final Map<int, Completer<void>> gates = {};
  int fetchCalls = 0;
  bool online = true;

  @override
  Future<List<FilterRulePack>?> fetchCatalog() async {
    fetchCalls++;
    return online ? packs : null;
  }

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
