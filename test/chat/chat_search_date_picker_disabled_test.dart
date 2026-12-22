// The search date-jump picker disables days proven to hold no messages: the
// selectable-day predicate greys and inert-ifies a day once it answers false,
// while days with messages (and callers that pass no predicate) stay live.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chat/links_search/chat_message_search_controller.dart';
import 'package:mithka/components/app_date_picker.dart';
import 'package:mithka/l10n/app_localizations.dart';
import 'package:mithka/tdlib/td_client.dart';
import 'package:mithka/theme/app_theme.dart';

const _chatId = 700;

Map<String, dynamic> _message({required int date}) => {
  '@type': 'message',
  'id': 900 << 20,
  'chat_id': _chatId,
  'date': date,
  'is_outgoing': false,
  'sender_id': {'@type': 'messageSenderUser', 'user_id': 55},
  'content': {
    '@type': 'messageText',
    'text': {'@type': 'formattedText', 'text': 'hello'},
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<Map<String, dynamic>> updates;

  setUpAll(() {
    updates = StreamController<Map<String, dynamic>>.broadcast();
    TdClient.shared.configureProxy(
      TdClientProxyTransport(
        accountSlot: 0,
        query: (request) async {
          if (request['@type'] == 'getChatMessageByDate') {
            final date = request['date'] as int;
            final dt = DateTime.fromMillisecondsSinceEpoch(date * 1000);
            // The 15th's anchor falls on the 14th: the 15th provably has no
            // messages. Every other day's anchor lands inside the day.
            if (dt.day == 15) {
              return _message(
                date:
                    DateTime(
                      dt.year,
                      dt.month,
                      14,
                      12,
                    ).millisecondsSinceEpoch ~/
                    1000,
              );
            }
            return _message(date: date);
          }
          return {'@type': 'ok'};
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

  Future<void> pumpOpener(
    WidgetTester tester,
    Future<DateTime?> Function(BuildContext context) open,
  ) async {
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
          body: Builder(
            builder: (context) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => open(context),
              child: const SizedBox(
                width: 200,
                height: 40,
                child: Center(child: Text('open picker')),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<DateTime?> openPicker(
    BuildContext context, {
    Future<bool> Function(DateTime)? predicate,
    DateTime? initialDate,
    DateTime? lastDate,
  }) => showAppDatePicker(
    context,
    title: 'Jump to date',
    initialDate: initialDate ?? DateTime(2024, 6, 16),
    firstDate: DateTime(2024, 6),
    lastDate: lastDate ?? DateTime(2024, 6, 30),
    selectableDatePredicate: predicate,
  );

  /// The day cell's tap handler: null exactly when the day renders inert.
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

  testWidgets('a proven-empty day cannot be picked', (tester) async {
    DateTime? picked;
    await pumpOpener(
      tester,
      (context) async => picked = await openPicker(
        context,
        initialDate: DateTime(2024, 6, 15),
        predicate: (date) async => date.day != 15,
      ),
    );
    await tester.tap(find.text('open picker'));
    await tester.pumpAndSettle();

    // The 15th is the seeded selection but the predicate proves it empty, so
    // confirm is inert and the sheet stays open.
    await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
    await tester.pumpAndSettle();
    expect(picked, isNull);
    expect(find.byKey(const ValueKey('appDatePickerConfirm')), findsOneWidget);

    // A day with messages is still pickable.
    await tester.tap(find.text('20'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
    await tester.pumpAndSettle();
    expect(picked, DateTime(2024, 6, 20));
  });

  testWidgets('a disabled day does not steal the selection on tap', (
    tester,
  ) async {
    DateTime? picked;
    await pumpOpener(
      tester,
      (context) async => picked = await openPicker(
        context,
        predicate: (date) async => date.day != 15,
      ),
    );
    await tester.tap(find.text('open picker'));
    await tester.pumpAndSettle();

    // Tapping the disabled 15th leaves the seeded 16th selected.
    await tester.tap(find.text('15'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
    await tester.pumpAndSettle();
    expect(picked, DateTime(2024, 6, 16));
  });

  testWidgets('without a predicate every in-range day stays selectable', (
    tester,
  ) async {
    DateTime? picked;
    await pumpOpener(
      tester,
      (context) async => picked = await openPicker(context),
    );
    await tester.tap(find.text('open picker'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('15'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
    await tester.pumpAndSettle();
    expect(picked, DateTime(2024, 6, 15));
  });

  testWidgets('a proven-empty day is inert and dimmed like a future day', (
    tester,
  ) async {
    await pumpOpener(
      tester,
      (context) => openPicker(
        context,
        // The 20th is the last selectable day: the 25th is out of range
        // ("future") and the 15th is proven empty.
        lastDate: DateTime(2024, 6, 20),
        predicate: (date) async => date.day != 15,
      ),
    );
    await tester.tap(find.text('open picker'));
    await tester.pumpAndSettle();

    expect(dayTap(tester, '15'), isNull);
    expect(dayTap(tester, '25'), isNull);
    Color dayColor(String day) =>
        tester.widget<Text>(find.text(day)).style!.color!;
    expect(dayColor('15'), dayColor('25'));
    expect(dayTap(tester, '16'), isNotNull);
  });

  testWidgets('confirming an unprobed day awaits the probe and cannot '
      'confirm an empty day', (tester) async {
    DateTime? picked;
    final emptyDayGate = Completer<bool>();
    var probesFor15 = 0;
    await pumpOpener(
      tester,
      (context) async => picked = await openPicker(
        context,
        predicate: (date) {
          if (date.day != 15) return Future.value(true);
          probesFor15++;
          return emptyDayGate.future;
        },
      ),
    );
    await tester.tap(find.text('open picker'));
    await tester.pumpAndSettle();

    // Fast tap on the not-yet-probed 15th: it is still optimistically
    // tappable, but confirming must wait for the probe, not pop the day.
    await tester.tap(find.text('15'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
    await tester.pump();
    expect(picked, isNull);
    expect(find.byKey(const ValueKey('appDatePickerConfirm')), findsOneWidget);

    // The probe proves the day empty: it disables like a future day and
    // confirm stays inert. The confirm reused the in-flight probe — one
    // anchor query for the day, not two.
    emptyDayGate.complete(false);
    await tester.pumpAndSettle();
    expect(probesFor15, 1);
    expect(dayTap(tester, '15'), isNull);
    await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
    await tester.pumpAndSettle();
    expect(picked, isNull);
    expect(find.byKey(const ValueKey('appDatePickerConfirm')), findsOneWidget);

    // A day with messages is still pickable and confirmable.
    await tester.tap(find.text('20'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
    await tester.pumpAndSettle();
    expect(picked, DateTime(2024, 6, 20));
  });

  testWidgets('confirming an unprobed day pops once the probe proves it live', (
    tester,
  ) async {
    DateTime? picked;
    final gate = Completer<bool>();
    await pumpOpener(
      tester,
      (context) async => picked = await openPicker(
        context,
        predicate: (date) => date.day == 15 ? gate.future : Future.value(true),
      ),
    );
    await tester.tap(find.text('open picker'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('15'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('appDatePickerConfirm')));
    await tester.pump();
    expect(picked, isNull);

    gate.complete(true);
    await tester.pumpAndSettle();
    expect(picked, DateTime(2024, 6, 15));
  });

  testWidgets(
    'hasMessagesOnDate proves an empty day false, a message day true',
    (tester) async {
      final controller = ChatMessageSearchController(chatId: _chatId);
      addTearDown(controller.dispose);
      controller.open();
      expect(
        await controller.hasMessagesOnDate(DateTime(2024, 6, 15)),
        isFalse,
      );
      expect(await controller.hasMessagesOnDate(DateTime(2024, 6, 16)), isTrue);
      // The answer is cached for the session: a second probe does not re-query.
      expect(
        await controller.hasMessagesOnDate(DateTime(2024, 6, 15)),
        isFalse,
      );
    },
  );
}
