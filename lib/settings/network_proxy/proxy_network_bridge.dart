//
//  proxy_network_bridge.dart
//
//  Native bridge for "auto proxy by network condition": the host tells Dart
//  whether the active bearer is VPN / mobile data / Wi-Fi and whether the
//  device currently has any network, so Dart can disable the enabled custom
//  proxy when the user's selected conditions match and restore it when they
//  stop matching.
//
//  The channel name is `mithka/proxy_network`. Host methods:
//
//    start      -> returns current snapshot map {vpn, cellular, wifi, hasNetwork}
//    getCurrent -> returns current snapshot map
//    stop       -> null
//
//  Host pushes async events:
//    onNetworkChanged -> {vpn, cellular, wifi, hasNetwork}
//
//  Platform implementations live in:
//    android:  android/app/src/main/kotlin/x/empty/mithka/ProxyNetworkPlugin.kt
//    ios:      ios/Runner/ProxyNetworkBridge.swift
//    ohos:     ohos/entry/src/main/ets/mithka/MithkaProxyNetworkPlugin.ets
//  All three register on channel `mithka/proxy_network`.

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// One network reading. All booleans are false when unknown/offline.
@immutable
class ProxyNetworkSnapshot {
  const ProxyNetworkSnapshot({
    required this.vpn,
    required this.cellular,
    required this.wifi,
    required this.hasNetwork,
  });

  final bool vpn;
  final bool cellular;
  final bool wifi;
  final bool hasNetwork;

  Map<String, Object?> toMap() => <String, Object?>{
    'vpn': vpn,
    'cellular': cellular,
    'wifi': wifi,
    'hasNetwork': hasNetwork,
  };

  factory ProxyNetworkSnapshot.fromMap(Map<Object?, Object?> m) =>
      ProxyNetworkSnapshot(
        vpn: (m['vpn'] as bool?) ?? false,
        cellular: (m['cellular'] as bool?) ?? false,
        wifi: (m['wifi'] as bool?) ?? false,
        hasNetwork: (m['hasNetwork'] as bool?) ?? false,
      );

  @override
  bool operator ==(Object other) =>
      other is ProxyNetworkSnapshot &&
      other.vpn == vpn &&
      other.cellular == cellular &&
      other.wifi == wifi &&
      other.hasNetwork == hasNetwork;

  @override
  int get hashCode => Object.hash(vpn, cellular, wifi, hasNetwork);

  @override
  String toString() =>
      'ProxyNetworkSnapshot(vpn:$vpn cellular:$cellular wifi:$wifi hasNetwork:$hasNetwork)';
}

/// Transport between Dart and the host's network bearer monitor.
abstract interface class ProxyNetworkTransport {
  /// Current snapshot. May throw `MissingPluginException` on hosts without
  /// an implementation; callers degrade to all-false.
  Future<ProxyNetworkSnapshot> current({bool force = false});

  /// Start listening for bearer changes. Returns the current snapshot.
  Future<void> start();

  /// Stop listening.
  Future<void> stop();

  /// Deliver a host-pushed `onNetworkChanged` event.
  Future<void> handleNativeCall(MethodCall call);

  /// Live stream of snapshots; emits the current value on every change.
  Stream<ProxyNetworkSnapshot> get snapshots;
}

const MethodChannel kProxyNetworkChannel = MethodChannel(
  'mithka/proxy_network',
);

const ProxyNetworkSnapshot _offlineSnapshot = ProxyNetworkSnapshot(
  vpn: false,
  cellular: false,
  wifi: false,
  hasNetwork: false,
);

/// Production transport: one MethodChannel to the host, one broadcast
/// controller for pushed snapshot events.
class ChannelProxyNetworkTransport implements ProxyNetworkTransport {
  ChannelProxyNetworkTransport({MethodChannel? channel})
    : _channel = channel ?? kProxyNetworkChannel {
    _controller = StreamController<ProxyNetworkSnapshot>.broadcast(sync: true);
    _channel.setMethodCallHandler(handleNativeCall);
  }

  final MethodChannel _channel;
  late final StreamController<ProxyNetworkSnapshot> _controller;
  ProxyNetworkSnapshot? _lastEmitted;

  @override
  Future<ProxyNetworkSnapshot> current({bool force = false}) async {
    try {
      final map = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'getCurrent',
      );
      if (map != null) return _parse(map);
    } on MissingPluginException {
      // Desktop / web have no bridge.
    } on PlatformException {
      // Native side not ready yet.
    }
    return _offlineSnapshot;
  }

  @override
  Future<void> start() async {
    try {
      final map = await _channel.invokeMethod<Map<dynamic, dynamic>>('start');
      final snapshot = map == null ? await current(force: true) : _parse(map);
      _emit(snapshot);
    } on MissingPluginException {
      // No bridge on this host.
    } on PlatformException {
      // Native side failed to start.
    }
  }

  @override
  Future<void> stop() async {
    _lastEmitted = null;
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // No bridge on this host.
    } on PlatformException {
      // Already stopped.
    }
    // Keep the broadcast stream and handler alive so the controller can be
    // restarted when a condition is re-enabled later.
  }

  @override
  Future<void> handleNativeCall(MethodCall call) async {
    if (call.method == 'onNetworkChanged' && call.arguments is Map) {
      _emit(_parse(call.arguments));
    }
    return;
  }

  void _emit(ProxyNetworkSnapshot snapshot) {
    if (snapshot == _lastEmitted || _controller.isClosed) return;
    _lastEmitted = snapshot;
    _controller.add(snapshot);
  }

  ProxyNetworkSnapshot _parse(dynamic arguments) {
    if (arguments is! Map) return _offlineSnapshot;
    return ProxyNetworkSnapshot.fromMap(arguments.cast<Object?, Object?>());
  }

  @override
  Stream<ProxyNetworkSnapshot> get snapshots => _controller.stream;
}
