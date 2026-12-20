import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chat/admin/add_members_view.dart';
import 'package:mithka/chat/admin/channel_direct_messages_service.dart';
import 'package:mithka/chat/admin/channel_direct_messages_view.dart';
import 'package:mithka/chat/admin/chat_administrator_edit_view.dart';
import 'package:mithka/chat/admin/chat_info_view.dart';
import 'package:mithka/chat/admin/chat_members_view.dart';
import 'package:mithka/chat/admin/group_management_view.dart';
import 'package:mithka/components/app_icons.dart';
import 'package:mithka/components/ui_components.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/settings/profile_account/edit_field_view.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Completer<Map<String, dynamic>>? titleGate;
  Completer<Map<String, dynamic>>? pinGate;
  var membersFail = false;
  var sendFail = false;

  setUpAll(() {
    TdClient.shared.configureProxy(
      TdClientProxyTransport(
        accountSlot: 0,
        query: (request) async {
          switch (request['@type']) {
            case 'getChat':
              return {
                '@type': 'chat',
                'id': 10,
                'title': 'Test Group',
                'type': {
                  '@type': 'chatTypeSupergroup',
                  'supergroup_id': 20,
                  'is_channel': false,
                },
              };
            case 'getMe':
              return {'@type': 'user', 'id': 1, 'first_name': 'Me'};
            case 'getChatMember':
              return {
                '@type': 'chatMember',
                'status': {'@type': 'chatMemberStatusCreator'},
              };
            case 'getSupergroup':
              return {
                '@type': 'supergroup',
                'id': 20,
                'is_channel': false,
                'usernames': {'@type': 'usernames', 'editable_username': 'grp'},
              };
            case 'getSupergroupFullInfo':
              return {
                '@type': 'supergroupFullInfo',
                'member_count': 1,
                'can_get_statistics': false,
              };
            case 'getSupergroupMembers':
              if (membersFail) {
                return {'@type': 'error', 'code': 400, 'message': 'flood'};
              }
              return {
                '@type': 'chatMembers',
                'member_count': 1,
                'members': [
                  {
                    '@type': 'chatMember',
                    'member_id': {'@type': 'messageSenderUser', 'user_id': 42},
                    'status': {'@type': 'chatMemberStatusMember'},
                  },
                ],
              };
            case 'getUser':
              return {
                '@type': 'user',
                'id': request['user_id'],
                'first_name': 'Bob',
                'last_name': '',
              };
            case 'setChatTitle':
              return titleGate?.future ?? {'@type': 'ok'};
            case 'toggleChatIsPinned':
              return pinGate?.future ?? {'@type': 'ok'};
            case 'getContacts':
              return {'@type': 'users', 'user_ids': const <int>[]};
            case 'getDirectMessagesChatTopicHistory':
              return {'@type': 'messages', 'messages': const <Object>[]};
            case 'sendMessage':
              if (sendFail) {
                return {'@type': 'error', 'code': 400, 'message': 'blocked'};
              }
              return {'@type': 'ok'};
            default:
              return {'@type': 'ok'};
          }
        },
        send: (_) async {},
        updates: const Stream<Map<String, dynamic>>.empty(),
      ),
    );
  });

  tearDownAll(TdClient.shared.closeProxy);

  setUp(() {
    titleGate = null;
    pinGate = null;
    membersFail = false;
    sendFail = false;
  });

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    SharedPreferences.setMockInitialValues({});
    final theme = ThemeController(await SharedPreferences.getInstance());
    addTearDown(theme.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<ThemeController>.value(
        value: theme,
        child: MaterialApp(
          theme: ThemeData(extensions: [AppColors.light]),
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: page,
        ),
      ),
    );
  }

  testWidgets('a title save that lands after the page closed does not crash', (
    tester,
  ) async {
    titleGate = Completer<Map<String, dynamic>>();
    await pumpPage(
      tester,
      const GroupManagementView(chatId: 10, title: 'Test Group'),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Test Group'));
    await tester.pumpAndSettle();
    expect(find.byType(EditFieldView), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'New Name');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    // The save is in flight; close the page before the response lands.
    await tester.pumpWidget(const SizedBox.shrink());
    titleGate!.complete({'@type': 'ok'});
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester.takeException(),
      isNull,
      reason: 'a late setChatTitle response must not setState a disposed page',
    );
  });

  testWidgets('admin rights switches read as disabled without edit rights', (
    tester,
  ) async {
    await pumpPage(
      tester,
      const ChatAdministratorEditView(
        chatId: 10,
        userId: 42,
        name: 'Bob',
        canEdit: false,
        status: {
          '@type': 'chatMemberStatusAdministrator',
          'custom_title': '',
          'rights': {
            '@type': 'chatAdministratorRights',
            'can_manage_chat': true,
          },
        },
      ),
    );
    await tester.pumpAndSettle();

    final switches = tester
        .widgetList<SettingsSwitchRow>(find.byType(SettingsSwitchRow))
        .toList();
    expect(switches, isNotEmpty);
    expect(
      switches.every((row) => !row.enabled),
      isTrue,
      reason: 'a switch that cannot persist must not look tappable',
    );
  });

  testWidgets('a failed member load offers retry instead of the empty state', (
    tester,
  ) async {
    membersFail = true;
    await pumpPage(tester, const ChatMembersView(chatId: 10, title: 'Group'));
    await tester.pumpAndSettle();

    expect(find.text('Failed to load group management'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('chat-members-load-retry')),
      findsOneWidget,
    );
    expect(find.text('No results'), findsNothing);

    membersFail = false;
    await tester.tap(find.byKey(const ValueKey('chat-members-load-retry')));
    await tester.pumpAndSettle();
    expect(find.text('Bob'), findsOneWidget);
  });

  testWidgets('a disposed chat info model survives a late pin failure', (
    tester,
  ) async {
    pinGate = Completer<Map<String, dynamic>>();
    final vm = ChatInfoViewModel(chatId: 10, title: 'Group');
    vm.setPinned(true);
    vm.dispose();
    pinGate!.complete({
      '@type': 'error',
      'code': 400,
      'message': 'PIN_LIMIT_REACHED',
    });
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      tester.takeException(),
      isNull,
      reason: 'the rollback must not notify a disposed ChangeNotifier',
    );
  });

  testWidgets('a failed direct-message send restores the composed text', (
    tester,
  ) async {
    sendFail = true;
    const topic = DirectMessagesTopic(
      chatId: 10,
      id: 5,
      senderId: {'@type': 'messageSenderUser', 'user_id': 42},
      order: 1,
      canSendUnpaidMessages: false,
      isMarkedAsUnread: false,
      unreadCount: 0,
      lastReadInboxMessageId: 0,
      lastReadOutboxMessageId: 0,
      unreadReactionCount: 0,
      senderTitle: 'Bob',
    );
    await pumpPage(
      tester,
      ChannelDirectMessageTopicView(
        service: ChannelDirectMessagesService(chatId: 10),
        topic: topic,
        channelTitle: 'Channel',
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'hello world');
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is AppIcon && w.icon == HeroAppIcons.paperPlane,
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'hello world',
      reason: 'a failed send must not swallow the composed message',
    );

    // Flush the error toast's timer before the body ends.
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('add members shows an empty state when there are no contacts', (
    tester,
  ) async {
    await pumpPage(tester, const AddMembersView(chatId: 10));
    await tester.pumpAndSettle();
    expect(find.text('No contacts yet'), findsOneWidget);
  });
}
