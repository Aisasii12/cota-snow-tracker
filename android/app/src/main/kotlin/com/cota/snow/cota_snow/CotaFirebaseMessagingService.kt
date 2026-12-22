package com.cota.snow.cota_snow

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import kotlin.math.max

class CotaFirebaseMessagingService : FirebaseMessagingService() {

    override fun onNewToken(token: String) {
        super.onNewToken(token)
        try {
            FirebaseMessaging.getInstance().subscribeToTopic("cota_updates")
        } catch (_: Exception) {
        }
    }

    override fun onMessageReceived(message: RemoteMessage) {
        super.onMessageReceived(message)
        if (message.data["type"] != "app_update") return

        val tagName = message.data["tag"]?.trim().orEmpty()
        if (tagName.isEmpty()) return

        val prefs = applicationContext.getSharedPreferences(
            "FlutterSharedPreferences",
            Context.MODE_PRIVATE
        )
        val globalEnabled = prefs.getBoolean("flutter.cota_notifications_enabled", true)
        val autoCheck = prefs.getBoolean("flutter.cota_auto_check_updates", true)
        if (!globalEnabled || !autoCheck) return

        val installedVersion = try {
            applicationContext.packageManager
                .getPackageInfo(applicationContext.packageName, 0)
                .versionName ?: "1.0.0"
        } catch (_: Exception) {
            "1.0.0"
        }

        val latestVersion = normalizeVersion(message.data["version"] ?: tagName)
        if (!isNewerVersion(latestVersion, installedVersion)) return

        val lastNotified = prefs.getString("flutter.cota_last_notified_update_tag", "") ?: ""
        if (lastNotified == tagName) return

        if (!NotificationManagerCompat.from(applicationContext).areNotificationsEnabled()) return

        val vibrate = prefs.getBoolean("flutter.cota_vibration_enabled", true)
        val sent = showUpdateNotification(latestVersion, vibrate)
        if (sent) {
            prefs.edit().putString("flutter.cota_last_notified_update_tag", tagName).apply()
        }
    }

    private fun showUpdateNotification(version: String, vibrate: Boolean): Boolean {
        val manager = applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channelId = if (vibrate) "cota_app_updates_vibrate" else "cota_app_updates_silent"
        val channelName = if (vibrate) {
            "Actualizaciones de la app (con vibración)"
        } else {
            "Actualizaciones de la app (sin vibración)"
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                channelName,
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                enableVibration(vibrate)
                if (vibrate) {
                    vibrationPattern = longArrayOf(0, 50, 45, 90)
                }
            }
            manager.createNotificationChannel(channel)
        }

        val launchIntent = Intent(applicationContext, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("cota_open_update", true)
        }
        val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getActivity(applicationContext, 904200, launchIntent, piFlags)

        val title = "Nueva actualización de COTA · v$version"
        val body = "Ya está disponible COTA v$version. Toca para descargar e instalar."

        val builder = NotificationCompat.Builder(applicationContext, channelId)
            .setSmallIcon(R.drawable.ic_stat_cota)
            .setColor(0xFF09090B.toInt())
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)

        if (!vibrate) {
            builder.setVibrate(longArrayOf(0L))
        }

        return try {
            manager.notify(904200, builder.build())
            true
        } catch (_: SecurityException) {
            false
        }
    }

    private fun normalizeVersion(raw: String): String {
        return raw.trim()
            .removePrefix("v")
            .removePrefix("V")
            .substringBefore("+")
            .substringBefore("-")
    }

    private fun isNewerVersion(latestRaw: String, currentRaw: String): Boolean {
        val lParts = normalizeVersion(latestRaw).split(".").map { it.toIntOrNull() ?: 0 }
        val cParts = normalizeVersion(currentRaw).split(".").map { it.toIntOrNull() ?: 0 }
        val len = max(lParts.size, cParts.size)
        for (i in 0 until len) {
            val lv = if (i < lParts.size) lParts[i] else 0
            val cv = if (i < cParts.size) cParts[i] else 0
            if (lv > cv) return true
            if (lv < cv) return false
        }
        return false
    }
}