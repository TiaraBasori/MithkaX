//
//  settings_folder_badge_search_test.dart
//
//  The per-folder "hide muted unread badge" toggle lives inside a folder's
//  editor, one row deeper than the Chat Folders page. Settings search must
//  still find it — by its localized label in the user's language and by the
//  English synonyms — and a hit must open the folder list, where the user
//  taps the folder whose badge they want to change. The editor itself draws
//  the toggle only for an existing folder: the preference is keyed by the
//  folder id, so a folder being created has nothing to store yet.
//

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/auth/account_store.dart';
import 'package:mithka/auth/auth_manager.dart';
import 'package:mithka/chats/folder_muted_badge_store.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/pro/mithka_pro_service.dart';
import 'package:mithka/settings/appearance/app_icon_controller.dart';
import 'package:mithka/settings/chat_folder_management_view.dart';
import 'package:mithka/settings/chat_folder_service.dart';
import 'package:mithka/settings/developer_mode_controller.dart';
import 'package:mithka/settings/settings_view.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _hitKey = ValueKey(
  'settings-search-entry-telegram-chat-folders'
  '-chatFolderManagementHideMutedUnreadBadge',
);

Future<void> _pumpSearch(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
}) async {
  // Tall compact surface: the phone layout renders the `settings-search-entry`
  // rows (the desktop split pane uses different sidebar keys), and every
  // index row mounts without scrolling.
  tester.view.physicalSize = const Size(420, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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
        locale: locale,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(extensions: [AppColors.light]),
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

Future<void> _pumpEditor(WidgetTester tester, {int? folderId}) async {
  // Tall surface so the unread-badge section near the editor's end mounts.
  tester.view.physicalSize = const Size(420, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  FolderMutedBadgeStore.shared.initialize(prefs);
  final theme = ThemeController(prefs);
  addTearDown(theme.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider<ThemeController>.value(
      value: theme,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [AppLocalizations.delegate],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(extensions: [AppColors.light]),
        home: ChatFolderEditorView(
          initial: const ChatFolderDraft(title: 'Work'),
          folderId: folderId,
          service: ChatFolderService(query: (request) async => {'@type': 'ok'}),
          tagsEnabled: false,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(FolderMutedBadgeStore.shared.clearForTesting);

  group('settings search', () {
    testWidgets('an English synonym finds the per-folder toggle', (
      tester,
    ) async {
      await _pumpSearch(tester);
      await _search(tester, 'muted');
      expect(find.byKey(_hitKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets("the localized label matches in the user's language", (
      tester,
    ) async {
      await _pumpSearch(tester, locale: AppLocalizations.simplifiedChinese);
      await _search(tester, '静音');
      expect(find.byKey(_hitKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a hit opens the folder list, not the editor row', (
      tester,
    ) async {
      await _pumpSearch(tester);
      await _search(tester, 'muted');
      await tester.tap(find.byKey(_hitKey));
      await tester.pump();
      await tester.pumpAndSettle();
      // The toggle lives inside a folder's editor: the hit lands on the
      // folder list, where the user picks the folder to edit.
      expect(find.byType(ChatFolderManagementView), findsOneWidget);
      expect(find.byKey(const ValueKey('folder-list')), findsOneWidget);
      expect(
        find.text(
          AppStrings.t(AppStringKeys.chatFolderManagementHideMutedUnreadBadge),
        ),
        findsNothing,
      );
      // Drain the load-failure toast (no TDLib client in this harness) so no
      // timer outlives the test.
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('folder editor', () {
    testWidgets('an existing folder shows the toggle', (tester) async {
      await _pumpEditor(tester, folderId: 7);
      expect(
        find.text(
          AppStrings.t(AppStringKeys.chatFolderManagementHideMutedUnreadBadge),
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          AppStrings.t(
            AppStringKeys.chatFolderManagementHideMutedUnreadBadgeHint,
          ),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a folder being created does not', (tester) async {
      await _pumpEditor(tester);
      expect(
        find.text(
          AppStrings.t(AppStringKeys.chatFolderManagementHideMutedUnreadBadge),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
