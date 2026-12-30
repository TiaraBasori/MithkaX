//
//  settings_search_platform_test.dart
//
//  Settings search only offers hits whose row the host page actually renders
//  on this platform. A result that opens a page without the matching row
//  cannot be revealed and silently fails.
//
//  CI runs this file once per define state (false, true+EXPECT_TOS_VIOLATIONS,
//  invalid). The guarded leg asserts the kept-messages hit is absent when the
//  flag is off and present when it is on.
//

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/auth/account_store.dart';
import 'package:mithka/auth/auth_manager.dart';
import 'package:mithka/config/build_flags.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/pro/mithka_pro_service.dart';
import 'package:mithka/settings/appearance/app_icon_controller.dart';
import 'package:mithka/settings/developer_mode_controller.dart';
import 'package:mithka/settings/settings_view.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const enabled = allowTelegramTosViolations;
const rawDefine = String.fromEnvironment('I_DONT_FUCKING_CARE_ABOUT_TOS');

Future<void> _pump(WidgetTester tester, TargetPlatform platform) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final theme = ThemeController(prefs);
  final accounts = AccountStore(prefs);
  final auth = AuthManager();
  final developer = DeveloperModeController(prefs);
  final pro = MithkaProService();
  final icons = AppIconController(prefs);
  addTearDown(theme.dispose);
  addTearDown(accounts.dispose);
  addTearDown(auth.dispose);
  addTearDown(developer.dispose);
  addTearDown(pro.dispose);
  addTearDown(icons.dispose);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<ThemeController>.value(value: theme),
        ChangeNotifierProvider<AccountStore>.value(value: accounts),
        ChangeNotifierProvider<AuthManager>.value(value: auth),
        ChangeNotifierProvider<DeveloperModeController>.value(value: developer),
        ChangeNotifierProvider<MithkaProService>.value(value: pro),
        ChangeNotifierProvider<AppIconController>.value(value: icons),
      ],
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
        home: const SettingsView(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _search(WidgetTester tester, String query) async {
  await tester.enterText(
    find.byKey(const ValueKey('settings-search-field')),
    query,
  );
  await tester.pumpAndSettle();
}

Finder _hit(String destination, String key) => find.byWidgetPredicate(
  (widget) =>
      widget.key == ValueKey('settings-search-entry-$destination-$key') ||
      widget.key == ValueKey('settings-match-entry-$destination-$key'),
);

void main() {
  test('build flag matches the expected variant', () {
    expect(enabled, rawDefine != 'false');
  });

  testWidgets('android-only and mobile-only hits stay off desktop', (
    tester,
  ) async {
    await _pump(tester, TargetPlatform.linux);
    await _search(tester, 'compatibility');
    expect(
      _hit('mithka-chat-behavior', 'videoPlaybackAndroidCompatibility'),
      findsNothing,
    );
    await _search(tester, 'swipe');
    expect(
      _hit('mithka-chat-behavior', 'videoPlaybackHorizontalSwipe'),
      findsNothing,
    );
    expect(_hit('mithka-appearance', 'gesturesChatListSwipe'), findsNothing);
    await _search(tester, 'simple mode');
    expect(_hit('mithka-appearance', 'appearanceSimpleMode'), findsNothing);
    await _search(tester, 'app icon');
    expect(_hit('mithka-appearance', 'appIconTitle'), findsNothing);
    await _search(tester, 'in-app vibrate');
    expect(_hit('notifications', 'notificationInAppVibrate'), findsNothing);
  });

  testWidgets('the same hits show on Android where the rows exist', (
    tester,
  ) async {
    await _pump(tester, TargetPlatform.android);
    await _search(tester, 'compatibility');
    expect(
      _hit('mithka-chat-behavior', 'videoPlaybackAndroidCompatibility'),
      findsOneWidget,
    );
    await _search(tester, 'swipe');
    expect(
      _hit('mithka-chat-behavior', 'videoPlaybackHorizontalSwipe'),
      findsOneWidget,
    );
    expect(_hit('mithka-appearance', 'gesturesChatListSwipe'), findsOneWidget);
    await _search(tester, 'simple mode');
    expect(_hit('mithka-appearance', 'appearanceSimpleMode'), findsOneWidget);
    await _search(tester, 'in-app vibrate');
    expect(_hit('notifications', 'notificationInAppVibrate'), findsOneWidget);
  });

  testWidgets('compact search reveals the video compatibility row', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, TargetPlatform.android);
    await _search(tester, 'compatibility');
    await tester.tap(
      _hit('mithka-chat-behavior', 'videoPlaybackAndroidCompatibility'),
    );
    await tester.pumpAndSettle();
    expect(
      find
          .byKey(const ValueKey('android-video-compatibility-toggle'))
          .hitTestable(),
      findsOneWidget,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      _hit('mithka-chat-behavior', 'videoPlaybackAndroidCompatibility'),
      findsOneWidget,
    );
  });

  testWidgets('wide search opens the sub-page and reveals its row', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pump(tester, TargetPlatform.linux);
    await _search(tester, 'hide all chats');
    final hit = _hit('mithka-appearance', 'appearanceHideAllChatsFolder');
    expect(hit, findsOneWidget);
    await tester.tap(hit);
    await tester.pumpAndSettle();
    expect(
      find.text(AppStrings.t(AppStringKeys.appearanceHideAllChatsFolder)),
      findsWidgets,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-search-field')), findsOneWidget);
  });

  if (!enabled) {
    testWidgets('guarded settings stay out of search when the flag is off', (
      tester,
    ) async {
      await _pump(tester, TargetPlatform.android);
      await _search(tester, 'kept messages');
      expect(_hit('mithka-advanced', 'keptSettingsTitle'), findsNothing);
    });
  } else {
    testWidgets('guarded settings appear in search when the flag is on', (
      tester,
    ) async {
      await _pump(tester, TargetPlatform.android);
      await _search(tester, 'kept messages');
      expect(_hit('mithka-advanced', 'keptSettingsTitle'), findsOneWidget);
    });
  }
}
