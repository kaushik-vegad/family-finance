package app.familyfinance.family_finance

import android.Manifest
import android.app.Activity
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import java.util.concurrent.Executors

/**
 * Reminders about bills and EMIs, shown by the phone itself: the app works out
 * the messages and leaves them here, and an alarm shows each on its morning.
 * Nothing is sent to a server. The messages are kept encrypted.
 */
class PaymentReminders(private val activity: Activity, messenger: BinaryMessenger) {
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var asking: MethodChannel.Result? = null

    init {
        MethodChannel(messenger, "family_finance/reminders").setMethodCallHandler { call, result ->
            when (call.method) {
                "allowed" -> result.success(ReminderAlarms.allowed(activity))
                "ask" -> ask(result)
                "settings" -> result.success(openSettings())
                "test" -> run(result) {
                    ReminderAlarms.show(
                        activity.applicationContext,
                        "Reminders are working",
                        "You will be told here when a bill or EMI is due.",
                    )
                }
                "set" -> {
                    val items = call.argument<String>("items") ?: "[]"
                    run(result) { ReminderAlarms.replace(activity.applicationContext, items) }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun run(result: MethodChannel.Result, block: () -> Unit) {
        executor.execute {
            val done = try {
                block()
                true
            } catch (_: Exception) {
                false
            }
            main.post { result.success(done) }
        }
    }

    private fun ask(result: MethodChannel.Result) {
        val granted = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        if (granted || asking != null) {
            result.success(ReminderAlarms.allowed(activity))
            return
        }
        asking = result
        activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST)
    }

    /** The activity passes the person's answer on. */
    fun answered(requestCode: Int) {
        if (requestCode != REQUEST) return
        asking?.success(ReminderAlarms.allowed(activity))
        asking = null
    }

    private fun openSettings(): Boolean = try {
        activity.startActivity(
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName),
        )
        true
    } catch (_: Exception) {
        false
    }

    fun close() {
        asking = null
        executor.shutdown()
    }

    private companion object {
        const val REQUEST = 7301
    }
}

/** The messages waiting, and the one alarm set for the next of them. */
object ReminderAlarms {
    private const val CHANNEL = "payments"
    private const val PREFS = "payment_reminders"
    private const val KEY = "items"

    /** A message missed by more than this (phone off) is not shown any more. */
    private const val TOO_LATE_MS = 18 * 60 * 60 * 1000L

    private class Item(val at: Long, val title: String, val body: String)

    fun allowed(context: Context): Boolean =
        context.getSystemService(NotificationManager::class.java).areNotificationsEnabled()

    /** [items] is a JSON list of {at, title, body}, or "[]" for none. */
    @Synchronized
    fun replace(context: Context, items: String) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (read(items).isEmpty()) {
            prefs.edit().remove(KEY).apply()
        } else {
            prefs.edit().putString(KEY, SnapshotCrypto.seal(items)).apply()
        }
        setNextAlarm(context)
    }

    /** Shows what is due by now, then waits for the next one. */
    @Synchronized
    fun showDue(context: Context) {
        val now = System.currentTimeMillis()
        val done = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        // Later than now only when the clock was set back since.
        val last = done.getLong("shown", 0L).takeIf { it <= now } ?: 0L
        // Only the newest: each morning's message covers the day before too.
        waiting(context)
            .filter { it.at <= now && it.at > last && now - it.at < TOO_LATE_MS }
            .maxByOrNull { it.at }
            ?.let { show(context, it.title, it.body) }
        done.edit().putLong("shown", now).apply()
        setNextAlarm(context)
    }

    @Synchronized
    fun setNextAlarm(context: Context) {
        val alarms = context.getSystemService(AlarmManager::class.java)
        val intent = PendingIntent.getBroadcast(
            context,
            0,
            Intent(context, ReminderReceiver::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        alarms.cancel(intent)
        val now = System.currentTimeMillis()
        val next = waiting(context).filter { it.at > now }.minByOrNull { it.at } ?: return
        // Not an exact alarm, which needs a special permission: Android may
        // show it a little later when the phone is asleep.
        alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next.at, intent)
    }

    fun show(context: Context, title: String, body: String) {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "Bills and EMIs", NotificationManager.IMPORTANCE_DEFAULT),
        )
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName)
        val tap = open?.let { PendingIntent.getActivity(context, 1, it, PendingIntent.FLAG_IMMUTABLE) }
        fun builder() = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_reminder)
            .setColor(0xFF6D4AFF.toInt())
            .setContentIntent(tap)
            .setAutoCancel(true)
        // On a locked phone that hides private content, no names or amounts.
        val outside = builder().setContentTitle("Family Finance")
            .setContentText("You have a payment reminder").build()
        manager.notify(
            1,
            builder()
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(Notification.BigTextStyle().bigText(body))
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setPublicVersion(outside)
                .build(),
        )
    }

    private fun waiting(context: Context): List<Item> = try {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, null)
            ?.let { read(SnapshotCrypto.open(it)) } ?: emptyList()
    } catch (_: Exception) {
        emptyList()
    }

    private fun read(json: String): List<Item> {
        val list = JSONArray(json)
        return (0 until list.length()).map {
            val item = list.getJSONObject(it)
            Item(item.getLong("at"), item.getString("title"), item.getString("body"))
        }
    }
}

/** The alarm, and the moments Android forgets alarms: a restart, an update. */
class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        try {
            ReminderAlarms.showDue(context)
        } catch (_: Exception) {
            // Opening the app sets the reminders again.
        }
    }
}
