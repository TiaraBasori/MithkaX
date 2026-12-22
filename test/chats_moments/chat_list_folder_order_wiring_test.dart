// The chat list's folder-order wiring after the every-account fix
// (f6db69016): the view hands the model the SERVER's premium answer from
// getMe — not the local-premium overlay — and the order sheet it opens lets
// every account move "All chats". The merge 2cbf0bf1d silently took
// upstream's older LocalPremium-gated side; these cases pin the view-level
// contract that the model-level folder_order tests cannot see.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chats/chat_list_view.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _folder(int id, String title) => {
  'id': id,
  'title': title,
  'pinned_chat_ids': <int>[],
  'included_chat_ids': <int>[],
};

Future<void> _pumpChatList(
  WidgetTester tester,
  StreamController<Map<String, dynamic>> updates, {
  required bool meIsPremium,
}) async {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({
    'communitiesEnabled': false,
    'showChatListSearch': true,
  });
  final theme = ThemeController(await SharedPreferences.getInstance());
  addTearDown(theme.dispose);

  await tester.pumpWidget(
    ChangeNotifierProvider<ThemeController>.value(
      value: theme,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [AppLocalizations.delegate],
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(extensions: [AppColors.light]),
        home: const Scaffold(body: ChatListView()),
      ),
    ),
  );

  updates.add({
    '@type': 'updateConnectionState',
    'state': {'@type': 'connectionStateReady'},
  });
  updates.add({
    '@type': 'updateChatFolders',
    'chat_folders': [_folder(1, 'Work'), _folder(2, 'Home')],
    'main_chat_list_position': 0,
  });
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pumpAndSettle();
}

void main() {
  final updates = StreamController<Map<String, dynamic>>.broadcast();
  late bool meIsPremium;
  setUpAll(() {
    TdClient.shared.configureProxy(
      TdClientProxyTransport(
        accountSlot: 0,
        query: (request) async => switch (request['@type']) {
          'getMe' => {
            '@type': 'user',
            'id': 1,
            'first_name': 'Test',
            'is_premium': meIsPremium,
          },
          'getConnectionState' => {'@type': 'connectionStateReady'},
          'getChatFolders' || 'loadChatFolders' => {
            '@type': 'chatFolders',
            'chat_folders': [_folder(1, 'Work'), _folder(2, 'Home')],
            'main_chat_list_position': 0,
          },
          _ => {'@type': 'ok'},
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

  testWidgets(
    'a non-Premium account moves All chats without the local overlay',
    (tester) async {
      meIsPremium = false;
      await _pumpChatList(tester, updates, meIsPremium: false);

      // The view handed the model the server's own answer (false), so the
      // device-side order is what orders the strip.
      final tab = find.text('Work');
      await tester.longPress(tab);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('app-anchored-menu-reorder')));
      await tester.pumpAndSettle();

      // No Premium and no local-premium switch: the All row keeps its grip.
      final mainRow = find.byKey(const ValueKey('chat-folder-order-main'));
      expect(mainRow, findsOneWidget);
      expect(
        find.descendant(
          of: mainRow,
          matching: find.byType(ReorderableDragStartListener),
        ),
        findsOneWidget,
        reason: 'no Premium and no local switch: All chats still moves',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
  );
}
