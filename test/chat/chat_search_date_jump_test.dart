import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chat/links_search/chat_message_search_bar.dart';
import 'package:mithka/chat/links_search/chat_message_search_controller.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';

/// The date jump now resolves every day from a single `getChatMessageCalendar`
/// query instead of a per-day `getChatMessageByDate` probe. The calendar is
/// authoritative: days it lists hold messages and are tappable; days it
/// omits provably have none. Tapping jumps to the calendar's representative
/// (first) message of the day, which TDLib loads history around — reliable
/// even for very old dates whose history `getChatMessageByDate` could never
/// anchor without first loading it.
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
    handler = (request) async => const <String, dynamic>{'@type': 'ok'};
  });

  tearDownAll(() async {
    await TdClient.shared.closeProxy();
    await updates.close();
  });

  /// A `messageCalendarDay` for one representative (first) message of a day.
  Map<String, dynamic> _calendarDay({
    required int serverId,
    required int date,
  }) {
    return <String, dynamic>{
      '@type': 'messageCalendarDay',
      'total_count': 1,
      'message': _message(serverId, date: date),
    };
  }

  /// A `messageCalendar` listing the given days.
  Map<String, dynamic> _calendar(List<Map<String, dynamic>> days) {
    return <String, dynamic>{
      '@type': 'messageCalendar',
      'total_count': days.length,
      'days': days,
    };
  }

  /// A `getChatMessageCalendar` answer listing [days].
  Future<Map<String, dynamic>> _calendarHandler(
    List<Map<String, dynamic>> days,
  ) async {
    return _calendar(days);
  }

  /// The calendar's day cell tap handler: null exactly when the day renders
  /// inert (out of range, or not yet proven selectable by the predicate).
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
    'a very old date that has messages becomes tappable and jumps to it',
    (tester) async {
      final controller = ChatMessageSearchController(chatId: _chatId);
      addTearDown(controller.dispose);
      final landed = <int>[];
      await tester.pumpWidget(
        _harness(controller, onJump: (m) => landed.add(m.id)),
      );

      // A far-back day whose history TDLib has not loaded. The calendar
      // answers authoritatively in one query: this day holds a message, so it
      // becomes tappable and jumping lands on its representative message.
      // With the old per-day `getChatMessageByDate` probe this date would
      // 404 (history not loaded), stay grey, and tapping would do nothing.
      final now = DateTime.now();
      final targetDay = now.day > 1
          ? DateTime(now.year, now.month)
          : DateTime(now.year, now.month - 1);
      final dayStart = targetDay.millisecondsSinceEpoch ~/ 1000;
      final morning = dayStart + 8 * 3600;
      final representative = _message(1001, date: morning);
      final calendarDays = [_calendarDay(serverId: 1001, date: morning)];
      var calendarCalls = 0;
      var byDateCalls = 0;
      handler = (request) async {
        switch (request['@type']) {
          case 'getChatMessageCalendar':
            calendarCalls++;
            return _calendar(calendarDays);
          case 'getChatMessageByDate':
            // The date jump must not probe per day anymore.
            byDateCalls++;
            throw StateError(
              'date jump must not probe per day with '
              'getChatMessageByDate',
            );
          default:
            return const <String, dynamic>{'@type': 'ok'};
        }
      };

      await tester.tap(find.byKey(const ValueKey('chatSearchDateJump')));
      await tester.pumpAndSettle();
      // The sheet seeds the current month; when today is the 1st the target
      // day lives one month back.
      if (now.day == 1) {
        await tester.tap(find.byKey(const ValueKey('appDatePickerPrevMonth')));
        await tester.pumpAndSettle();
      }

      // The single calendar query settles the whole month at once: no
      // per-day probe storm, and the far-back day is not grey forever.
      expect(calendarCalls, 1);
      expect(byDateCalls, 0);
      expect(dayTap(tester, '1'), isNotNull);
      await tester.tap(find.text('1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
      await tester.pumpAndSettle();

      // Confirm popped (the day was proven) and the jump landed on the
      // calendar's representative message, not an anchor re-derived from
      // getChatMessageByDate.
      expect(find.byKey(const ValueKey('appDatePickerConfirm')), findsNothing);
      expect(landed, [_packed(1001)]);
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

  testWidgets('a very old date with no messages stays grey', (tester) async {
    final controller = ChatMessageSearchController(chatId: _chatId);
    addTearDown(controller.dispose);
    final landed = <int>[];
    await tester.pumpWidget(
      _harness(controller, onJump: (m) => landed.add(m.id)),
    );

    // The calendar lists the first of the month but omits another far-back
    // day: that day provably has no messages and stays grey.
    final now = DateTime.now();
    final targetDay = now.day > 1
        ? DateTime(now.year, now.month)
        : DateTime(now.year, now.month - 1);
    final dayStart = targetDay.millisecondsSinceEpoch ~/ 1000;
    final morning = dayStart + 8 * 3600;
    final calendarDays = [_calendarDay(serverId: 1001, date: morning)];
    handler = (request) async {
      if (request['@type'] == 'getChatMessageCalendar') {
        return _calendar(calendarDays);
      }
      if (request['@type'] == 'getChatMessageByDate') {
        throw StateError(
          'date jump must not probe per day with '
          'getChatMessageByDate',
        );
      }
      return const <String, dynamic>{'@type': 'ok'};
    };

    await tester.tap(find.byKey(const ValueKey('chatSearchDateJump')));
    await tester.pumpAndSettle();
    if (now.day == 1) {
      await tester.tap(find.byKey(const ValueKey('appDatePickerPrevMonth')));
      await tester.pumpAndSettle();
    }

    // The listed day (1) is tappable; the unlisted far-back day (2) stays
    // grey and inert even after the calendar has answered.
    expect(dayTap(tester, '1'), isNotNull);
    expect(dayTap(tester, '2'), isNull);
    await tester.tap(find.text('2'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('appDatePickerConfirm')), findsOneWidget);
    expect(landed, isEmpty);
  });

  testWidgets(
    'a day whose calendar query fails stays grey: no optimistic tap',
    (tester) async {
      final controller = ChatMessageSearchController(chatId: _chatId);
      addTearDown(controller.dispose);
      final landed = <int>[];
      await tester.pumpWidget(
        _harness(controller, onJump: (m) => landed.add(m.id)),
      );
      final now = DateTime.now();

      // The calendar query fails (e.g. TDLib rejects the filter/topic): every
      // probe stays unresolved, so no day — today included — becomes tappable
      // or confirmable. The failure is not mistaken for an empty day.
      handler = (request) async {
        if (request['@type'] == 'getChatMessageCalendar') {
          throw _notFound();
        }
        if (request['@type'] == 'getChatMessageByDate') {
          throw StateError(
            'date jump must not probe per day with '
            'getChatMessageByDate',
          );
        }
        return const <String, dynamic>{'@type': 'ok'};
      };

      await tester.tap(find.byKey(const ValueKey('chatSearchDateJump')));
      await tester.pumpAndSettle();
      if (now.day == 1) {
        await tester.tap(find.byKey(const ValueKey('appDatePickerPrevMonth')));
        await tester.pumpAndSettle();
      }

      await tester.pump(_probeRetryDelay * 6);
      await tester.pumpAndSettle();
      expect(dayTap(tester, '1'), isNull);
      await tester.tap(find.text('1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('appDatePickerConfirm')),
        findsOneWidget,
      );
      expect(landed, isEmpty);
    },
  );

  test(
    'a calendar lookup started in an old session never lands after close/reopen',
    () async {
      final controller = ChatMessageSearchController(chatId: _chatId);
      addTearDown(controller.dispose);
      controller.open();

      final pickedDay = DateTime(2026, 10, 10);
      final dayStart = DateTime(2026, 10, 10).millisecondsSinceEpoch ~/ 1000;
      final morning = dayStart + 8 * 3600;
      final held = Completer<Map<String, dynamic>>();
      handler = (request) async {
        if (request['@type'] == 'getChatMessageCalendar') {
          return held.future;
        }
        if (request['@type'] == 'getChatMessageByDate') {
          throw StateError(
            'date jump must not probe per day with '
            'getChatMessageByDate',
          );
        }
        return const <String, dynamic>{'@type': 'ok'};
      };

      // Start the lookup; it blocks on the held calendar query.
      final lookup = controller.messageAtDate(pickedDay);

      // Close and reopen the search: a new session begins, so the lookup that
      // started in the old session must be abandoned.
      controller.close();
      controller.open();

      // Release the held calendar query: it belonged to the old session, so
      // the lookup is superseded and never lands.
      held.complete(_calendar([_calendarDay(serverId: 1001, date: morning)]));
      final result = await lookup;
      expect(result.current, isFalse);
      expect(result.emptyDay, isFalse);
      expect(result.message, isNull);
    },
  );

  test('a newer date-jump lookup supersedes an older held one', () async {
    final controller = ChatMessageSearchController(chatId: _chatId);
    addTearDown(controller.dispose);
    controller.open();

    final pickedDay = DateTime(2026, 10, 10);
    final dayStart = DateTime(2026, 10, 10).millisecondsSinceEpoch ~/ 1000;
    final morning = dayStart + 8 * 3600;
    final held = Completer<Map<String, dynamic>>();
    handler = (request) async {
      if (request['@type'] == 'getChatMessageCalendar') {
        return held.future;
      }
      if (request['@type'] == 'getChatMessageByDate') {
        throw StateError(
          'date jump must not probe per day with '
          'getChatMessageByDate',
        );
      }
      return const <String, dynamic>{'@type': 'ok'};
    };

    // The first lookup (pick 1) blocks on the held calendar query; a newer
    // pick (pick 2) supersedes it.
    final first = controller.messageAtDate(pickedDay);
    final second = controller.messageAtDate(pickedDay);

    // Release the calendar query: only the newer pick lands.
    held.complete(_calendar([_calendarDay(serverId: 1001, date: morning)]));
    final firstResult = await first;
    expect(firstResult.current, isFalse);
    expect(firstResult.message, isNull);
    final secondResult = await second;
    expect(secondResult.current, isTrue);
    expect(secondResult.emptyDay, isFalse);
    expect(secondResult.message?.id, _packed(1001));
    expect(secondResult.message?.date, morning);
  });

  test(
    'messageAtDate returns the calendar representative message for the day',
    () async {
      final controller = ChatMessageSearchController(chatId: _chatId);
      addTearDown(controller.dispose);
      controller.open();

      final pickedDay = DateTime(2026, 10, 10);
      final dayStart = DateTime(2026, 10, 10).millisecondsSinceEpoch ~/ 1000;
      final morning = dayStart + 8 * 3600;
      handler = (request) async {
        if (request['@type'] == 'getChatMessageCalendar') {
          return _calendar([_calendarDay(serverId: 1001, date: morning)]);
        }
        if (request['@type'] == 'getChatMessageByDate') {
          throw StateError(
            'date jump must not probe per day with '
            'getChatMessageByDate',
          );
        }
        return const {'@type': 'ok'};
      };

      // The representative message of the picked day is its first message,
      // not its latest.
      final result = await controller.messageAtDate(pickedDay);
      expect(result.current, isTrue);
      expect(result.emptyDay, isFalse);
      expect(result.message?.id, _packed(1001));
      expect(result.message?.date, morning);
      expect(result.anchorFallback, isFalse);

      // The probe predicate agrees: the day is proven selectable.
      expect(
        await controller.probeDayMessages(pickedDay),
        DateDayProbe.hasMessages,
      );

      // A day the calendar omits (within its range) is an empty day.
      final empty = DateTime(2026, 10, 11);
      final emptyResult = await controller.messageAtDate(empty);
      expect(emptyResult.current, isTrue);
      expect(emptyResult.emptyDay, isTrue);
      expect(emptyResult.message, isNull);
    },
  );

  test(
    'messageAtDate is unresolved for a day older than the calendar range',
    () async {
      final controller = ChatMessageSearchController(chatId: _chatId);
      addTearDown(controller.dispose);
      controller.open();

      final pickedDay = DateTime(2026, 10, 10);
      final dayStart = DateTime(2026, 10, 10).millisecondsSinceEpoch ~/ 1000;
      final morning = dayStart + 8 * 3600;
      // The calendar covers only 2026-10-10; 2026-10-09 is older than minDate
      // and unresolved, not empty.
      handler = (request) async {
        if (request['@type'] == 'getChatMessageCalendar') {
          return _calendar([_calendarDay(serverId: 1001, date: morning)]);
        }
        if (request['@type'] == 'getChatMessageByDate') {
          throw StateError(
            'date jump must not probe per day with '
            'getChatMessageByDate',
          );
        }
        return const {'@type': 'ok'};
      };

      final covered = await controller.messageAtDate(pickedDay);
      expect(covered.current, isTrue);
      expect(covered.emptyDay, isFalse);
      expect(covered.message?.id, _packed(1001));

      final older = DateTime(2026, 10, 9);
      final unresolved = await controller.messageAtDate(older);
      expect(unresolved.current, isTrue);
      expect(unresolved.emptyDay, isFalse);
      expect(unresolved.message, isNull);
      expect(unresolved.anchorFallback, isFalse);
    },
  );

  test(
    'messageAtDate is unresolved and retried when the calendar query fails',
    () async {
      final controller = ChatMessageSearchController(chatId: _chatId);
      addTearDown(controller.dispose);
      controller.open();

      final pickedDay = DateTime(2026, 10, 10);
      handler = (request) async {
        if (request['@type'] == 'getChatMessageCalendar') {
          throw _notFound();
        }
        if (request['@type'] == 'getChatMessageByDate') {
          throw StateError(
            'date jump must not probe per day with '
            'getChatMessageByDate',
          );
        }
        return const {'@type': 'ok'};
      };

      final failed = await controller.messageAtDate(pickedDay);
      expect(failed.current, isTrue);
      expect(failed.emptyDay, isFalse);
      expect(failed.message, isNull);
      expect(
        requests.where((r) => r['@type'] == 'getChatMessageCalendar').length,
        1,
      );

      // The failed load is cached for the session: a re-probe returns
      // unresolved without re-issuing the single calendar query (it is never
      // mistaken for an empty day).
      requests.clear();
      final retried = await controller.messageAtDate(pickedDay);
      expect(retried.current, isTrue);
      expect(retried.emptyDay, isFalse);
      expect(retried.message, isNull);
      expect(
        requests.where((r) => r['@type'] == 'getChatMessageCalendar').length,
        0,
        reason: 'one calendar query per session; a failed load is cached',
      );
    },
  );

  test(
    'probeDayMessages caches settled hasMessages and empty answers',
    () async {
      final controller = ChatMessageSearchController(chatId: _chatId);
      addTearDown(controller.dispose);
      controller.open();
      requests = [];

      final day16 = DateTime(2024, 6, 16);
      final day17 = DateTime(2024, 6, 17);
      final day16MsgDate =
          DateTime(2024, 6, 16, 12).millisecondsSinceEpoch ~/ 1000;

      // Settled hasMessages: cached, no re-query.
      handler = (request) async =>
          _calendarHandler([_calendarDay(serverId: 1001, date: day16MsgDate)]);
      expect(
        await controller.probeDayMessages(day16),
        DateDayProbe.hasMessages,
      );
      expect(
        await controller.probeDayMessages(day16),
        DateDayProbe.hasMessages,
      );
      expect(
        requests.where((r) => r['@type'] == 'getChatMessageCalendar').length,
        1,
      );

      // Settled empty: day17 is within the calendar's range (minDate = day16)
      // but omitted, so it provably has no messages. Served from the cache.
      requests.clear();
      expect(await controller.probeDayMessages(day17), DateDayProbe.empty);
      expect(
        requests.where((r) => r['@type'] == 'getChatMessageCalendar').length,
        0,
        reason: 'served from the cached calendar, no new query',
      );

      // The settled answers are reused without re-querying.
      requests.clear();
      expect(
        await controller.probeDayMessages(day16),
        DateDayProbe.hasMessages,
      );
      expect(await controller.probeDayMessages(day17), DateDayProbe.empty);
      expect(
        requests.where((r) => r['@type'] == 'getChatMessageCalendar'),
        isEmpty,
      );
    },
  );

  test(
    'probeDayMessages treats a failed calendar load as unresolved and caches it',
    () async {
      final controller = ChatMessageSearchController(chatId: _chatId);
      addTearDown(controller.dispose);
      controller.open();
      requests = [];

      final day16 = DateTime(2024, 6, 16);
      handler = (request) async {
        if (request['@type'] == 'getChatMessageCalendar') {
          throw _notFound();
        }
        if (request['@type'] == 'getChatMessageByDate') {
          throw StateError(
            'date jump must not probe per day with '
            'getChatMessageByDate',
          );
        }
        return const {'@type': 'ok'};
      };
      expect(await controller.probeDayMessages(day16), DateDayProbe.unresolved);
      expect(
        requests.where((r) => r['@type'] == 'getChatMessageCalendar').length,
        1,
      );
      // A re-probe returns unresolved without re-issuing the single query;
      // the failure is cached for the session, not mistaken for an empty day.
      requests.clear();
      expect(await controller.probeDayMessages(day16), DateDayProbe.unresolved);
      expect(
        requests.where((r) => r['@type'] == 'getChatMessageCalendar').length,
        0,
        reason: 'one calendar query per session; a failed load is cached',
      );
    },
  );

  test(
    'probeDayMessages answers unresolved on a closed session without querying',
    () async {
      final controller = ChatMessageSearchController(chatId: _chatId);
      addTearDown(controller.dispose);
      controller.open();
      controller.close();
      requests = [];

      handler = (request) async {
        if (request['@type'] == 'getChatMessageCalendar') {
          throw StateError('a closed session must not query the calendar');
        }
        if (request['@type'] == 'getChatMessageByDate') {
          throw StateError(
            'date jump must not probe per day with '
            'getChatMessageByDate',
          );
        }
        return const {'@type': 'ok'};
      };

      expect(
        await controller.probeDayMessages(DateTime(2024, 6, 16)),
        DateDayProbe.unresolved,
      );
      expect(requests, isEmpty);
    },
  );

  test('no per-day getChatMessageByDate storm drives the picker', () async {
    final controller = ChatMessageSearchController(chatId: _chatId);
    addTearDown(controller.dispose);
    controller.open();

    final pickedDay = DateTime(2026, 10, 10);
    final dayStart = DateTime(2026, 10, 10).millisecondsSinceEpoch ~/ 1000;
    handler = (request) async {
      if (request['@type'] == 'getChatMessageCalendar') {
        return _calendar([_calendarDay(serverId: 1001, date: dayStart + 3600)]);
      }
      if (request['@type'] == 'getChatMessageByDate') {
        throw StateError(
          'date jump must not probe per day with '
          'getChatMessageByDate',
        );
      }
      return const {'@type': 'ok'};
    };

    // Probing many days issues exactly one calendar query, not one per day.
    for (var day = 1; day <= 5; day++) {
      await controller.probeDayMessages(DateTime(2026, 10, day));
    }
    expect(
      requests.where((r) => r['@type'] == 'getChatMessageCalendar').length,
      1,
      reason: 'one calendar query for the whole month',
    );
    expect(
      requests.where((r) => r['@type'] == 'getChatMessageByDate'),
      isEmpty,
      reason: 'no per-day getChatMessageByDate storm',
    );
  });
}

/// TDLib packs a server message id as `server_id << 20`: the low 20 bits are
/// the message type, so a plain server id has them all zero. `MessageId`'s
/// validity check accepts exactly three shapes there — server (0), yet-unsent
/// (1) and local (2) — and `getChatHistory` answers everything else with
/// `400 Invalid value of parameter from_message_id specified`.
const int _serverIdShift = 20;
const int _typeBitsMask = (1 << _serverIdShift) - 1;

/// The wire id TDLib uses for server message [serverId].
int _packed(int serverId) => serverId << _serverIdShift;

/// The error TDLib hands the client when `getChatMessageCalendar` rejects a
/// request (e.g. an unsupported filter or topic) with 404.
TdError _notFound() => TdError(<String, dynamic>{
  '@type': 'error',
  'code': 404,
  'message': 'Not Found',
});

/// A `message` object carrying a real packed id: [serverId] is the server-side
/// message id, packed the way TDLib packs it (`serverId << 20`).
Map<String, dynamic> _message(int serverId, {required int date}) => {
  '@type': 'message',
  'id': _packed(serverId),
  'chat_id': _chatId,
  'date': date,
  'is_outgoing': false,
  'sender_id': {'@type': 'messageSenderUser', 'user_id': 55},
  'content': {
    '@type': 'messageText',
    'text': {
      '@type': 'formattedText',
      'text': 'a needle in message $serverId',
      'entities': <Map<String, dynamic>>[],
    },
  },
};

const _chatId = -100200;

/// The picker's re-probe cadence: a test pumping this much sees a retry round
/// land. Mirrors `_AppDatePickerDialogState._reprobeInterval`.
const _probeRetryDelay = Duration(milliseconds: 350);

Widget _harness(
  ChatMessageSearchController controller, {
  required ValueChanged<dynamic> onJump,
}) {
  // A search session in progress: the date lookup only resolves while the
  // session is open, as it does in production.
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
      body: ChatSearchHeaderBar(
        controller: controller,
        height: 48,
        onClose: () {},
        onJumpToMessage: onJump,
      ),
    ),
  );
}
