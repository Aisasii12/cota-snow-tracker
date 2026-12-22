package com.cota.snow.cota_snow

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Native Android background worker that checks subscribed resorts every 15 min
 * via Open-Meteo (temperature, live snowfall rate, snow depth, 48h forecast).
 * Requires 2 consecutive dry intervals (~30 min without snowfall) before
 * confirming a snowfall has ended to prevent false alerts during brief lulls.
 */
class SnowCheckWorker(
    context: Context,
    params: WorkerParameters
) : Worker(context, params) {

    override fun doWork(): Result {
        val prefs = applicationContext.getSharedPreferences(
            "FlutterSharedPreferences",
            Context.MODE_PRIVATE
        )

        val globalEnabled = prefs.getBoolean("flutter.cota_notifications_enabled", true)
        if (!globalEnabled) return Result.success()

        val vibrationEnabled = prefs.getBoolean("flutter.cota_vibration_enabled", true)
        val forecastAlertsEnabled = prefs.getBoolean("flutter.cota_forecast_alerts_enabled", true)
        val forecastThresholdCm = prefs.getLong("flutter.cota_forecast_threshold_cm", 15L).toInt()

        // Periodically check GitHub Releases for a newer COTA app version even if no resorts are subscribed
        checkForAppUpdate(prefs, vibrationEnabled)

        val watchedJson = prefs.getString("flutter.cota_bg_watched_resorts", null) ?: return Result.success()
        val watchedArray = try {
            JSONArray(watchedJson)
        } catch (_: Exception) {
            return Result.success()
        }
        if (watchedArray.length() == 0) return Result.success()

        val lats = mutableListOf<String>()
        val lons = mutableListOf<String>()
        val elevs = mutableListOf<String>()
        val resorts = mutableListOf<JSONObject>()

        for (i in 0 until watchedArray.length()) {
            val item = watchedArray.optJSONObject(i) ?: continue
            resorts.add(item)
            lats.add(String.format(java.util.Locale.US, "%.4f", item.optDouble("lat", 42.6)))
            lons.add(String.format(java.util.Locale.US, "%.4f", item.optDouble("lon", 0.9)))
            elevs.add(item.optInt("elevationMid", 2000).toString())
        }
        if (resorts.isEmpty()) return Result.success()

        val apiUrl = "https://api.open-meteo.com/v1/forecast" +
            "?latitude=${lats.joinToString(",")}" +
            "&longitude=${lons.joinToString(",")}" +
            "&elevation=${elevs.joinToString(",")}" +
            "&current=temperature_2m,snowfall,snow_depth" +
            "&hourly=snowfall" +
            "&daily=snowfall_sum" +
            "&forecast_days=4&timezone=Europe%2FMadrid"

        val responseText = try {
            val conn = (URL(apiUrl).openConnection() as HttpURLConnection).apply {
                connectTimeout = 8000
                readTimeout = 8000
                requestMethod = "GET"
            }
            if (conn.responseCode != 200) return Result.retry()
            conn.inputStream.bufferedReader().use { it.readText() }
        } catch (_: Exception) {
            return Result.retry()
        }

        val entries = try {
            if (responseText.trim().startsWith("[")) {
                JSONArray(responseText)
            } else {
                JSONArray().put(JSONObject(responseText))
            }
        } catch (_: Exception) {
            return Result.success()
        }

        val stateMap = try {
            JSONObject(prefs.getString("flutter.cota_bg_snow_states", "{}") ?: "{}")
        } catch (_: Exception) {
            JSONObject()
        }

        val nowMs = System.currentTimeMillis()
        val todayEpochDay = nowMs / 86_400_000L
        val minDryDurationMs = 45L * 60_000L // 45 min reales sin nieve

        for (i in 0 until minOf(resorts.size, entries.length())) {
            val resort = resorts[i]
            val id = resort.optString("id")
            val name = resort.optString("name")
            val loc = resort.optString("location")
            val entry = entries.optJSONObject(i) ?: continue
            val current = entry.optJSONObject("current") ?: continue
            val daily = entry.optJSONObject("daily")
            val hourly = entry.optJSONObject("hourly")

            val temp = current.optDouble("temperature_2m", 0.0).roundToInt()
            val snowRate = current.optDouble("snowfall", 0.0)
            val liveDepthCm = if (current.has("snow_depth") && !current.isNull("snow_depth")) {
                (current.optDouble("snow_depth", 0.0) * 100.0).roundToInt()
            } else {
                resort.optInt("depthMax", 60)
            }
            val isSnowing = snowRate > 0.05

            // Comprueba si se espera nieve en las próximas 3 horas para no cerrar por una pausa corta
            var snowExpectedSoon = false
            val currentTime = current.optString("time", "")
            val hourlyTimes = hourly?.optJSONArray("time")
            val hourlySnow = hourly?.optJSONArray("snowfall")
            if (currentTime.length >= 13 && hourlyTimes != null && hourlySnow != null) {
                val hourPrefix = currentTime.substring(0, 13)
                var curIdx = -1
                for (h in 0 until hourlyTimes.length()) {
                    if (hourlyTimes.optString(h, "").startsWith(hourPrefix)) {
                        curIdx = h
                        break
                    }
                }
                if (curIdx >= 0) {
                    val endIdx = minOf(curIdx + 3, hourlySnow.length() - 1)
                    for (h in (curIdx + 1)..endIdx) {
                        if (hourlySnow.optDouble(h, 0.0) > 0.1) {
                            snowExpectedSoon = true
                            break
                        }
                    }
                }
            }

            val dailySums = daily?.optJSONArray("snowfall_sum")
            val next48h = ((dailySums?.optDouble(1, 0.0) ?: 0.0) +
                (dailySums?.optDouble(2, 0.0) ?: 0.0)).roundToInt()

            val prev = stateMap.optJSONObject(id)
            if (prev == null) {
                // Primera observación: guardar estado base sin disparar alerta falsa
                val init = JSONObject().apply {
                    put("wasSnowing", isSnowing)
                    put("dryStreak", 0)
                    put("drySinceMs", 0L)
                    put("stormAccumCm", if (isSnowing) max(0.5, snowRate) else 0.0)
                    put("lastCheckMs", nowMs)
                    put("depthBefore", liveDepthCm)
                    put("pistesBefore", resort.optInt("pistesOpen", 20))
                    put("kmBefore", resort.optDouble("kmOpen", 25.0))
                    put("lastForecastAlertDay", todayEpochDay)
                }
                stateMap.put(id, init)
                continue
            }

            var wasSnowing = prev.optBoolean("wasSnowing", false)
            var dryStreak = prev.optInt("dryStreak", 0)
            var drySinceMs = prev.optLong("drySinceMs", 0L)
            var stormAccumCm = prev.optDouble("stormAccumCm", 0.0)
            val lastCheckMs = prev.optLong("lastCheckMs", nowMs)
            var depthBefore = prev.optInt("depthBefore", liveDepthCm)
            val pistesBefore = prev.optInt("pistesBefore", resort.optInt("pistesOpen", 20))
            val kmBefore = prev.optDouble("kmBefore", resort.optDouble("kmOpen", 25.0))
            val lastForecastAlertDay = prev.optLong("lastForecastAlertDay", 0L)

            val elapsedHours = ((nowMs - lastCheckMs).toDouble() / 3_600_000.0).coerceIn(0.15, 2.0)

            if (!wasSnowing && isSnowing) {
                wasSnowing = true
                dryStreak = 0
                drySinceMs = 0L
                stormAccumCm = max(0.5, snowRate * elapsedHours)
                depthBefore = liveDepthCm
                val rateStr = String.format(java.util.Locale.US, "%.1f", max(0.5, snowRate))
                sendNotification(
                    id = id.hashCode() + 101,
                    title = "Empieza a nevar · $name",
                    body = "Nieve activa en $loc ($temp°C · ~$rateStr cm/h). Previsión de +$next48h cm en 48 h.",
                    vibrate = vibrationEnabled
                )
            } else if (wasSnowing && isSnowing) {
                dryStreak = 0
                drySinceMs = 0L
                stormAccumCm += snowRate * elapsedHours
            } else if (wasSnowing && !isSnowing) {
                if (snowExpectedSoon) {
                    // Pausa breve dentro de la misma borrasca: no darla por terminada aún
                    dryStreak = 0
                    drySinceMs = 0L
                } else {
                    if (drySinceMs <= 0L) {
                        drySinceMs = nowMs
                        dryStreak = 1
                    } else {
                        dryStreak += 1
                    }
                    if (dryStreak >= 2 && (nowMs - drySinceMs) >= minDryDurationMs) {
                        val depthDiff = liveDepthCm - depthBefore
                        val gainedCm = max(1, max(depthDiff, stormAccumCm.roundToInt()))
                        val depthAfter = max(liveDepthCm, depthBefore + gainedCm)
                        sendNotification(
                            id = id.hashCode() + 202,
                            title = "Nevada finalizada · $name (+$gainedCm cm)",
                            body = "Han pasado más de 45 min sin precipitación. Acumulados +$gainedCm cm nuevos (espesor: $depthBefore cm → $depthAfter cm). Abre COTA para ver las pistas y km recién abiertos.",
                            vibrate = vibrationEnabled
                        )
                        wasSnowing = false
                        dryStreak = 0
                        drySinceMs = 0L
                        stormAccumCm = 0.0
                        depthBefore = liveDepthCm
                    }
                }
            } else {
                dryStreak = 0
                drySinceMs = 0L
                depthBefore = liveDepthCm
            }

            if (forecastAlertsEnabled && next48h >= forecastThresholdCm && lastForecastAlertDay != todayEpochDay) {
                sendNotification(
                    id = id.hashCode() + 303,
                    title = "Previsión de nevada · $name (+$next48h cm)",
                    body = "Se esperan +$next48h cm en las próximas 48 h en $loc (supera tu umbral de $forecastThresholdCm cm).",
                    vibrate = vibrationEnabled
                )
            }

            val updated = JSONObject().apply {
                put("wasSnowing", wasSnowing)
                put("dryStreak", dryStreak)
                put("drySinceMs", drySinceMs)
                put("stormAccumCm", stormAccumCm)
                put("lastCheckMs", nowMs)
                put("depthBefore", depthBefore)
                put("pistesBefore", pistesBefore)
                put("kmBefore", kmBefore)
                put(
                    "lastForecastAlertDay",
                    if (forecastAlertsEnabled && next48h >= forecastThresholdCm) todayEpochDay else lastForecastAlertDay
                )
            }
            stateMap.put(id, updated)
        }

        prefs.edit().putString("flutter.cota_bg_snow_states", stateMap.toString()).apply()
        return Result.success()
    }

    private fun checkForAppUpdate(
    prefs: android.content.SharedPreferences,
    vibrationEnabled: Boolean
) {
    try {
        val autoCheck = prefs.getBoolean("flutter.cota_auto_check_updates", true)
        if (!autoCheck) return

        val nowMs = System.currentTimeMillis()
        val lastCheckMs = prefs.getLong("flutter.cota_last_bg_update_check_ms", 0L)
        // 15 min (WorkManager ya limita a >=15 min; GitHub permite 60 req/h sin token)
        val minIntervalMs = 15L * 60_000L
        if (nowMs - lastCheckMs < minIntervalMs) return

        val repo = prefs.getString("flutter.cota_github_repo", "Aisasii12/cota-snow-tracker")
            ?.trim()
            ?.ifEmpty { "Aisasii12/cota-snow-tracker" }
            ?: "Aisasii12/cota-snow-tracker"
        val token = prefs.getString("flutter.cota_github_token", "")?.trim() ?: ""

        val installedVersion = try {
            applicationContext.packageManager
                .getPackageInfo(applicationContext.packageName, 0)
                .versionName ?: "1.0.0"
        } catch (_: Exception) {
            "1.0.0"
        }

        val url = URL("https://api.github.com/repos/$repo/releases/latest")
        fun fetchRelease(useToken: Boolean): Pair<Int, String?> {
            val conn = (url.openConnection() as HttpURLConnection).apply {
                connectTimeout = 8000
                readTimeout = 8000
                requestMethod = "GET"
                setRequestProperty("Accept", "application/vnd.github+json")
                setRequestProperty("User-Agent", "COTA-Snow-App/$installedVersion")
                if (useToken && token.isNotEmpty()) {
                    setRequestProperty("Authorization", "Bearer $token")
                }
            }
            return try {
                val code = conn.responseCode
                val body = if (code == 200) {
                    conn.inputStream.bufferedReader().use { it.readText() }
                } else null
                Pair(code, body)
            } finally {
                conn.disconnect()
            }
        }

        var (code, body) = fetchRelease(useToken = token.isNotEmpty())
        if ((code == 401 || code == 403) && token.isNotEmpty()) {
            val retry = fetchRelease(useToken = false)
            code = retry.first
            body = retry.second
        }
        if (code != 200 || body.isNullOrBlank()) return

        // Guardar timestamp SOLO si GitHub respondió 200
        prefs.edit().putLong("flutter.cota_last_bg_update_check_ms", nowMs).apply()

        val json = JSONObject(body)
        val tagName = json.optString("tag_name", "").trim()
        if (tagName.isEmpty()) return

        val latestVersion = normalizeVersion(tagName)
        if (!isNewerVersion(latestVersion, installedVersion)) return

        val lastNotified = prefs.getString("flutter.cota_last_notified_update_tag", "") ?: ""
        if (lastNotified == tagName) return

        // No quemar el tag si Android tiene bloqueadas las notificaciones
        if (!NotificationManagerCompat.from(applicationContext).areNotificationsEnabled()) return

        val sent = sendNotification(
            id = 904200,
            title = "Nueva actualización de COTA · v$latestVersion",
            body = "Ya está disponible COTA v$latestVersion. Abre la app para descargar e instalar.",
            vibrate = vibrationEnabled,
            isUpdate = true
        )
        if (sent) {
            prefs.edit().putString("flutter.cota_last_notified_update_tag", tagName).apply()
        }
    } catch (_: Exception) {
        // Never fail snow monitoring if GitHub is unreachable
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

    private fun sendNotification(
        id: Int,
        title: String,
        body: String,
        vibrate: Boolean,
        isUpdate: Boolean = false
    ): Boolean {
        val manager = applicationContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channelId = if (isUpdate) {
            if (vibrate) "cota_app_updates_vibrate" else "cota_app_updates_silent"
        } else {
            if (vibrate) "cota_snow_alerts_vibrate" else "cota_snow_alerts_silent"
        }
        val channelName = if (isUpdate) {
            if (vibrate) "Actualizaciones de la app (con vibración)" else "Actualizaciones de la app (sin vibración)"
        } else {
            if (vibrate) "Alertas de nevada (con vibración)" else "Alertas de nevada (sin vibración)"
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
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getActivity(applicationContext, id, launchIntent, piFlags)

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
            manager.notify(id, builder.build())
            true
        } catch (_: SecurityException) {
            false
        }
    }
}
