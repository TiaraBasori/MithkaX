package x.empty.mithka

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import org.json.JSONObject

/**
 * A last-resort notification for messages that arrive while the Flutter
 * engine is not attached (the process was started by the UnifiedPush
 * service). TDLib normally turns pushes into notifications in Dart; without
 * an engine we can only show what the payload already contains, and the tap
 * reopens the app so TDLib can sync.
 */
object PushFallbackNotifier {
    private const val CHANNEL_ID = "mithka_push_messages_v2"
    private const val NOTIFICATION_ID_BASE = 0x4D590000
    private const val PREFS = "mithka_push_notifications"
    private const val KEY_POSTED = "posted_ids"

    /**
     * Telegram's service notifications: they update local state, but there is
     * no message behind them. Without this set a READ_HISTORY push (a chat
     * read on another device) rendered as a "new message" notification with
     * no content at all.
     */
    private val SERVICE_LOC_KEYS = setOf(
        "READ_HISTORY",
        "READ_STORIES",
        "READ_REACTION",
        "MESSAGE_DELETED",
        "STORY_DELETED",
        "MESSAGE_MUTED",
        "SESSION_REVOKE",
        "DC_UPDATE",
        "AUTH_REGION",
        "AUTH_UNKNOWN",
        "LOCKED_MESSAGE",
        "GEO_LIVE_PENDING",
        "OAUTH_REQUEST",
    )

    /// Ids live in prefs, not in a field: the fallback notification is posted
    /// by a process the system may recycle before the app is opened, and a
    /// fresh in-memory set would leave the old entries on the shade forever.
    private fun rememberPosted(context: Context, id: Int) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val stored = prefs.getStringSet(KEY_POSTED, emptySet()) ?: emptySet()
        prefs.edit().putStringSet(KEY_POSTED, stored + id.toString()).apply()
    }

    /**
     * Renders [payload] as a notification and returns whether one was posted.
     *
     * A `false` means the caller should wake the app instead: the payload is
     * either opaque (an encrypted push this process cannot read), a service
     * push with nothing to show, or a message push without arguments. The
     * engine then fetches the truth from the server and posts the real
     * notification, instead of a placeholder no message corresponds to.
     */
    fun post(context: Context, payload: String?): Boolean {
        val app = context.applicationContext
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(
                app,
                Manifest.permission.POST_NOTIFICATIONS,
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            return false
        }
        ensureChannel(app)
        val parsed = parse(app, payload)
        // A service push (history read on another device, deleted messages,
        // session revoked ...) carries a loc_key but no message to show.
        // Rendering it as a generic "new message" is the contentless
        // notification users reported; for READ_HISTORY the only correct
        // action is to retire that chat's entry.
        if (parsed.locKey in SERVICE_LOC_KEYS) {
            if (parsed.locKey == "READ_HISTORY") {
                parsed.chatId?.let { cancelChat(app, it) }
            }
            return false
        }
        // An encrypted push arrives as base64 the native side cannot open
        // (the key lives in TDLib's database), so it parses to no loc_key.
        // Guessing "新消息" from it is what produced a contentless entry for
        // every read receipt; the same goes for a message key without args.
        if (parsed.locKey.isEmpty() || !parsed.hasArguments) return false
        // MUST be the enabled launcher component, not MainActivity: naming the
        // alias target starts a second Activity (and a second FlutterEngine) in
        // a process that already has one, and TDLib aborts on a second receive
        // thread (Client.cpp:285).
        val intent = AppEntry.intent(app).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            parsed.tapPayload?.let {
                putExtra(PushServiceBridge.EXTRA_TAP_PAYLOAD, it)
            }
        }
        val pendingIntent = PendingIntent.getActivity(
            app,
            (parsed.chatId ?: 0L).hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        // Dart redacts the chat name and marks the notification SECRET when the
        // user turns names off on the lock screen. This path runs with no Dart
        // side, so it has to read the same preference itself — otherwise a cold
        // push reveals exactly what the user asked to hide.
        val namesAllowed = lockScreenNamesAllowed(app)
        val notification = NotificationCompat.Builder(app, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_push)
            .setContentTitle(if (namesAllowed) parsed.title else app.getString(R.string.app_name))
            .setVisibility(
                if (namesAllowed) NotificationCompat.VISIBILITY_PRIVATE
                else NotificationCompat.VISIBILITY_SECRET,
            )
            .setContentText(parsed.body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(parsed.body))
            .setAutoCancel(true)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(pendingIntent)
            .build()
        val id = parsed.chatId?.let { notificationIdFor(it) }
            ?: (NOTIFICATION_ID_BASE + (System.currentTimeMillis().hashCode() and 0xFFFF))
        return try {
            NotificationManagerCompat.from(app).notify(id, notification)
            rememberPosted(app, id)
            true
        } catch (_: SecurityException) {
            false
        }
    }

    /** Removes fallback notifications once Dart is up and owns the inbox. */
    fun clear(context: Context) {
        val app = context.applicationContext
        val manager = NotificationManagerCompat.from(app)
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val stored = prefs.getStringSet(KEY_POSTED, emptySet()) ?: emptySet()
        for (value in stored) {
            val id = value.toIntOrNull() ?: continue
            try {
                manager.cancel(id)
            } catch (_: Throwable) {
            }
        }
        prefs.edit().remove(KEY_POSTED).apply()
    }

    /**
     * Removes the notification of one chat. A read on another device arrives
     * as a READ_HISTORY push and must retire what this device already showed,
     * even when no Flutter engine exists to cancel it from Dart.
     */
    fun cancelChat(context: Context, chatId: Long) {
        val app = context.applicationContext
        val id = notificationIdFor(chatId)
        try {
            NotificationManagerCompat.from(app).cancel(id)
        } catch (_: Throwable) {
            return
        }
        val prefs = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val stored = prefs.getStringSet(KEY_POSTED, emptySet()) ?: emptySet()
        val rest = stored - id.toString()
        prefs.edit().putStringSet(KEY_POSTED, rest).apply()
    }

    /**
     * The whole chat id, not its low 16 bits: two conversations 65536 apart
     * would otherwise share a notification and the newer message would open
     * the wrong chat.
     */
    private fun notificationIdFor(chatId: Long): Int =
        NOTIFICATION_ID_BASE + (chatId.hashCode() and 0xFFFF)

    /**
     * The same switch `NotificationPreferences.namesOnLockScreen` reads in
     * Dart. Flutter's legacy shared preferences live in `FlutterSharedPreferences`
     * with a `flutter.` key prefix; the default matches Dart's (names shown).
     */
    private fun lockScreenNamesAllowed(context: Context): Boolean = try {
        context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getBoolean("flutter.mithka.notifications.namesOnLockScreen.v1", true)
    } catch (_: Throwable) {
        true
    }

    private fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(
            CHANNEL_ID,
            context.getString(R.string.push_fallback_channel),
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            setShowBadge(true)
        }
        manager.createNotificationChannel(channel)
    }

    private class Parsed(
        val title: String,
        val body: String,
        val chatId: Long?,
        val tapPayload: String?,
        val locKey: String,
        val hasArguments: Boolean,
    )

    private fun parse(context: Context, payload: String?): Parsed {
        val appName = context.getString(R.string.app_name)
        val fallback = Parsed(
            appName,
            context.getString(R.string.push_fallback_new_message),
            null,
            null,
            "",
            hasArguments = false,
        )
        if (payload.isNullOrBlank()) return fallback
        val root = try {
            JSONObject(payload)
        } catch (_: Throwable) {
            return fallback
        }
        val custom = root.optJSONObject("custom") ?: JSONObject()
        val locKey = root.optString("loc_key", "")
        val arguments = root.optJSONArray("loc_args")
        val args = buildList {
            if (arguments != null) {
                for (index in 0 until arguments.length()) {
                    add(arguments.optString(index, ""))
                }
            }
        }
        val title = args.firstOrNull()?.takeIf { it.isNotBlank() } ?: appName
        val body = when {
            locKey.contains("TEXT") -> args.lastOrNull()?.takeIf { it.isNotBlank() }
                ?: context.getString(R.string.push_fallback_new_message)
            locKey.contains("PHOTO") -> context.getString(R.string.push_fallback_photo)
            locKey.contains("VIDEO") -> context.getString(R.string.push_fallback_video)
            locKey.contains("VOICE") -> context.getString(R.string.push_fallback_voice)
            locKey.contains("AUDIO") || locKey.contains("MUSIC") ->
                context.getString(R.string.push_fallback_audio)
            locKey.contains("STICKER") -> context.getString(R.string.push_fallback_sticker)
            locKey.contains("GIF") -> context.getString(R.string.push_fallback_gif)
            locKey.contains("FILE") || locKey.contains("DOCUMENT") ->
                context.getString(R.string.push_fallback_file)
            locKey.contains("LOCATION") -> context.getString(R.string.push_fallback_location)
            locKey.contains("CONTACT") -> context.getString(R.string.push_fallback_contact)
            locKey.contains("POLL") -> context.getString(R.string.push_fallback_poll)
            locKey.contains("GIFT") -> context.getString(R.string.push_fallback_gift)
            else -> context.getString(R.string.push_fallback_new_message)
        }
        val userId = root.optLong("user_id", 0L)
            .takeIf { it != 0L }
            ?: custom.optLong("user_id", 0L).takeIf { it != 0L }
        val chatId = when {
            custom.optLong("encryption_id", 0L) > 0L ->
                -2_000_000_000_000L + custom.optLong("encryption_id")
            custom.optLong("channel_id", 0L) > 0L ->
                -1_000_000_000_000L - custom.optLong("channel_id")
            custom.optLong("chat_id", 0L) > 0L -> -custom.optLong("chat_id")
            custom.optLong("from_id", 0L) > 0L -> custom.optLong("from_id")
            else -> null
        }
        val messageId = custom.optLong("msg_id", 0L)
            .takeIf { it > 0L }
            ?.shl(20)
        val tapPayload = if (chatId != null) {
            JSONObject().apply {
                put("chat_id", chatId)
                if (messageId != null) put("message_id", messageId)
                put("title", title)
                if (userId != null) put("account_user_id", userId)
            }.toString()
        } else {
            null
        }
        return Parsed(title, body, chatId, tapPayload, locKey, args.isNotEmpty())
    }
}
