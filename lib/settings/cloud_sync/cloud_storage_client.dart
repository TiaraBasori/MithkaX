//
//  cloud_storage_client.dart
//
//  Telegram Mini-App CloudStorage KV transport for the settings backup. The
//  four reserved custom methods run as the signed-in USER through TDLib's
//  sendWebAppCustomRequest (MTProto bots.invokeWebViewCustomMethod) against
//  the @MithkaApp namespace bot — no bot token is embedded anywhere; the
//  user's own session authorizes every call. Storage is per (bot, account),
//  so every query is pinned to the owning account's slot and never rides the
//  active-account shortcut.
//

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../tdlib/json_helpers.dart';
import '../../tdlib/td_client.dart';

/// A CloudStorage operation failed. [messageKey] names the localized reason
/// the UI can toast; [detail] carries the transport's own words for logs.
class CloudStorageException implements Exception {
  const CloudStorageException(this.messageKey, {this.detail});

  final String messageKey;
  final String? detail;

  @override
  String toString() =>
      'CloudStorageException($messageKey${detail == null ? '' : ': $detail'})';
}

/// Thin wrapper over the four reserved Mini-App CloudStorage methods.
///
/// Method names and parameter shapes are fixed by Telegram; nothing here may
/// invent variants. Keys are 1–128 chars of `[A-Za-z0-9_-]`, values 0–4096
/// chars, and a (bot, user) pair holds at most 1024 keys.
class CloudStorageClient {
  CloudStorageClient({TdClient? client}) : _client = client ?? TdClient.shared;

  /// The namespace bot for MithkaX settings storage ("Mithka Settings
  /// Cloud"). Only the public id and username are embedded — the client acts
  /// as the user, so no bot token exists in this codebase.
  static const int botUserId = 9027405526;
  static const String botUsername = 'MithkaApp';

  static const int maxKeyLength = 128;
  static const int maxValueLength = 4096;
  static const int maxKeysPerAccount = 1024;

  /// getStorageValues answers at most 50 keys per call.
  static const int readBatchSize = 50;

  /// How long the single warm-up retry waits before re-resolving the bot:
  /// long enough for a just-resolved user to reach the client's cache,
  /// short enough that a retrying user is not left waiting.
  static const Duration _warmUpRetryDelay = Duration(milliseconds: 400);

  static final RegExp _keyPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

  final TdClient _client;

  /// Resolved bot user id, cached for the process. searchPublicChat returns
  /// the private chat whose id equals the bot user id, and the resolve also
  /// warms TDLib's user cache so the first custom request does not race it.
  int? _cachedBotId;

  /// Slots whose TDLib client has resolved the bot. Each slot is a separate
  /// client with its own user cache: sendWebAppCustomRequest looks the bot
  /// up with get_input_user, which fails on a client that never loaded the
  /// user. The numeric id is global, but the warm-up is per slot — a second
  /// account must run searchPublicChat on its own client before its first
  /// custom request.
  final Set<int> _warmedSlots = {};

  static bool isValidKey(String key) => _keyPattern.hasMatch(key);

  Future<int> _botId(int slot) async {
    final cached = _cachedBotId;
    if (cached != null && _warmedSlots.contains(slot)) return cached;
    final chat = await _client.queryForSlot(
      {'@type': 'searchPublicChat', 'username': botUsername},
      slot,
      timeout: const Duration(seconds: 10),
    );
    final id = chat.int64('id');
    if (id == null || id == 0) {
      throw const CloudStorageException(
        'cloudSyncErrorNoAccount',
        detail: 'searchPublicChat returned no chat id',
      );
    }
    _cachedBotId = id;
    _warmedSlots.add(slot);
    return id;
  }

  /// Invokes one reserved custom method and decodes its JSON string result.
  /// saveStorageValue / deleteStorageValues answer with an empty body, which
  /// decodes to null; the getters answer with a JSON object / array string.
  ///
  /// A slot's FIRST custom request gets exactly one retry: right after
  /// login the resolve can race the client's user cache (a "user not
  /// found"-shaped answer), or the resolve plus the request can outrun the
  /// 20-second budget on a slow mobile link. The retry re-runs
  /// searchPublicChat for the slot and resends once; a warm slot or a
  /// non-warm-up failure rethrows untouched, so a genuinely failing bot is
  /// never masked by a retry loop.
  Future<Object?> _invoke(
    String method,
    Map<String, Object?> parameters,
    int slot,
  ) async {
    final resolving = !_warmedSlots.contains(slot);
    var botId = await _botId(slot);
    try {
      return _decode(await _customRequest(method, parameters, slot, botId));
    } catch (error) {
      if (!resolving || !_isWarmUpRace(error)) rethrow;
      debugPrint(
        '[cloud_sync] warm-up race on slot $slot: $error; retrying once',
      );
      await Future<void>.delayed(_warmUpRetryDelay);
      _warmedSlots.remove(slot);
      botId = await _botId(slot);
      return _decode(await _customRequest(method, parameters, slot, botId));
    }
  }

  Future<Map<String, dynamic>> _customRequest(
    String method,
    Map<String, Object?> parameters,
    int slot,
    int botId,
  ) => _client.queryForSlot(
    {
      '@type': 'sendWebAppCustomRequest',
      'bot_user_id': botId,
      'method': method,
      'parameters': jsonEncode(parameters),
    },
    slot,
    timeout: const Duration(seconds: 20),
  );

  static Object? _decode(Map<String, dynamic> response) {
    final result = response.str('result') ?? '';
    if (result.isEmpty) return null;
    try {
      return jsonDecode(result);
    } catch (_) {
      // A non-JSON body is still a successful answer for the void methods.
      return result;
    }
  }

  /// Whether a failed custom request looks like the first-call warm-up race
  /// (the bot user is not resolvable yet, or the resolve plus the request
  /// outran the timeout) and is worth one immediate retry.
  static bool _isWarmUpRace(Object error) {
    if (error is TimeoutException) return true;
    if (error is! TdError) return false;
    final message = error.message.toLowerCase();
    return message.contains('not found') &&
        (message.contains('user') || message.contains('bot'));
  }

  /// Maps transport failures onto the localized error family. A missing
  /// account (no client for the slot, nothing active) reads as "no account";
  /// everything else keeps TDLib's own code/message for the log.
  Future<T> _guard<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on CloudStorageException {
      rethrow;
    } on TdError catch (error) {
      debugPrint(
        '[cloud_sync] transport failed: code=${error.code} '
        'message=${error.message}',
      );
      throw CloudStorageException(
        'cloudSyncErrorNetwork',
        detail: 'code=${error.code} message=${error.message}',
      );
    } on StateError catch (error) {
      debugPrint('[cloud_sync] transport failed: $error');
      throw CloudStorageException('cloudSyncErrorNoAccount', detail: '$error');
    } catch (error) {
      debugPrint('[cloud_sync] transport failed: $error');
      throw CloudStorageException('cloudSyncErrorNetwork', detail: '$error');
    }
  }

  void _validateKey(String key) {
    if (!isValidKey(key)) {
      throw CloudStorageException(
        'cloudSyncErrorNetwork',
        detail: 'invalid storage key "$key"',
      );
    }
  }

  /// saveStorageValue — writes one key/value pair.
  Future<void> saveValue(
    String key,
    String value, {
    required int accountSlot,
  }) => _guard(() async {
    _validateKey(key);
    if (value.length > maxValueLength) {
      throw CloudStorageException(
        'cloudSyncErrorTooLarge',
        detail: 'value for "$key" is ${value.length} chars',
      );
    }
    await _invoke('saveStorageValue', {
      'key': key,
      'value': value,
    }, accountSlot);
  });

  /// getStorageValues — reads up to [readBatchSize] keys per call; larger
  /// lists are split and merged. Missing keys are absent from the result.
  Future<Map<String, String>> getValues(
    List<String> keys, {
    required int accountSlot,
  }) => _guard(() async {
    for (final key in keys) {
      _validateKey(key);
    }
    final values = <String, String>{};
    for (var start = 0; start < keys.length; start += readBatchSize) {
      final batch = keys.sublist(
        start,
        (start + readBatchSize).clamp(0, keys.length),
      );
      if (batch.isEmpty) continue;
      final result = await _invoke('getStorageValues', {
        'keys': batch,
      }, accountSlot);
      if (result is Map) {
        for (final entry in result.entries) {
          final value = entry.value;
          if (entry.key is String && value is String) {
            values[entry.key as String] = value;
          }
        }
      }
    }
    return values;
  });

  /// deleteStorageValues — removes the given keys in batches.
  Future<void> deleteValues(List<String> keys, {required int accountSlot}) =>
      _guard(() async {
        for (final key in keys) {
          _validateKey(key);
        }
        for (var start = 0; start < keys.length; start += readBatchSize) {
          final batch = keys.sublist(
            start,
            (start + readBatchSize).clamp(0, keys.length),
          );
          if (batch.isEmpty) continue;
          await _invoke('deleteStorageValues', {'keys': batch}, accountSlot);
        }
      });

  /// getStorageKeys — every key this (bot, account) pair holds.
  Future<List<String>> getKeys({required int accountSlot}) => _guard(() async {
    final result = await _invoke('getStorageKeys', const {}, accountSlot);
    if (result is! List) return const [];
    return [
      for (final key in result)
        if (key is String) key,
    ];
  });
}
