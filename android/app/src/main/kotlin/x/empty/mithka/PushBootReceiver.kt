package x.empty.mithka

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * Restarts the in-app keep-alive after a reboot, and after the app itself is
 * replaced: an update stops the foreground service and the system does not
 * send BOOT_COMPLETED, so without this the connection stays down until the
 * user opens the app.
 */
class PushBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action
        if (action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            // An update can leave every launcher alias disabled (a removed alias,
            // or an icon switch interrupted by the kill); repair from the receiver
            // so a stuck install regains its icon without launching the app first.
            val pendingResult = goAsync()
            Thread {
                try {
                    LauncherIcons.repair(context)
                } catch (e: Exception) {
                    Log.w("PushBootReceiver", "Could not repair the launcher icon", e)
                } finally {
                    pendingResult.finish()
                }
            }.start()
        }
        if (action != Intent.ACTION_BOOT_COMPLETED && action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        if (!PushServiceStore.keepAliveEnabled(context)) return
        PushKeepAliveService.start(context)
    }
}
