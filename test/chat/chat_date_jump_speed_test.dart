import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chat/links_search/chat_message_search_bar.dart';
import 'package:mithka/chat/links_search/chat_message_search_controller.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';

/// Speed contract for calendar date jumps:
/// - Opening and browsing the picker never issues per-day `getChatMessageByDate`
///   probes; every in-range day is live immediately and lookup queries run only
///   after confirm.
/// - After confirm, `messageAtDate` issues at most 4 `getChatMessageByDate`
///   requests and at most 8 `getChatHistory` requests (including stall retries),
///   all with `offset: 0` and real packed TDLib message ids, landing inside the
///   picked day in well under two seconds even when the cursor never advances.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const chatId = -100555;
  const typeBitsMask = (1 << 20) - 1;

  int packed(int serverId) => serverId << 20;

  Map<String, dynamic> message(int serverId, {required int date}) => {
    '@type': 'message',
    'id': packed(serverId),
    'chat_id': chatId,
    'date': date,
    'is_outgoing': false,
    'sender_id': {'@type': 'messageSenderUser', 'user_id': 55},
    'content': {
      '@type': 'messageText',
      'text': {
        '@type': 'formattedText',
        'text': 'message $serverId',
        'entities': <Map<String, dynamic>>[],
      },
    },
  };

  TdError notFound() => TdError(<String, dynamic>{
    '@type': 'error',
    'code': 404,
    'message': 'Not Found',
  });

  void enforceHistoryContract(Map<String, dynamic> request) {
    final offset = (request['offset'] as int?) ?? 0;
    if (offset != 0) {
      throw TdError(<String, dynamic>{
        '@type': 'error',
        'code': 400,
        'message': 'Parameter offset must be non-positive',
      });
    }
    final fromMessageId = (request['from_message_id'] as int?) ?? 0;
    if (fromMessageId <= 0 || fromMessageId & typeBitsMask != 0) {
      throw TdError(<String, dynamic>{
        '@type': 'error',
        'code': 400,
        'message': 'Invalid value of parameter from_message_id specified',
      });
    }
  }

  /// Faithful `getChatHistory` page at `offset: 0`: inclusive upper bound on
  /// packed message id, newest→oldest, at most `limit` entries.
  Map<String, dynamic> historyPage(
    List<Map<String, dynamic>> newestFirst,
    int fromMessageId,
    int limit,
  ) {
    final page = newestFirst
        .where((m) => (m['id'] as int) <= fromMessageId)
        .take(limit)
        .toList(growable: false);
    return {'@type': 'messages', 'total_count': page.length, 'messages': page};
  }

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
    handler = (request) async => const <String, dynamic>{'@type': 'ok'};
  });

  tearDownAll(() async {
    await TdClient.shared.closeProxy();
    await updates.close();
  });

  VoidCallback? dayTap(WidgetTester tester, String day) => tester
      .widget<GestureDetector>(
        find
            .ancestor(
              of: find.text(day),
              matching: find.byType(GestureDetector),
            )
            .first,
      )
      .onTap;

  testWidgets(
    'picker sends zero getChatMessageByDate probes on open, month flips, or timer ticks; lookup runs only after confirm',
    (tester) async {
      final controller = ChatMessageSearchController(chatId: chatId);
      addTearDown(controller.dispose);
      final landed = <int>[];
      await tester.pumpWidget(
        MaterialApp(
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
            body: ChatSearchHeaderBar(
              controller: controller,
              height: 48,
              onClose: () {},
              onJumpToMessage: (m) => landed.add(m.id),
            ),
          ),
        ),
      );
      controller.open();
      await tester.pump();

      final now = DateTime.now();
      final targetDay = DateTime(now.year, now.month - 3, 10);
      final targetMonth = DateTime(targetDay.year, targetDay.month);
      final dayStart = targetDay.millisecondsSinceEpoch ~/ 1000;
      final dayEnd =
          DateTime(
            targetDay.year,
            targetDay.month,
            targetDay.day + 1,
          ).millisecondsSinceEpoch ~/
          1000;
      final morningDate = dayStart + 8 * 3600;
      final world = <Map<String, dynamic>>[
        // Newest first.
        message(2004, date: dayEnd + 3600),
        message(2003, date: dayStart + 21 * 3600),
        message(2002, date: dayStart + 13 * 3600),
        message(2001, date: morningDate),
        message(2000, date: dayStart - 3600),
      ];

      var confirmed = false;
      final byDateBeforeConfirm = <Map<String, dynamic>>[];
      final byDateAfterConfirm = <Map<String, dynamic>>[];
      handler = (request) async {
        switch (request['@type']) {
          case 'getChatMessageByDate':
            if (confirmed) {
              byDateAfterConfirm.add(request);
            } else {
              byDateBeforeConfirm.add(request);
            }
            final qDate = request['date'] as int;
            for (final m in world) {
              if ((m['date'] as int) <= qDate) return m;
            }
            throw notFound();
          case 'getChatHistory':
            enforceHistoryContract(request);
            return historyPage(
              world,
              request['from_message_id'] as int,
              request['limit'] as int,
            );
          default:
            return const <String, dynamic>{'@type': 'ok'};
        }
      };

      int byDateRequestCount() =>
          requests.where((r) => r['@type'] == 'getChatMessageByDate').length;

      var shownMonth = DateTime(now.year, now.month);
      Future<void> showMonth(DateTime month) async {
        final goal = DateTime(month.year, month.month);
        while (shownMonth != goal) {
          final backwards = shownMonth.isAfter(goal);
          await tester.tap(
            find.byKey(
              ValueKey(
                backwards ? 'appDatePickerPrevMonth' : 'appDatePickerNextMonth',
              ),
            ),
          );
          shownMonth = DateTime(
            shownMonth.year,
            shownMonth.month + (backwards ? -1 : 1),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
        }
      }

      await tester.tap(find.byKey(const ValueKey('chatSearchDateJump')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // From frame 0 every in-range day in the current month is live and no
      // probe query has been sent.
      expect(dayTap(tester, '1'), isNotNull);
      expect(dayTap(tester, '${now.day}'), isNotNull);
      expect(byDateRequestCount(), 0);

      // Let fake time run well past the old 350 ms re-probe cadence.
      await tester.pump(const Duration(seconds: 3));
      expect(byDateRequestCount(), 0);

      // Flip to an older month, back and forth, and across several more
      // months: still zero anchor probes, and in-range days never grey out.
      await showMonth(targetMonth);
      await tester.pump(const Duration(seconds: 2));
      expect(byDateRequestCount(), 0);
      for (final day in ['1', '10', '15', '28']) {
        expect(dayTap(tester, day), isNotNull, reason: 'day $day tappable');
      }

      await showMonth(DateTime(targetMonth.year, targetMonth.month - 2));
      await tester.pump(const Duration(seconds: 1));
      expect(byDateRequestCount(), 0);
      await showMonth(targetMonth);
      await tester.pump(const Duration(seconds: 2));
      expect(byDateRequestCount(), 0);
      expect(
        requests.where((r) => r['@type'] == 'getChatMessageByDate'),
        isEmpty,
      );

      // Selecting a day before confirm still issues no lookup query.
      await tester.tap(find.text('10'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(byDateRequestCount(), 0);
      expect(byDateBeforeConfirm, isEmpty);
      expect(landed, isEmpty);

      // Confirming starts the lookup, which lands on the day's first message
      // (08:00, id 2001<<20), not the 21:00 evening anchor.
      confirmed = true;
      await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('appDatePickerConfirm')), findsNothing);
      expect(byDateBeforeConfirm, isEmpty);
      expect(byDateAfterConfirm, isNotEmpty);
      expect(byDateAfterConfirm.length, lessThanOrEqualTo(4));
      expect(byDateAfterConfirm.single['date'], dayEnd - 1);
      expect(landed, [packed(2001)]);
      expect(
        find.text(AppStrings.t(AppStringKeys.chatSearchNoMessagesAtDate)),
        findsNothing,
      );
      expect(
        find.text(AppStrings.t(AppStringKeys.chatSearchDateJumpFailed)),
        findsNothing,
      );
    },
  );

  test(
    'busy 10,000-message day resolves within query budgets well back from the evening anchor',
    () async {
      final controller = ChatMessageSearchController(chatId: chatId);
      addTearDown(controller.dispose);
      controller.open();

      final pickedDay = DateTime(2026, 10, 10);
      final dayStart = pickedDay.millisecondsSinceEpoch ~/ 1000;
      final dayEnd = DateTime(2026, 10, 11).millisecondsSinceEpoch ~/ 1000;
      final eveningAnchorDate = dayStart + 9999 * 6;
      final previous = message(500, date: dayStart - 3600);
      final next = message(20001, date: dayEnd + 60);
      final byDateNewestFirst = <Map<String, dynamic>>[
        next,
        for (var i = 9999; i >= 0; i--)
          message(10000 + i, date: dayStart + i * 6),
        previous,
      ];

      var byDateCalls = 0;
      var historyCalls = 0;
      handler = (request) async {
        switch (request['@type']) {
          case 'getChatMessageByDate':
            byDateCalls++;
            final qDate = request['date'] as int;
            for (final m in byDateNewestFirst) {
              if ((m['date'] as int) <= qDate) return m;
            }
            throw notFound();
          case 'getChatHistory':
            enforceHistoryContract(request);
            historyCalls++;
            return historyPage(
              byDateNewestFirst,
              request['from_message_id'] as int,
              request['limit'] as int,
            );
          default:
            return const {'@type': 'ok'};
        }
      };

      final result = await controller.messageAtDate(pickedDay);
      final historyRequests = requests
          .where((r) => r['@type'] == 'getChatHistory')
          .toList();

      expect(result.current, isTrue);
      expect(result.emptyDay, isFalse);
      expect(result.message, isNotNull);
      expect(result.message!.date, greaterThanOrEqualTo(dayStart));
      expect(result.message!.date, lessThan(dayEnd));
      expect(
        result.message!.date,
        lessThan(eveningAnchorDate - 3000),
        reason: 'walk moves well back from the late-afternoon anchor',
      );
      expect(historyCalls, lessThanOrEqualTo(8));
      expect(historyRequests, hasLength(historyCalls));
      expect(byDateCalls, lessThanOrEqualTo(4));
      expect(historyRequests.every((r) => r['offset'] == 0), isTrue);
      expect(
        historyRequests.every(
          (r) => ((r['from_message_id'] as int) & typeBitsMask) == 0,
        ),
        isTrue,
      );
      for (final r in historyRequests) {
        expect(r['from_message_id'] as int, greaterThan(0));
      }
    },
  );

  test(
    'stuck cursor stops after 2 attempts and lands inside the picked day fast',
    () async {
      final controller = ChatMessageSearchController(chatId: chatId);
      addTearDown(controller.dispose);
      controller.open();

      final pickedDay = DateTime(2026, 10, 10);
      final dayStart = pickedDay.millisecondsSinceEpoch ~/ 1000;
      final dayEnd = DateTime(2026, 10, 11).millisecondsSinceEpoch ~/ 1000;
      final anchorMessage = message(500, date: dayStart + 20 * 3600);

      var historyCalls = 0;
      handler = (request) async {
        switch (request['@type']) {
          case 'getChatMessageByDate':
            return anchorMessage;
          case 'getChatHistory':
            enforceHistoryContract(request);
            historyCalls++;
            return {
              '@type': 'messages',
              'total_count': 1,
              'messages': [anchorMessage],
            };
          default:
            return const {'@type': 'ok'};
        }
      };

      final stopwatch = Stopwatch()..start();
      final result = await controller.messageAtDate(pickedDay);
      stopwatch.stop();

      expect(historyCalls, 2);
      expect(result.current, isTrue);
      expect(result.message, isNotNull);
      expect(result.message!.date, greaterThanOrEqualTo(dayStart));
      expect(result.message!.date, lessThan(dayEnd));
      expect(result.emptyDay, isFalse);
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
    },
  );
}
