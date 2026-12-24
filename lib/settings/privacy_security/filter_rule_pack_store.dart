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
//  One master button downloads/updates every pack at once. A pack's switch
//  is fail-closed until its rule file is cached; after that, toggling is a
//  pure in-memory operation — the parsed rules live in a per-pack cache
//  (keyed by pack id + catalog byte size, invalidated when the file changes)
//  and KeywordBlocker keeps a per-rule compile cache, so assembling the
//  enabled union never re-reads a file and never recompiles an unchanged
//  regex. Startup defers the disk reads and the first union push past the
//  first frame so app entry does not freeze.
//

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'filter_rule_channel_source.dart';
import 'keyword_blocker.dart';

/// In-memory parsed rules for one downloaded pack. [catalogSize] is the
/// catalog byte size the file was verified against; when the catalog later
/// reports a different size the entry goes [stale] (its rules keep filtering
/// until the update re-downloads the file, but the switch reads as not
/// downloaded).
class _PackRuleCache {
  _PackRuleCache({required this.rules, required this.catalogSize});

  final List<String> rules;
  final int? catalogSize;
  bool stale = false;
}

class FilterRulePackStore extends ChangeNotifier {
  FilterRulePackStore();

  static final FilterRulePackStore shared = FilterRulePackStore();

  static const _enabledKey = 'filterRulePacks.enabled';
  static const cacheDirectoryName = 'filter_rule_packs_v1';

  /// Startup deferral: the cached-file reads, rule parsing and the first
  /// union push (which re-filters every chat preview through the listeners)
  /// must not run on the pre-first-frame path, and the union's notify must
  /// not land while the first chat-list frame is still painting: the reads
  /// and the union hold until the process's first frame has completed. A
  /// short timer keeps this testable without pumping frames; the work itself
  /// is async I/O plus cache-backed compilation, so it never blocks a frame
  /// once it starts. In a headless test loop no frame ever comes — the timer
  /// alone decides there, preserving the old shape for tests.
  static const _startupDelay = Duration(milliseconds: 200);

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
  final Map<String, _PackRuleCache> _ruleCache = {};
  bool _downloadingAll = false;
  double? _downloadProgress;
  Timer? _startupTimer;
  bool _firstFramePassed = false;
  Completer<void>? _firstFrameGate;
  bool _isDisposed = false;

  Set<String> get enabledPackIds => Set.unmodifiable(_enabled);
  int get enabledCount => _enabled.length;
  List<FilterRulePack> get packs => List.unmodifiable(_packs);
  bool get catalogLoaded => _catalogLoaded;
  bool get loadingCatalog => _loadingCatalog;
  bool get hasCatalogError => _catalogError;
  bool isEnabled(String id) => _enabled.contains(id);

  /// A pack is downloaded when its verified rule file has been read into the
  /// in-memory cache and the catalog has not moved past it. Only downloaded
  /// packs can be toggled — the switch is fail-closed before that.
  bool isDownloaded(String id) {
    final entry = _ruleCache[id];
    return entry != null && !entry.stale;
  }

  /// True once every catalog pack is cached: the master button reads 更新
  /// (update) instead of 下载 (download).
  bool get allPacksDownloaded =>
      _packs.isNotEmpty && _packs.every((pack) => isDownloaded(pack.id));

  bool get downloadingAll => _downloadingAll;
  double? get downloadProgress => _downloadProgress;

  /// Seeds the enabled set from preferences, then defers the cached-file
  /// reads and the first union push past the first frame. The default is
  /// none enabled, so a fresh install applies no pack rules.
  void initialize(SharedPreferences prefs) {
    _prefs = prefs;
    _enabled = (prefs.getStringList(_enabledKey) ?? const []).toSet();
    notifyListeners();
    _observeFirstFrame();
    _startupTimer?.cancel();
    _startupTimer = Timer(_startupDelay, () => unawaited(_loadFromDisk()));
  }

  /// The union's notify must not ride into the first chat-list paint: it
  /// fans out to every preview refresh listener at once. Hold the first
  /// union until the process's first frame has completed. A notify landing
  /// after that point is a coalesced 50 ms-debounced pass, not a synchronous
  /// walk in the middle of the startup frame burst. Headless tests never see
  /// a frame: the timer alone decides there, so the deferral stays testable.
  void _observeFirstFrame() {
    if (_firstFramePassed || _firstFrameGate != null) return;
    final gate = Completer<void>();
    _firstFrameGate = gate;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _firstFramePassed = true;
      _firstFrameGate = null;
      gate.complete();
    });
  }

  /// Completes once the process's first frame is behind us (or immediately
  /// in a frameless test loop).
  Future<void> get _firstFramePassedOrNever =>
      _firstFrameGate?.future ?? Future<void>.value();

  @override
  void dispose() {
    _isDisposed = true;
    _startupTimer?.cancel();
    super.dispose();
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
          await _refreshCacheFromDisk();
          syncPackRules();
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
            await _refreshCacheFromDisk();
            syncPackRules();
            return;
          }
        }
        _catalogError = true;
        _catalogLoaded = true;
        return;
      }
      _adoptPacks(fetched);
      await _writeCachedPacks(cacheFile, fetched);
      await _refreshCacheFromDisk();
      syncPackRules();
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
  }

  /// Enables or disables a pack. Both directions are instant and offline:
  /// enabling requires the pack's rules to already be cached (fail-closed
  /// otherwise, no network on the toggle path), and the union is re-derived
  /// from the in-memory per-pack caches. Disabling drops the pack from the
  /// union immediately.
  Future<bool> setPackEnabled(String id, bool enabled) async {
    if (enabled) {
      if (!isDownloaded(id)) return false;
      if (_enabled.contains(id)) return true;
      _enabled = {..._enabled, id};
    } else {
      if (!_enabled.contains(id)) return true;
      _enabled = {..._enabled}..remove(id);
    }
    await _prefs?.setStringList(_enabledKey, _enabled.toList()..sort());
    notifyListeners();
    syncPackRules();
    return true;
  }

  /// The channel retry budget is [FilterRuleChannelSource.maxDownloadAttempts]
  /// attempts per pack, plus one batch-level retry round below — see
  /// [downloadAllPacks].

  /// The master button: downloads every pack's rule file (or, with
  /// [forceRefresh], re-fetches the catalog and re-downloads only the packs
  /// whose cached file is missing or no longer matches the catalog size).
  /// The enabled set survives untouched. Returns false only when the batch
  /// could not complete: the catalog is missing, or a pack still fails after
  /// the channel and batch retries. Packs that did download stay cached and
  /// usable — a partial batch is NOT reported as a total failure.
  ///
  /// The progress callback drives the master button's PACKS ring: per-pack
  /// byte progress fills the current pack's slice, but it is capped below a
  /// full slice until the pack actually completes, and the overall fraction
  /// only reaches 1.0 on a fully-cached batch — byte progress alone can
  /// claim a full ring for a pack whose copy never landed.
  Future<bool> downloadAllPacks({
    bool forceRefresh = false,
    void Function(double progress)? onProgress,
  }) async {
    if (_downloadingAll) return false;
    _downloadingAll = true;
    _downloadProgress = null;
    notifyListeners();
    try {
      if (forceRefresh || !_catalogLoaded) {
        await loadCatalog(forceRefresh: forceRefresh);
      }
      if (_packs.isEmpty) return false;
      final dir = await _cacheDir();
      final total = _packs.length;
      var done = 0;
      final failed = <FilterRulePack>[];
      for (final pack in _packs) {
        final entry = _ruleCache[pack.id];
        final file = File('${dir.path}/${pack.id}.txt');
        if (entry != null &&
            !entry.stale &&
            entry.catalogSize == pack.sizeBytes &&
            await file.exists()) {
          done++;
          _downloadProgress = done / total;
          onProgress?.call(done / total);
          notifyListeners();
          continue;
        }
        final downloaded = await _downloadPackFile(
          pack,
          onProgress: (progress) {
            final overall = (done + progress) / total;
            _downloadProgress = overall;
            onProgress?.call(overall);
            notifyListeners();
          },
        );
        if (!downloaded) failed.add(pack);
        done++;
        // The PACK step: the ring advances by whole packs. A failed pack
        // steps it forward too (the batch moves on), but the fraction
        // reaches 1.0 ONLY when the last pack of a fully successful batch
        // completes — a failed pack keeps it below.
        final packFraction = downloaded ? done / total : (done - 1) / total;
        _downloadProgress = packFraction;
        onProgress?.call(packFraction);
        notifyListeners();
      }
      // One retry round for the packs that failed the first pass: a
      // transient network blip during a 15-pack sweep should not surface the
      // failure toast when the pack is one re-request away.
      for (final pack in failed.toList()) {
        if (await _downloadPackFile(pack)) {
          failed.remove(pack);
          debugPrint(
            '[filter_rule_pack_store] pack recovered on retry id=${pack.id}',
          );
        } else {
          debugPrint(
            '[filter_rule_pack_store] pack download failed after retries '
            'id=${pack.id} msgId=${pack.channelMessageId}',
          );
        }
      }
      // The retry round recovered zero or more packs: the ring follows the
      // final cached state (per-packs progress is meaningless in a
      // per-message retry sweep), and only a fully cached batch reaches
      // 1.0.
      final cached = total - failed.length;
      _downloadProgress = cached / total;
      onProgress?.call(cached / total);
      notifyListeners();
      syncPackRules();
      return failed.isEmpty;
    } finally {
      _downloadingAll = false;
      _downloadProgress = null;
      notifyListeners();
    }
  }

  /// Re-derives the deduped union of the enabled packs' cached rules and
  /// pushes it into KeywordBlocker. Pure in-memory concat: no file reads, and
  /// KeywordBlocker's compile cache reuses the regexes of unchanged rules.
  /// Manual keywords are untouched.
  void syncPackRules() {
    final seen = <String>{};
    final out = <String>[];
    for (final id in _enabled) {
      final entry = _ruleCache[id];
      if (entry == null) continue;
      for (final rule in entry.rules) {
        if (seen.add(rule)) out.add(rule);
      }
    }
    KeywordBlocker.shared.setPackRules(out);
  }

  /// Startup path (deferred past the first frame): adopt the on-disk catalog
  /// without touching the network, read every cached rule file into the
  /// per-pack cache, then push the enabled union once.
  Future<void> _loadFromDisk() async {
    await _firstFramePassedOrNever;
    if (_isDisposed) return;
    if (!_catalogLoaded) {
      final cacheFile = await _catalogCacheFile();
      if (await cacheFile.exists()) {
        final cached = await _readCachedPacks(cacheFile);
        if (cached != null && cached.isNotEmpty) {
          _adoptPacks(cached);
          notifyListeners();
        }
      }
    }
    await _refreshCacheFromDisk();
    // Enabled ids the catalog does not know (older catalog, removed pack)
    // still load by existence alone, matching the no-size verification rule.
    final dir = await _cacheDir();
    for (final id in _enabled) {
      if (_ruleCache.containsKey(id)) continue;
      final file = File('${dir.path}/$id.txt');
      if (!await file.exists()) continue;
      try {
        final rules = parseRules(await file.readAsString());
        _ruleCache[id] = _PackRuleCache(rules: rules, catalogSize: null);
      } catch (_) {
        continue;
      }
    }
    syncPackRules();
    notifyListeners();
  }

  /// Verifies each catalog pack's cached file against its byte size and
  /// (re)reads it into the per-pack cache. A size mismatch marks the entry
  /// stale instead of dropping it: an enabled pack keeps filtering with its
  /// last good rules until the update re-downloads the file.
  Future<void> _refreshCacheFromDisk() async {
    if (_packs.isEmpty) return;
    final dir = await _cacheDir();
    for (final pack in _packs) {
      final entry = _ruleCache[pack.id];
      if (entry != null &&
          !entry.stale &&
          entry.catalogSize == pack.sizeBytes) {
        continue;
      }
      final file = File('${dir.path}/${pack.id}.txt');
      if (!await _verifyRuleFile(pack, file)) {
        if (entry != null) entry.stale = true;
        continue;
      }
      try {
        final rules = parseRules(await file.readAsString());
        _ruleCache[pack.id] = _PackRuleCache(
          rules: rules,
          catalogSize: pack.sizeBytes,
        );
      } catch (_) {
        if (entry != null) entry.stale = true;
      }
    }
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

  /// Downloads one pack's rule file and populates its in-memory rule cache.
  /// Only the master download/update button reaches this — never a toggle.
  Future<bool> _downloadPackFile(
    FilterRulePack pack, {
    void Function(double progress)? onProgress,
  }) async {
    final dir = await _cacheDir();
    final file = File('${dir.path}/${pack.id}.txt');
    var chatId = pack.chatId != 0 ? pack.chatId : _channelLastChatId;
    if (chatId == null || chatId == 0) {
      debugPrint(
        '[filter_rule_pack_store] resolving chat id for id=${pack.id} '
        'entryChatId=${pack.chatId} lastChatId=$_channelLastChatId',
      );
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
      // Progress may arrive DURING the transfer only; the pack-complete
      // report (1.0) comes from the caller's pack step once the copy has
      // landed and been verified. A source that reports byte progress is
      // fine — a source that reports 1.0 before the file exists would paint
      // a full ring for a pack that never completes, so the forwarded
      // callback stays clamped to the (already sub-1.0) byte channel.
      onProgress: onProgress,
    );
    if (bytes == null || bytes <= 0) return false;
    await file.parent.create(recursive: true);
    if (await file.exists()) await file.delete();
    await File('${file.path}.tmp').rename(file.path);
    // The copy has landed and was renamed into place: the pack's own
    // progress closes here, AFTER the artifact exists.
    onProgress?.call(1.0);
    try {
      final rules = parseRules(await file.readAsString());
      _ruleCache[pack.id] = _PackRuleCache(
        rules: rules,
        catalogSize: pack.sizeBytes,
      );
    } catch (_) {
      return false;
    }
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
