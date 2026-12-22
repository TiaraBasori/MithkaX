//
//  chat_list_startup_prewarm_test.dart
//
//  Startup jank: the home chat-list first paint must not pay a synchronous
//  full-matcher pass. The bulk preview matching runs off the UI isolate and
//  seeds the memo, so the ingest+refresh burst keeps its synchronous matcher
//  evaluations bounded; the resolver's TDLib windows resolve behind a
//  concurrency cap instead of a startup flood; the pack-rule union waits for
//  the first frame before notifying.
//

import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chats/chat_list_view_model.dart';
import 'package:mithka/chats/filter_preview_resolver.dart';
import 'package:mithka/settings/privacy_security/hidden_sender_store.dart';
import 'package:mithka/settings/privacy_security/keyword_blocker.dart';
import 'package:mithka/settings/privacy_security/message_filter_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _chatCount = 200;

Map<String, dynamic> _textMessage(
  int id,
  int chatId,
  String text, {
  int senderId = 55,
}) => {
  '@type': 'message',
  'id': id,
  'chat_id': chatId,
  'date': 1700000000 + id,
  'is_outgoing': false,
  'sender_id': {'@type': 'messageSenderUser', 'user_id': senderId},
  'content': {
    '@type': 'messageText',
    'text': {'@type': 'formattedText', 'text': text, 'entities': []},
  },
};

Map<String, dynamic> _rawChat(int id, int lastMessageId, String lastText) => {
  '@type': 'chat',
  'id': id,
  'title': 'Chat $id',
  'type': {'@type': 'chatTypePrivate', 'user_id': 55},
  'last_message': _textMessage(lastMessageId, id, lastText),
  'positions': [
    {
      '@type': 'chatPosition',
      'list': {'@type': 'chatListMain'},
      'order': 9000000000000000000 - id,
      'is_pinned': false,
    },
  ],
};

/// Every third preview carries a pack trigger, the rest stay clean.
String _previewFor(int i) => i % 3 == 0
    ? 'chat $i packtoken7offer and more text'
    : 'chat $i an ordinary preview with nothing relevant';

/// The pack union the startup sync would push.
const _packUnion = [
  're:packtoken7(?:offer|deal)',
  're:packtoken12(?:offer|deal)',
  're:packtoken29(?:offer|deal)',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late Map<int, List<Map<String, dynamic>>> history;
  late List<Map<String, dynamic>> historyRequests;
  int historyConcurrenctPeak = 0;
  int historyInFlight = 0;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    KeywordBlocker.shared.initialize(prefs);
    KeywordBlocker.shared.setPackRules(const []);
    MessageFilterSettings.shared.initialize(prefs);
    HiddenSenderStore.shared.initialize(prefs);
    FilterPreviewResolver.shared.resetForTesting();
    history = {};
    historyRequests = [];
    historyConcurrenctPeak = 0;
    historyInFlight = 0;
    for (var i = 0; i < _chatCount; i++) {
      history[i] = [_textMessage(280 + i, i, 'older unfiltered hello $i')];
    }
    for (var i = 0; i < 10; i++) {
      history[500 + i] = [
        _textMessage(280, 500 + i, 'older unfiltered hello $i'),
      ];
    }
  });

  ChatListViewModel newModel() {
    final model = ChatListViewModel(
      queryForTesting: (request) async {
        if (request['@type'] == 'getChatHistory') {
          historyRequests.add(Map<String, dynamic>.from(request));
          historyInFlight++;
          historyConcurrenctPeak = historyConcurrenctPeak > historyInFlight
              ? historyConcurrenctPeak
              : historyInFlight;
          try {
            await Future<void>.delayed(const Duration(milliseconds: 2));
            final chatId = (request['chat_id'] as num).toInt();
            return {
              '@type': 'messages',
              'messages': history[chatId] ?? const <Map<String, dynamic>>[],
            };
          } finally {
            historyInFlight--;
          }
        }
        return {'@type': 'ok'};
      },
    );
    model.onAppear();
    return model;
  }

  Future<void> settle() async {
    for (var i = 0; i < 200; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await pumpEventQueue();
    }
  }

  test(
    'the startup ingest+refresh burst keeps the matcher off the UI isolate',
    () async {
      MessageFilterSettings.shared.setExemptPrivateChats(false);
      KeywordBlocker.shared.setPackRules(_packUnion);
      final blocker = KeywordBlocker.shared;

      final model = newModel();
      // Ingest the startup page: 200 chats, mixed filtered/unfiltered
      // previews — the initial burst.
      for (var i = 0; i < _chatCount; i++) {
        await model.ingestRawChatForTesting(_rawChat(i, 300, _previewFor(i)));
      }
      await settle();

      // A policy change fires the full all-chat refresh pass — the pass the
      // pack union's notify triggers after the first frame.
      final evaluationsBefore = blocker.debugMatchEvaluations;
      KeywordBlocker.shared.setPackRules([..._packUnion, 're:newrule']);
      await settle();

      // Correctness: every preview matches the unoptimized reference.
      expect(model.chats, hasLength(_chatCount));
      for (final chat in model.chats) {
        final i = chat.id;
        expect(
          chat.lastMessage,
          i % 3 == 0 ? 'older unfiltered hello $i' : _previewFor(i),
          reason: 'chat $i preview must match the unfiltered reference',
        );
      }

      // The refresh burst ran at most a bounded number of full matcher
      // evaluations on the UI isolate: the prewarm covered the rest.
      final syncEvaluations = blocker.debugMatchEvaluations - evaluationsBefore;
      expect(
        syncEvaluations,
        lessThanOrEqualTo(12),
        reason:
            'the ingest+refresh burst ran $syncEvaluations synchronous '
            'matcher evaluations on the UI isolate; the off-isolate prewarm '
            'should have covered the bulk',
      );
      model.dispose();
    },
  );

  test(
    'the resolver keeps at most 4 concurrent history loads in flight',
    () async {
      MessageFilterSettings.shared.setExemptPrivateChats(false);
      KeywordBlocker.shared.setPackRules(_packUnion);

      final model = newModel();
      for (var i = 0; i < 40; i++) {
        await model.ingestRawChatForTesting(
          _rawChat(i, 300, 'chat $i packtoken7offer'),
        );
      }
      await settle();

      expect(historyRequests, hasLength(40));
      expect(
        historyConcurrenctPeak,
        lessThanOrEqualTo(4),
        reason:
            'the resolver fired $historyConcurrenctPeak concurrent '
            'getChatHistory requests; the cap is 4',
      );
      model.dispose();
    },
  );

  test('a small ingest burst below the threshold stays synchronous', () async {
    MessageFilterSettings.shared.setExemptPrivateChats(false);
    KeywordBlocker.shared.setPackRules(_packUnion);
    final blocker = KeywordBlocker.shared;

    final model = newModel();
    final evaluationsBefore = blocker.debugMatchEvaluations;
    for (var i = 0; i < 10; i++) {
      await model.ingestRawChatForTesting(
        _rawChat(500 + i, 300, _previewFor(i)),
      );
    }
    await settle();

    // Small passes never pay the isolate round trip: the synchronous
    // matcher runs, exactly as before, and the result is still correct.
    expect(
      blocker.debugMatchEvaluations - evaluationsBefore,
      greaterThanOrEqualTo(10),
    );
    for (var i = 0; i < 10; i++) {
      final chat = model.chats.firstWhere((c) => c.id == 500 + i);
      expect(
        chat.lastMessage,
        i % 3 == 0 ? 'older unfiltered hello $i' : _previewFor(i),
      );
    }
    model.dispose();
  });
}
