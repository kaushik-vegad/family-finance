package app.familyfinance.family_finance

import android.annotation.TargetApi
import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter

/**
 * Why the app closed by itself last time, so the next start can say so instead
 * of nobody knowing. Android 11 and later remember it; for errors in the app's
 * own Android code the place is written down here too. It stays on the phone.
 */
class CrashNotes(private val context: Context, messenger: BinaryMessenger) {
    init {
        MethodChannel(messenger, "family_finance/crash").setMethodCallHandler { call, result ->
            when (call.method) {
                "last" -> result.success(
                    try {
                        last()
                    } catch (_: Exception) {
                        null
                    },
                )
                else -> result.notImplemented()
            }
        }
    }

    /** "time|reason|details", once for each time the app closed; else null. */
    private fun last(): String? {
        val prefs = context.getSharedPreferences("crash_notes", Context.MODE_PRIVATE)
        val seen = prefs.getLong("seen", 0L)
        val file = File(context.filesDir, FILE)
        val written = if (file.exists()) file.readText() else ""
        val writtenAt = if (file.exists()) file.lastModified() else 0L

        var at = 0L
        var reason = ""
        var details = ""
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val exit = lastExit()
            if (exit != null) {
                at = exit.first
                reason = exit.second
                details = exit.third
            }
        }
        if (writtenAt > 0 && writtenAt > at - NEAR_MS) {
            if (at == 0L) at = writtenAt
            if (reason.isEmpty()) reason = "error"
            details = "$details\n$written".trim()
        }
        if (at <= seen) return null
        prefs.edit().putLong("seen", at).apply()
        file.delete()
        return "$at|$reason|$details"
    }

    @TargetApi(Build.VERSION_CODES.R)
    private fun lastExit(): Triple<Long, String, String>? {
        val manager = context.getSystemService(ActivityManager::class.java) ?: return null
        for (exit in manager.getHistoricalProcessExitReasons(context.packageName, 0, 10)) {
            val open = exit.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE
            val reason = when (exit.reason) {
                ApplicationExitInfo.REASON_CRASH -> "error"
                ApplicationExitInfo.REASON_CRASH_NATIVE -> "native"
                ApplicationExitInfo.REASON_ANR -> "stuck"
                ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "start"
                // In the background this is ordinary.
                ApplicationExitInfo.REASON_LOW_MEMORY -> if (open) "memory" else ""
                else -> ""
            }
            if (reason.isEmpty()) continue
            return Triple(
                exit.timestamp,
                reason,
                "${exit.description ?: ""} (Android ${Build.VERSION.RELEASE}, ${Build.MANUFACTURER} " +
                    "${Build.MODEL}, memory ${exit.pss / 1024} MB)",
            )
        }
        return null
    }

    companion object {
        private const val FILE = "last_crash.txt"
        private const val NEAR_MS = 60_000L
        private var installed = false

        /** Writes down an error nobody caught, then lets Android close the app as usual. */
        @Synchronized
        fun install(context: Context) {
            if (installed) return
            installed = true
            val before = Thread.getDefaultUncaughtExceptionHandler()
            val file = File(context.filesDir, FILE)
            Thread.setDefaultUncaughtExceptionHandler { thread, error ->
                try {
                    val text = StringWriter().also { error.printStackTrace(PrintWriter(it)) }.toString()
                    file.writeText(text.take(4000))
                } catch (_: Throwable) {
                }
                before?.uncaughtException(thread, error)
            }
        }
    }
}
