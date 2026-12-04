//
//  chat_search_scope_test.dart
//
//  exteraless scopes a chat search to the folder it was opened from: the main
//  list's field cannot see an archived chat, and the archive's own field finds
//  exactly those. Both halves matter — the split is the whole point.
//

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/auth/account_store.dart';
import 'package:mithka/chats/search_history_store.dart';
import 'package:mithka/chats/search_view.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/l10n_fixtures.dart';

const _mainChatId = 501;
const _archivedChatId = 502;
const _selfUserId = 7;

Map<String, dynamic> _chat(int id, String title, {required bool archived}) => {
  '@type': 'chat',
  'id': id,
  'title': title,
  'type': {'@type': 'chatTypePrivate', 'user_id': id},
  'unread_count': 0,
  'notification_settings': {
    '@type': 'chatNotificationSettings',
    'use_default_mute_for': true,
    'mute_for': 0,
  },
  'positions': [
    {
      '@type': 'chatPosition',
      'list': {'@type': archived ? 'chatListArchive' : 'chatListMain'},
      'order': 100,
      'is_pinned': false,
    },
  ],
};

void main() {
  late StreamController<Map<String, dynamic>> updates;

  setUpAll(() {
    L10nFixtures.load().install();
    updates = StreamController<Map<String, dynamic>>.broadcast();
    TdClient.shared.configureProxy(
      TdClientProxyTransport(
        accountSlot: 0,
        accountUserId: _selfUserId,
        query: (request) async {
          switch (request['@type']) {
            case 'getMe':
              return {'@type': 'user', 'id': _selfUserId, 'first_name': 'Me'};
            case 'searchChats':
              return {
                '@type': 'chats',
                'chat_ids': [_mainChatId, _archivedChatId],
              };
            case 'getChat':
              return request['chat_id'] == _archivedChatId
                  ? _chat(_archivedChatId, 'Archived Chat', archived: true)
                  : _chat(_mainChatId, 'Main Chat', archived: false);
            case 'searchContacts':
              return {'@type': 'users', 'user_ids': <int>[]};
            case 'searchPublicChats':
              return {'@type': 'chats', 'chat_ids': <int>[]};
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

  Future<void> pumpSearch(
    WidgetTester tester, {
    required ChatSearchScope scope,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final accounts = AccountStore(prefs);
    final theme = ThemeController(prefs, initialAccountUserId: _selfUserId);
    addTearDown(accounts.dispose);
    addTearDown(theme.dispose);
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
          home: Scaffold(
            body: SearchView(
              initialQuery: 'Chat',
              historyStore: SearchHistoryStore.shared,
              scope: scope,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }

  testWidgets('the main list search never shows an archived chat', (
    tester,
  ) async {
    await pumpSearch(tester, scope: ChatSearchScope.main);

    expect(find.text('Main Chat'), findsOneWidget);
    expect(
      find.text('Archived Chat'),
      findsNothing,
      reason: 'an archived chat is invisible to the main list search',
    );
  });

  testWidgets('the archive search finds the archived chat', (tester) async {
    await pumpSearch(tester, scope: ChatSearchScope.archive);

    expect(find.text('Archived Chat'), findsOneWidget);
    expect(
      find.text('Main Chat'),
      findsNothing,
      reason: 'the archive scope lists archived chats, not the main list',
    );
  });
}
