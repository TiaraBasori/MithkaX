//
//  settings_folder_badge_search_test.dart
//
//  The "hide muted unread badge" preference is now ONE global switch on the
//  folder management list page — not a per-folder toggle inside a folder's
//  editor. Settings search must find it (by its localized label and by the
//  English synonyms) and a hit must land where the switch actually IS: the
//  folder management list, with the switch on screen and no editor push.
//
//  The deep link needs a TDLib-side folder snapshot, so these tests give the
//  shared client a proxy transport that answers queries and routes
//  `updateChatFolders` the way the real engine does.
//

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/auth/account_store.dart';
import 'package:mithka/auth/auth_manager.dart';
import 'package:mithka/chats/folder_muted_badge_store.dart';
import 'package:mithka/components/ui_components.dart' show AppSwitch;
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/pro/mithka_pro_service.dart';
import 'package:mithka/settings/appearance/app_icon_controller.dart';
import 'package:mithka/settings/chat_folder_management_view.dart';
import 'package:mithka/settings/chat_folder_service.dart';
import 'package:mithka/settings/developer_mode_controller.dart';
import 'package:mithka/settings/settings_view.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _hitKey = ValueKey(
  'settings-search-entry-telegram-chat-folders'
  '-chatFolderManagementHideMutedUnreadBadge',
);

const _badgeRowKey = ValueKey('folder-global-hide-muted-unread-badge');

String _badgeTitle() =>
    AppStrings.t(AppStringKeys.chatFolderManagementHideMutedUnreadBadge);

Map<String, dynamic> _folderInfo(int id, String title) => {
  '@type': 'chatFolderInfo',
  'id': id,
  'title': title,
  'is_shareable': false,
};

Map<String, dynamic> _folderRaw(int id, String title) => {
  '@type': 'chatFolder',
  'id': id,
  'title': title,
  'icon': const {'@type': 'chatFolderIcon', 'name': 'Custom'},
};

/// The fake account the transport registers: an ordinary non-Premium user
/// whose identity the account store reads from its prefs cache.
const _accountUserId = 33;

/// The cached account identity the [AccountStore] reads.
Map<String, Object> _accountPrefs() => {
  'drachma.accountSummaries': jsonEncode([
    AccountSummary(
      slot: 0,
      userId: _accountUserId,
      name: 'Account',
      phone: '+15550033',
    ).toJson(),
  ]),
};

/// Requests that exercise folder loading. The management page calls
/// `getChatFolder` per folder and `getRecommendedChatFolders`.
Future<Map<String, dynamic>> _query(Map<String, dynamic> request) async {
  switch (request['@type']) {
    case 'getChatFolder':
      final id = request['chat_folder_id'] as int;
      return _folderRaw(id, 'Folder $id');
    case 'getRecommendedChatFolders':
      return {'@type': 'chatFolders', 'chat_folders': const <Object>[]};
    default:
      return {'@type': 'ok'};
  }
}

void _configureTdClient() {
  TdClient.shared.configureProxy(
    TdClientProxyTransport(
      accountSlot: 0,
      accountUserId: _accountUserId,
      query: _query,
      send: (_) async {},
      updates: const Stream.empty(),
    ),
  );
}

/// Pushes the account's folder snapshot into the shared client's cache and
/// its active-account update stream, exactly as the real engine's router does
/// for `updateChatFolders`.
void _pushFolders(Iterable<Map<String, dynamic>> infos) {
  TdClient.shared.routeUpdateForTesting({
    '@type': 'updateChatFolders',
    '@client_id': TdClient.shared.activeClientId,
    'chat_folders': infos.toList(),
    'main_chat_list_position': 0,
  });
}

Future<void> _clearFolders() async {
  TdClient.shared.clearChatFoldersForTesting();
}

Future<void> _pumpSearch(
  WidgetTester tester, {
  Locale locale = const Locale('en'),
}) async {
  // Tall compact surface: the phone layout renders the `settings-search-entry`
  // rows (the desktop split pane uses different sidebar keys), and every
  // index row mounts without scrolling. Tall enough that the pushed management
  // page mounts the global badge switch near its top without scrolling.
  tester.view.physicalSize = const Size(420, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues(_accountPrefs());
  final prefs = await SharedPreferences.getInstance();
  FolderMutedBadgeStore.shared.initialize(prefs);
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
  // Tall surface so the editor mounts without scrolling.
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
  setUpAll(_configureTdClient);
  tearDownAll(() async {
    await TdClient.shared.closeProxy();
  });

  setUp(() async {
    FolderMutedBadgeStore.shared.clearForTesting();
    await _clearFolders();
  });

  group('settings search', () {
    testWidgets('an English synonym finds the global switch', (tester) async {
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

    testWidgets('the hit surfaces the global-switch hint as its subtitle', (
      tester,
    ) async {
      await _pumpSearch(tester);
      await _search(tester, 'muted');
      expect(
        find.descendant(
          of: find.byKey(_hitKey),
          matching: find.text(
            AppStrings.t(
              AppStringKeys.chatFolderManagementHideMutedUnreadBadgeHint,
            ),
          ),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'a hit lands on the folder list with the global switch, no editor push',
      (tester) async {
        await _pumpSearch(tester);
        // Phone-sized viewport: the switch sits at the top of the list, so no
        // reveal scroll is needed.
        tester.view.physicalSize = const Size(420, 844);
        // Two folders: the list page opens regardless of which folder exists.
        _pushFolders([_folderInfo(7, 'Folder 7'), _folderInfo(8, 'Folder 8')]);
        await _search(tester, 'muted');
        await tester.tap(find.byKey(_hitKey));
        await tester.pump();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();

        // The management page opened on the LIST (no editor route pushed).
        expect(find.byType(ChatFolderManagementView), findsOneWidget);
        expect(find.byType(ChatFolderEditorView), findsNothing);
        // The global switch is on screen at the top of the list.
        expect(find.byKey(_badgeRowKey), findsOneWidget);
        expect(find.text(_badgeTitle()), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(_badgeRowKey),
            matching: find.byType(AppSwitch),
          ),
          findsOneWidget,
        );
        expect(FolderMutedBadgeStore.shared.hidesMutedUnread, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('toggling the global switch flips the store', (tester) async {
      await _pumpSearch(tester);
      await _search(tester, 'muted');
      await tester.tap(find.byKey(_hitKey));
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(FolderMutedBadgeStore.shared.hidesMutedUnread, isFalse);
      final switchFinder = find.descendant(
        of: find.byKey(_badgeRowKey),
        matching: find.byType(AppSwitch),
      );
      await tester.tap(switchFinder);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(FolderMutedBadgeStore.shared.hidesMutedUnread, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a hit with no folders lands on the management page', (
      tester,
    ) async {
      await _pumpSearch(tester);
      await _search(tester, 'muted');
      await tester.tap(find.byKey(_hitKey));
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      // No folder to edit: the destination is the management page itself, not
      // a dead editor and not a crash. The global switch is still on screen.
      expect(find.byType(ChatFolderManagementView), findsOneWidget);
      expect(find.byType(ChatFolderEditorView), findsNothing);
      expect(find.byKey(_badgeRowKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('global switch persistence', () {
    testWidgets(
      'toggling the switch remembers the choice in SharedPreferences',
      (tester) async {
        await _pumpSearch(tester);
        await _search(tester, 'muted');
        await tester.tap(find.byKey(_hitKey));
        await tester.pump();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();

        final prefs = await SharedPreferences.getInstance();
        const key = 'mithka.folderBadge.hideMutedUnreadGlobal.v1';
        final switchFinder = find.descendant(
          of: find.byKey(_badgeRowKey),
          matching: find.byType(AppSwitch),
        );

        // Nothing persisted yet: muted chats count in every folder badge.
        expect(prefs.getBool(key), isNull);
        expect(FolderMutedBadgeStore.shared.hidesMutedUnread, isFalse);
        expect(tester.widget<AppSwitch>(switchFinder).value, isFalse);

        // Switch on: the choice is remembered app-wide.
        await tester.tap(switchFinder);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(tester.widget<AppSwitch>(switchFinder).value, isTrue);
        expect(FolderMutedBadgeStore.shared.hidesMutedUnread, isTrue);
        expect(prefs.getBool(key), isTrue);

        // Switch off: the key is removed and the default (false) returns.
        await tester.tap(switchFinder);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(tester.widget<AppSwitch>(switchFinder).value, isFalse);
        expect(FolderMutedBadgeStore.shared.hidesMutedUnread, isFalse);
        expect(prefs.getBool(key), isNull);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('the store reads the persisted choice back on init', (
      tester,
    ) async {
      await _pumpSearch(tester);
      final prefs = await SharedPreferences.getInstance();
      const key = 'mithka.folderBadge.hideMutedUnreadGlobal.v1';

      await prefs.setBool(key, true);
      FolderMutedBadgeStore.shared.initialize(prefs);
      expect(FolderMutedBadgeStore.shared.hidesMutedUnread, isTrue);

      await prefs.remove(key);
      FolderMutedBadgeStore.shared.initialize(prefs);
      expect(FolderMutedBadgeStore.shared.hidesMutedUnread, isFalse);
    });
  });

  group('folder editor', () {
    testWidgets('an existing folder no longer shows the toggle', (
      tester,
    ) async {
      await _pumpEditor(tester, folderId: 7);
      expect(find.text(_badgeTitle()), findsNothing);
      expect(
        find.text(
          AppStrings.t(
            AppStringKeys.chatFolderManagementHideMutedUnreadBadgeHint,
          ),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a folder being created does not', (tester) async {
      await _pumpEditor(tester);
      expect(find.text(_badgeTitle()), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
