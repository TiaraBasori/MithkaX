//
//  ProxyNetworkPlugin.kt
//
//  Native side of `mithka/proxy_network`: reports the active bearer (VPN /
//  mobile data / Wi-Fi) and whether the device currently has internet, so Dart
//  can disable/restore the enabled custom proxy when the user's selected
//  network conditions match.
//
//  Registers in MainActivity.configureFlutterEngine alongside WebProxyBridge.
package x.empty.mithka

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Reports the active bearer and whether the device has internet right now. */
private data class ProxySnapshot(
  val vpn: Boolean,
  val cellular: Boolean,
  val wifi: Boolean,
  val hasNetwork: Boolean,
) {
  fun toMap() = mapOf(
    "vpn" to vpn,
    "cellular" to cellular,
    "wifi" to wifi,
    "hasNetwork" to hasNetwork,
  )
}

/**
 * Host-side proxy network monitor for `mithka/proxy_network`.
 *
 * [start] registers a default network callback and returns the current
 * snapshot; [stop] unregisters it. Bearer changes push `onNetworkChanged` to
 * Dart with a deduped snapshot map.
 */
class ProxyNetworkPlugin(
  private val context: Context,
  messenger: BinaryMessenger,
) : FlutterPlugin, MethodChannel.MethodCallHandler {

  private val channel = MethodChannel(messenger, "mithka/proxy_network")
  private val manager =
      context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
          as ConnectivityManager
  private val mainHandler = Handler(Looper.getMainLooper())
  private var callback: ConnectivityManager.NetworkCallback? = null
  private var lastKey: String? = null

  override fun onAttachedToEngine(flutterEngine: FlutterEngine) {
    channel.setMethodCallHandler(this)
  }

  override fun onDetachedFromEngine(flutterEngine: FlutterEngine) {
    stop()
    channel.setMethodCallHandler(null)
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.MethodResult) {
    when (call.method) {
      "start" -> {
        start()
        result.success(currentSnapshot().toMap())
      }
      "getCurrent" -> result.success(currentSnapshot().toMap())
      "stop" -> {
        stop()
        result.success(null)
      }
      else -> result.notImplemented()
    }
  }

  /** Register the default network callback and post the current snapshot. */
  fun start() {
    if (callback != null) return
    callback = object : ConnectivityManager.NetworkCallback() {
      override fun onAvailable(network: android.net.Network) {
        postSnapshot()
      }

      override fun onCapabilitiesChanged(
        network: android.net.Network,
        networkCapabilities: NetworkCapabilities,
      ) {
        // Re-read the active network's capabilities; the callback's network
        // may not be the active one.
        postSnapshot()
      }

      override fun onLost(network: android.net.Network) {
        // Debounce: re-check after a short grace so a brief hando-off blip
        // does not flip the proxy off and back on.
        mainHandler.postDelayed({ postSnapshot() }, 300)
        mainHandler.postDelayed({ postSnapshot() }, 800)
      }
    }
    try {
      manager.registerDefaultNetworkCallback(callback)
    } catch (_: Exception) {
      callback = null
    }
    postSnapshot()
  }

  /** Unregister the callback and stop pushing. */
  fun stop() {
    callback?.let { manager.unregisterNetworkCallback(it) }
    callback = null
    mainHandler.removeCallbacksAndMessages(null)
  }

  /** Read the active network's capabilities and build a snapshot. */
  private fun currentSnapshot(): ProxySnapshot {
    val active = manager.activeNetwork
    val caps = active?.let { manager.getNetworkCapabilities(it) }
    val hasNetwork =
        caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
    return ProxySnapshot(
      vpn = caps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true,
      cellular = caps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true,
      wifi = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true,
      hasNetwork = hasNetwork,
    )
  }

  /** Post [onNetworkChanged] to Dart when the snapshot actually changed. */
  private fun postSnapshot() {
    val snap = currentSnapshot()
    val key = snap.toMap().toString()
    if (key == lastKey) return
    lastKey = key
    channel.invokeMethod("onNetworkChanged", snap.toMap())
  }
}
