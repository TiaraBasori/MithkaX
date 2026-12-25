//
//  chat_message_search_controller.dart
//
//  In-chat message search. The transcript never leaves the screen, so this
//  owns only the query, the paged `searchChatMessages` results, and the cursor
//  the search header, navigator, and results pane step through. Moving the
//  transcript to a hit stays the chat view's job; the controller announces it
//  through [ChatMessageSearchController.onActivateResult].
//

import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import '../../app/adaptive_split_layout.dart';
import '../../chats/search_token_suggestions.dart';
import '../../l10n/app_localizations.dart';
import '../../tdlib/json_helpers.dart';
import '../../tdlib/td_client.dart';
import '../../tdlib/td_models.dart';
import 'chat_search_query.dart';

/// Width of the trailing results pane in a wide chat.
const double chatSearchResultsPaneWidth = 300;

/// A wide chat lists every hit beside the transcript and keeps the composer;
/// anything narrower steps through hits from a bottom navigator so the
/// transcript keeps the full width.
bool chatSearchUsesResultsPane({
  required Size windowSize,
  required double conversationWidth,
  TargetPlatform? platform,
  bool isWeb = kIsWeb,
}) =>
    usesSplitSelectionLayout(windowSize, platform: platform, isWeb: isWeb) &&
    conversationWidth >=
        chatSearchResultsPaneWidth + desktopConversationMinWidth;

/// Splits [text] around every occurrence of [query] so a result row can weight
/// the matched runs. Returns a single unstyled span when nothing matches.
List<InlineSpan> chatSearchHighlightSpans({
  required String text,
  required String query,
  required TextStyle matchStyle,
}) {
  final needle = query.trim();
  if (needle.isEmpty || text.isEmpty) return [TextSpan(text: text)];
  final haystack = text.toLowerCase();
  final lowerNeedle = needle.toLowerCase();
  final spans = <InlineSpan>[];
  var start = 0;
  while (start < text.length) {
    final index = haystack.indexOf(lowerNeedle, start);
    if (index < 0) break;
    if (index > start) spans.add(TextSpan(text: text.substring(start, index)));
    final end = index + needle.length;
    spans.add(TextSpan(text: text.substring(index, end), style: matchStyle));
    start = end;
  }
  if (start < text.length) spans.add(TextSpan(text: text.substring(start)));
  return spans.isEmpty ? [TextSpan(text: text)] : spans;
}

/// The tri-state answer of a day probe: whether a local day holds any
/// message, as reported by `getChatMessageCalendar`.
enum DateDayProbe {
  /// The calendar lists a message for the day: the day has messages.
  hasMessages,

  /// The calendar covered the day and lists no message for it: the day
  /// provably has no messages.
  empty,

  /// The calendar has not answered yet (still loading), the day is older than
  /// the range it covered, or the query failed. Not proof of anything, never
  /// cached as final, and always re-probeable.
  unresolved,
}

/// What one `date:` lookup established, for the search header's calendar jump.
///
/// Four outcomes are deliberately distinct, because they mean different
/// things to the user:
/// - [current] is false when the lookup was superseded (search closed,
///   disposal, a newer pick, a results restart). The answer was abandoned, so
///   the caller must neither land nor toast.
/// - [emptyDay] is true only when the picked day provably has no messages:
///   the calendar covered the day and lists no message for it. A query error
///   is not proof, so it never sets [emptyDay].
/// - [message], when non-null, is the calendar's representative (first)
///   message of the picked day, which the jump scrolls TDLib to directly.
///   TDLib loads history around a known message id, so this resolves even for
///   very old dates. [anchorFallback] is always `false`: the calendar-driven
///   lookup has no anchor fallback.
///
/// When [current] is true, [emptyDay] is false and [message] is null, the
/// calendar has not resolved the day yet or the day is older than the range it
/// covered. That is "unresolved": the caller says so rather than claiming the
/// day is empty or presenting a mid-day message as its first.
typedef DateLookupResult = ({
  bool current,
  bool emptyDay,
  ChatMessage? message,
  bool anchorFallback,
});

/// The kinds of message an in-chat search can narrow to.
///
/// Labels and TDLib filter names are the ones global search already uses, so a
/// chat's filter strip reads the same as the search screen's category tabs.
enum ChatSearchFilter {
  all,
  media,
  photos,
  videos,
  links,
  files,
  music,
  voice;

  String get labelKey => switch (this) {
    ChatSearchFilter.all => AppStringKeys.sharedMediaFilterAll,
    ChatSearchFilter.photos => AppStringKeys.sharedMediaPhotos,
    ChatSearchFilter.videos => AppStringKeys.sharedMediaVideos,
    ChatSearchFilter.media => AppStringKeys.searchTabMedia,
    ChatSearchFilter.links => AppStringKeys.searchTabLinks,
    ChatSearchFilter.files => AppStringKeys.searchTabFiles,
    ChatSearchFilter.music => AppStringKeys.searchTabMusic,
    ChatSearchFilter.voice => AppStringKeys.searchTabVoiceMessages,
  };

  String get tdlibFilter => switch (this) {
    ChatSearchFilter.all => 'searchMessagesFilterEmpty',
    ChatSearchFilter.media => 'searchMessagesFilterPhotoAndVideo',
    ChatSearchFilter.photos => 'searchMessagesFilterPhoto',
    ChatSearchFilter.videos => 'searchMessagesFilterVideo',
    ChatSearchFilter.links => 'searchMessagesFilterUrl',
    ChatSearchFilter.files => 'searchMessagesFilterDocument',
    ChatSearchFilter.music => 'searchMessagesFilterAudio',
    ChatSearchFilter.voice => 'searchMessagesFilterVoiceNote',
  };

  /// Whether [message] belongs to this kind, mirroring TDLib's message index
  /// mask for the same filter. Used when the server rejects a combination the
  /// client has to narrow itself (a sender plus a kind).
  bool matches(ChatMessage message) => switch (this) {
    ChatSearchFilter.all => true,
    ChatSearchFilter.media =>
      message.contentType == 'messagePhoto' ||
          message.contentType == 'messageVideo',
    ChatSearchFilter.photos => message.contentType == 'messagePhoto',
    ChatSearchFilter.videos => message.contentType == 'messageVideo',
    ChatSearchFilter.links => message.textEntities.any(_isLinkEntity),
    ChatSearchFilter.files => message.contentType == 'messageDocument',
    ChatSearchFilter.music => message.contentType == 'messageAudio',
    ChatSearchFilter.voice => message.contentType == 'messageVoiceNote',
  };

  static bool _isLinkEntity(MessageTextEntity entity) =>
      entity.type == 'textEntityTypeUrl' ||
      entity.type == 'textEntityTypeEmailAddress' ||
      entity.type == 'textEntityTypeTextUrl';
}

/// Sender identity for a hit, resolved once per sender and shared by every
/// result row that quotes them.
class _SearchSender {
  const _SearchSender({required this.name, this.photo});

  final String name;
  final TdFileRef? photo;
}

/// Query, results, and cursor for search inside one open chat.
///
/// Results arrive newest-first, matching TDLib. "Older" therefore walks
/// forward through [results] and "newer" walks back, which is also the
/// direction the up/down controls point in the transcript.
class ChatMessageSearchController extends ChangeNotifier {
  ChatMessageSearchController({
    required this.chatId,
    TdClient? client,
    this.onActivateResult,
    this.autoActivateFirstResult = true,

    /// The forum or saved-messages topic this search is scoped to, if any.
    /// `null` for a plain chat, for which the calendar covers every topic.
    int? topicId,

    /// Whether [topicId] identifies a saved-messages topic rather than a
    /// forum topic. `getChatMessageCalendar` cannot topic-filter a forum
    /// topic (TDLib answers 400 "Unsupported for the specified topic type"),
    /// so a forum topic falls back to the chat-wide calendar; a
    /// saved-messages topic is passed through as `messageTopicSavedMessages`.
    bool isSavedMessagesTopic = false,
  }) : _client = client ?? TdClient.shared,
       _topicId = topicId,
       _isSavedMessagesTopic = isSavedMessagesTopic;

  static const Duration _debounceDelay = Duration(milliseconds: 280);
  static const int _pageSize = 40;

  final int chatId;
  final TdClient _client;

  /// The forum or saved-messages topic this search is scoped to, if any.
  final int? _topicId;

  /// Whether [_topicId] is a saved-messages topic.
  final bool _isSavedMessagesTopic;

  /// Called whenever the cursor lands on a hit.
  ///
  /// `automatic` marks the landing a fresh query performs on its own, which a
  /// caller must treat differently from a deliberate step: it happens on every
  /// keystroke's worth of results.
  final void Function(ChatMessage message, {required bool automatic})?
  onActivateResult;

  /// Whether a fresh query moves the cursor to its newest hit.
  ///
  /// A transcript wants that — the view follows what was typed. A surface that
  /// only lists hits does not: there is nothing to follow, and a marked first
  /// row would read as a choice the user did not make.
  final bool autoActivateFirstResult;

  final TextEditingController textController = TextEditingController();
  final FocusNode focusNode = FocusNode();

  final Map<int, _SearchSender> _senders = {};
  Timer? _debounce;
  int _runId = 0;

  /// Ownership token for calendar-jump lookups; a newer pick (or any run
  /// invalidation) abandons the older one so a stale response never lands.
  int _datePickId = 0;

  /// The `getChatMessageCalendar` result for this session, keyed by the
  /// day's local-midnight epoch seconds. Each entry maps to that day's
  /// representative (first) message, which the jump scrolls to directly.
  /// `null` until the calendar query has settled; once settled, days present
  /// provably hold messages and days absent (within the covered range)
  /// provably hold none. One server query resolves the whole sheet instead
  /// of a per-day `getChatMessageByDate` probe that can never settle on old
  /// history TDLib has not loaded yet.
  Map<int, ChatMessage>? _calendarByDay;

  /// The oldest day (local-midnight epoch seconds) the loaded calendar
  /// covers, or `null` until the query settles. Days older than this are not
  /// covered by the authoritative answer and stay retryable.
  int? _calendarMinDate;

  /// The single in-flight calendar query, shared by every day probe so the
  /// sheet issues exactly one `getChatMessageCalendar` instead of a per-day
  /// storm. Kept after it settles so repeat probes reuse the cached answer;
  /// cleared on [close] so a reopened sheet refetches.
  Future<void>? _calendarLoad;

  /// Whether the calendar query failed (transport error or a TDLib rejection
  /// such as an unsupported filter/topic). Kept distinct from a settled
  /// empty calendar so a failed load stays retryable.
  bool _calendarLoadFailed = false;

  /// Monotonic session counter bumped by [open] and [close], so a picker sheet
  /// or lookup started in an older session is dropped after close/reopen.
  int _sessionId = 0;

  /// Current session token, or 0 when the search session is closed/disposed.
  int get sessionToken => _disposed || !_active ? 0 : _sessionId;

  /// Whether [token] still identifies the currently open search session.
  bool isCurrentSession(int token) =>
      !_disposed && _active && token != 0 && token == _sessionId;

  bool _disposed = false;
  bool _active = false;
  bool _loading = false;
  bool _loadingMore = false;
  String _query = '';
  int _totalCount = 0;
  int _nextFromMessageId = 0;
  int _activeIndex = -1;
  List<ChatMessage> _results = const [];
  ChatSearchFilter _filter = ChatSearchFilter.all;
  late final ChatSearchTokenSuggester _suggester = ChatSearchTokenSuggester(
    client: _client,
  );

  /// The sender narrowed to from the From picker; independent of the message
  /// kind filter and the typed text, so all three combine.
  _SearchSenderFilter? _committedSender;

  bool get isActive => _active;
  String get query => _query;
  List<ChatMessage> get results => _results;
  int get activeIndex => _activeIndex;
  ChatMessage? get activeResult =>
      _activeIndex >= 0 && _activeIndex < _results.length
      ? _results[_activeIndex]
      : null;
  int? get activeMessageId => activeResult?.id;

  /// The message-kind filter in force, independent of the sender filter and
  /// the typed text.
  ChatSearchFilter get filter => _filter;

  /// The sender picked from the From picker, if any.
  int? get senderUserId => _committedSender?.userId;
  String? get senderName => _committedSender?.name;

  /// A run is in flight, or one is queued behind the debounce.
  bool get isLoading => _loading || _debounce?.isActive == true;
  bool get hasQuery => _query.trim().isNotEmpty;

  /// Whether anything is being searched for. A narrowed filter, a typed
  /// `from:` token, or a sender committed from the suggestion list counts on
  /// its own — "every photo Bob sent" is a useful result set with no words
  /// typed.
  bool get hasSearch =>
      _query.trim().isNotEmpty ||
      filter != ChatSearchFilter.all ||
      _committedSender != null;
  bool get hasResults => _results.isNotEmpty;
  bool get hasMore => _nextFromMessageId != 0;

  /// TDLib reports the full match count even while only the first page is
  /// loaded; a short or exhausted response can still exceed it.
  int get matchCount => math.max(_totalCount, _results.length);

  /// The cursor's 1-based position, or 0 before anything is selected.
  int get matchPosition => _activeIndex < 0 ? 0 : _activeIndex + 1;

  bool get canStepOlder =>
      _activeIndex + 1 < _results.length || (hasMore && hasResults);
  bool get canStepNewer => _activeIndex > 0;

  void open({String? initialQuery}) {
    if (_disposed) return;
    final seed = initialQuery?.trim() ?? '';
    if (!_active) {
      _active = true;
      _sessionId++;
      notifyListeners();
    }
    if (seed.isNotEmpty && seed != _query) {
      textController.value = TextEditingValue(
        text: seed,
        selection: TextSelection.collapsed(offset: seed.length),
      );
      updateQuery(seed);
    }
    focusNode.requestFocus();
  }

  /// Opens the search with a sender filter already committed, without a
  /// query and without raising the keyboard: the hits are the sender's
  /// messages in this chat.
  void openFromSender({
    required int senderId,
    required String name,
    bool isChat = false,
  }) {
    if (_disposed) return;
    if (_active) close();
    if (_disposed) return;
    _active = true;
    _sessionId++;
    _query = '';
    _filter = ChatSearchFilter.all;
    _committedSender = _SearchSenderFilter(
      userId: senderId,
      name: name,
      isChat: isChat,
    );
    textController.clear();
    notifyListeners();
    _restart();
  }

  /// Sets the sender filter from the From picker, keeping the typed text and
  /// the message-kind filter so all three combine.
  void setSender({
    required int userId,
    required String name,
    bool isChat = false,
  }) {
    if (_disposed) return;
    _committedSender = _SearchSenderFilter(
      userId: userId,
      name: name,
      isChat: isChat,
    );
    _restart();
  }

  /// Sender candidates for the From picker; an empty query lists the chat's
  /// members, falling back to its recent authors when members cannot be read.
  Future<List<ChatSearchTokenSuggestion>> suggestSenders(String query) =>
      _suggester.suggest(
        ChatSearchActiveToken(
          kind: ChatSearchTokenKind.from,
          value: query.trim(),
          start: 0,
          end: 0,
        ),
        scopeChatId: chatId,
      );

  void close() {
    if (_disposed || !_active) return;
    _cancelRun();
    _sessionId++;
    _active = false;
    _query = '';
    _results = const [];
    _activeIndex = -1;
    _totalCount = 0;
    _nextFromMessageId = 0;
    _loading = false;
    _loadingMore = false;
    _filter = ChatSearchFilter.all;
    _committedSender = null;
    _calendarByDay = null;
    _calendarMinDate = null;
    _calendarLoad = null;
    _calendarLoadFailed = false;
    textController.clear();
    focusNode.unfocus();
    notifyListeners();
  }

  void updateQuery(String value) {
    if (_disposed) return;
    _query = value;
    _restart();
  }

  /// Narrows the search to one kind of message, keeping whatever is typed.
  void setFilter(ChatSearchFilter filter) {
    if (_disposed || filter == _filter) return;
    _filter = filter;
    _restart();
  }

  /// Whether [date] (local day) holds any message, for the date-jump picker's
  /// selectable-day predicate.
  ///
  /// Returns a [DateDayProbe], never a bool: the answer is tri-state because
  /// it decides whether the picker renders a day tappable.
  /// - [DateDayProbe.hasMessages] — the day-boundary anchor settled on a
  ///   message inside the day: the day provably has messages.
  /// - [DateDayProbe.empty] — the anchor settled on a message from before the
  ///   day: the day provably has none.
  /// - [DateDayProbe.unresolved] — the anchor could not settle: an error
  ///   (NOT_FOUND included), a non-message answer, or a closed session.
  ///   TDLib answers `getChatMessageByDate` with a null message (which reaches
  ///   the client as error 404) both for days that provably hold nothing and
  ///   for any date it cannot yet settle a message at or before — an earlier
  ///   day whose history is not loaded is exactly such a date. An unresolved
  ///   answer is therefore never proof, is never cached, and never enables a
  ///   day: the picker keeps the day grey and retries later, and old history
  ///   progressively becomes tappable as those retries settle.
  ///
  /// This is a single anchor query, not the full backward walk
  /// [ChatMessageSearchController.messageAtDate] performs after a confirm.
  /// Settled answers are cached for the rest of the session, so reopening the
  /// picker does not re-probe a month it already proved.
  Future<DateDayProbe> probeDayMessages(DateTime date) async {
    final dayStart =
        DateTime(date.year, date.month, date.day).millisecondsSinceEpoch ~/
        1000;
    if (_disposed || !_active) return DateDayProbe.unresolved;
    await _loadCalendar();
    if (_disposed || !_active) return DateDayProbe.unresolved;
    // A failed calendar load stays retryable: it is not an emptiness proof.
    if (_calendarLoadFailed) return DateDayProbe.unresolved;
    final byDay = _calendarByDay;
    if (byDay == null) return DateDayProbe.unresolved;
    final message = byDay[dayStart];
    if (message != null) return DateDayProbe.hasMessages;
    // The calendar covered this day and lists no message for it: provably
    // empty. Days older than the covered range stay unresolved so they can
    // be retried when the calendar is extended (e.g. on a month change).
    if (_calendarMinDate != null && dayStart >= _calendarMinDate!) {
      return DateDayProbe.empty;
    }
    return DateDayProbe.unresolved;
  }

  /// The `MessageTopic` payload for `getChatMessageCalendar`'s `topic_id`.
  ///
  /// TDLib semantics (verified against the pinned TDLib source):
  /// - `null` (no topic) returns the calendar for every topic of the chat —
  ///   the correct payload for a plain chat, and the fallback for a forum
  ///   topic, because TDLib rejects a `messageTopicForum`/`messageTopicThread`
  ///   `topic_id` with 400 "Unsupported for the specified topic type".
  /// - A saved-messages topic is passed through as
  ///   `messageTopicSavedMessages`, which TDLib accepts for this function.
  Map<String, dynamic>? _calendarTopicId() {
    if (_topicId == null) return null;
    if (_isSavedMessagesTopic) {
      return <String, dynamic>{
        '@type': 'messageTopicSavedMessages',
        'saved_messages_topic_id': _topicId,
      };
    }
    // Forum topics are not topic-filterable in getChatMessageCalendar; fall
    // back to the chat-wide calendar rather than sending a payload TDLib
    // rejects.
    return null;
  }

  /// Starts (or joins) the single `getChatMessageCalendar` query for this
  /// session. Every day probe of the sheet awaits this shared future, so the
  /// picker issues exactly one server query instead of one per day.
  Future<void> _loadCalendar() {
    final existing = _calendarLoad;
    if (existing != null) return existing;
    return _calendarLoad = _fetchCalendar();
  }

  /// Fetches the message calendar once and caches it: the days that hold
  /// messages, each mapped to its representative (first) message, plus the
  /// oldest day covered. A failed load leaves `_calendarByDay` null and sets
  /// `_calendarLoadFailed` so probes stay unresolved and retryable instead
  /// of caching a failure as an empty day.
  Future<void> _fetchCalendar() async {
    _calendarByDay = null;
    _calendarMinDate = null;
    _calendarLoadFailed = false;
    try {
      final response = await _client.query(<String, dynamic>{
        '@type': 'getChatMessageCalendar',
        'chat_id': chatId,
        'topic_id': _calendarTopicId(),
        'filter': <String, dynamic>{'@type': 'searchMessagesFilterEmpty'},
        'from_message_id':
            0, // from the last message, backwards through history
      });
      if (_disposed || !_active) return;
      final days = response.objects('days');
      final byDay = <int, ChatMessage>{};
      int? minDate;
      if (days != null) {
        for (final day in days) {
          final messageMap = day.obj('message');
          final message = messageMap == null
              ? null
              : TDParse.message(messageMap);
          if (message == null || message.date <= 0) continue;
          // The server splits days by its utc_time_offset; normalize the
          // representative message's date to the local midnight that the
          // picker uses, so a day key matches the picker's day key.
          final dayStart = DateTime.fromMillisecondsSinceEpoch(
            message.date * 1000,
          );
          final normalized = DateTime(
            dayStart.year,
            dayStart.month,
            dayStart.day,
          );
          final epoch = normalized.millisecondsSinceEpoch ~/ 1000;
          final existing = byDay[epoch];
          if (existing == null || message.date < existing.date) {
            byDay[epoch] = message;
          }
          if (minDate == null || epoch < minDate) minDate = epoch;
        }
      }
      _calendarByDay = byDay;
      _calendarMinDate = minDate;
    } catch (_) {
      // A transport error or a TDLib rejection (e.g. an unsupported
      // filter/topic) is not an emptiness proof: keep the load retryable.
      _calendarLoadFailed = true;
    }
  }

  /// The first message sent on [date] (local-time day bounds `[dayStart, dayEnd)`),
  /// as reported by `getChatMessageCalendar`.
  ///
  /// This is the `date:` jump. Instead of anchoring with `getChatMessageByDate`
  /// and walking `getChatHistory` backwards — which cannot settle an anchor in
  /// old history TDLib has not loaded — it consults the single
  /// `getChatMessageCalendar` result (see [_loadCalendar]). The server says
  /// exactly which days hold messages and gives each day a representative
  /// (first) message, so the jump scrolls TDLib to that known message id,
  /// which loads history around it reliably even for very old dates.
  ///
  /// - If the calendar lists a message for the day, that message is the day's
  ///   first message and the jump lands on it.
  /// - If the calendar covered the day and lists no message for it, the day
  ///   provably has none ([DateLookupResult.emptyDay]).
  /// - If the calendar has not answered yet, the day is older than the range
  ///   it covered, or the query failed, the lookup is unresolved: the caller
  ///   reports a failed jump rather than claiming the day is empty.
  ///
  /// `current` is false when the lookup was superseded — closed search
  /// session, disposal, a results restart, or a newer pick — and the caller
  /// must drop the answer without toasting: a mounted context and a live
  /// controller cannot tell a stale response from a current one, ownership is
  /// checked at every await seam here.
  Future<DateLookupResult> messageAtDate(DateTime date) async {
    if (_disposed || !_active) {
      return (
        current: false,
        emptyDay: false,
        message: null,
        anchorFallback: false,
      );
    }
    final dayStart =
        DateTime(date.year, date.month, date.day).millisecondsSinceEpoch ~/
        1000;
    final pick = ++_datePickId;
    final runIdAtStart = _runId;
    final sessionAtStart = _sessionId;
    bool isStillCurrent() =>
        !_disposed &&
        _active &&
        _sessionId == sessionAtStart &&
        pick == _datePickId &&
        _runId == runIdAtStart;
    DateLookupResult superseded() =>
        (current: false, emptyDay: false, message: null, anchorFallback: false);
    DateLookupResult unresolved() =>
        (current: true, emptyDay: false, message: null, anchorFallback: false);
    DateLookupResult emptyDay() =>
        (current: true, emptyDay: true, message: null, anchorFallback: false);
    DateLookupResult found(ChatMessage message) => (
      current: true,
      emptyDay: false,
      message: message,
      anchorFallback: false,
    );

    await _loadCalendar();
    if (!isStillCurrent()) return superseded();
    // A failed calendar load is not an emptiness proof.
    if (_calendarLoadFailed) return unresolved();
    final byDay = _calendarByDay;
    if (byDay == null) return unresolved();
    final message = byDay[dayStart];
    if (message != null) {
      // The calendar's representative message is this day's first message:
      // scroll TDLib to that known message id. TDLib loads history around it,
      // so this resolves even for very old dates that `getChatMessageByDate`
      // could never anchor without first loading that history.
      return found(message);
    }
    // The calendar covered this day and lists no message for it: provably
    // empty. Days older than the range the calendar covered stay unresolved
    // instead of being mistaken for empty days.
    if (_calendarMinDate != null && dayStart >= _calendarMinDate!) {
      return emptyDay();
    }
    return unresolved();
  }

  /// Drops the current results and queues a fresh first page. Hits from the
  /// previous query or filter describe a different set, so they are discarded
  /// rather than filtered down.
  void _restart() {
    _cancelRun();
    _results = const [];
    _activeIndex = -1;
    _totalCount = 0;
    _nextFromMessageId = 0;
    _loadingMore = false;
    _loading = false;
    if (hasSearch) {
      final runId = _runId;
      _debounce = Timer(
        _debounceDelay,
        () => _runFirstPage(_query.trim(), runId),
      );
    }
    notifyListeners();
  }

  /// Drops the sender filter picked from the From chip.
  void clearSender() {
    if (_disposed || _committedSender == null) return;
    _committedSender = null;
    _restart();
  }

  void clear() {
    if (_disposed) return;
    textController.clear();
    updateQuery('');
    focusNode.requestFocus();
  }

  /// Moves the cursor to [index] and announces the hit. Out-of-range indexes
  /// are ignored so callers can step without bounds-checking twice.
  void selectIndex(int index, {bool automatic = false}) {
    if (_disposed || index < 0 || index >= _results.length) return;
    _activeIndex = index;
    notifyListeners();
    onActivateResult?.call(_results[index], automatic: automatic);
  }

  void selectResult(ChatMessage message) {
    final index = _results.indexWhere((result) => result.id == message.id);
    if (index >= 0) selectIndex(index);
  }

  /// Steps one hit further back in time, loading the next page first when the
  /// cursor is sitting on the oldest loaded hit.
  Future<void> stepOlder() async {
    if (_disposed || _results.isEmpty) return;
    if (_activeIndex + 1 >= _results.length) {
      if (!hasMore) return;
      await loadMore();
      if (_disposed || _activeIndex + 1 >= _results.length) return;
    }
    selectIndex(_activeIndex + 1);
  }

  void stepNewer() {
    if (_disposed || _activeIndex <= 0) return;
    selectIndex(_activeIndex - 1);
  }

  Future<void> loadMore() async {
    if (_disposed || _loadingMore || !hasMore || !hasSearch) return;
    final trimmed = _query.trim();
    final runId = _runId;
    _loadingMore = true;
    notifyListeners();
    final page = await _fetchPage(trimmed, from: _nextFromMessageId);
    if (_disposed || runId != _runId) return;
    _loadingMore = false;
    if (page == null) {
      notifyListeners();
      return;
    }
    _appendPage(page, runId: runId);
  }

  Future<void> _runFirstPage(String trimmed, int runId) async {
    if (_disposed || runId != _runId) return;
    _loading = true;
    notifyListeners();
    final page = await _fetchPage(trimmed, from: 0);
    if (_disposed || runId != _runId) return;
    _loading = false;
    if (page == null) {
      notifyListeners();
      return;
    }
    _appendPage(page, runId: runId, activateFirst: true);
  }

  void _appendPage(
    _SearchPage page, {
    required int runId,
    bool activateFirst = false,
  }) {
    final known = {for (final result in _results) result.id};
    final merged = <ChatMessage>[
      ..._results,
      ...page.messages.where((message) => known.add(message.id)),
    ];
    final grew = merged.length > _results.length;
    _results = List<ChatMessage>.unmodifiable(merged);
    _totalCount = page.totalCount;
    // Keep the cursor only while it moved: a stalled or repeating page would
    // otherwise be paged forever. A client-filtered scan may add no match on a
    // page whose cursor did advance (the matches sit on a later page).
    final cursorAdvanced =
        page.nextFromMessageId != 0 &&
        page.nextFromMessageId != _nextFromMessageId;
    _nextFromMessageId = cursorAdvanced && (grew || _filtersKindOnClient)
        ? page.nextFromMessageId
        : 0;
    notifyListeners();
    unawaited(_hydrateSenders(page.messages, runId));
    // Typing lands on the newest hit so the transcript follows the query
    // without a second gesture; later pages never move the cursor.
    if (activateFirst && autoActivateFirstResult && _results.isNotEmpty) {
      selectIndex(0, automatic: true);
    }
  }

  /// Whether the kind filter has to run on the client: TDLib forwards a
  /// sender plus a media filter to the server, which rejects the combination
  /// with `INPUT_FILTER_INVALID` (official clients never send both). The
  /// sender's messages are fetched unfiltered and narrowed here instead.
  bool get _filtersKindOnClient =>
      _committedSender != null && _filter != ChatSearchFilter.all;

  /// How many server pages one client-side kind scan may walk. Enough for a
  /// busy sender's recent history without ever looping over a huge chat.
  static const int _clientFilterScanPages = 20;
  static const int _clientFilterPageSize = 100;

  Future<_SearchPage?> _fetchPage(String query, {required int from}) async {
    if (!_filtersKindOnClient) {
      return _requestPage(query, from: from, requestFilter: _filter);
    }
    final run = _runId;
    final matched = <ChatMessage>[];
    var cursor = from;
    var next = 0;
    for (var scanned = 0; scanned < _clientFilterScanPages; scanned++) {
      final page = await _requestPage(
        query,
        from: cursor,
        requestFilter: ChatSearchFilter.all,
        limit: _clientFilterPageSize,
      );
      if (_disposed || run != _runId) return null;
      if (page == null) {
        if (matched.isEmpty && scanned == 0) return null;
        return _SearchPage(
          messages: List<ChatMessage>.unmodifiable(matched),
          totalCount: matched.length,
          nextFromMessageId: next,
        );
      }
      matched.addAll(page.messages.where(_filter.matches));
      next = page.nextFromMessageId;
      if (matched.isNotEmpty || next == 0) break;
      cursor = next;
    }
    return _SearchPage(
      messages: List<ChatMessage>.unmodifiable(matched),
      totalCount: matched.length,
      nextFromMessageId: next,
    );
  }

  Future<_SearchPage?> _requestPage(
    String query, {
    required int from,
    required ChatSearchFilter requestFilter,
    int limit = _pageSize,
  }) async {
    final sender = _committedSender;
    final dates = MessageDateQuery.parse(query);
    final tdFilter = requestFilter.tdlibFilter;
    final run = _runId;
    var fromMessageId = from;
    try {
      if (dates.emptyRange) return null;
      if (fromMessageId == 0 && dates.maxDate != 0) {
        final anchor = await _client.query({
          '@type': 'getChatMessageByDate',
          'chat_id': chatId,
          'date': dates.maxDate,
        });
        fromMessageId = anchor.int64('id') ?? 0;
        if (_disposed || run != _runId || fromMessageId == 0) return null;
      }
      final response = await _client.query({
        '@type': 'searchChatMessages',
        'chat_id': chatId,
        'query': dates.text,
        'sender_id': sender == null
            ? null
            : {
                '@type': sender.isChat
                    ? 'messageSenderChat'
                    : 'messageSenderUser',
                sender.isChat ? 'chat_id' : 'user_id': sender.userId,
              },
        'from_message_id': fromMessageId,
        'offset': 0,
        'limit': limit,
        'filter': {'@type': tdFilter},
      });
      final raw =
          response.objects('messages') ?? const <Map<String, dynamic>>[];
      final messages = raw
          .where((row) => dates.contains(row.integer('date')))
          .map(TDParse.message)
          .whereType<ChatMessage>()
          .where((message) => !message.isService)
          .toList(growable: false);
      // A zero cursor means TDLib reached the beginning of the chat. Without
      // one, the oldest message in the page is the only usable cursor, and a
      // short page is the only proof that paging is done.
      final nextFromMessageId =
          response.int64('next_from_message_id') ??
          (raw.length < limit
              ? 0
              : (raw.lastOrNull?.integer('id') ??
                    (messages.lastOrNull?.id ?? 0)));
      return _SearchPage(
        messages: messages,
        totalCount: dates.bounded
            ? messages.length
            : response.integer('total_count') ?? messages.length,
        nextFromMessageId:
            dates.minDate > 0 &&
                raw.any((row) => (row.integer('date') ?? 0) < dates.minDate)
            ? 0
            : nextFromMessageId,
      );
    } catch (_) {
      return null;
    }
  }

  /// Search hits arrive without a resolved sender, so a group would otherwise
  /// attribute every row to the chat itself. Every hit names its author —
  /// including our own outgoing messages, which a result row still attributes
  /// to a person — so a custom title (sender_tag / author_signature) never
  /// stands in for the sender's name.
  Future<void> _hydrateSenders(List<ChatMessage> batch, int runId) async {
    var changed = false;
    for (final message in batch) {
      if (_disposed || runId != _runId) return;
      final senderId = message.senderId;
      if (senderId == null || senderId == 0) continue;
      if (message.senderName != null && message.senderPhoto != null) continue;
      var sender = _senders[senderId];
      if (sender == null) {
        sender = await _resolveSender(senderId);
        if (_disposed || runId != _runId) return;
        if (sender == null) continue;
        _senders[senderId] = sender;
      }
      message.senderName ??= sender.name;
      message.senderPhoto ??= sender.photo;
      changed = true;
    }
    if (changed && !_disposed && runId == _runId) notifyListeners();
  }

  Future<_SearchSender?> _resolveSender(int senderId) async {
    try {
      if (senderId > 0) {
        final user = await _client.query({
          '@type': 'getUser',
          'user_id': senderId,
        });
        return _SearchSender(
          name: TDParse.userName(user),
          photo: TDParse.smallPhoto(user.obj('profile_photo')),
        );
      }
      final chat = await _client.query({
        '@type': 'getChat',
        'chat_id': senderId,
      });
      final title = chat.str('title')?.trim();
      // An untitled sender chat keeps the row's own peer-title fallback rather
      // than showing a placeholder name.
      if (title == null || title.isEmpty) return null;
      return _SearchSender(
        name: title,
        photo: TDParse.smallPhoto(chat.obj('photo')),
      );
    } catch (_) {
      return null;
    }
  }

  /// Invalidates every in-flight page so a stale response can never repopulate
  /// the list behind a newer query.
  void _cancelRun() {
    _debounce?.cancel();
    _debounce = null;
    _runId++;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelRun();
    textController.dispose();
    focusNode.dispose();
    super.dispose();
  }
}

/// The sender picked from the From picker.
class _SearchSenderFilter {
  const _SearchSenderFilter({
    required this.userId,
    required this.name,
    this.isChat = false,
  });

  final int userId;
  final String name;
  final bool isChat;
}

class _SearchPage {
  const _SearchPage({
    required this.messages,
    required this.totalCount,
    required this.nextFromMessageId,
  });

  final List<ChatMessage> messages;
  final int totalCount;
  final int nextFromMessageId;
}
