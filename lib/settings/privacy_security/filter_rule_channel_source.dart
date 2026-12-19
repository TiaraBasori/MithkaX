//
//  filter_rule_channel_source.dart
//
//  Message-filter rule packs served from the @mithka_metadata Telegram
//  channel — the same remote-source shape the emoji font catalog uses. A
//  #filtersv1 catalog message holds a JSON body naming each pack's rule
//  document; the rule files are channel text documents fetched through the
//  active TDLib account, so no external HTTP host is involved once the client
//  is signed in. Self-contained mirror of emoji_channel_source.dart; the
//  emoji feature is deliberately left untouched.
//

import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../../tdlib/json_helpers.dart';
import '../../tdlib/td_client.dart';

/// One pack in the #filtersv1 catalog: a text/plain rule document inside
/// @mithka_metadata, addressed by message id and downloaded through TDLib.
class FilterRulePack {
  const FilterRulePack({
    required this.id,
    required this.name,
    required this.edition,
    required this.risk,
    this.riskCode,
    required this.count,
    required this.recommended,
    required this.channelMessageId,
    this.sizeBytes,
    this.chatId = 0,
  });

  final String id;
  final String name;

  /// 'targeted' (recommended, low false-positive) or 'broad' (wider net).
  final String edition;

  /// Risk label from the catalog (Chinese 低/中/高), kept verbatim for older
  /// clients that display it as-is. New clients localize [riskCode] instead.
  final String risk;

  /// Risk code from the catalog ('low' / 'medium' / 'high'). The UI maps it
  /// to a localized label; an unknown code falls back to the raw string.
  /// Null when an older catalog omits it.
  final String? riskCode;
  final int count;
  final bool recommended;

  /// Message id of this pack's rule document inside the channel.
  final int channelMessageId;

  /// Byte size from the catalog message, used to verify cached files and to
  /// show the download size before the pack is fetched.
  final int? sizeBytes;

  /// @mithka_metadata chat id (0 until fetchCatalog stamps the resolved id).
  final int chatId;

  bool get isTargeted => edition == 'targeted';

  /// Catalog-shaped JSON so the on-disk cache can be re-read through the same
  /// [FilterRuleChannelSource.parseCatalog] the channel body uses.
  Map<String, dynamic> toCatalogJson() => {
    'id': id,
    'name': name,
    'edition': edition,
    'risk': risk,
    'riskCode': riskCode,
    'count': count,
    'recommended': recommended,
    'file': channelMessageId,
    'size': sizeBytes,
  };

  FilterRulePack withChatId(int chatId) => FilterRulePack(
    id: id,
    name: name,
    edition: edition,
    risk: risk,
    riskCode: riskCode,
    count: count,
    recommended: recommended,
    channelMessageId: channelMessageId,
    sizeBytes: sizeBytes,
    chatId: chatId,
  );
}

/// The channel that serves the fork's message-filter rule packs.
class FilterRuleChannelSource {
  FilterRuleChannelSource({TdClient? client})
    : _client = client ?? TdClient.shared;

  static const channelUsername = 'mithka_metadata';
  static const catalogTag = '#filtersv1';

  final TdClient _client;

  /// Cache of chat_id so repeated lookups don't re-resolve the peer.
  int? _cachedChatId;

  /// Resolves the metadata channel to its chat id via searchPublicChat.
  Future<int?> _chatId() async {
    final cached = _cachedChatId;
    if (cached != null) return cached;
    if (!_client.hasActiveClient) return null;
    try {
      final chat = await _client.query({
        '@type': 'searchPublicChat',
        'username': channelUsername,
      }, timeout: const Duration(seconds: 10));
      final id = chat.int64('id');
      if (id == null || id == 0) return null;
      _cachedChatId = id;
      return id;
    } catch (error) {
      debugPrint(
        '[filter_rule_channel_source] metadata channel lookup failed '
        'type=${error.runtimeType}',
      );
      return null;
    }
  }

  /// Fetches and parses the #filtersv1 catalog into pack entries. Returns
  /// null when the channel is unreachable (no account / network) so the
  /// caller can fall back to its on-disk cache.
  Future<List<FilterRulePack>?> fetchCatalog() async {
    final chatId = await _chatId();
    if (chatId == null) return null;
    try {
      final response = await _client.query({
        '@type': 'searchChatMessages',
        'chat_id': chatId,
        'query': catalogTag,
        'from_message_id': 0,
        'offset': 0,
        'limit': 4,
        'filter': {'@type': 'searchMessagesFilterEmpty'},
      }, timeout: const Duration(seconds: 15));
      final messages = response.objects('messages') ?? const [];
      for (final message in messages) {
        final text = message.obj('content')?.obj('text')?.str('text');
        if (text == null || !text.startsWith(catalogTag)) continue;
        final packs = parseCatalog(text);
        if (packs == null) continue;
        return [for (final pack in packs) pack.withChatId(chatId)];
      }
      return null;
    } catch (error) {
      debugPrint(
        '[filter_rule_channel_source] catalog search failed '
        'type=${error.runtimeType}',
      );
      return null;
    }
  }

  /// Catalog text is `<tag>\n{json}`. The body's `packs` array names each
  /// rule document; chatId is left 0 for fetchCatalog to stamp once the
  /// channel is known. Every field is carried so a rebuild never drops the
  /// size/file address the download and verification depend on.
  @visibleForTesting
  static List<FilterRulePack>? parseCatalog(String body) =>
      parseCatalogBody(body);

  /// Public worker behind [parseCatalog]; the pack store re-reads its on-disk
  /// catalog cache through this same parser so a cached entry carries every
  /// field the live catalog does.
  static List<FilterRulePack>? parseCatalogBody(String body) {
    final jsonStart = body.indexOf('{');
    if (jsonStart < 0) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(body.substring(jsonStart));
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final packs = decoded['packs'];
    if (packs is! List) return null;
    final entries = <FilterRulePack>[];
    for (final item in packs) {
      if (item is! Map) continue;
      final id = (item['id'] as String?)?.trim() ?? '';
      final name = (item['name'] as String?)?.trim() ?? '';
      final file = (item['file'] as num?)?.toInt();
      if (id.isEmpty || name.isEmpty || file == null || file <= 0) continue;
      entries.add(
        FilterRulePack(
          id: id,
          name: name,
          edition: (item['edition'] as String?)?.trim() ?? 'broad',
          risk: (item['risk'] as String?)?.trim() ?? '',
          riskCode: (item['riskCode'] as String?)?.trim(),
          count: (item['count'] as num?)?.toInt() ?? 0,
          recommended: item['recommended'] == true,
          channelMessageId: file,
          sizeBytes: (item['size'] as num?)?.toInt(),
        ),
      );
    }
    return entries.isEmpty ? null : entries;
  }

  /// Downloads a pack's rule file (a text/plain document in the channel) to
  /// [destPath]. Returns the byte length, or null on any failure.
  Future<int?> downloadPack({
    required int chatId,
    required int messageId,
    required String destPath,
    void Function(double progress)? onProgress,
  }) => _downloadChannelDocument(
    chatId: chatId,
    messageId: messageId,
    destPath: destPath,
    expectedMimeType: 'text/',
    onProgress: onProgress,
  );

  /// TDLib stores supergroup/channel message ids as `server_id << 20`; the
  /// catalog text carries the plain server ids (file: 64 → TDLib 67108864).
  /// Passing the server id straight to getMessages yields TdError 400
  /// "Invalid message identifier" and every download silently fails.
  static const _channelMessageIdShift = 20;

  @visibleForTesting
  static int toTdlibMessageId(int channelMessageId) =>
      channelMessageId << _channelMessageIdShift;

  /// Shared message → document → downloadFile pipeline. [expectedMimeType]
  /// rejects wrong-kind messages (a font where a rule file should be).
  ///
  /// downloadFile is fired with synchronous: false, then getFile is polled
  /// until is_downloading_completed flips true — mirroring the emoji source.
  /// synchronous: true on real devices can report incomplete even when the
  /// transfer is in flight, which made every pack download fail.
  Future<int?> _downloadChannelDocument({
    required int chatId,
    required int messageId,
    required String destPath,
    required String expectedMimeType,
    void Function(double progress)? onProgress,
  }) async {
    final tdMessageId = toTdlibMessageId(messageId);
    try {
      final messages = await _client.query({
        '@type': 'getMessages',
        'chat_id': chatId,
        'message_ids': [tdMessageId],
      }, timeout: const Duration(seconds: 15));
      final list = messages.objects('messages') ?? const [];
      Map<String, dynamic>? message;
      for (final candidate in list) {
        if (candidate.int64('id') == tdMessageId) message = candidate;
      }
      if (message == null) {
        debugPrint(
          '[filter_rule_channel_source] message missing chatId=$chatId '
          'serverMsgId=$messageId tdMsgId=$tdMessageId returned=${list.length}',
        );
        return null;
      }
      final document = message.obj('content')?.obj('document');
      // TDLib's document object keeps the download file one level deeper:
      // content.document is the `document`, and content.document.document is
      // the `file` carrying id/size. Reading document.id yields null.
      final file = document?.obj('document');
      final fileId = file?.int64('id');
      if (fileId == null || fileId == 0) {
        debugPrint(
          '[filter_rule_channel_source] no fileId chatId=$chatId '
          'msgId=$messageId',
        );
        return null;
      }
      final mime = document?.str('mime_type') ?? '';
      if (expectedMimeType.isNotEmpty && !mime.startsWith(expectedMimeType)) {
        debugPrint(
          '[filter_rule_channel_source] mime mismatch chatId=$chatId '
          'msgId=$messageId expected=$expectedMimeType actual=$mime',
        );
        return null;
      }

      final downloadResponse = await _client.query({
        '@type': 'downloadFile',
        // TDLib JSON API transports int64 fields as strings to avoid precision
        // loss on large file ids. Sending a raw Dart int through JSON would
        // round-trip through a double and corrupt the id.
        'file_id': fileId.toString(),
        'priority': 32,
        'offset': 0,
        'limit': 0,
        'synchronous': false,
      }, timeout: const Duration(seconds: 10));
      // A failed downloadFile (error response) means the pack can't be
      // fetched — bail out immediately instead of polling getFile for minutes.
      if (downloadResponse.str('@type') == 'error') {
        debugPrint(
          '[filter_rule_channel_source] downloadFile error chatId=$chatId '
          'msgId=$messageId fileId=$fileId',
        );
        return null;
      }

      final stopwatch = Stopwatch()..start();
      while (stopwatch.elapsed < const Duration(minutes: 9)) {
        await Future.delayed(const Duration(seconds: 2));
        final fileInfo = await _client.query({
          '@type': 'getFile',
          'file_id': fileId.toString(),
        }, timeout: const Duration(seconds: 10));
        final local = fileInfo.obj('local');
        final done = local?.boolean('is_downloading_completed') == true;
        final path = local?.str('path');
        final total = fileInfo.int64('size') ?? file?.int64('size') ?? 0;
        final downloaded = local?.int64('downloaded_prefix_size') ?? 0;
        if (onProgress != null && total > 0) {
          onProgress((downloaded / total).clamp(0.0, 1.0));
        }
        if (done && path != null && path.isNotEmpty) {
          final src = File(path);
          if (await src.exists()) {
            final dst = File(destPath);
            await dst.parent.create(recursive: true);
            await src.copy(destPath);
            return await dst.length();
          }
        }
      }
      return null;
    } catch (error) {
      final detail = error is TdError
          ? 'code=${error.code} message=${error.message}'
          : '$error';
      debugPrint(
        '[filter_rule_channel_source] document download failed '
        'type=${error.runtimeType} $detail',
      );
      return null;
    }
  }
}
