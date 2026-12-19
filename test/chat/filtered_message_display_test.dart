// Regression tests for the filtered-message display: with
// MessageFilterSettings.showFilteredMessages ON a keyword-filtered message
// renders as a translucent (0.55) placeholder carrying ONLY the hint, and a
// long-press reveals the real content (still at 0.55) with the standard action
// menu and every interaction intact. With the switch OFF the message stays
// hidden exactly as before; sender-blocked messages stay hidden regardless.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/auth/account_store.dart';
import 'package:mithka/auth/auth_manager.dart';
import 'package:mithka/chat/chat_view.dart';
import 'package:mithka/chat/chat_view_model.dart';
import 'package:mithka/chat/messages/message_action_menu.dart';
import 'package:mithka/l10n/app_locale_controller.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/settings/ai_translation/translation_controller.dart';
import 'package:mithka/settings/privacy_security/keyword_blocker.dart';
import 'package:mithka/settings/privacy_security/message_filter_settings.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/tdlib/td_models.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _chatId = -10020260410;
const _supergroupId = 20260410;
const _senderId = 42;
const _filteredText = 'blocked-promo secret deal';
const _visibleText = 'Visible group post 100';

Map<String, dynamic> _rawPost(
  int id,
  String text, {
  int senderId = _senderId,
}) => {
  '@type': 'message',
  'id': id,
  'chat_id': _chatId,
  'date': 1700000000 + id,
  'is_outgoing': false,
  'sender_id': {'@type': 'messageSenderUser', 'user_id': senderId},
  'content': {
    '@type': 'messageText',
    'text': {'@type': 'formattedText', 'text': text, 'entities': []},
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final updates = StreamController<Map<String, dynamic>>.broadcast();
  late FutureOr<Map<String, dynamic>> Function(Map<String, dynamic> request)
  historyHandler;
  late Map<String, dynamic> chatResponse;
  late String hint;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    KeywordBlocker.shared.initialize(prefs);
    MessageFilterSettings.shared.initialize(prefs);
    await AppStrings.ensureLoaded(const Locale('zh', 'CN'));
    AppStrings.setLocale(const Locale('zh', 'CN'));
    hint = AppStrings.t(AppStringKeys.filteredMessageHint);
    TdClient.shared.configureProxy(
      TdClientProxyTransport(
        accountSlot: 0,
        query: (request) async {
          switch (request['@type']) {
            case 'getMe':
              return {'@type': 'user', 'id': 1, 'first_name': 'Test'};
            case 'getChat':
              return chatResponse;
            case 'getSupergroup':
              return {
                '@type': 'supergroup',
                'id': _supergroupId,
                'is_channel': false,
                'member_count': 12,
                'status': {'@type': 'chatMemberStatusMember'},
              };
            case 'getSupergroupFullInfo':
              return {'@type': 'supergroupFullInfo', 'member_count': 12};
            case 'getChatHistory':
              return historyHandler(request);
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
    KeywordBlocker.shared.replaceAll(const []);
    await TdClient.shared.closeProxy();
    await updates.close();
  });

  setUp(() {
    clearChatMemoryCaches();
    KeywordBlocker.shared.replaceAll(const ['blocked-promo']);
    KeywordBlocker.shared.removeBlockedSender(_senderId);
    MessageFilterSettings.shared.setShowFilteredMessages(false);
    MessageFilterSettings.shared.setExemptPrivateChats(true);
    MessageFilterSettings.shared.setExemptManagedChats(true);
    chatResponse = {
      '@type': 'chat',
      'id': _chatId,
      'title': 'Group',
      'type': {
        '@type': 'chatTypeSupergroup',
        'supergroup_id': _supergroupId,
        'is_channel': false,
      },
      'unread_count': 0,
      'last_read_inbox_message_id': 101,
      'last_message': _rawPost(101, _filteredText),
    };
    historyHandler = (request) {
      final fromId = request['from_message_id'] as int? ?? 0;
      if (fromId == 0) {
        return {
          '@type': 'messages',
          'total_count': 2,
          'messages': [
            _rawPost(101, _filteredText),
            _rawPost(100, _visibleText),
          ],
        };
      }
      return {
        '@type': 'messages',
        'total_count': 0,
        'messages': const <Map<String, dynamic>>[],
      };
    };
  });

  tearDown(() {
    KeywordBlocker.shared.replaceAll(const []);
    KeywordBlocker.shared.removeBlockedSender(_senderId);
    MessageFilterSettings.shared.setShowFilteredMessages(false);
  });

  Future<void> pumpChatView(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final prefs = await SharedPreferences.getInstance();
    final theme = ThemeController(prefs);
    final accounts = AccountStore(prefs);
    final auth = AuthManager();
    final translation = TranslationController(prefs);
    addTearDown(theme.dispose);
    addTearDown(accounts.dispose);
    addTearDown(auth.dispose);
    addTearDown(translation.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ThemeController>.value(value: theme),
          ChangeNotifierProvider<AppLocaleController>.value(
            value: AppLocaleController(prefs),
          ),
          ChangeNotifierProvider<AccountStore>.value(value: accounts),
          ChangeNotifierProvider<AuthManager>.value(value: auth),
          ChangeNotifierProvider<TranslationController>.value(
            value: translation,
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(
            brightness: Brightness.dark,
            extensions: [AppColors.dark],
            platform: TargetPlatform.iOS,
          ),
          locale: const Locale('zh', 'CN'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: const ChatView(chatId: _chatId, title: 'Group'),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> endChatView(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
  }

  // The hint is a plain Text line; the real bubble content is rich spans, so
  // its presence/absence is read with findRichText.
  Finder hintFinder() => find.text(hint);
  Finder contentFinder() =>
      find.textContaining(_filteredText, findRichText: true);

  double closestOpacity(WidgetTester tester, Finder of) {
    final opacities = tester
        .widgetList<Opacity>(
          find.ancestor(of: of, matching: find.byType(Opacity)),
        )
        .map((o) => o.opacity)
        .toList();
    expect(opacities, isNotEmpty, reason: 'expected an Opacity ancestor');
    return opacities.first;
  }

  testWidgets('showFiltered ON renders a 0.55 placeholder with only the hint', (
    tester,
  ) async {
    MessageFilterSettings.shared.setShowFilteredMessages(true);
    await pumpChatView(tester);

    expect(find.byKey(const ValueKey('message-101')), findsOneWidget);
    expect(hintFinder(), findsOneWidget);
    // None of the filtered content leaks into the placeholder.
    expect(contentFinder(), findsNothing);
    expect(closestOpacity(tester, hintFinder()), 0.55);
    // The unfiltered neighbour renders normally at full opacity.
    expect(
      find.textContaining(_visibleText, findRichText: true),
      findsOneWidget,
    );

    await endChatView(tester);
  });

  testWidgets(
    'long-press reveals the real content at 0.55 and opens the menu',
    (tester) async {
      MessageFilterSettings.shared.setShowFilteredMessages(true);
      await pumpChatView(tester);
      expect(hintFinder(), findsOneWidget);

      await tester.longPress(hintFinder());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Real content is back, still translucent, and the action menu is up.
      expect(contentFinder(), findsOneWidget);
      expect(hintFinder(), findsNothing);
      expect(find.byType(MessageActionMenu), findsOneWidget);
      expect(closestOpacity(tester, contentFinder()), 0.55);

      await endChatView(tester);
    },
  );

  testWidgets('showFiltered OFF keeps the filtered message hidden', (
    tester,
  ) async {
    await pumpChatView(tester);

    expect(find.byKey(const ValueKey('message-101')), findsNothing);
    expect(hintFinder(), findsNothing);
    expect(contentFinder(), findsNothing);
    expect(
      find.textContaining(_visibleText, findRichText: true),
      findsOneWidget,
    );

    await endChatView(tester);
  });

  testWidgets('a sender-blocked message stays hidden even with showFiltered ON', (
    tester,
  ) async {
    MessageFilterSettings.shared.setShowFilteredMessages(true);
    KeywordBlocker.shared.addBlockedSender(_senderId);
    // A plain-text post from the blocked sender: no keyword match, so only the
    // sender block can hide it — and it must, regardless of the display switch.
    historyHandler = (request) {
      final fromId = request['from_message_id'] as int? ?? 0;
      if (fromId == 0) {
        return {
          '@type': 'messages',
          'total_count': 2,
          'messages': [
            _rawPost(101, 'plain blocked sender text'),
            _rawPost(100, _visibleText, senderId: 7),
          ],
        };
      }
      return {
        '@type': 'messages',
        'total_count': 0,
        'messages': const <Map<String, dynamic>>[],
      };
    };
    await pumpChatView(tester);

    expect(find.byKey(const ValueKey('message-101')), findsNothing);
    expect(
      find.textContaining('plain blocked sender text', findRichText: true),
      findsNothing,
    );
    expect(hintFinder(), findsNothing);
    expect(
      find.textContaining(_visibleText, findRichText: true),
      findsOneWidget,
    );

    await endChatView(tester);
  });

  testWidgets('a reveal survives a transcript rebuild from a live arrival', (
    tester,
  ) async {
    MessageFilterSettings.shared.setShowFilteredMessages(true);
    await pumpChatView(tester);
    await tester.longPress(hintFinder());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(contentFinder(), findsOneWidget);

    // A new message arrives: the fast append path reassigns `messages`, which
    // rebuilds the transcript. The revealed message must stay revealed.
    updates.add({
      '@type': 'updateNewMessage',
      'message': _rawPost(103, 'Fresh group post 103', senderId: 7),
    });
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(
      find.textContaining('Fresh group post 103', findRichText: true),
      findsOneWidget,
    );
    expect(contentFinder(), findsOneWidget);
    expect(hintFinder(), findsNothing);
    expect(closestOpacity(tester, contentFinder()), 0.55);

    await endChatView(tester);
  });

  testWidgets('toggling showFiltered live re-renders the transcript', (
    tester,
  ) async {
    await pumpChatView(tester);
    expect(find.byKey(const ValueKey('message-101')), findsNothing);

    MessageFilterSettings.shared.setShowFilteredMessages(true);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('message-101')), findsOneWidget);
    expect(hintFinder(), findsOneWidget);

    MessageFilterSettings.shared.setShowFilteredMessages(false);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('message-101')), findsNothing);
    expect(hintFinder(), findsNothing);

    await endChatView(tester);
  });

  test('an exempt private chat never produces a text-filtered placeholder', () {
    MessageFilterSettings.shared.setShowFilteredMessages(true);
    final vm = ChatViewModel(
      chatId: 999,
      title: 'Private',
      markReadOnOpen: false,
    );
    vm.chatKind = ChatKind.privateChat;
    vm.debugMergeMessagesForTesting([
      ChatMessage(
        id: 1,
        chatId: 999,
        isOutgoing: false,
        senderId: _senderId,
        text: _filteredText,
        date: 1700000001,
      ),
    ]);
    expect(vm.messages.map((m) => m.id), [1]);
    expect(vm.messages.single.isTextFiltered, isFalse);
    vm.dispose();
  });
}
