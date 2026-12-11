package x.empty.mithka

import android.app.NotificationManager
import android.app.Service
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager

/**
 * Keeps the Flutter/TDLib process alive for the in-app push mode.
 *
 * The service never posts a notification. A foreground service cannot hide
 * its entry: NotificationManagerService.enqueueNotificationInternal raises a
 * MIN/NONE channel to IMPORTANCE_LOW on the first FGS post ("unless the user
 * had an opinion otherwise") and persists that, and the app is not allowed to
 * cancel its own FGS notification. Every channel-swapping design therefore
 * ends with a visible "keep connection" entry in the shade.
 *
 * Instead this is a plain started service holding a partial wake lock:
 *
 *  * while a window is resumed the process is TOP, so the service survives;
 *  * in the background, an app exempt from battery optimization is exempt
 *    from background service stops (ActivityManagerService
 *    .appServicesRestrictedInBackgroundLOSP answers NORMAL for the idle
 *    allowlist), so the socket stays open with no notification at all;
 *  * without the exemption the system stops idle background services — the
 *    persisted periodic job brings the connection back, and the push settings
 *    page offers the exemption.
 *
 * A restarted process has no Dart isolate, so onCreate acquires the cached
 * Flutter engine; without it the service would hold a socket for nothing.
 */
class PushKeepAliveService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private val handler = Handler(Looper.getMainLooper())
    private var wakeStop: Runnable? = null

    override fun onCreate() {
        super.onCreate()
        deleteLegacyChannels(this)
        // Jobs scheduled by an older build outlive the update; they would
        // bring this service back after the user had already swiped the app
        // away.
        cancelRestart(this)
        // A restarted process has no Dart side at all; without this the
        // service keeps a process and nothing else.
        try {
            CachedEngine.acquire(this)
        } catch (error: Throwable) {
            android.util.Log.w(TAG, "Could not start the cached engine", error)
        }
        // A started service keeps the process, not the CPU. With the screen
        // off the device went into Doze, TDLib's socket stopped being read and
        // messages only arrived once the user opened the app. The lock is held
        // only while this service (in-app keep-alive or push fallback) runs.
        try {
            val power = getSystemService(POWER_SERVICE) as PowerManager
            wakeLock = power.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "mithka:keepalive",
            ).apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (error: Throwable) {
            android.util.Log.w(TAG, "Could not acquire the keep-alive wake lock", error)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // No startForeground: there is no notification to promote, and a
        // plain startService delivery arms no five-second timer.
        wakeStop?.let { handler.removeCallbacks(it) }
        wakeStop = null
        if (PushServiceStore.keepAliveEnabled(this)) {
            // In-app mode or an engaged fallback: hold the connection for as
            // long as the system lets us, and let the persisted job bring it
            // back if the process is reclaimed.
            scheduleRestart(this)
        } else {
            // A push wake in a transport that does not need the service: keep
            // the process only long enough for the engine to sync and post
            // the real notification, then let go of the wake lock.
            val stop = Runnable {
                if (!PushServiceStore.keepAliveEnabled(this)) stopSelf()
            }
            wakeStop = stop
            handler.postDelayed(stop, WAKE_GRACE_MS)
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Swiping the app out of recents is the user closing it. Nothing may
        // outlive that: a persisted job that fires minutes later would restart
        // the connection with no app left to notify.
        PushKeepAliveService.stop(this)
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        wakeStop?.let { handler.removeCallbacks(it) }
        wakeStop = null
        try {
            wakeLock?.release()
        } catch (_: Throwable) {
        }
        wakeLock = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        private const val TAG = "MithkaPush"
        private const val NOTIFICATION_ID = 0x4D58
        private const val JOB_ID = 0x4D59
        private const val RESTART_INTERVAL_MS = 15 * 60 * 1000L
        private const val WAKE_GRACE_MS = 60 * 1000L

        fun start(context: Context) {
            try {
                context.applicationContext.startService(
                    Intent(context.applicationContext, PushKeepAliveService::class.java),
                )
            } catch (error: Throwable) {
                // A background start the system refused (no allowlist at this
                // moment): the persisted job retries at an allowed moment.
                android.util.Log.w(TAG, "Failed to start keep-alive service", error)
                scheduleRestart(context.applicationContext)
            }
        }

        /**
         * Asks for a later restart through JobScheduler.
         *
         * An `inexactRepeating` alarm whose PendingIntent is
         * `getForegroundService` is refused from Android 12 on
         * (ForegroundServiceStartNotAllowedException). A persisted periodic
         * job survives reboots and Doze, and its execution is an allowed
         * moment to start the service again.
         */
        fun scheduleRestart(context: Context) {
            try {
                val scheduler = context.applicationContext
                    .getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
                val component = ComponentName(context.applicationContext, PushKeepAliveJobService::class.java)
                val job = JobInfo.Builder(JOB_ID, component)
                    .setPeriodic(RESTART_INTERVAL_MS)
                    .setPersisted(true)
                    .build()
                scheduler.schedule(job)
            } catch (error: Throwable) {
                android.util.Log.w(TAG, "Failed to schedule keep-alive restart", error)
            }
        }

        fun cancelRestart(context: Context) {
            try {
                val application = context.applicationContext
                (application.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler)
                    .cancel(JOB_ID)
            } catch (_: Throwable) {
            }
        }

        fun stop(context: Context) {
            try {
                val application = context.applicationContext
                cancelRestart(application)
                application.stopService(
                    Intent(application, PushKeepAliveService::class.java),
                )
            } catch (_: Throwable) {
            }
        }

        /**
         * Older builds ran a foreground service here. Its channels (and any
         * entry they left) are deleted so the connection can never surface in
         * the shade again; a channel's importance belongs to the user once
         * created, so the ids are dropped instead of being reused.
         */
        private fun deleteLegacyChannels(context: Context) {
            try {
                val manager = context.getSystemService(NotificationManager::class.java)
                manager.cancel(NOTIFICATION_ID)
                manager.deleteNotificationChannel("mithka_push_keepalive")
                manager.deleteNotificationChannel("mithka_push_keepalive_quiet")
                manager.deleteNotificationChannel("mithka_push_keepalive_hidden")
                manager.deleteNotificationChannel("mithka_push_keepalive_hidden_v2")
                manager.deleteNotificationChannel("mithka_push_keepalive_visible_v2")
                manager.deleteNotificationChannel("mithka_push_keepalive_hidden_v3")
            } catch (_: Throwable) {
            }
        }
    }
}

/**
 * The scheduled half of the keep-alive: a periodic job whose only task is to
 * start (or restart) [PushKeepAliveService].
 */
class PushKeepAliveJobService : JobService() {
    override fun onStartJob(params: JobParameters?): Boolean {
        PushKeepAliveService.start(this)
        return false
    }

    override fun onStopJob(params: JobParameters?): Boolean = true
}
