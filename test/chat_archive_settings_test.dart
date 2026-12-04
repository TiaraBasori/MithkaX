//
//  archive_settings_test.dart
//
//  The archive's own settings page (exteraless's ArchiveSettingsActivity) and
//  the archive header that opens it: the three global privacy switches write
//  the WHOLE settings object back, so a toggle never resets a sibling.
//

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/auth/account_store.dart';
import 'package:mithka/chats/archive_settings_view.dart';
import 'package:mithka/chats/archived_chats_view.dart';
import 'package:mithka/chats/chat_list_view_model.dart';
import 'package:mithka/chats/search_view.dart';
import 'package:mithka/components/ui_components.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/l10n_fixtures.dart';

Map<String, dynamic> _privacySettings({
  bool unmuted = true,
  bool folders = false,
  bool nonContacts = false,
}) => {
  '@type': 'globalPrivacySettings',
  'keep_archived_unmuted': unmuted,
  'keep_archived_folders': folders,
  'archive_and_mute_new_noncontact_peers': nonContacts,
};

void main() {
  late StreamController<Map<String, dynamic>> updates;
  final writes = <Map<String, dynamic>>[];
  var serverSettings = _privacySettings();
  var refuseWrites = false;

  setUpAll(() {
    L10nFixtures.load().install();
    updates = StreamController<Map<String, dynamic>>.broadcast();
    // The proxy is configured once; the handlers read the mutable state each
    // test resets.
    TdClient.shared.configureProxy(
      TdClientProxyTransport(
        accountSlot: 0,
        accountUserId: 1,
        query: (request) async {
          switch (request['@type']) {
            case 'getMe':
              return {'@type': 'user', 'id': 1, 'first_name': 'Me'};
            case 'getGlobalPrivacySettings':
              return serverSettings;
            case 'setGlobalPrivacySettings':
              if (refuseWrites) throw StateError('refused');
              writes.add(Map<String, dynamic>.from(request['settings'] as Map));
              return {'@type': 'ok'};
            default:
              return {'@type': 'ok'};
          }
        },
        send: (_) async {},
        updates: updates.stream,
      ),
    );
  });

  tearDownAll(() async {
    await TdClient.shared.closeProxy();
    await updates.close();
  });

  setUp(() {
    writes.clear();
    refuseWrites = false;
    serverSettings = _privacySettings();
  });

  Future<void> pumpSettings(
    WidgetTester tester, {
    bool showFolderChats = true,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final theme = ThemeController(prefs, initialAccountUserId: 1);
    final accounts = AccountStore(prefs);
    addTearDown(theme.dispose);
    addTearDown(accounts.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AccountStore>.value(value: accounts),
          ChangeNotifierProvider<ThemeController>.value(value: theme),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [AppLocalizations.delegate],
          supportedLocales: AppLocalizations.supportedLocales,
          home: ArchiveSettingsView(showFolderChats: showFolderChats),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
  }

  bool switchValue(WidgetTester tester, String key) =>
      tester.widget<SettingsSwitchRow>(find.byKey(ValueKey(key))).value;

  testWidgets('the archive settings page mirrors the server switches', (
    tester,
  ) async {
    await pumpSettings(tester);

    expect(find.text('Unmuted chats'), findsOneWidget);
    expect(find.text('Chats from folders'), findsOneWidget);
    expect(find.text('New chats from unknown users'), findsOneWidget);
    expect(
      switchValue(tester, 'archive-settings-unmuted'),
      isTrue,
      reason: 'keep_archived_unmuted came back true',
    );
    expect(switchValue(tester, 'archive-settings-folders'), isFalse);
    expect(switchValue(tester, 'archive-settings-non-contacts'), isFalse);
    expect(writes, isEmpty);
  });

  testWidgets('toggling one switch writes the whole settings object', (
    tester,
  ) async {
    await pumpSettings(tester);

    await tester.tap(
      find.byKey(const ValueKey('archive-settings-non-contacts')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(writes, hasLength(1));
    // The server object is echoed back field for field: a write must never
    // reset the switches this page did not touch.
    expect(writes.single['@type'], 'globalPrivacySettings');
    expect(writes.single['archive_and_mute_new_noncontact_peers'], isTrue);
    expect(writes.single['keep_archived_unmuted'], isTrue);
    expect(writes.single['keep_archived_folders'], isFalse);
    expect(
      switchValue(tester, 'archive-settings-non-contacts'),
      isTrue,
      reason: 'the switch answers the tap immediately',
    );
  });

  testWidgets('a rejected write puts the switch back', (tester) async {
    refuseWrites = true;
    await pumpSettings(tester);

    await tester.tap(find.byKey(const ValueKey('archive-settings-unmuted')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      switchValue(tester, 'archive-settings-unmuted'),
      isTrue,
      reason: 'the rejected toggle fell back to the server value',
    );
  });

  testWidgets('an account without folders hides the folder switch', (
    tester,
  ) async {
    await pumpSettings(tester, showFolderChats: false);

    expect(find.byKey(const ValueKey('archive-settings-unmuted')), findsOne);
    expect(
      find.byKey(const ValueKey('archive-settings-folders')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('archive-settings-non-contacts')),
      findsOne,
    );
  });

  testWidgets('the archive header opens its own search and settings', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final theme = ThemeController(prefs, initialAccountUserId: 1);
    final accounts = AccountStore(prefs);
    final model = ChatListViewModel(accountSlot: 0);
    addTearDown(theme.dispose);
    addTearDown(accounts.dispose);
    addTearDown(model.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AccountStore>.value(value: accounts),
          ChangeNotifierProvider<ThemeController>.value(value: theme),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [AppLocalizations.delegate],
          supportedLocales: AppLocalizations.supportedLocales,
          home: ArchivedChatsView(model: model),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const ValueKey('archived-chats-search')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('archived-chats-settings')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('archived-chats-search')));
    await tester.pumpAndSettle();
    final search = tester.widget<SearchView>(find.byType(SearchView));
    expect(
      search.scope,
      ChatSearchScope.archive,
      reason: 'the archive opens its own scoped search',
    );

    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('archived-chats-settings')));
    await tester.pumpAndSettle();
    expect(find.byType(ArchiveSettingsView), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
  });
}
