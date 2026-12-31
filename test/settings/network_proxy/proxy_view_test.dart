//
//  proxy_view_test.dart
//
//  Redesigned proxy page: cloud-sync entry scope, mode rows, IPv6 switch,
//  auto-proxy condition chips, reconnect interval slider + immediate redial
//  and offline-vs-unavailable availability verdicts.
//

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/components/app_icons.dart';
import 'package:mithka/components/ui_components.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/platform/network_change_monitor.dart';
import 'package:mithka/settings/network_proxy/proxy_auto_controller.dart';
import 'package:mithka/settings/network_proxy/proxy_config.dart';
import 'package:mithka/settings/network_proxy/proxy_network_bridge.dart';
import 'package:mithka/settings/network_proxy/proxy_status.dart';
import 'package:mithka/settings/network_proxy/proxy_view.dart';
import 'package:mithka/tdlib/td_bindings.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/l10n_fixtures.dart';

Map<String, dynamic> _savedProxy({
  required int id,
  required String server,
  required int port,
  bool enabled = false,
}) => {
  '@type': 'addedProxy',
  'id': id,
  'last_used_date': 0,
  'is_enabled': enabled,
  'comment': '',
  'proxy': {
    '@type': 'proxy',
    'server': server,
    'port': port,
    'type': {'@type': 'proxyTypeSocks5', 'username': '', 'password': ''},
  },
};

class _FakeBindings implements TdBindings {
  _FakeBindings(this._client, this._clientIds);

  final TdClient _client;
  final List<int> _clientIds;

  @override
  int createClientId() => _clientIds.removeAt(0);

  @override
  void send(int clientId, String request) {
    final decoded = jsonDecode(request) as Map<String, dynamic>;
    if (decoded['@type'] == 'close') {
      _client.debugCompleteClientClosed(clientId);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Harness {
  _Harness(this.client, this.proxies);

  final TdClient client;
  final Map<int, List<Map<String, dynamic>>> proxies;
  final List<Map<String, dynamic>> requests = [];
  final Set<int> failingPorts = {};

  List<Map<String, dynamic>> requestsOfType(String type) => [
    for (final request in requests)
      if (request['@type'] == type) request,
  ];

  Future<Map<String, dynamic>> respond(
    Map<String, dynamic> request,
    int clientId,
  ) async {
    requests.add(Map<String, dynamic>.of(request));
    switch (request['@type']) {
      case 'getProxies':
        final list = proxies[clientId] ?? const [];
        return {
          '@type': 'proxies',
          'total_count': list.length,
          'proxies': list,
        };
      case 'addProxy':
        if (request['enable'] != true) return {'@type': 'ok'};
        final entry = <String, dynamic>{
          '@type': 'addedProxy',
          'id': 90 + (proxies[clientId]?.length ?? 0),
          'proxy': request['proxy'],
          'is_enabled': true,
        };
        for (final row in proxies[clientId] ?? const []) {
          row['is_enabled'] = false;
        }
        proxies[clientId] = [...proxies[clientId] ?? [], entry];
        return entry;
      case 'enableProxy':
      case 'disableProxy':
        for (final row in proxies[clientId] ?? const []) {
          row['is_enabled'] = row['id'] == request['proxy_id'];
        }
        return {'@type': 'ok'};
      case 'testProxy':
        final details = request['proxy'] as Map<String, dynamic>? ?? const {};
        final port = details['port'] as int? ?? 0;
        if (failingPorts.contains(port)) {
          return {
            '@type': 'error',
            'code': 400,
            'message': 'Connection refused',
          };
        }
        return {'@type': 'ok'};
      case 'getConnectionState':
        return {'@type': 'connectionStateReady'};
      default:
        return {'@type': 'ok'};
    }
  }
}

Future<_Harness> _prepare() async {
  SharedPreferences.setMockInitialValues(const {});
  final prefs = await SharedPreferences.getInstance();
  final dir = Directory.systemTemp.createTempSync('mithka_proxy_view');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final client = TdClient.forTesting();
  final harness = _Harness(client, {
    1: [
      _savedProxy(id: 42, server: 'one.invalid', port: 1141, enabled: true),
      _savedProxy(id: 43, server: 'two.invalid', port: 1142),
    ],
  });
  client.prepareForTesting(
    prefs: prefs,
    supportDir: dir.path,
    bindings: _FakeBindings(client, [1, 101]),
    queryOverride: harness.respond,
  );
  final slot = client.addSlot();
  client.setActive(slot);
  return harness;
}

class _FakeTransport implements ProxyNetworkTransport {
  final _controller = StreamController<ProxyNetworkSnapshot>.broadcast();

  void close() => _controller.close();

  @override
  Future<ProxyNetworkSnapshot> current({bool force = false}) async =>
      const ProxyNetworkSnapshot(
        vpn: false,
        cellular: false,
        wifi: true,
        hasNetwork: true,
      );

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> handleNativeCall(MethodCall call) async {}

  @override
  Stream<ProxyNetworkSnapshot> get snapshots => _controller.stream;
}

class _FakeActions implements ProxyAutoActions {
  @override
  Future<List<int>> activeClientIds() async => [1];

  @override
  Future<void> applyConfig(ProxyConfig config, int clientId) async {}

  @override
  Future<void> notifyProxiesChanged() async {}
}

final Finder _headerCloudIcon = find.descendant(
  of: find.byType(NavHeader),
  matching: find.byWidgetPredicate(
    (widget) => widget is AppIcon && widget.icon == HeroAppIcons.cloud,
  ),
);

Future<void> _pumpApp(
  WidgetTester tester,
  Widget home, {
  TargetPlatform platform = TargetPlatform.android,
}) async {
  final prefs = await SharedPreferences.getInstance();
  final theme = ThemeController(prefs);
  addTearDown(theme.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: theme,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(platform: platform, extensions: [AppColors.light]),
        home: home,
      ),
    ),
  );
  await settle(tester);
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  L10nFixtures.load().install();

  final secureValues = <String, String>{};

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    ProxyStatusController.shared.debugReset();
    secureValues.clear();
    ProxyConfig.debugSecureRead = (key) async => secureValues[key];
    ProxyConfig.debugSecureWrite = (key, value) async {
      if (value == null) {
        secureValues.remove(key);
      } else {
        secureValues[key] = value;
      }
    };
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    ProxyConfig.debugSecureRead = null;
    ProxyConfig.debugSecureWrite = null;
    ProxyStatusController.shared.debugReset();
    // Clear mock method handlers so they don't leak into the next test.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('mithka/proxy_network'),
          null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('mithka/proxy_network_test_push'),
          null,
        );
  });

  void useTallViewport(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('header cloud icon follows settings-menu scope', (tester) async {
    useTallViewport(tester);
    final monitor = NetworkChangeMonitor(
      readInterfaces: () async => 'wlan0|192.168.1.5',
      refreshNetwork: () {},
      refreshSystemProxy: () {},
      connectionState: () => 'connectionStateReady',
    );
    addTearDown(monitor.dispose);
    await _pumpApp(
      tester,
      ProxyView(networkMonitor: monitor),
    );
    expect(find.byType(ProxyView), findsOneWidget);
    expect(_headerCloudIcon, findsOneWidget);

    await _pumpApp(
      tester,
      const SettingsCloudSyncScope.outsideMenu(child: ProxyView()),
    );
    expect(_headerCloudIcon, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('mode radio taps and IPv6 switch reach owner TDLib client', (
    tester,
  ) async {
    useTallViewport(tester);
    final h = await _prepare();
    await ProxyConfig.save(ProxyConfig.fromTdProxy(h.proxies[1]!.first));
    final monitor = NetworkChangeMonitor(
      readInterfaces: () async => 'wlan0|192.168.1.5',
      refreshNetwork: () {},
      refreshSystemProxy: () {},
      connectionState: () => 'connectionStateReady',
    );
    addTearDown(monitor.dispose);

    await _pumpApp(
      tester,
      ProxyView(
        accounts: TdProxyViewAccounts(h.client),
        networkMonitor: monitor,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('proxy-mode-disabled')));
    await settle(tester);
    expect(h.requestsOfType('disableProxy'), isNotEmpty);
    expect(
      ProxyConfig.mode(await SharedPreferences.getInstance()),
      ProxyMode.disabled,
    );

    h.proxies[1]!.first['is_enabled'] = true;
    await tester.tap(find.byKey(const ValueKey('proxy-mode-custom')));
    await settle(tester);
    expect(h.requestsOfType('enableProxy'), isNotEmpty);

    await tester.tap(find.byKey(const ValueKey('proxy-ipv6')));
    await settle(tester);
    expect(h.requestsOfType('setOption').single['name'], 'prefer_ipv6');
    expect(tester.takeException(), isNull);
  });

  testWidgets('auto-by-network chips toggle and persist condition mask', (
    tester,
  ) async {
    useTallViewport(tester);
    final h = await _prepare();
    final prefs = await SharedPreferences.getInstance();
    final transport = _FakeTransport();
    final controller = ProxyAutoController.forTesting(
      network: transport,
      actions: _FakeActions(),
      prefs: prefs,
    );
    addTearDown(controller.dispose);
    addTearDown(transport.close);
    final monitor = NetworkChangeMonitor(
      readInterfaces: () async => 'wlan0|192.168.1.5',
      refreshNetwork: () {},
      refreshSystemProxy: () {},
      connectionState: () => 'connectionStateReady',
    );
    addTearDown(monitor.dispose);

    await _pumpApp(
      tester,
      ProxyView(
        accounts: TdProxyViewAccounts(h.client),
        networkMonitor: monitor,
        proxyAutoController: controller,
      ),
    );

    expect(find.byKey(const ValueKey('proxy-auto-chip-wifi')), findsOneWidget);
    expect(find.byKey(const ValueKey('proxy-auto-chip-vpn')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('proxy-auto-chip-mobile')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('proxy-auto-chip-wifi')));
    await settle(tester);
    expect(controller.disableMask & kProxyAutoWifi, kProxyAutoWifi);
    expect(prefs.getInt(ProxyAutoController.disableMaskKey), kProxyAutoWifi);

    await tester.tap(find.byKey(const ValueKey('proxy-auto-chip-vpn')));
    await settle(tester);
    expect(controller.disableMask, kProxyAutoWifi | kProxyAutoVpn);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reconnect slider, interval value, redial button and countdown', (
    tester,
  ) async {
    useTallViewport(tester);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(NetworkChangeMonitor.reconnectIntervalKey, 25);
    var state = 'connectionStateConnectingToProxy';
    var refreshes = 0;
    final monitor = NetworkChangeMonitor(
      readInterfaces: () async => 'wlan0|192.168.1.5',
      refreshNetwork: () => refreshes++,
      refreshSystemProxy: () {},
      connectionState: () => state,
    );
    addTearDown(monitor.dispose);
    await monitor.loadPreferences();
    await monitor.poll();

    final h = await _prepare();
    await _pumpApp(
      tester,
      ProxyView(
        accounts: TdProxyViewAccounts(h.client),
        networkMonitor: monitor,
      ),
    );

    final sliderFinder = find.byKey(const ValueKey('proxy-reconnect-slider'));
    expect(sliderFinder, findsOneWidget);
    expect(tester.widget<Slider>(sliderFinder).value, 25);
    expect(tester.widget<Slider>(sliderFinder).divisions, 23);
    expect(find.text('25 s'), findsWidgets);

    final countdownFinder = find.byKey(
      const ValueKey('proxy-reconnect-countdown'),
    );
    expect(countdownFinder, findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('proxy-reconnect-now')));
    await settle(tester);
    expect(refreshes, 1);
    expect(countdownFinder, findsOneWidget);

    state = 'connectionStateReady';
    monitor.notifyListeners();
    await settle(tester);
    expect(countdownFinder, findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('proxy-reconnect-now')),
      warnIfMissed: false,
    );
    await settle(tester);
    expect(refreshes, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('offline paints grey No network chip, never red or bulk delete; '
      'online failed probe paints red unavailable chip', (tester) async {
    useTallViewport(tester);
    var state = 'connectionStateWaitingForNetwork';
    var interfaces = '';
    final monitor = NetworkChangeMonitor(
      readInterfaces: () async => interfaces,
      refreshNetwork: () {},
      refreshSystemProxy: () {},
      connectionState: () => state,
    );
    addTearDown(monitor.dispose);
    await monitor.poll();

    final h = await _prepare();
    h.failingPorts.add(1142);
    await _pumpApp(
      tester,
      ProxyView(
        accounts: TdProxyViewAccounts(h.client),
        networkMonitor: monitor,
      ),
    );

    final offlineChip = find.byKey(const ValueKey('proxy-check-offline'));
    expect(offlineChip, findsOneWidget);
    expect(
      find.text(AppStrings.t(AppStringKeys.proxyStatusUnreachable)),
      findsWidgets,
    );
    expect(find.byKey(const ValueKey('proxy-check-unavailable')), findsNothing);
    expect(
      find.byKey(const ValueKey('proxy-delete-unavailable')),
      findsNothing,
    );
    final offlineText = tester.widget<Text>(
      find.descendant(of: offlineChip, matching: find.byType(Text)),
    );
    expect(offlineText.style?.color, isNot(AppTheme.tagRed));

    // Connectivity returns; the offline chip gives way and a real failed
    // probe now marks the proxy red and unlocks bulk delete.
    interfaces = 'wlan0|192.168.1.5';
    state = 'connectionStateReady';
    await monitor.poll();
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('proxy-test-all')));
    await settle(tester);

    final unavailableChip = find.byKey(
      const ValueKey('proxy-check-unavailable'),
    );
    expect(unavailableChip, findsOneWidget);
    final unavailableText = tester.widget<Text>(
      find.descendant(of: unavailableChip, matching: find.byType(Text)),
    );
    expect(unavailableText.style?.color, AppTheme.tagRed);
    expect(find.textContaining('refused'), findsWidgets);
    expect(
      find.byKey(const ValueKey('proxy-delete-unavailable')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
