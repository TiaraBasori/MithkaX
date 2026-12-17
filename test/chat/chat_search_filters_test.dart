//
//  chat_search_filters_test.dart
//
//  In-chat search filters: the From chip opens a searchable sender picker, the
//  message-kind chips stay independent, and every combination maps onto the
//  TDLib parameters searchChatMessages actually takes. The typed syntax
//  (`from:` / `has:`) no longer replaces the results with suggestions.
//

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chat/links_search/chat_message_search_bar.dart';
import 'package:mithka/chat/links_search/chat_message_search_controller.dart';
import 'package:mithka/components/app_icons.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';

const _chatId = 700;
const _aliceId = 501;
const _bobId = 502;

Map<String, dynamic> _message(int id, {String text = 'hello there'}) => {
  '@type': 'message',
  'id': id,
  'chat_id': _chatId,
  'date': 1700000000 + id * 60,
  'is_outgoing': false,
  'sender_id': {'@type': 'messageSenderUser', 'user_id': _aliceId},
  'content': {
    '@type': 'messageText',
    'text': {'@type': 'formattedText', 'text': text},
  },
};

Map<String, dynamic> _user(int id, String name, String username) => {
  '@type': 'user',
  'id': id,
  'first_name': name,
  'usernames': {
    '@type': 'usernames',
    'active_usernames': [username],
    'editable_username': username,
  },
  'type': {'@type': 'userTypeRegular'},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<Map<String, dynamic>> updates;
  late List<Map<String, dynamic>> requests;
  late Future<Map<String, dynamic>> Function(Map<String, dynamic>) handler;

  setUpAll(() {
    updates = StreamController<Map<String, dynamic>>.broadcast();
    TdClient.shared.configureProxy(
      TdClientProxyTransport(
        accountSlot: 0,
        query: (request) async {
          requests.add(Map<String, dynamic>.from(request));
          return handler(request);
        },
        send: (_) async {},
        updates: updates.stream,
      ),
    );
  });

  setUp(() {
    requests = [];
    handler = (request) async => switch (request['@type']) {
      'searchChatMembers' => () {
        final query = (request['query'] ?? '').toString().toLowerCase();
        final members = <Map<String, dynamic>>[];
        if (query.isEmpty || 'alice'.contains(query) || query == '@alice') {
          members.add({
            '@type': 'chatMember',
            'member_id': {'@type': 'messageSenderUser', 'user_id': _aliceId},
          });
        }
        if (query.isEmpty || 'bob'.contains(query) || query == '@bob') {
          members.add({
            '@type': 'chatMember',
            'member_id': {'@type': 'messageSenderUser', 'user_id': _bobId},
          });
        }
        return {
          '@type': 'chatMembers',
          'total_count': members.length,
          'members': members,
        };
      }(),
      'getUser' =>
        request['user_id'] == _bobId
            ? _user(_bobId, 'Bob', 'bob')
            : _user(_aliceId, 'Alice', 'alice'),
      'searchChatMessages' => {
        '@type': 'messages',
        'total_count': 2,
        'messages': [_message(120), _message(110)],
      },
      _ => {'@type': 'ok'},
    };
  });

  tearDownAll(() async {
    await TdClient.shared.closeProxy();
    await updates.close();
  });

  Widget harness(ChatMessageSearchController controller) {
    controller.open();
    return MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(extensions: [AppColors.light]),
      home: Scaffold(
        body: Column(
          children: [
            ChatSearchHeaderBar(
              controller: controller,
              height: 48,
              onClose: () {},
              onJumpToMessage: (_) {},
            ),
            Expanded(
              child: ChatSearchResultsPane(
                controller: controller,
                peerTitle: 'Group',
                onSelect: (_) {},
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Map<String, dynamic>> searches() => [
    for (final request in requests)
      if (request['@type'] == 'searchChatMessages') request,
  ];

  Future<void> settleSearch(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pump();
  }

  testWidgets('the calendar jump matches the header controls', (tester) async {
    final controller = ChatMessageSearchController(chatId: _chatId);
    addTearDown(controller.dispose);
    await tester.pumpWidget(harness(controller));
    await tester.pump();

    final target = find.byKey(const ValueKey('chatSearchDateJump'));
    expect(target, findsOneWidget);
    expect(
      tester.getSize(target),
      const Size(AppMetric.hitTarget, AppMetric.hitTarget),
    );
    final icon = tester.widget<AppIcon>(
      find.descendant(of: target, matching: find.byType(AppIcon)),
    );
    expect(icon.size, AppIconSize.nav);
    expect(icon.icon, HeroAppIcons.calendarDays);
  });

  testWidgets('From and the kind chips combine with the typed text', (
    tester,
  ) async {
    final controller = ChatMessageSearchController(chatId: _chatId);
    addTearDown(controller.dispose);
    await tester.pumpWidget(harness(controller));
    await tester.pump();

    await tester.enterText(
      find.byKey(const ValueKey('chatSearchField')),
      'hello',
    );
    await settleSearch(tester);
    expect(searches(), isNotEmpty);
    var request = searches().last;
    expect(request['query'], 'hello');
    expect(request['sender_id'], isNull);
    expect((request['filter'] as Map)['@type'], 'searchMessagesFilterEmpty');

    // Open the From picker and pick Alice.
    await tester.tap(find.byKey(const ValueKey('chatSearchFromFilter')));
    await tester.pumpAndSettle();
    expect(
      find.text(AppStrings.t(AppStringKeys.searchTokenFromTitle)),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('searchTokenSuggestion-$_aliceId')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('searchTokenSuggestion-$_bobId')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('searchTokenSuggestion-$_aliceId')),
    );
    await tester.pumpAndSettle();
    await settleSearch(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('chatSearchFromFilter')),
        matching: find.text('Alice'),
      ),
      findsOneWidget,
    );
    request = searches().last;
    expect(request['query'], 'hello');
    expect(request['sender_id'], {
      '@type': 'messageSenderUser',
      'user_id': _aliceId,
    });
    expect((request['filter'] as Map)['@type'], 'searchMessagesFilterEmpty');

    // Add the links kind: the sender stays and the text stays.
    await tester.tap(find.byKey(const ValueKey('chatSearchFilter-links')));
    await settleSearch(tester);
    request = searches().last;
    expect(request['query'], 'hello');
    expect(request['sender_id'], {
      '@type': 'messageSenderUser',
      'user_id': _aliceId,
    });
    expect((request['filter'] as Map)['@type'], 'searchMessagesFilterUrl');

    // Changing the sender while a kind is active keeps that kind and the text.
    await tester.tap(find.byKey(const ValueKey('chatSearchFromFilter')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('searchTokenSuggestion-$_bobId')),
    );
    await tester.pumpAndSettle();
    await settleSearch(tester);
    request = searches().last;
    expect(request['query'], 'hello');
    expect(request['sender_id'], {
      '@type': 'messageSenderUser',
      'user_id': _bobId,
    });
    expect((request['filter'] as Map)['@type'], 'searchMessagesFilterUrl');

    // Clear only the sender; the kind and text survive.
    await tester.tap(find.byKey(const ValueKey('chatSearchFromFilterRemove')));
    await settleSearch(tester);
    request = searches().last;
    expect(request['query'], 'hello');
    expect(request['sender_id'], isNull);
    expect((request['filter'] as Map)['@type'], 'searchMessagesFilterUrl');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('chatSearchFromFilter')),
        matching: find.text('Alice'),
      ),
      findsNothing,
    );
  });

  testWidgets('the sender picker filters members as you type', (tester) async {
    final controller = ChatMessageSearchController(chatId: _chatId);
    addTearDown(controller.dispose);
    await tester.pumpWidget(harness(controller));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('chatSearchFromFilter')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('chatSearchFromSearchField')),
      'bob',
    );
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('searchTokenSuggestion-$_aliceId')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('searchTokenSuggestion-$_bobId')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('searchTokenSuggestion-$_bobId')),
    );
    await tester.pumpAndSettle();
    await settleSearch(tester);
    expect(controller.senderUserId, _bobId);
    expect(controller.senderName, 'Bob');
  });

  testWidgets('typing from: or has: no longer replaces results with hints', (
    tester,
  ) async {
    final controller = ChatMessageSearchController(chatId: _chatId);
    addTearDown(controller.dispose);
    await tester.pumpWidget(harness(controller));
    await tester.pump();

    expect(find.byKey(const ValueKey('searchTokenHints')), findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('chatSearchField')),
      'from:',
    );
    await settleSearch(tester);
    expect(find.byKey(const ValueKey('searchTokenSuggestions')), findsNothing);
    expect(find.byKey(const ValueKey('chatSearchResultsPane')), findsOneWidget);
    expect(searches().last['query'], 'from:');
  });
}
