package x.empty.mithka

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * Keeps the Flutter/TDLib process alive for the in-app push mode.
 *
 * A foreground service is the Android-sanctioned way to hold a socket while
 * the app is backgrounded. When the unified-push distributor is missing or FCM
 * is unavailable, this service is also the fallback so a self-hosted setup
 * still receives messages.
 *
 * Two things make the difference between "a notification that claims to keep
 * the app awake" and an actual connection:
 *
 *  * the service acquires the cached Flutter engine, because a process that is
 *    restarted by the system has no Dart isolate, no TDLib client and no
 *    socket — it would hold a notification and deliver nothing;
 *  * the restart runs through JobScheduler. An `inexactRepeating` alarm that
 *    fires `startForegroundService` is refused with
 *    ForegroundServiceStartNotAllowedException from Android 12 on, so the old
 *    path could never bring the service back once the system stopped it.
 */
class PushKeepAliveService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    init {
        instance = this
    }

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        createChannels()
        // Jobs scheduled by an older build outlive the update; they would
        // bring this service (and its notification) back after the user had
        // already swiped the app away.
        cancelRestart(this)
        // A restarted process has no Dart side at all; without this the
        // service keeps a notification and nothing else.
        try {
            CachedEngine.acquire(this)
        } catch (error: Throwable) {
            android.util.Log.w(TAG, "Could not start the cached engine", error)
        }
        // A foreground service keeps the process, not the CPU. With the screen
        // off the device went into Doze, TDLib's socket stopped being read and
        // messages only arrived once the user opened the app — the exact
        // "notifications only in the foreground" behaviour. The lock is held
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
        val quiet = intent?.getBooleanExtra(EXTRA_QUIET, false) ?: false
        // EVERY startForegroundService() delivery arms its own five-second
        // timer, and only a startForeground() reached from THAT delivery
        // cancels it (ActiveServices.setServiceForegroundInnerLocked clears
        // SERVICE_FOREGROUND_TIMEOUT_MSG and r.fgRequired when startForeground
        // runs). The previous `foregroundRequirementSatisfied` latch answered
        // the first delivery and then skipped every later one, so the next
        // timer stayed armed until the system threw
        // ForegroundServiceDidNotStartInTimeException on the main thread and
        // killed the process — the crash on the loading page.
        if (!goForeground("onStartCommand")) {
            // A startForeground() that threw (permission, declared type, or a
            // background start that is not allowed) leaves the timer armed.
            // Only taking the service down cancels it.
            stopSelf(startId)
            // Ask the job to try again later instead of giving up for good.
            scheduleRestart()
            return START_NOT_STICKY
        }
        // The start above was mandatory; whether the entry stays is not.
        if (quiet) {
            // A push wake only needs the process long enough to fetch and
            // post the message. It must never leave the connection entry
            // behind, which is what covered the message it had just delivered.
            stopForegroundCompat()
            isForeground = false
        } else {
            applyWindowVisibility()
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Swiping the app out of recents is the user closing it. Nothing may
        // outlive that: the previous implementation relied on JobScheduler to
        // bring the service back minutes later, which posted the connection
        // notification again with no app left to notify.
        PushKeepAliveService.stop(this)
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        try {
            wakeLock?.release()
        } catch (_: Throwable) {
        }
        wakeLock = null
        stopForegroundCompat()
        isRunning = false
        isForeground = false
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    /// Enters the foreground for the start currently being handled.
    ///
    /// Returns false only when the platform refused the transition, in which
    /// case the caller must take the service down: staying alive without ever
    /// reaching startForeground() is what the system punishes five seconds
    /// later.
    private fun goForeground(reason: String): Boolean {
        // A fallback start is a silent safety net: it must stay invisible even
        // when the user's resident-notification switch is on. Only a
        // user-chosen in-app keep-alive may show the resident notification.
        val resident = PushServiceStore.resident(this) &&
            !PushServiceStore.keepAliveFallback(this)
        // Android never allows a foreground service without a notification.
        // The switch is about *seeing* it: when it is off the service enters
        // the foreground on a channel created at IMPORTANCE_NONE, which the
        // platform accepts but never shows in the shade or the status bar.
        val channelId = if (resident) CHANNEL_VISIBLE else CHANNEL_HIDDEN
        val notification = buildNotification(channelId, resident)
        val entered = enterForeground(notification, reason)
        isForeground = entered
        return entered
    }

    private fun enterForeground(notification: Notification, reason: String): Boolean {
        try {
            // Cancel first: a startForeground() with an id the manager still
            // holds would keep the old channel/importance for the entry.
            (getSystemService(NOTIFICATION_SERVICE) as NotificationManager)
                .cancel(NOTIFICATION_ID)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            return true
        } catch (error: Throwable) {
            android.util.Log.w(TAG, "Failed to enter foreground", error)
            isForeground = false
            return false
        }
    }

    /// Applies the window state to the service.
    ///
    /// A resumed window needs no entry in the shade: the process is TOP, so a
    /// started (non-foreground) service is not killed, and the socket stays
    /// open in this very process. Going to the background re-promotes the
    /// service, which posts the silent entry again.
    ///
    /// The old design kept the service foreground and only swapped channels.
    /// Android rewrites a foreground service's channel to IMPORTANCE_LOW the
    /// first time it is used (`NotificationManagerService.enqueue` raises
    /// MIN/NONE "unless the user had an opinion otherwise"), so the hidden
    /// channel became visible after its first post and never went back —
    /// exactly the entry that stayed after returning to the app.
    private fun applyWindowVisibility() {
        if (PushServiceStore.foreground(this)) {
            if (isForeground) {
                stopForegroundCompat()
                isForeground = false
            }
            // Nothing has to survive while the app is on screen.
            cancelRestart(this)
        } else {
            if (!isForeground && !goForeground("window")) {
                // Android refused the promotion (background start restriction).
                // Leave the job to retry; the socket still lives in the process
                // for as long as the system keeps it.
                scheduleRestart()
            }
            // Still in recents: the connection may be restarted after the
            // system reclaims the process. Swiping the task away cancels it
            // (onTaskRemoved), so this never outlives the app.
            if (PushServiceStore.keepAliveEnabled(this)) scheduleRestart()
        }
    }

    private fun buildNotification(channelId: String, resident: Boolean): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, channelId)
            .setSmallIcon(R.drawable.ic_stat_push)
            .setContentTitle(getString(R.string.push_keepalive_title))
            .setContentText(getString(R.string.push_keepalive_text))
            .setShowWhen(false)
            .setOngoing(true)
            .setSilent(!resident)
            .setContentIntent(pendingIntent)
            .setPriority(
                if (resident) NotificationCompat.PRIORITY_LOW
                else NotificationCompat.PRIORITY_MIN,
            )
            .build()
    }

    private fun createChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        // Two channels: the low-importance entry the user may choose to see,
        // and an IMPORTANCE_NONE one that satisfies startForeground() without
        // ever rendering. Older builds left other ids behind; a channel's
        // importance is the user's once created, so those ids are dropped
        // instead of being reused.
        manager.deleteNotificationChannel("mithka_push_keepalive")
        manager.deleteNotificationChannel("mithka_push_keepalive_quiet")
        manager.deleteNotificationChannel("mithka_push_keepalive_hidden")
        manager.deleteNotificationChannel("mithka_push_keepalive_hidden_v2")
        val visible = NotificationChannel(
            CHANNEL_VISIBLE,
            getString(R.string.push_keepalive_channel),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }
        // IMPORTANCE_NONE is a real channel importance: startForeground() is
        // satisfied, the notification is never rendered. A fresh id, because
        // the importance of an existing channel belongs to the user once it
        // has been created and cannot be lowered from code.
        val hidden = NotificationChannel(
            CHANNEL_HIDDEN,
            getString(R.string.push_keepalive_channel_hidden),
            NotificationManager.IMPORTANCE_NONE,
        ).apply {
            setShowBadge(false)
            setSound(null, null)
        }
        manager.createNotificationChannels(listOf(visible, hidden))
    }

    /**
     * Asks for a later restart through JobScheduler.
     *
     * The previous implementation posted an `inexactRepeating` alarm whose
     * PendingIntent was `getForegroundService`: from Android 12 the delivery
     * of that alarm is a background start, the platform refuses the foreground
     * promotion, and the alarm is dropped — so a service the system stopped
     * never came back. A persisted periodic job survives reboots and Doze, and
     * its execution is an allowed moment to start the service again.
     */
    private fun scheduleRestart() {
        try {
            val scheduler = getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
            val component = ComponentName(this, PushKeepAliveJobService::class.java)
            val job = JobInfo.Builder(JOB_ID, component)
                .setPeriodic(RESTART_INTERVAL_MS)
                .setPersisted(true)
                .build()
            scheduler.schedule(job)
        } catch (error: Throwable) {
            android.util.Log.w(TAG, "Failed to schedule keep-alive restart", error)
        }
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Throwable) {
        }
    }

    companion object {
        private const val TAG = "MithkaPush"
        private const val CHANNEL_VISIBLE = "mithka_push_keepalive_visible_v2"
        private const val CHANNEL_HIDDEN = "mithka_push_keepalive_hidden_v3"
        private const val EXTRA_QUIET = "mithka_push_keepalive_quiet"
        private const val NOTIFICATION_ID = 0x4D58
        private const val JOB_ID = 0x4D59
        private const val RESTART_INTERVAL_MS = 15 * 60 * 1000L

        @Volatile
        private var instance: PushKeepAliveService? = null

        /// Re-posts the foreground notification after a resume/pause, because
        /// only a resumed window suppresses it. Runs on the main thread; the
        /// Activity and this service share the process.
        fun refresh(context: Context) {
            val service = instance ?: return
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                service.applyWindowVisibility()
            }
        }

        @Volatile
        var isRunning: Boolean = false

        @Volatile
        var isForeground: Boolean = false

        fun start(context: Context, quiet: Boolean = false) {
            try {
                ContextCompat.startForegroundService(
                    context.applicationContext,
                    Intent(context.applicationContext, PushKeepAliveService::class.java)
                        .putExtra(EXTRA_QUIET, quiet),
                )
            } catch (error: Throwable) {
                android.util.Log.w(TAG, "Failed to start keep-alive service", error)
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
                (application.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler)
                    .cancel(JOB_ID)
                application.stopService(
                    Intent(application, PushKeepAliveService::class.java),
                )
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
