//
//  filter_rule_pack_store.dart
//
//  Downloads message-filter rule packs from the @mithka_metadata channel
//  (#filtersv1) and feeds the enabled packs' rules into KeywordBlocker.
//  Mirrors the emoji font catalog's cache/offline shape: an on-disk catalog
//  cache keeps the last manifest for offline starts, rule files are verified
//  against the catalog byte size, and the enabled set defaults to NONE — the
//  runtime switches are off until the user turns a pack on. Manual keywords
//  stay separate: the union is pushed through KeywordBlocker.setPackRules,
//  never into spamBlockKeywords.
//

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'filter_rule_channel_source.dart';
import 'keyword_blocker.dart';

class FilterRulePackStore extends ChangeNotifier {
  FilterRulePackStore();

  static final FilterRulePackStore shared = FilterRulePackStore();

  static const _enabledKey = 'filterRulePacks.enabled';
  static const cacheDirectoryName = 'filter_rule_packs_v2';

  /// Pluggable channel source; production shares one instance so the channel
  /// chat id resolves once per process. Tests inject a fake.
  @visibleForTesting
  FilterRuleChannelSource? debugChannelSource;
  final FilterRuleChannelSource _channelSource = FilterRuleChannelSource();

  SharedPreferences? _prefs;
  Set<String> _enabled = <String>{};
  List<FilterRulePack> _packs = const [];
  bool _catalogLoaded = false;
  bool _loadingCatalog = false;
  bool _catalogError = false;
  int? _channelLastChatId;

  /// Packs whose silent restore download is in flight, so overlapping
  /// catalog adoptions (cache path + fetch path, initialize + loadCatalog)
  /// never double-download the same rule file.
  final Set<String> _restoringPackIds = {};

  Set<String> get enabledPackIds => Set.unmodifiable(_enabled);
  int get enabledCount => _enabled.length;
  List<FilterRulePack> get packs => List.unmodifiable(_packs);
  bool get catalogLoaded => _catalogLoaded;
  bool get loadingCatalog => _loadingCatalog;
  bool get hasCatalogError => _catalogError;
  bool isEnabled(String id) => _enabled.contains(id);

  /// Seeds the enabled set from preferences and re-derives the pack rules from
  /// the enabled packs' cached files, pushing them into KeywordBlocker. The
  /// default is none enabled, so a fresh install applies no pack rules.
  ///
  /// Legacy per-category ids migrate onto the two consolidated packs: any
  /// `targeted-*` becomes pack1, any `broad-*` becomes pack2, unioned with
  /// whatever pack1/pack2 choice already exists.
  void initialize(SharedPreferences prefs) {
    _prefs = prefs;
    final stored = (prefs.getStringList(_enabledKey) ?? const []).toSet();
    final migrated = <String>{
      for (final id in stored)
        if (id.startsWith('targeted-'))
          'pack1'
        else if (id.startsWith('broad-'))
          'pack2'
        else
          id,
    };
    _enabled = migrated;
    if (!setEquals(migrated, stored)) {
      unawaited(prefs.setStringList(_enabledKey, migrated.toList()..sort()));
    }
    notifyListeners();
    unawaited(syncPackRules());
    // Migrated ids may point at packs whose rule file the fresh v2 cache
    // does not hold yet; restore them as soon as the catalog is known.
    unawaited(_restoreEnabledPackRules());
  }

  /// Loads the catalog: on-disk cache first, then the channel, falling back to
  /// the cache when the channel is unreachable (offline). [forceRefresh] skips
  /// the cache read and re-fetches from the channel.
  Future<void> loadCatalog({bool forceRefresh = false}) async {
    if (_loadingCatalog) return;
    _loadingCatalog = true;
    _catalogError = false;
    notifyListeners();
    try {
      final cacheFile = await _catalogCacheFile();
      if (!forceRefresh && await cacheFile.exists()) {
        final cached = await _readCachedPacks(cacheFile);
        if (cached != null && cached.isNotEmpty) {
          _adoptPacks(cached);
          return;
        }
      }
      final fetched = await (debugChannelSource ?? _channelSource)
          .fetchCatalog();
      if (fetched == null || fetched.isEmpty) {
        if (await cacheFile.exists()) {
          final cached = await _readCachedPacks(cacheFile);
          if (cached != null && cached.isNotEmpty) {
            _adoptPacks(cached);
            return;
          }
        }
        _catalogError = true;
        _catalogLoaded = true;
        return;
      }
      _adoptPacks(fetched);
      await _writeCachedPacks(cacheFile, fetched);
    } catch (error) {
      debugPrint(
        '[filter_rule_pack_store] catalog load failed '
        'type=${error.runtimeType}',
      );
      _catalogError = true;
      _catalogLoaded = true;
    } finally {
      _loadingCatalog = false;
      notifyListeners();
    }
  }

  void _adoptPacks(List<FilterRulePack> packs) {
    _packs = packs;
    _channelLastChatId = packs.first.chatId;
    _catalogLoaded = true;
    unawaited(_restoreEnabledPackRules());
  }

  /// Silently downloads the rule file of every ENABLED pack whose cached
  /// file is missing or fails verification, then re-syncs the union. This is
  /// the migration repair: legacy ids become pack1/pack2 while the fresh v2
  /// cache holds no rule file, and the pack must keep filtering without a
  /// manual re-toggle. Runs on every catalog adoption (cache and fetch path)
  /// and on initialize. No progress UI, no toast; a failed download leaves
  /// the pack enabled and retries on the next catalog load.
  Future<void> _restoreEnabledPackRules() async {
    var restored = false;
    for (final id in _enabled.toList()) {
      if (_restoringPackIds.contains(id)) continue;
      final pack = _packById(id);
      if (pack == null) continue;
      final dir = await _cacheDir();
      final file = File('${dir.path}/$id.txt');
      if (await _verifyRuleFile(pack, file)) continue;
      _restoringPackIds.add(id);
      try {
        if (await _ensurePackDownloaded(pack)) restored = true;
      } catch (_) {
        // A failed restore never disables the pack; the next catalog load
        // retries it.
      } finally {
        _restoringPackIds.remove(id);
      }
    }
    if (restored) {
      await syncPackRules();
      notifyListeners();
    }
  }

  /// Enables or disables a pack. Enabling downloads and caches its rule file
  /// first (only then is the choice persisted), so an enabled pack always has
  /// rules on disk; a failed download leaves the pack off and returns false.
  /// Disabling drops the pack from the union immediately.
  Future<bool> setPackEnabled(
    String id,
    bool enabled, {
    void Function(double progress)? onProgress,
  }) async {
    if (enabled) {
      final pack = _packById(id);
      if (pack == null) return false;
      final downloaded = await _ensurePackDownloaded(
        pack,
        onProgress: onProgress,
      );
      if (!downloaded) return false;
      if (_enabled.contains(id)) {
        await syncPackRules();
        return true;
      }
      _enabled = {..._enabled, id};
    } else {
      if (!_enabled.contains(id)) return true;
      _enabled = {..._enabled}..remove(id);
    }
    await _prefs?.setStringList(_enabledKey, _enabled.toList()..sort());
    notifyListeners();
    await syncPackRules();
    return true;
  }

  /// Re-derives the deduped union of the enabled packs' cached rule files and
  /// pushes it into KeywordBlocker. Manual keywords are untouched.
  Future<void> syncPackRules() async {
    final rules = await _collectPackRules();
    KeywordBlocker.shared.setPackRules(rules);
  }

  FilterRulePack? _packById(String id) {
    for (final pack in _packs) {
      if (pack.id == id) return pack;
    }
    return null;
  }

  Future<List<String>> _collectPackRules() async {
    final dir = await _cacheDir();
    final seen = <String>{};
    final out = <String>[];
    for (final id in _enabled) {
      final file = File('${dir.path}/$id.txt');
      if (!await file.exists()) continue;
      final String body;
      try {
        body = await file.readAsString();
      } catch (_) {
        continue;
      }
      for (final rule in parseRules(body)) {
        if (seen.add(rule)) out.add(rule);
      }
    }
    return out;
  }

  /// One rule per line; blank lines and `#` / `//` comments are skipped. The
  /// `re:` prefix is KeywordBlocker's case-insensitive regex form.
  @visibleForTesting
  static List<String> parseRules(String body) {
    return body.split(RegExp(r'\r?\n')).map((line) => line.trim()).where((
      line,
    ) {
      if (line.isEmpty) return false;
      if (line.startsWith('#') || line.startsWith('//')) return false;
      return true;
    }).toList();
  }

  Future<bool> _ensurePackDownloaded(
    FilterRulePack pack, {
    void Function(double progress)? onProgress,
  }) async {
    final dir = await _cacheDir();
    final file = File('${dir.path}/${pack.id}.txt');
    if (await _verifyRuleFile(pack, file)) return true;
    var chatId = pack.chatId != 0 ? pack.chatId : _channelLastChatId;
    if (chatId == null || chatId == 0) {
      final refreshed = await (debugChannelSource ?? _channelSource)
          .fetchCatalog();
      if (refreshed != null && refreshed.isNotEmpty) {
        _channelLastChatId = refreshed.first.chatId;
        chatId = refreshed.first.chatId;
      }
    }
    if (chatId == null || chatId == 0) return false;
    final bytes = await (debugChannelSource ?? _channelSource).downloadPack(
      chatId: chatId,
      messageId: pack.channelMessageId,
      destPath: '${file.path}.tmp',
      onProgress: onProgress,
    );
    if (bytes == null || bytes <= 0) return false;
    await file.parent.create(recursive: true);
    if (await file.exists()) await file.delete();
    await File('${file.path}.tmp').rename(file.path);
    return true;
  }

  /// A rule file is valid when its size matches the catalog byte size. Files
  /// with no catalog size are trusted by existence alone.
  Future<bool> _verifyRuleFile(FilterRulePack pack, File file) async {
    if (!await file.exists()) return false;
    final catalogSize = pack.sizeBytes;
    if (catalogSize != null && catalogSize > 0) {
      try {
        return await file.length() == catalogSize;
      } catch (_) {
        return false;
      }
    }
    return true;
  }

  Future<File> _catalogCacheFile() async {
    final dir = await _cacheDir();
    return File('${dir.path}/catalog.json');
  }

  Future<List<FilterRulePack>?> _readCachedPacks(File file) async {
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      final chatId = (decoded['chat_id'] as num?)?.toInt() ?? 0;
      final packs = decoded['packs'];
      if (packs is! List) return null;
      // Re-read through the same parser the channel body uses, so a cached
      // entry carries every field the live catalog does.
      final parsed = FilterRuleChannelSource.parseCatalogBody(
        jsonEncode({'packs': packs}),
      );
      if (parsed == null) return null;
      return [for (final pack in parsed) pack.withChatId(chatId)];
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCachedPacks(File file, List<FilterRulePack> packs) async {
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'chat_id': packs.first.chatId,
        'packs': [for (final pack in packs) pack.toCatalogJson()],
      }),
      flush: true,
    );
  }

  Future<Directory> _cacheDir() async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/$cacheDirectoryName');
  }
}
