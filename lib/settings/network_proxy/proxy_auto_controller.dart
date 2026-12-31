//
//  proxy_auto_controller.dart
//
//  "依照网络情况自动开关代理": when the active bearer matches one of the
//  user-selected conditions (VPN / mobile data / Wi-Fi) and a custom proxy is
//  enabled, the proxy is disabled automatically. When the device leaves those
//  conditions the previously enabled proxy is restored. A manual user change
//  (toggling the proxy, editing the endpoint, switching to system/direct)
//  clears the auto-disabled state so the proxy is never re-enabled against the
//  user's explicit choice.
//
//  Auto-disable persists across restarts: if the device boots on a matching
//  network the proxy stays off until the user leaves that network or toggles
//  the proxy manually.
//
//  Desktop (macOS / Windows / Linux) and web are not supported: the page gate
//  hides the whole auto-proxy card there. HarmonyOS is supported through its
//  own native bridge.
//
//  The controller owns no TDLib state itself: it routes through
//  `ProxyAutoActions` (production: `TdAutoActions`, which applies per-client
//  via `TdClient.applyProxyConfigToClient` on `proxyManagedClientIds`), so
//  every account slot keeps its own proxy decision.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../platform/ohos_support.dart';
import '../../tdlib/td_client.dart';
import 'proxy_config.dart';
import 'proxy_network_bridge.dart';
import 'proxy_status.dart';

/// Bitmask flags for the user-selected auto-disable conditions.
const int kProxyAutoVpn = 1;
const int kProxyAutoMobileData = 2;
const int kProxyAutoWifi = 4;

/// Whether auto-proxy-by-network is supported on the current host.
bool proxyAutoSupportedOnPlatform() =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS ||
        isOhosTarget);

/// Whether a [ProxyNetworkSnapshot] matches the selected disable mask.
bool proxyAutoMatchesConditions(ProxyNetworkSnapshot snap, int mask) {
  if (!snap.hasNetwork) return false;
  if (mask & kProxyAutoVpn != 0 && snap.vpn) return true;
  if (mask & kProxyAutoMobileData != 0 && snap.cellular) return true;
  if (mask & kProxyAutoWifi != 0 && snap.wifi) return true;
  return false;
}

/// One account-scoped proxy application. Production routes every concrete
/// TDLib client id in `TdClient.proxyManagedClientIds`.
abstract interface class ProxyAutoActions {
  /// Concrete TDLib client ids that own parameters and are not Bot API
  /// backends — the set auto-proxy decisions apply to.
  Future<List<int>> activeClientIds();

  /// Applies [config] to [clientId] (adds/enables/disables as needed).
  Future<void> applyConfig(ProxyConfig config, int clientId);

  /// Tells the sidebar / page to re-read proxy status after a change.
  Future<void> notifyProxiesChanged();
}

/// Production actions: TDLib per-client apply + shared status refresh.
class TdAutoActions implements ProxyAutoActions {
  const TdAutoActions();

  @override
  Future<List<int>> activeClientIds() async {
    return TdClient.shared.proxyManagedClientIds.toList();
  }

  @override
  Future<void> applyConfig(ProxyConfig config, int clientId) async {
    await TdClient.shared.applyProxyConfigToClient(config, clientId);
  }

  @override
  Future<void> notifyProxiesChanged() async {
    unawaited(ProxyStatusController.shared.refresh());
  }
}

/// Persisted keys.
const String _kDisableMaskKey = 'mithka.proxy.autoDisableConditions.v1';
const String _kAutoDisabledKey = 'mithka.proxy.autoDisabledByNetwork.v1';

/// Serial evaluation guard so overlapping network snapshots never race.
class _EvalGate {
  Completer<void> _current = Completer<void>();
  int _generation = 0;

  Future<void> run(Future<void> Function(int generation) body) async {
    final gen = ++_generation;
    await body(gen);
    _current = Completer<void>();
    if (gen == _generation) _current.complete();
  }

  Future<void> get idle => _current.future;
}

/// Controller: one per app (shared), or injected for tests.
class ProxyAutoController extends ChangeNotifier {
  ProxyAutoController._();

  static final ProxyAutoController shared = ProxyAutoController._();

  /// Test constructor: inject transport, actions and preference store.
  ProxyAutoController.forTesting({
    required ProxyNetworkTransport network,
    required ProxyAutoActions actions,
    required SharedPreferences prefs,
  }) : _network = network,
       _actions = actions,
       _prefs = prefs {
    _network!.snapshots.listen((snap) => _onNetworkSnapshot(snap));
  }

  ProxyNetworkTransport? _network;
  ProxyAutoActions? _actions;
  SharedPreferences? _prefs;

  int _disableMask = 0;

  /// Bitmask of user-selected conditions (VPN | mobile | wifi).
  int get disableMask => _disableMask;

  bool _autoDisabled = false;

  /// Whether the proxy is currently disabled because of a matching network.
  bool get autoDisabled => _autoDisabled;

  ProxyNetworkSnapshot? _networkSnapshot;

  /// Last bearer reading from the host, or null before the first update.
  ProxyNetworkSnapshot? get networkSnapshot => _networkSnapshot;

  bool _started = false;
  StreamSubscription<ProxyNetworkSnapshot>? _sub;
  final _gate = _EvalGate();

  /// Whether the current host can run auto-proxy at all.
  bool get supportsAutoProxyByNetwork => proxyAutoSupportedOnPlatform();

  /// Initialize from persisted prefs. Idempotent.
  Future<void> initialize({
    required ProxyNetworkTransport network,
    required ProxyAutoActions actions,
    required SharedPreferences prefs,
  }) async {
    if (_started) return;
    _network = network;
    _actions = actions;
    _prefs = prefs;

    _disableMask = _prefs!.getInt(_kDisableMaskKey) ?? 0;
    _autoDisabled = _prefs!.getBool(_kAutoDisabledKey) ?? false;

    if (_disableMask != 0) {
      await _startNetwork();
    }
    _sub = _network!.snapshots.listen((snap) => _onNetworkSnapshot(snap));
    _started = true;
    notifyListeners();
  }

  /// Select/deselect one condition flag. Persists and re-evaluates.
  Future<void> setCondition(int flag, bool enabled) async {
    if (_prefs == null) return;
    final newMask = enabled ? _disableMask | flag : _disableMask & ~flag;
    if (newMask == _disableMask) return;
    _disableMask = newMask;
    await _prefs!.setInt(_kDisableMaskKey, newMask);
    if (newMask == 0) {
      await _stopNetwork();
      if (_autoDisabled) await _applyProxyDisable(false);
    } else {
      await _startNetworkIfNeeded();
      await evaluate(_networkSnapshot);
    }
    notifyListeners();
  }

  /// Call on every explicit user proxy change: toggling on/off, switching
  /// modes, editing the endpoint, adding/removing a proxy. Clears the
  /// auto-disabled state so a matching network does not immediately re-disable
  /// a proxy the user just turned on.
  Future<void> onManualProxyChange() async {
    if (_prefs == null) return;
    _autoDisabled = false;
    // Remember the current network decision so a matching network does not
    // immediately re-disable a proxy the user just turned back on.
    _wasDisabled =
        _networkSnapshot != null &&
        proxyAutoMatchesConditions(_networkSnapshot!, _disableMask);
    await _prefs!.setBool(_kAutoDisabledKey, false);
    notifyListeners();
  }

  /// Re-evaluate against [snap]. Skips re-application when the disable
  /// decision is unchanged from the last evaluation.
  Future<void> evaluate(ProxyNetworkSnapshot? snap) async {
    if (_actions == null) return;
    if (snap != null) _networkSnapshot = snap;
    final current = _networkSnapshot;
    if (current == null) return;
    await _gate.run((gen) async {
      if (_actions == null) return;
      final disable = proxyAutoMatchesConditions(current, _disableMask);
      if (disable == _wasDisabled) return;
      _wasDisabled = disable;
      await _applyProxyDisable(disable);
    });
  }

  bool _wasDisabled = false;

  void _onNetworkSnapshot(ProxyNetworkSnapshot snap) {
    if (_networkSnapshot == snap) return;
    _networkSnapshot = snap;
    notifyListeners();
    unawaited(evaluate(snap));
  }

  Future<void> _startNetwork() async {
    if (_started) return;
    await _network?.start();
    _sub = _network!.snapshots.listen((snap) => _onNetworkSnapshot(snap));
    _started = true;
  }

  Future<void> _startNetworkIfNeeded() async {
    if (_started) return;
    await _startNetwork();
  }

  Future<void> _stopNetwork() async {
    await _sub?.cancel();
    _sub = null;
    await _network?.stop();
    _started = false;
    _networkSnapshot = null;
  }

  /// Actually disable or restore the proxy on every managed client.
  Future<void> _applyProxyDisable(bool disable) async {
    if (_actions == null || _prefs == null) return;

    final config = await ProxyConfig.load(preferences: _prefs!);

    if (disable) {
      // Never turn off a proxy the user already turned off.
      if (_autoDisabled || !config.enabled) return;
      await _prefs!.setBool(_kAutoDisabledKey, true);
      _autoDisabled = true;
      final effective = config.copyWith(enabled: false);
      final ids = await _actions!.activeClientIds();
      for (final id in ids) {
        try {
          await _actions!.applyConfig(effective, id);
        } catch (_) {
          // One account failing must not strand the rest.
        }
      }
      await _actions!.notifyProxiesChanged();
      notifyListeners();
    } else {
      if (!_autoDisabled) return;
      // Nothing valid to restore.
      if (!config.configured ||
          config.server.trim().isEmpty ||
          config.port <= 0) {
        _autoDisabled = false;
        await _prefs!.setBool(_kAutoDisabledKey, false);
        notifyListeners();
        return;
      }
      await _prefs!.setBool(_kAutoDisabledKey, false);
      _autoDisabled = false;
      final effective = config.copyWith(enabled: true);
      final ids = await _actions!.activeClientIds();
      for (final id in ids) {
        try {
          await _actions!.applyConfig(effective, id);
        } catch (_) {}
      }
      await ProxyConfig.setEnabledFlag(true, preferences: _prefs!);
      await _actions!.notifyProxiesChanged();
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _network?.stop();
    super.dispose();
  }
}
