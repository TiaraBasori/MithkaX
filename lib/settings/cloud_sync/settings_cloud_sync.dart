//
//  settings_cloud_sync.dart
//
//  Backs the fork's appearance/behavior settings up to Telegram's own
//  Mini-App CloudStorage (reference: exteraless CloudSettingsHelper) and
//  restores them on another device. The payload is a versioned, chunked,
//  commit-marker-last document: every chunk lands before the metadata keys,
//  and readers treat the chunk-count key as the only commit signal, so an
//  interrupted upload can never restore a truncated payload.
//
//  Security: the synced scope is an explicit WHITELIST of ThemeController
//  appearance/behavior preferences. API keys, tokens, passcode hashes, proxy
//  credentials and account secrets live in other controllers and are
//  structurally absent — nothing outside the whitelist is ever read. The
//  gzip+base64 layer is ENCODING, not encryption: Telegram's servers see the
//  bytes, which is why the whitelist carries no secret material.
//

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../chat/messages/message_double_tap_action.dart';
import '../../chat/messages/quick_reaction_choice.dart';
import '../../tdlib/td_client.dart';
import '../../theme/message_bubble_background.dart';
import '../../theme/theme_controller.dart';
import 'cloud_storage_client.dart';

/// The value shapes a whitelisted preference may carry. Restore validates
/// every entry against its declared type before applying it, so a bool can
/// never come back as a string.
enum SettingsSyncValueType { boolean, integer, real, text, textList }

/// One whitelisted preference: its stable storage key, its value type, and
/// the ThemeController getter/setter pair that reads and applies it. Going
/// through the controller's own accessors keeps per-account scoping and
/// persistence in one place instead of duplicating its parsing logic.
class SettingsSyncEntry {
  const SettingsSyncEntry({
    required this.key,
    required this.type,
    required this.collect,
    required this.apply,
    this.validValues,
  });

  final String key;
  final SettingsSyncValueType type;

  /// Reads the current value through the controller's getter.
  final Object? Function(ThemeController theme) collect;

  /// Applies a validated value through the controller's setter, which
  /// persists it and notifies listeners so the UI updates live.
  final FutureOr<void> Function(ThemeController theme, Object value) apply;

  /// For enum-name text values: the only spellings restore accepts.
  final Set<String>? validValues;
}

SettingsSyncEntry _boolEntry(
  String key,
  bool Function(ThemeController) read,
  void Function(ThemeController, bool) write,
) => SettingsSyncEntry(
  key: key,
  type: SettingsSyncValueType.boolean,
  collect: read,
  apply: (theme, value) => write(theme, value as bool),
);

SettingsSyncEntry _enumEntry<T extends Enum>(
  String key,
  List<T> values,
  T Function(ThemeController) read,
  void Function(ThemeController, T) write,
) => SettingsSyncEntry(
  key: key,
  type: SettingsSyncValueType.text,
  validValues: {for (final value in values) value.name},
  collect: (theme) => read(theme).name,
  apply: (theme, value) {
    final match = values.where((v) => v.name == value).firstOrNull;
    if (match != null) write(theme, match);
  },
);

/// The synced scope. Every entry is a UI preference of ThemeController; the
/// sensitive material (AI API keys, proxy credentials, passcode hashes,
/// session tokens) lives in other controllers and is never read here.
/// Device-local state is deliberately left out too: installed cloud themes
/// and custom bubble images reference account-scoped caches / local files,
/// font selections reference fonts downloaded on this device, and the
/// per-account-theming switch is a local scoping policy.
final List<SettingsSyncEntry> kSettingsSyncWhitelist = [
  // Appearance.
  _enumEntry(
    'appearanceMode',
    AppearanceMode.values,
    (t) => t.mode,
    (t, v) => t.mode = v,
  ),
  SettingsSyncEntry(
    key: 'brandColor',
    type: SettingsSyncValueType.integer,
    collect: (t) => t.brandColor.toARGB32(),
    apply: (t, v) => t.brandColor = Color(v as int),
  ),
  _boolEntry(
    'appearanceThemingEnabled',
    (t) => t.themingEnabled,
    (t, v) => t.themingEnabled = v,
  ),
  _boolEntry(
    'messageBubblesEnabled.v1',
    (t) => t.messageBubblesEnabled,
    (t, v) => t.messageBubblesEnabled = v,
  ),
  _enumEntry(
    'messageBubbleBackground.v1',
    MessageBubbleBackground.values,
    (t) => t.messageBubbleBackground,
    (t, v) => t.messageBubbleBackground = v,
  ),
  _enumEntry(
    'messageBubbleApplicationScope.v1',
    MessageBubbleApplicationScope.values,
    (t) => t.messageBubbleApplicationScope,
    (t, v) => t.messageBubbleApplicationScope = v,
  ),
  SettingsSyncEntry(
    key: 'fontScale',
    type: SettingsSyncValueType.real,
    collect: (t) => t.fontScale,
    // The async setter persists immediately instead of riding the drag
    // debounce, so a restore is durable before it reports success.
    apply: (t, v) => t.setFontScale(v as double),
  ),
  SettingsSyncEntry(
    key: 'interfaceScale',
    type: SettingsSyncValueType.real,
    // The getter reports the squared presentation value and the setter
    // accepts it back, so the round trip stays consistent.
    collect: (t) => t.interfaceScale,
    apply: (t, v) => t.interfaceScale = v as double,
  ),
  _boolEntry(
    'circularGroupAvatars',
    (t) => t.circularGroupAvatars,
    (t, v) => t.circularGroupAvatars = v,
  ),
  _boolEntry(
    'animateAvatars',
    (t) => t.animateAvatars,
    (t, v) => t.animateAvatars = v,
  ),
  _boolEntry(
    'animateStatusEmoji',
    (t) => t.animateStatusEmoji,
    (t, v) => t.animateStatusEmoji = v,
  ),
  // Chat view.
  _enumEntry(
    'channelBottomBarMode.v1',
    ChannelBottomBarMode.values,
    (t) => t.channelBottomBarMode,
    (t, v) => t.channelBottomBarMode = v,
  ),
  _enumEntry(
    'doubleTapAction.incoming.v1',
    MessageDoubleTapAction.values,
    (t) => t.doubleTapIncoming,
    (t, v) => t.doubleTapIncoming = v,
  ),
  _enumEntry(
    'doubleTapAction.outgoing.v1',
    MessageDoubleTapAction.values,
    (t) => t.doubleTapOutgoing,
    (t, v) => t.doubleTapOutgoing = v,
  ),
  _boolEntry(
    'avatarOnlineStatus.v1',
    (t) => t.showAvatarOnlineStatus,
    (t, v) => t.showAvatarOnlineStatus = v,
  ),
  _boolEntry(
    'avatarPreviewMenu.v1',
    (t) => t.avatarPreviewMenuEnabled,
    (t, v) => t.avatarPreviewMenuEnabled = v,
  ),
  _boolEntry(
    'showChannelPostStats.v1',
    (t) => t.showChannelPostStats,
    (t, v) => t.showChannelPostStats = v,
  ),
  _boolEntry(
    'showMessageMetaIndicators',
    (t) => t.showMessageMetaIndicators,
    (t, v) => t.showMessageMetaIndicators = v,
  ),
  _boolEntry(
    'alwaysShowMessageTime',
    (t) => t.alwaysShowMessageTime,
    (t, v) => t.alwaysShowMessageTime = v,
  ),
  _enumEntry(
    'mobileMessageActionMenuStyle.v1',
    MobileMessageActionMenuStyle.values,
    (t) => t.mobileMessageActionMenuStyle,
    (t, v) => t.mobileMessageActionMenuStyle = v,
  ),
  _enumEntry(
    'senderNameReadabilityMode.v1',
    SenderNameReadabilityMode.values,
    (t) => t.senderNameReadabilityMode,
    (t, v) => t.senderNameReadabilityMode = v,
  ),
  _boolEntry(
    'replyQuoteSenderStyle',
    (t) => t.replyQuoteSenderStyle,
    (t, v) => t.replyQuoteSenderStyle = v,
  ),
  SettingsSyncEntry(
    key: 'stickerMediaSize',
    type: SettingsSyncValueType.real,
    collect: (t) => t.stickerMediaSize,
    apply: (t, v) => t.stickerMediaSize = v as double,
  ),
  _boolEntry(
    'groupImageMessages',
    (t) => t.groupImageMessages,
    (t, v) => t.groupImageMessages = v,
  ),
  _boolEntry(
    'wideChannelPosts',
    (t) => t.wideChannelPosts,
    (t, v) => t.wideChannelPosts = v,
  ),
  _boolEntry('simpleMode', (t) => t.simpleMode, (t, v) => t.simpleMode = v),
  _boolEntry(
    'hideChatContextPane',
    (t) => t.hideChatContextPane,
    (t, v) => t.hideChatContextPane = v,
  ),
  // Chat list.
  _enumEntry(
    'chatFolderDisplayMode',
    ChatFolderDisplayMode.values,
    (t) => t.chatFolderDisplayMode,
    (t, v) => t.chatFolderDisplayMode = v,
  ),
  _enumEntry(
    'chatListSwipeMode.v1',
    ChatListSwipeMode.values,
    (t) => t.chatListSwipeMode,
    (t, v) => t.chatListSwipeMode = v,
  ),
  _boolEntry(
    'showChatListSearch',
    (t) => t.showChatListSearch,
    (t, v) => t.showChatListSearch = v,
  ),
  _boolEntry(
    'hideSidebarPhone',
    (t) => t.hideSidebarPhone,
    (t, v) => t.hideSidebarPhone = v,
  ),
  _boolEntry(
    'showMemberTags',
    (t) => t.showMemberTags,
    (t, v) => t.showMemberTags = v,
  ),
  _boolEntry(
    'showPlainMemberRoleTags',
    (t) => t.showPlainMemberRoleTags,
    (t, v) => t.showPlainMemberRoleTags = v,
  ),
  _enumEntry(
    'chatListNameColorAudience.v1',
    NameColorAudience.values,
    (t) => t.chatListNameColorAudience,
    (t, v) => t.chatListNameColorAudience = v,
  ),
  _enumEntry(
    'chatNameColorAudience.v1',
    NameColorAudience.values,
    (t) => t.chatNameColorAudience,
    (t, v) => t.chatNameColorAudience = v,
  ),
  _enumEntry(
    'chatListStatusEmojiMode.v1',
    StatusEmojiDisplayMode.values,
    (t) => t.chatListStatusEmojiMode,
    (t, v) => t.chatListStatusEmojiMode = v,
  ),
  _enumEntry(
    'chatStatusEmojiMode.v1',
    StatusEmojiDisplayMode.values,
    (t) => t.chatStatusEmojiMode,
    (t, v) => t.chatStatusEmojiMode = v,
  ),
  _enumEntry(
    'archivedChatsDisplayMode',
    ArchivedChatsDisplayMode.values,
    (t) => t.archivedChatsDisplayMode,
    (t, v) => t.archivedChatsDisplayMode = v,
  ),
  _enumEntry(
    'unreadBadgeMode',
    UnreadBadgeMode.values,
    (t) => t.unreadBadgeMode,
    (t, v) => t.unreadBadgeMode = v,
  ),
  _enumEntry(
    'unreadBadgeOverflowMode',
    UnreadBadgeOverflowMode.values,
    (t) => t.unreadBadgeOverflowMode,
    (t, v) => t.unreadBadgeOverflowMode = v,
  ),
  _boolEntry(
    'roundUnreadCounts',
    (t) => t.roundUnreadCounts,
    (t, v) => t.roundUnreadCounts = v,
  ),
  _boolEntry(
    'restoreLastFolderOnLaunch',
    (t) => t.restoreLastFolderOnLaunch,
    (t, v) => t.restoreLastFolderOnLaunch = v,
  ),
  _boolEntry(
    'showFolderUnreadBadges',
    (t) => t.showFolderUnreadBadges,
    (t, v) => t.showFolderUnreadBadges = v,
  ),
  _boolEntry(
    'hideAllChatsFolder',
    (t) => t.hideAllChatsFolder,
    (t, v) => t.hideAllChatsFolder = v,
  ),
  // Behavior.
  _boolEntry('enterToSend', (t) => t.enterToSend, (t, v) => t.enterToSend = v),
  _boolEntry(
    'openChatsAtLatest',
    (t) => t.openChatsAtLatest,
    (t, v) => t.openChatsAtLatest = v,
  ),
  _enumEntry(
    'linkOpenMode.v1',
    LinkOpenMode.values,
    (t) => t.linkOpenMode,
    (t, v) => t.linkOpenMode = v,
  ),
  _boolEntry(
    'showSavedMessagesIdentity',
    (t) => t.showSavedMessagesIdentity,
    (t, v) => t.showSavedMessagesIdentity = v,
  ),
  _boolEntry(
    'preserveSenderWhenRepeating',
    (t) => t.preserveSenderWhenRepeating,
    (t, v) => t.preserveSenderWhenRepeating = v,
  ),
  _boolEntry(
    'forwardRichMarkdown',
    (t) => t.forwardRichMarkdown,
    (t, v) => t.forwardRichMarkdown = v,
  ),
  _boolEntry(
    'mediaMetadataEnabled',
    (t) => t.mediaMetadataEnabled,
    (t, v) => t.mediaMetadataEnabled = v,
  ),
  _boolEntry(
    'panguOnReceive',
    (t) => t.panguOnReceive,
    (t, v) => t.panguOnReceive = v,
  ),
  _boolEntry('panguOnSend', (t) => t.panguOnSend, (t, v) => t.panguOnSend = v),
  _boolEntry('panguOnEdit', (t) => t.panguOnEdit, (t, v) => t.panguOnEdit = v),
  _boolEntry(
    'quickRepliesEnabled',
    (t) => t.quickRepliesEnabled,
    (t, v) => t.quickRepliesEnabled = v,
  ),
  SettingsSyncEntry(
    key: 'quickReactions',
    type: SettingsSyncValueType.textList,
    collect: (t) => [for (final r in t.quickReactions) r.storageValue],
    apply: (t, v) {
      final choices = (v as List)
          .whereType<String>()
          .map(QuickReactionChoice.fromStorage)
          .whereType<QuickReactionChoice>();
      t.setQuickReactions(choices);
    },
  ),
  _boolEntry(
    'hideBlockedUserMessages',
    (t) => t.hideBlockedUserMessages,
    (t, v) => t.hideBlockedUserMessages = v,
  ),
  _boolEntry(
    'autoRevealRestrictedMedia',
    (t) => t.autoRevealRestrictedMedia,
    (t, v) => t.autoRevealRestrictedMedia = v,
  ),
  _boolEntry(
    'hideBottomBar',
    (t) => t.hideBottomBar,
    (t, v) => t.hideBottomBar = v,
  ),
  _boolEntry(
    'liquidGlassBottomBar',
    (t) => t.liquidGlassBottomBar,
    (t, v) => t.liquidGlassBottomBar = v,
  ),
  _boolEntry(
    'showChannelsTab',
    (t) => t.showChannelsTab,
    (t, v) => t.showChannelsTab = v,
  ),
  _boolEntry(
    'showContactsTab',
    (t) => t.showContactsTab,
    (t, v) => t.showContactsTab = v,
  ),
  _boolEntry(
    'showMomentsTab',
    (t) => t.showMomentsTab,
    (t, v) => t.showMomentsTab = v,
  ),
  _boolEntry(
    'showShortVideos',
    (t) => t.showShortVideos,
    (t, v) => t.showShortVideos = v,
  ),
  _boolEntry(
    'communitiesEnabled',
    (t) => t.communitiesEnabled,
    (t, v) => t.communitiesEnabled = v,
  ),
  _boolEntry(
    'saveCapturedPhotosToAlbum',
    (t) => t.saveCapturedPhotosToAlbum,
    (t, v) => t.saveCapturedPhotosToAlbum = v,
  ),
  _boolEntry(
    'useSystemPhotoPicker',
    (t) => t.useSystemPhotoPicker,
    (t, v) => t.useSystemPhotoPicker = v,
  ),
];

/// The payload encoding this version writes and the only one it restores.
const String kSettingsSyncEncoding = 'gzip_base64_v1';

/// Chunk-count / commit key. Readers trust it as the only commit signal.
const String kSettingsSyncCountKey = 'mithkax_settings';
const String kSettingsSyncUpdatedAtKey = 'mithkax_settings_updated_at';
const String kSettingsSyncEncodingKey = 'mithkax_settings_encoding';
const String kSettingsSyncKeyPrefix = 'mithkax_settings';

/// Values stay under the 4096-char CloudStorage cap with headroom.
const int kSettingsSyncChunkSize = 3000;

String settingsSyncChunkKey(int index) => '${kSettingsSyncKeyPrefix}_$index';

/// Splits the encoded payload into ≤[kSettingsSyncChunkSize]-char chunks.
List<String> chunkSettingsPayload(String encoded) => [
  for (var start = 0; start < encoded.length; start += kSettingsSyncChunkSize)
    encoded.substring(
      start,
      (start + kSettingsSyncChunkSize).clamp(0, encoded.length),
    ),
];

/// JSON → gzip → base64 (no line wraps). Top-level so it runs in a compute
/// isolate: a large settings dump never janks the UI thread. This is
/// encoding, not encryption — the whitelist keeps secrets out of the bytes.
String encodeSettingsPayload(Map<String, Object?> settings) {
  final json = utf8.encode(jsonEncode(settings));
  return base64.encode(gzip.encode(json));
}

/// base64 → gunzip → JSON. Returns null on any malformed input so a corrupt
/// or truncated payload is rejected instead of half-applied.
Map<String, Object?>? decodeSettingsPayload(String encoded) {
  try {
    final json = utf8.decode(gzip.decode(base64.decode(encoded)));
    final decoded = jsonDecode(json);
    return decoded is Map<String, Object?> ? decoded : null;
  } catch (_) {
    return null;
  }
}

/// Which operation a busy controller is running, so the page can spin the
/// matching row.
enum SettingsCloudSyncOperation { sync, restore, delete, fetch }

/// Settings backup controller. A process-wide singleton: auto-sync follows
/// the primary engine's ThemeController even while the page is closed, and
/// desktop child windows reuse it through their proxied TDLib transport.
class SettingsCloudSync extends ChangeNotifier {
  SettingsCloudSync({
    TdClient? client,
    CloudStorageClient? storage,
    this.autoSyncDebounce = const Duration(milliseconds: 1200),
  }) : _tdClient = client ?? TdClient.shared,
       _storage = storage ?? CloudStorageClient(client: client);

  static final SettingsCloudSync shared = SettingsCloudSync();

  static const String autoSyncPreferenceKey = 'mithkax.cloudSync.autoSync.v1';
  static const String localSyncedAtPreferenceKey =
      'mithkax.cloudSync.localSyncedAt.v1';

  final TdClient _tdClient;
  final CloudStorageClient _storage;

  /// Burst window before an auto-sync upload. Injectable so tests do not
  /// wait the production 1200 ms.
  final Duration autoSyncDebounce;

  SharedPreferences? _prefs;
  ThemeController? _theme;
  bool _autoSync = false;
  int? _localSyncedAt;
  int? _cloudSyncedAt;

  /// Null until a fetch answers: unknown is not "no backup".
  bool? _hasCloudBackup;
  SettingsCloudSyncOperation? _operation;
  Object? _lastError;
  Timer? _debounce;
  bool _applyingRestore = false;
  bool _disposed = false;

  bool get autoSync => _autoSync;
  bool get busy => _operation != null;
  SettingsCloudSyncOperation? get operation => _operation;
  Object? get lastError => _lastError;
  bool? get hasCloudBackup => _hasCloudBackup;

  DateTime? get localSyncedDate => _localSyncedAt == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(_localSyncedAt!);
  DateTime? get cloudSyncedDate => _cloudSyncedAt == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(_cloudSyncedAt!);

  /// Reads the persisted toggle and local sync stamp. Idempotent.
  void initialize(SharedPreferences prefs) {
    _prefs = prefs;
    _autoSync = prefs.getBool(autoSyncPreferenceKey) ?? false;
    final stored = prefs.getInt(localSyncedAtPreferenceKey);
    _localSyncedAt = stored != null && stored > 0 ? stored : null;
  }

  /// Follows the primary engine's appearance controller. Re-attaching on a
  /// desktop settings reload drops the retired instance's subscription.
  /// This is the OWNING attachment: auto-sync uploads follow this theme.
  void attachTheme(ThemeController theme) {
    if (_theme == theme) return;
    _theme?.removeListener(_onThemeChanged);
    _theme = theme;
    theme.addListener(_onThemeChanged);
  }

  /// Fallback for a surface whose engine never called [attachTheme] (a
  /// desktop child window): manual sync/restore read this theme, but auto
  /// sync stays owned by the primary engine so two engines never upload the
  /// same change twice.
  void ensureThemeAttached(ThemeController theme) {
    _theme ??= theme;
  }

  void detachTheme() {
    _theme?.removeListener(_onThemeChanged);
    _theme = null;
  }

  void _onThemeChanged() {
    if (_disposed || !_autoSync || busy || _applyingRestore) return;
    _debounce?.cancel();
    _debounce = Timer(autoSyncDebounce, () {
      if (_disposed || !_autoSync || busy || _applyingRestore) return;
      // Last-writer-wins: a failed auto upload keeps the error for the page
      // to surface; the next change retries.
      unawaited(
        syncToCloud().catchError((Object error) {
          _lastError = error;
          notifyListeners();
        }),
      );
    });
  }

  Future<void> setAutoSync(bool value) async {
    if (_autoSync == value) return;
    _autoSync = value;
    await _prefs?.setBool(autoSyncPreferenceKey, value);
    if (!value) _debounce?.cancel();
    notifyListeners();
  }

  /// Collects the whitelisted values through the controller's getters.
  /// Nothing outside the whitelist is read, so planted secrets in the same
  /// preference store can never ride along.
  Map<String, Object?> collectSettings() {
    final theme = _theme;
    if (theme == null) {
      throw const CloudStorageException(
        'cloudSyncErrorNoAccount',
        detail: 'no ThemeController attached',
      );
    }
    return {
      for (final entry in kSettingsSyncWhitelist)
        entry.key: ?entry.collect(theme),
    };
  }

  bool _begin(SettingsCloudSyncOperation operation) {
    if (_disposed || busy) return false;
    _operation = operation;
    _lastError = null;
    notifyListeners();
    return true;
  }

  void _end() {
    _operation = null;
    notifyListeners();
  }

  /// Uploads the current settings. All chunks land before the metadata keys;
  /// the chunk-count key is written last as the commit marker.
  Future<void> syncToCloud() async {
    if (!_begin(SettingsCloudSyncOperation.sync)) return;
    try {
      final slot = _tdClient.activeSlot;
      final settings = collectSettings();
      final encoded = await compute(encodeSettingsPayload, settings);
      final chunks = chunkSettingsPayload(encoded);
      // The 1024-key cap is per (bot, account): foreign keys plus this
      // backup's chunks and three metadata keys must fit.
      final existing = await _storage.getKeys(accountSlot: slot);
      final foreign = existing
          .where((key) => !key.startsWith(kSettingsSyncKeyPrefix))
          .length;
      if (foreign + chunks.length + 3 > CloudStorageClient.maxKeysPerAccount) {
        throw const CloudStorageException(
          'cloudSyncErrorTooLarge',
          detail: 'cloud storage key cap would be exceeded',
        );
      }
      for (var index = 0; index < chunks.length; index++) {
        await _storage.saveValue(
          settingsSyncChunkKey(index),
          chunks[index],
          accountSlot: slot,
        );
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      await _storage.saveValue(
        kSettingsSyncEncodingKey,
        kSettingsSyncEncoding,
        accountSlot: slot,
      );
      await _storage.saveValue(
        kSettingsSyncUpdatedAtKey,
        '$now',
        accountSlot: slot,
      );
      // Commit marker last: a reader that sees it can trust every chunk.
      await _storage.saveValue(
        kSettingsSyncCountKey,
        '${chunks.length}',
        accountSlot: slot,
      );
      _localSyncedAt = now;
      _cloudSyncedAt = now;
      _hasCloudBackup = true;
      await _prefs?.setInt(localSyncedAtPreferenceKey, now);
    } catch (error) {
      _lastError = error;
      rethrow;
    } finally {
      _end();
    }
  }

  /// Restores the cloud backup over the local settings. Throws a
  /// [CloudStorageException] with `cloudSyncErrorNoBackup` when no committed
  /// backup exists (an interrupted upload never restores garbage), and
  /// `cloudSyncErrorCorrupt` when the payload fails validation.
  Future<void> restoreFromCloud() async {
    if (!_begin(SettingsCloudSyncOperation.restore)) return;
    try {
      final slot = _tdClient.activeSlot;
      final meta = await _storage.getValues([
        kSettingsSyncCountKey,
        kSettingsSyncEncodingKey,
        kSettingsSyncUpdatedAtKey,
      ], accountSlot: slot);
      final count = int.tryParse(meta[kSettingsSyncCountKey] ?? '');
      if (count == null || count <= 0) {
        throw const CloudStorageException('cloudSyncErrorNoBackup');
      }
      if (meta[kSettingsSyncEncodingKey] != kSettingsSyncEncoding) {
        throw CloudStorageException(
          'cloudSyncErrorCorrupt',
          detail: 'unknown encoding ${meta[kSettingsSyncEncodingKey]}',
        );
      }
      final chunkKeys = [
        for (var index = 0; index < count; index++) settingsSyncChunkKey(index),
      ];
      final values = await _storage.getValues(chunkKeys, accountSlot: slot);
      final buffer = StringBuffer();
      for (final key in chunkKeys) {
        final chunk = values[key];
        if (chunk == null) {
          throw CloudStorageException(
            'cloudSyncErrorCorrupt',
            detail: 'missing chunk $key',
          );
        }
        buffer.write(chunk);
      }
      final settings = await compute(decodeSettingsPayload, buffer.toString());
      if (settings == null) {
        throw const CloudStorageException(
          'cloudSyncErrorCorrupt',
          detail: 'payload failed gzip/base64/JSON validation',
        );
      }
      final theme = _theme;
      if (theme == null) {
        throw const CloudStorageException(
          'cloudSyncErrorNoAccount',
          detail: 'no ThemeController attached',
        );
      }
      // Applying through the setters notifies listeners; suppress the
      // auto-sync echo so a restore does not immediately re-upload itself.
      _applyingRestore = true;
      try {
        for (final entry in kSettingsSyncWhitelist) {
          final value = settings[entry.key];
          if (!_matchesType(entry, value)) continue;
          await entry.apply(theme, value!);
        }
      } finally {
        _applyingRestore = false;
      }
      final updatedAt = int.tryParse(meta[kSettingsSyncUpdatedAtKey] ?? '');
      _cloudSyncedAt = updatedAt != null && updatedAt > 0 ? updatedAt : null;
      _hasCloudBackup = true;
    } catch (error) {
      _lastError = error;
      rethrow;
    } finally {
      _end();
    }
  }

  /// Type gate for restore: unknown keys are never applied, and a value of
  /// the wrong shape (a bool stored as a string, a non-string list item) is
  /// skipped instead of corrupting the preference.
  bool _matchesType(SettingsSyncEntry entry, Object? value) {
    if (value == null) return false;
    switch (entry.type) {
      case SettingsSyncValueType.boolean:
        return value is bool;
      case SettingsSyncValueType.integer:
        return value is int;
      case SettingsSyncValueType.real:
        return value is double && value.isFinite;
      case SettingsSyncValueType.text:
        if (value is! String) return false;
        final valid = entry.validValues;
        return valid == null || valid.contains(value);
      case SettingsSyncValueType.textList:
        return value is List && value.every((item) => item is String);
    }
  }

  /// Removes every `mithkax_settings*` key and nothing else.
  Future<void> deleteCloudBackup() async {
    if (!_begin(SettingsCloudSyncOperation.delete)) return;
    try {
      final slot = _tdClient.activeSlot;
      final keys = await _storage.getKeys(accountSlot: slot);
      final ours = keys
          .where((key) => key.startsWith(kSettingsSyncKeyPrefix))
          .toList();
      await _storage.deleteValues(ours, accountSlot: slot);
      _cloudSyncedAt = null;
      _hasCloudBackup = false;
    } catch (error) {
      _lastError = error;
      rethrow;
    } finally {
      _end();
    }
  }

  /// Reads the cloud backup's commit marker and timestamp so the page can
  /// enable restore and show the cloud date. A failed fetch leaves the
  /// state unknown rather than claiming "no backup".
  Future<void> fetchCloudSyncedDate() async {
    if (!_begin(SettingsCloudSyncOperation.fetch)) return;
    try {
      final slot = _tdClient.activeSlot;
      final meta = await _storage.getValues([
        kSettingsSyncCountKey,
        kSettingsSyncUpdatedAtKey,
      ], accountSlot: slot);
      final count = int.tryParse(meta[kSettingsSyncCountKey] ?? '');
      if (count == null || count <= 0) {
        _hasCloudBackup = false;
        _cloudSyncedAt = null;
      } else {
        _hasCloudBackup = true;
        final updatedAt = int.tryParse(meta[kSettingsSyncUpdatedAtKey] ?? '');
        _cloudSyncedAt = updatedAt != null && updatedAt > 0 ? updatedAt : null;
      }
    } catch (error) {
      _lastError = error;
      rethrow;
    } finally {
      _end();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    detachTheme();
    super.dispose();
  }
}
