//
//  chat_list_filter_coalesce_test.dart
//
//  Chat-list preview re-filter coalescing: a resolver notification refreshes
//  ONLY the chat whose fallback actually landed (not every chat), and a
//  policy change burst (KeywordBlocker + resolver cache clear) coalesces into
//  ONE debounced refresh pass instead of a synchronous O(chats) matcher walk
//  per notification.
//

import 'package:flutter_test/flutter_test.dart';
import 'package:mithka/chats/chat_list_view_model.dart';
import 'package:mithka/chats/filter_preview_resolver.dart';
import 'package:mithka/settings/privacy_security/hidden_sender_store.dart';
import 'package:mithka/settings/privacy_security/keyword_blocker.dart';
import 'package:mithka/settings/privacy_security/message_filter_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      'order': 100,
      'is_pinned': false,
    },
  ],
};

Map<String, dynamic> _lastMessageUpdate(
  int chatId,
  int messageId,
  String text,
) => {
  '@type': 'updateChatLastMessage',
  'chat_id': chatId,
  'last_message': _textMessage(messageId, chatId, text),
  'positions': [
    {
      '@type': 'chatPosition',
      'list': {'@type': 'chatListMain'},
      'order': 100,
      'is_pinned': false,
    },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late Map<int, List<Map<String, dynamic>>> history;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    KeywordBlocker.shared.initialize(prefs);
    KeywordBlocker.shared.setPackRules(const []);
    MessageFilterSettings.shared.initialize(prefs);
    HiddenSenderStore.shared.initialize(prefs);
    FilterPreviewResolver.shared.resetForTesting();
    history = {};
  });

  ChatListViewModel newModel() {
    final model = ChatListViewModel(
      queryForTesting: (request) async {
        if (request['@type'] == 'getChatHistory') {
          final chatId = (request['chat_id'] as num).toInt();
          return {
            '@type': 'messages',
            'messages': history[chatId] ?? const <Map<String, dynamic>>[],
          };
        }
        return {'@type': 'ok'};
      },
    );
    model.onAppear();
    return model;
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 120));

  test('a resolver notification refreshes only the affected chat', () async {
    MessageFilterSettings.shared.setExemptPrivateChats(false);
    KeywordBlocker.shared.add('spam');
    for (final id in [910, 911, 912]) {
      history[id] = [_textMessage(280, id, 'hello there')];
    }
    final model = newModel();
    for (final id in [910, 911, 912]) {
      await model.ingestRawChatForTesting(_rawChat(id, 300, 'buy spam now'));
    }
    await settle();
    expect(model.chats, hasLength(3));
    expect(
      model.chats.every((c) => c.lastMessage == 'hello there'),
      isTrue,
      reason: 'every filtered preview fell back to its unfiltered window',
    );

    final passesBefore = model.debugPreviewRefreshPasses;
    final visitsBefore = model.debugPreviewRefreshChatVisits;

    // A new filtered last message on ONE chat re-resolves only its window;
    // the resolver notification must refresh that chat alone.
    history[910] = [_textMessage(305, 910, 'newer hello')];
    model.applyUpdateForTesting(_lastMessageUpdate(910, 310, 'spam again'));
    await settle();

    expect(
      model.chats.firstWhere((c) => c.id == 910).lastMessage,
      'newer hello',
    );
    expect(model.debugPreviewRefreshPasses - passesBefore, 1);
    expect(
      model.debugPreviewRefreshChatVisits - visitsBefore,
      1,
      reason:
          'only the chat whose fallback landed is refreshed; the old '
          'handler walked every chat on every resolved window',
    );
    model.dispose();
  });

  test('a policy change burst coalesces into one refresh pass', () async {
    MessageFilterSettings.shared.setExemptPrivateChats(false);
    KeywordBlocker.shared.add('spam');
    for (final id in [920, 921, 922]) {
      history[id] = [_textMessage(280, id, 'hello there')];
    }
    final model = newModel();
    for (final id in [920, 921, 922]) {
      await model.ingestRawChatForTesting(_rawChat(id, 300, 'buy spam now'));
    }
    await settle();
    expect(model.chats.every((c) => c.lastMessage == 'hello there'), isTrue);

    final passesBefore = model.debugPreviewRefreshPasses;
    final visitsBefore = model.debugPreviewRefreshChatVisits;

    // One toggle notifies KeywordBlocker AND clears the resolver cache (a
    // second notification); both must land in a single coalesced pass.
    KeywordBlocker.shared.replaceAll(const []);
    await settle();

    expect(
      model.chats.every((c) => c.lastMessage == 'buy spam now'),
      isTrue,
      reason: 'with no rules the raw preview text shows directly',
    );
    expect(
      model.debugPreviewRefreshPasses - passesBefore,
      1,
      reason:
          'the policy burst must coalesce into one pass, not one per notify',
    );
    expect(model.debugPreviewRefreshChatVisits - visitsBefore, 3);
    model.dispose();
  });
}
