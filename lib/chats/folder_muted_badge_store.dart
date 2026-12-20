//
//  folder_muted_badge_store.dart
//
//  Per-folder "hide muted unread badge" display preference on this device.
//
//  This is a client-side badge preference, NOT Telegram's `exclude_muted`
//  folder flag: `exclude_muted` removes muted chats from the folder entirely,
//  while this switch keeps them visible but stops them counting toward the
//  folder tab's unread-chat badge. It therefore lives in this app's preference
//  store, never in the folder draft sent to TDLib.
//
//  Keyed by the stable Telegram user id as well as the folder id, because
//  folder ids are account-scoped — the same shape as the local folder order.
//

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FolderMutedBadgeStore extends ChangeNotifier {
  FolderMutedBadgeStore();

  /// The app-wide store; the chat list model and the folder editor share it.
  static final FolderMutedBadgeStore shared = FolderMutedBadgeStore();

  static const String _prefix = 'mithka.folderBadge.hideMutedUnread.v1.user';

  SharedPreferences? _prefs;
  final Map<String, bool> _cache = {};

  void initialize(SharedPreferences prefs) {
    _prefs = prefs;
  }

  static String _key(int userId, int folderId) =>
      '$_prefix$userId.folder$folderId';

  /// Whether muted chats are excluded from [folderId]'s unread-chat badge for
  /// [userId]. Defaults to false (muted chats count), the historical behavior.
  bool hidesMutedUnread(int? userId, int folderId) {
    if (userId == null) return false;
    final key = _key(userId, folderId);
    final cached = _cache[key];
    if (cached != null) return cached;
    final prefs = _prefs;
    if (prefs == null) return false;
    final stored = prefs.getBool(key) ?? false;
    _cache[key] = stored;
    return stored;
  }

  /// Remembers the choice for this account's folder and notifies listeners so
  /// the chat list re-counts the badge without waiting for a server update.
  Future<void> setHidesMutedUnread(
    int? userId,
    int folderId,
    bool value,
  ) async {
    if (userId == null) return;
    if (hidesMutedUnread(userId, folderId) == value) return;
    final key = _key(userId, folderId);
    _cache[key] = value;
    notifyListeners();
    if (value) {
      await _prefs?.setBool(key, true);
    } else {
      await _prefs?.remove(key);
    }
  }

  @visibleForTesting
  void clearForTesting() {
    _cache.clear();
  }
}
