package x.empty.mithka

import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import java.util.Collections
import java.util.WeakHashMap

/**
 * Registers the generated plugin set on an engine, once per engine.
 *
 * MainActivity cannot be the only entrance: a push can restart the process
 * through [PushKeepAliveService] with no window at all, and [CachedEngine]
 * runs `main()` immediately. Dart asks for SharedPreferences, Firebase and
 * Sentry on the first line of the bootstrap; without this the entrypoint dies
 * before `runApp`, the cached engine keeps a dead isolate, and the window
 * that attaches later never draws a frame — the system loading page stays
 * forever.
 *
 * Activity-bound plugins are safe to add here: they implement `ActivityAware`
 * and attach when a window does, which is the normal warm-engine order.
 */
internal object AppPluginRegistrant {
    private val registered = Collections.newSetFromMap(
        WeakHashMap<FlutterEngine, Boolean>(),
    )

    /** Mirrors the generated production registry. */
    private val pluginClasses = listOf(
        "com.llfbandit.app_links.AppLinksPlugin",
        "com.ryanheise.audio_session.AudioSessionPlugin",
        "io.flutter.plugins.camerax.CameraAndroidCameraxPlugin",
        "com.fluttercavalry.fc_native_video_thumbnail.FcNativeVideoThumbnailPlugin",
        "com.mr.flutter.plugin.filepicker.FilePickerPlugin",
        "io.flutter.plugins.firebase.analytics.FlutterFirebaseAnalyticsPlugin",
        "io.flutter.plugins.firebase.core.FlutterFirebaseCorePlugin",
        "io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingPlugin",
        "com.dexterous.flutterlocalnotifications.FlutterLocalNotificationsPlugin",
        "io.flutter.plugins.flutter_plugin_android_lifecycle.FlutterAndroidLifecyclePlugin",
        "com.it_nomads.fluttersecurestorage.FlutterSecureStoragePlugin",
        "xyz.canardoux.fluttersound.FlutterSound",
        "com.mediadevkit.fvp.FvpPlugin",
        "com.baseflow.geolocator.GeolocatorPlugin",
        "io.flutter.plugins.imagepicker.ImagePickerPlugin",
        "com.fluttercandies.photo_manager.PhotoManagerPlugin",
        "com.github.dart_lang.jni.JniPlugin",
        "com.gurfdev.light_compressor_v2.LightCompressorPlugin",
        "io.flutter.plugins.localauth.LocalAuthPlugin",
        "dev.steenbakker.mobile_scanner.MobileScannerPlugin",
        "com.crazecoder.openfile.OpenFilePlugin",
        "dev.fluttercommunity.plus.packageinfo.PackageInfoPlugin",
        "io.flutter.plugins.pathprovider.PathProviderPlugin",
        "com.baseflow.permissionhandler.PermissionHandlerPlugin",
        "com.llfbandit.record.RecordPlugin",
        "dev.fluttercommunity.plus.sensors.SensorsPlugin",
        "io.sentry.flutter.SentryFlutterPlugin",
        "io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin",
        "com.iebb.cineplay_pip.FVideoPictureInPicturePlugin",
        "io.flutter.plugins.urllauncher.UrlLauncherPlugin",
        "io.flutter.plugins.videoplayer.VideoPlayerPlugin",
        "io.flutter.plugins.webviewflutter.WebViewFlutterPlugin",
    )

    @Synchronized
    fun register(engine: FlutterEngine) {
        if (!registered.add(engine)) return
        for (className in pluginClasses) {
            try {
                val plugin = Class
                    .forName(className, false, javaClass.classLoader)
                    .asSubclass(FlutterPlugin::class.java)
                    .getDeclaredConstructor()
                    .newInstance()
                engine.plugins.add(plugin)
            } catch (error: Exception) {
                Log.e("Mithka", "Error registering plugin $className", error)
            }
        }
    }
}
