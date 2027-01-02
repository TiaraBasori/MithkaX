//
//  proxy-test-all lives at the leading edge of the saved proxy list, leaving
//  the settings header's trailing corner free for the cloud-sync icon when the
//  page is opened inside the settings-menu scope (and hidden outside it).
//

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/components/app_icons.dart';
import 'package:mithka/components/ui_components.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/platform/network_change_monitor.dart';
import 'package:mithka/settings/network_proxy/proxy_config.dart';
import 'package:mithka/settings/network_proxy/proxy_status.dart';
import 'package:mithka/settings/network_proxy/proxy_view.dart';
import 'package:mithka/tdlib/td_bindings.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/l10n_fixtures.dart';

Map<String, dynamic> _savedProxy({
  required int id,
  required String server,
  required int port,
}) => {
  '@type': 'addedProxy',
  'id': id,
  'last_used_date': 0,
  'is_enabled': false,
  'comment': '',
  'proxy': {
    '@type': 'proxy',
    'server': server,
    'port': port,
    'type': {'@type': 'proxyTypeSocks5'},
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

class _ProxyFixture {
  final List<Map<String, dynamic>> requests = [];
  List<Map<String, dynamic>> proxies = [
    _savedProxy(id: 11, server: 'one.invalid', port: 1081),
    _savedProxy(id: 12, server: 'two.invalid', port: 1082),
    _savedProxy(id: 13, server: 'three.invalid', port: 1083),
  ];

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
        return {
          '@type': 'proxies',
          'total_count': proxies.length,
          'proxies': proxies,
        };
      case 'testProxy':
        return {'@type': 'ok'};
      default:
        return {'@type': 'ok'};
    }
  }
}

Future<TdClient> _prepareClient(_ProxyFixture fixture) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final dir = Directory.systemTemp.createTempSync('proxy_test_all_placement');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  final client = TdClient.forTesting();
  client.prepareForTesting(
    prefs: prefs,
    supportDir: dir.path,
    bindings: _FakeBindings(client, [1, 101]),
    queryOverride: fixture.respond,
  );
  final slot = client.addSlot();
  client.setActive(slot);
  return client;
}

void main() {
  L10nFixtures.load().install();

  const systemProxyChannel = MethodChannel('mithka/system_proxy');

  setUp(() {
    ProxyStatusController.shared.debugReset();
    ProxyConfig.debugSecureRead = (key) async => null;
    ProxyConfig.debugSecureWrite = (key, value) async {};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      systemProxyChannel,
      (call) async => null,
    );
  });

  tearDown(() {
    ProxyStatusController.shared.debugReset();
    ProxyConfig.debugSecureRead = null;
    ProxyConfig.debugSecureWrite = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(systemProxyChannel, null);
  });

  final cloudIconFinder = find.descendant(
    of: find.byType(NavHeader),
    matching: find.byWidgetPredicate(
      (widget) => widget is AppIcon && widget.icon == HeroAppIcons.cloud,
    ),
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    required TdClient client,
    Widget Function(Widget child)? wrap,
    NetworkChangeMonitor? networkMonitor,
  }) async {
    tester.view.physicalSize = const Size(460, 2800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final theme = ThemeController(await SharedPreferences.getInstance());
    addTearDown(theme.dispose);
    final page = ProxyView(
      accounts: TdProxyViewAccounts(client),
      targetPlatform: TargetPlatform.android,
      networkMonitor: networkMonitor,
    );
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
          theme: ThemeData(extensions: [AppColors.light]),
          home: wrap == null ? page : wrap(page),
        ),
      ),
    );
    await settle(tester);
  }

  void expectInTrailingListRegion(WidgetTester tester) {
    final buttonRect = tester.getRect(
      find.byKey(const ValueKey('proxy-test-all')),
    );
    final listRect = tester.getRect(
      find.byKey(const ValueKey('proxy-saved-section')),
    );
    final cardRect = tester.getRect(
      find.byKey(const ValueKey('proxy-configured-card')),
    );
    final headerRect = tester.getRect(find.byType(NavHeader));

    expect(buttonRect.top, greaterThanOrEqualTo(headerRect.bottom));
    expect(buttonRect.top, greaterThanOrEqualTo(listRect.top));
    expect(buttonRect.bottom, lessThanOrEqualTo(listRect.bottom));
    expect(buttonRect.bottom, lessThanOrEqualTo(cardRect.top));
    expect(buttonRect.top, lessThan(cardRect.top));
    expect(
      buttonRect.center.dx,
      greaterThan(cardRect.left + cardRect.width / 2),
    );
    expect(
      cardRect.right - buttonRect.right,
      lessThan(cardRect.width / 3),
      reason: 'test-all button aligns to the card trailing edge',
    );
    expect(buttonRect.right, lessThanOrEqualTo(cardRect.right + 0.5));
  }

  testWidgets(
    'inside settings scope cloud icon returns and test-all leads saved list',
    (tester) async {
      final fixture = _ProxyFixture();
      final client = await _prepareClient(fixture);

      await pumpPage(tester, client: client);

      expect(cloudIconFinder, findsOneWidget);
      expect(find.byKey(const ValueKey('proxy-test-all')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(NavHeader),
          matching: find.byKey(const ValueKey('proxy-test-all')),
        ),
        findsNothing,
      );

      await tester.ensureVisible(find.byKey(const ValueKey('proxy-test-all')));
      await tester.pump();
      expectInTrailingListRegion(tester);

      expect(fixture.requestsOfType('testProxy'), isEmpty);
      await tester.tap(find.byKey(const ValueKey('proxy-test-all')));
      await settle(tester);
      expect(fixture.requestsOfType('testProxy'), hasLength(3));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('explicit allow scope also shows cloud icon with list test-all', (
    tester,
  ) async {
    final fixture = _ProxyFixture();
    final client = await _prepareClient(fixture);

    await pumpPage(
      tester,
      client: client,
      wrap: (child) => SettingsCloudSyncScope(allow: true, child: child),
    );

    expect(cloudIconFinder, findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('proxy-test-all')));
    await tester.pump();
    expectInTrailingListRegion(tester);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('reconnect interval slider keeps 5-120s range and 5s steps', (
    tester,
  ) async {
    final fixture = _ProxyFixture();
    final client = await _prepareClient(fixture);
    final monitor = NetworkChangeMonitor(
      readInterfaces: () async => '',
      refreshNetwork: () {},
      refreshSystemProxy: () {},
      connectionState: () => null,
    );
    addTearDown(monitor.dispose);
    await monitor.setReconnectIntervalSeconds(20);

    await pumpPage(tester, client: client, networkMonitor: monitor);

    final slider = find.byKey(const ValueKey('proxy-reconnect-slider'));
    expect(slider, findsOneWidget);
    await tester.ensureVisible(slider);
    await tester.pump();

    final rect = tester.getRect(slider);
    await tester.tapAt(Offset(rect.right - rect.width * 0.02, rect.center.dy));
    await tester.pump();
    expect(monitor.reconnectIntervalSeconds, greaterThan(100));
    expect(monitor.reconnectIntervalSeconds, lessThanOrEqualTo(120));
    expect(monitor.reconnectIntervalSeconds % 5, 0);

    await tester.tapAt(Offset(rect.left + rect.width * 0.01, rect.center.dy));
    await tester.pump();
    expect(monitor.reconnectIntervalSeconds, 5);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('outsideMenu scope hides cloud icon but keeps list test-all', (
    tester,
  ) async {
    final fixture = _ProxyFixture();
    final client = await _prepareClient(fixture);

    await pumpPage(
      tester,
      client: client,
      wrap: (child) => SettingsCloudSyncScope.outsideMenu(child: child),
    );

    expect(cloudIconFinder, findsNothing);
    expect(find.byKey(const ValueKey('proxy-test-all')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('proxy-test-all')));
    await tester.pump();
    expectInTrailingListRegion(tester);

    await tester.tap(find.byKey(const ValueKey('proxy-test-all')));
    await settle(tester);
    expect(fixture.requestsOfType('testProxy'), hasLength(3));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
