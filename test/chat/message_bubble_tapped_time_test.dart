//
//  message_bubble_tapped_time_test.dart
//
//  Tap-to-show timestamp when alwaysShowMessageTime is off: the painted time
//  capsule must keep real background-to-background air from neighbouring band
//  chips (views, replies, reactions) and close on the bubble's right edge when
//  it is the only chip on the band.
//

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chat/messages/message_bubble.dart';
import 'package:mithka/chat/messages/message_channel_stats.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/tdlib/td_models.dart';
import 'package:mithka/theme/theme_controller.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<Map<String, dynamic>> updates;

  setUpAll(() {
    updates = StreamController<Map<String, dynamic>>.broadcast();
    TdClient.shared.configureProxy(
      TdClientProxyTransport(
        accountSlot: 1,
        accountUserId: 1,
        query: (request) async => switch (request['@type']) {
          'getCustomEmojiStickers' => <String, dynamic>{
            '@type': 'stickers',
            'stickers': const <Map<String, dynamic>>[],
          },
          _ => throw StateError('Unexpected TDLib request: $request'),
        },
        send: (_) async {},
        updates: updates.stream,
      ),
    );
  });

  tearDownAll(() => updates.close());

  setUp(
    () => SharedPreferences.setMockInitialValues({
      'alwaysShowMessageTime': false,
    }),
  );

  Future<void> pumpBubble(
    WidgetTester tester,
    ChatMessage message, {
    bool isGroup = false,
    double width = 390,
  }) async {
    SharedPreferences.setMockInitialValues({'alwaysShowMessageTime': false});
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final preferences = await SharedPreferences.getInstance();
    final theme = ThemeController(preferences);
    addTearDown(theme.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<ThemeController>.value(
        value: theme,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: MessageBubble(
                message: message,
                peerTitle: 'Channel',
                isGroup: isGroup,
                meId: 1,
                showChannelPostStats: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  ChatMessage message({
    int id = 9,
    bool outgoing = true,
    int viewCount = 0,
    int forwardCount = 0,
    int commentCount = 0,
    String text = 'A post with enough width for the whole band',
  }) => ChatMessage(
    id: id,
    isOutgoing: outgoing,
    text: text,
    date: 1700000000,
    contentType: 'messageText',
    senderId: outgoing ? 1 : 2,
    senderName: outgoing ? null : 'Alice',
    viewCount: viewCount,
    forwardCount: forwardCount,
    commentCount: commentCount,
  );

  Finder timeCapsule() => find.byKey(const ValueKey('messageTappedTimestamp'));

  Rect timeCapsuleRect(WidgetTester tester) {
    final capsule = timeCapsule();
    if (tester.widget(capsule) is DecoratedBox) {
      return tester.getRect(capsule);
    }
    // Before the fix the key sat on the inner Text while the painted backing
    // hung outside it on a Stack sibling. Measure the backing either way so
    // this test catches the old overlap instead of reading the glyph box.
    final stack = find
        .ancestor(of: capsule, matching: find.byType(Stack))
        .first;
    return tester.getRect(
      find.descendant(of: stack, matching: find.byType(DecoratedBox)),
    );
  }

  testWidgets(
    'tapped time capsule leaves a visible gap before the views chip',
    (tester) async {
      await pumpBubble(tester, message(viewCount: 42));
      expect(timeCapsule(), findsNothing);

      await tester.tap(find.byKey(const ValueKey('messageTapTarget-9')));
      await tester.pump(const Duration(milliseconds: 100));

      final timeRect = timeCapsuleRect(tester);
      final viewsRect = tester.getRect(
        find.byKey(const ValueKey('messageViews-9')),
      );
      expect(
        timeRect.overlaps(viewsRect),
        isFalse,
        reason: 'the time capsule and views chip must not overlap',
      );
      expect(
        viewsRect.left - timeRect.right,
        greaterThanOrEqualTo(3.5),
        reason: 'time-to-views gap must match the uniform 4px chip gap',
      );
      expect(
        viewsRect.left - timeRect.right,
        lessThanOrEqualTo(4.5),
        reason: 'time-to-views gap must match the uniform 4px chip gap',
      );
      expect(
        (viewsRect.center.dy - timeRect.center.dy).abs(),
        lessThan(6),
        reason: 'the time and views chip share one band line',
      );
      expect(
        tester.widget<MessageChannelStatChip>(
          find.byType(MessageChannelStatChip),
        ),
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tapped time capsule clears the reply-count badge', (
    tester,
  ) async {
    await pumpBubble(
      tester,
      message(outgoing: false, commentCount: 3),
      isGroup: true,
    );
    await tester.tap(find.byKey(const ValueKey('messageTapTarget-9')));
    await tester.pump(const Duration(milliseconds: 100));

    final timeRect = timeCapsuleRect(tester);
    final replyRect = tester.getRect(
      find.byKey(const ValueKey('messageCompactReplies-9')),
    );
    expect(
      timeRect.overlaps(replyRect),
      isFalse,
      reason: 'the reply badge must not overlap the time capsule',
    );
    expect(
      (replyRect.center.dy - timeRect.center.dy).abs(),
      lessThan(6),
      reason: 'the time and reply badge share one band line',
    );
    expect(
      replyRect.left - timeRect.right,
      greaterThanOrEqualTo(3.5),
      reason:
          'reply badge keeps the uniform 4px chip gap from the time capsule',
    );
    expect(
      replyRect.left - timeRect.right,
      lessThanOrEqualTo(4.5),
      reason:
          'reply badge keeps the uniform 4px chip gap from the time capsule',
    );
    expect(tester.takeException(), isNull);
  });

  for (final outgoing in [true, false]) {
    testWidgets('lone tapped time capsule right-aligns to bubble ($outgoing)', (
      tester,
    ) async {
      await pumpBubble(tester, message(outgoing: outgoing));
      final bubbleRect = tester.getRect(
        find.byKey(const ValueKey('messageTextBubble-9')),
      );
      expect(timeCapsule(), findsNothing);
      await tester.tap(find.byKey(const ValueKey('messageTapTarget-9')));
      await tester.pump(const Duration(milliseconds: 100));

      expect(timeCapsule(), findsOneWidget);
      final timeRect = timeCapsuleRect(tester);
      expect(
        (timeRect.right - bubbleRect.right).abs(),
        lessThan(1.5),
        reason: 'time capsule right edge must close on bubble right edge',
      );
      expect(
        timeRect.top,
        greaterThanOrEqualTo(bubbleRect.bottom - 1.5),
        reason: 'the time hangs under the bubble surface',
      );
      expect(tester.takeException(), isNull);

      // A second tap disarms the timestamp again.
      await tester.tap(find.byKey(const ValueKey('messageTapTarget-9')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(timeCapsule(), findsNothing);
    });
  }

  testWidgets(
    'tapped time with views and reactions never overlaps or overflows',
    (tester) async {
      final msg = message(outgoing: false, viewCount: 8300)
        ..reactions = const [
          MessageReaction(emoji: '👍', count: 3, chosen: false),
          MessageReaction(emoji: '🔥', count: 2, chosen: false),
        ];
      await pumpBubble(tester, msg, isGroup: true);
      expect(timeCapsule(), findsNothing);
      await tester.tap(find.byKey(const ValueKey('messageTapTarget-9')));
      await tester.pump(const Duration(milliseconds: 100));

      expect(timeCapsule(), findsOneWidget);
      final timeRect = timeCapsuleRect(tester);
      final viewsRect = tester.getRect(
        find.byKey(const ValueKey('messageViews-9')),
      );
      expect(
        timeRect.overlaps(viewsRect),
        isFalse,
        reason: 'the time capsule must stay clear of the views chip',
      );
      expect(
        viewsRect.left - timeRect.right,
        greaterThanOrEqualTo(3.5),
        reason: 'the time capsule keeps the uniform 4px chip gap before views',
      );
      expect(
        viewsRect.left - timeRect.right,
        lessThanOrEqualTo(4.5),
        reason: 'the time capsule to views gap uses the uniform 4px chip gap',
      );

      final reactionChips = find.byWidgetPredicate((widget) {
        final key = widget.key;
        return key is ValueKey<String> &&
            key.value.startsWith('reactionChip-9-');
      });
      expect(reactionChips, findsNWidgets(2));
      for (final element in reactionChips.evaluate()) {
        final reactionRect = tester.getRect(find.byKey(element.widget.key!));
        expect(
          timeRect.overlaps(reactionRect),
          isFalse,
          reason: 'reaction chips may share another line, never the clock box',
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('time-to-chip gap equals chip-to-chip gap on the band', (
    tester,
  ) async {
    await pumpBubble(tester, message(viewCount: 42, forwardCount: 7));
    await tester.tap(find.byKey(const ValueKey('messageTapTarget-9')));
    await tester.pump(const Duration(milliseconds: 100));

    final timeRect = timeCapsuleRect(tester);
    final viewsRect = tester.getRect(
      find.byKey(const ValueKey('messageViews-9')),
    );
    final forwardsRect = tester.getRect(
      find.byKey(const ValueKey('messageForwards-9')),
    );
    final timeToViews = viewsRect.left - timeRect.right;
    final viewsToForwards = forwardsRect.left - viewsRect.right;
    expect(timeToViews, closeTo(4, 0.5));
    expect(viewsToForwards, closeTo(4, 0.5));
    expect(
      (timeToViews - viewsToForwards).abs(),
      lessThan(0.5),
      reason: 'gap after time capsule must equal gap between other chips',
    );
    expect(tester.takeException(), isNull);
  });
}
