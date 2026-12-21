//
//  chat_floating_date_test.dart
//
//  The reference client pins a date plate at the top of the transcript while
//  the list is scrolling, follows the topmost visible message, and fades the
//  plate out after the scroll stops (ChatActivity.showFloatingDateView /
//  hideFloatingDateView). MithkaX had no such plate. The plates linger 1200
//  ms after the scroll stops — the reference's 500 ms blink vanished before
//  the eye landed — and fade in on entrance as well as out on exit.
//

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/auth/account_store.dart';
import 'package:mithka/auth/auth_manager.dart';
import 'package:mithka/chat/chat_view.dart';
import 'package:mithka/l10n/app_locale_controller.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/settings/ai_translation/translation_controller.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _chatId = 5150;
const _peerId = 777;

Map<String, dynamic> _message(int id) => {
  '@type': 'message',
  'id': id,
  'chat_id': _chatId,
  'date': 1700000000 + id * 21600,
  'is_outgoing': false,
  'sender_id': {'@type': 'messageSenderUser', 'user_id': _peerId},
  'content': {
    '@type': 'messageText',
    'text': {'@type': 'formattedText', 'text': 'message $id'},
  },
};

Future<void> _pumpChat(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);

  SharedPreferences.setMockInitialValues({});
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
        ChangeNotifierProvider<TranslationController>.value(value: translation),
      ],
      child: MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          extensions: [AppColors.light],
          platform: TargetPlatform.iOS,
        ),
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: const ChatView(chatId: _chatId, title: 'Peer'),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 400));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final updates = StreamController<Map<String, dynamic>>.broadcast();

  setUpAll(() {
    TdClient.shared.configureProxy(
      TdClientProxyTransport(
        accountSlot: 0,
        query: (request) async => switch (request['@type']) {
          'getMe' => {'@type': 'user', 'id': 1, 'first_name': 'Me'},
          'getChat' => {
            '@type': 'chat',
            'id': _chatId,
            'type': {'@type': 'chatTypePrivate', 'user_id': _peerId},
            'title': 'Peer',
            'unread_count': 0,
          },
          'getUser' => {
            '@type': 'user',
            'id': _peerId,
            'first_name': 'Peer',
            'type': {'@type': 'userTypeRegular'},
          },
          'getChatHistory' =>
            request['only_local'] == true
                ? <String, dynamic>{'@type': 'messages', 'messages': []}
                : {
                    '@type': 'messages',
                    'messages': [for (var id = 40; id >= 1; id--) _message(id)],
                  },
          'getConnectionState' => {'@type': 'connectionStateReady'},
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
    'the plate lingers 1200 ms after the scroll stops, then fades out',
    (tester) async {
      await _pumpChat(tester);

      final floating = find.byKey(const ValueKey('chat-floating-date'));
      expect(
        floating,
        findsNothing,
        reason: 'no plate before the transcript has been scrolled',
      );

      final transcript = find.byType(CustomScrollView);
      final gesture = await tester.startGesture(tester.getCenter(transcript));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveBy(const Offset(0, 90));
      await tester.pump(const Duration(milliseconds: 16));
      // The plate hides while the topmost row's own date separator is on screen,
      // so a fixed drag distance is not guaranteed to land mid-row after any row
      // height change. Step until it is up (it must be within one row).
      AnimatedOpacity plate() => tester.widget<AnimatedOpacity>(
        find.byKey(const ValueKey('chat-floating-date-animation')),
      );
      for (var step = 0; step < 10 && plate().opacity != 1; step++) {
        await gesture.moveBy(const Offset(0, 24));
        await tester.pump(const Duration(milliseconds: 16));
      }

      expect(
        floating,
        findsOneWidget,
        reason: 'the plate appears while scrolling',
      );
      expect(plate().opacity, 1);
      final dateText = tester.widget<Text>(
        find.descendant(of: floating, matching: find.byType(Text)).first,
      );
      expect(dateText.data, isNotEmpty);

      // Pause with the finger still down so the momentum decays to zero, then
      // lift: the drag ends with no ballistic motion, so the scroll end fires
      // at a known instant and the linger window is a pure timer from there.
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 16));
      // Find the frame the hide actually fired on, and assert both sides of the
      // boundary around it: the plate is still fully visible just before the
      // linger elapsed, and fades out (target 0) after it.
      var hideFiredAtMs = -1;
      for (var elapsed = 0; elapsed < 4000; elapsed += 50) {
        await tester.pump(const Duration(milliseconds: 50));
        if (plate().opacity != 1) {
          hideFiredAtMs = elapsed + 50;
          break;
        }
      }
      expect(
        hideFiredAtMs,
        greaterThan(1150),
        reason: 'the plate lingers ~1200 ms, not the old 500 ms blink',
      );
      expect(
        hideFiredAtMs,
        lessThan(2000),
        reason: 'the hide eventually fires',
      );
      expect(plate().opacity, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets('a fresh scroll inside the linger window cancels the hide', (
    tester,
  ) async {
    await _pumpChat(tester);
    final floating = find.byKey(const ValueKey('chat-floating-date'));
    expect(floating, findsNothing);

    final transcript = find.byType(CustomScrollView);
    final gesture = await tester.startGesture(tester.getCenter(transcript));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, 90));
    await tester.pump(const Duration(milliseconds: 16));
    AnimatedOpacity plate() => tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('chat-floating-date-animation')),
    );
    for (var step = 0; step < 10 && plate().opacity != 1; step++) {
      await gesture.moveBy(const Offset(0, 24));
      await tester.pump(const Duration(milliseconds: 16));
    }
    // A fresh drag inside the lingering window restarts the linger: the
    // plate is still up well past the old 500 ms hide.
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveBy(const Offset(0, 24));
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      plate().opacity,
      1,
      reason: 'the linger restarts on a fresh scroll, not the old timer',
    );
    await gesture.up();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('reduced motion shows and hides the plate instantly', (
    tester,
  ) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await _pumpChat(tester);

    final transcript = find.byType(CustomScrollView);
    final gesture = await tester.startGesture(tester.getCenter(transcript));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, 90));
    await tester.pump(const Duration(milliseconds: 16));
    AnimatedOpacity plate() => tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('chat-floating-date-animation')),
    );
    for (var step = 0; step < 10 && plate().opacity != 1; step++) {
      await gesture.moveBy(const Offset(0, 24));
      await tester.pump(const Duration(milliseconds: 16));
    }
    // Duration.zero animations complete within the same frame, so the plate
    // reaches full opacity without a settle pump.
    expect(plate().opacity, 1);
    expect(plate().duration, Duration.zero);

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 4000));
    await tester.pump(const Duration(milliseconds: 1500));
    expect(plate().opacity, 0, reason: 'reduced motion hides without a fade');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
  });
}
