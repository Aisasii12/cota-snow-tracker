package com.cota.snow.cota_snow

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.os.Build
import androidx.core.content.ContextCompat
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import org.json.JSONArray
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.util.Calendar
import java.util.concurrent.TimeUnit
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

data class ResortBound(
    val id: String,
    val name: String,
    val minLat: Double,
    val maxLat: Double,
    val minLon: Double,
    val maxLon: Double
) {
    fun distanceToPerimeterKm(lat: Double, lon: Double): Double {
        val cLat = lat.coerceIn(minLat, maxLat)
        val cLon = lon.coerceIn(minLon, maxLon)
        if (cLat == lat && cLon == lon) return 0.0
        return FriendLocationHelper.haversineKm(lat, lon, cLat, cLon)
    }
}

data class FriendBgConfig(
    val enabled: Boolean,
    val dbUrl: String,
    val groupCode: String,
    val memberId: String,
    val memberName: String,
    val colorHex: String,
    val currentResortId: String,
    val currentResortName: String,
    val isRestingInResort: Boolean = false
)

data class ResortEvalResult(
    val insideResort: ResortBound?,
    val nearestResort: ResortBound?,
    val distanceToMapKm: Double
)

object FriendLocationHelper {
    private const val PREFS_NAME = "cota_friend_bg_config"
    private const val WORK_UNIQUE_NAME = "cota_friend_presence_check"

    fun saveConfig(
        context: Context,
        enabled: Boolean,
        dbUrl: String,
        groupCode: String,
        memberId: String,
        memberName: String,
        colorHex: String,
        currentResortId: String,
        currentResortName: String,
        resortBoundsJson: String?,
        isRestingInResort: Boolean = false
    ) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val ed = prefs.edit()
            .putBoolean("enabled", enabled)
            .putBoolean("isRestingInResort", isRestingInResort)
            .putString("dbUrl", dbUrl)
            .putString("groupCode", groupCode)
            .putString("memberId", memberId)
            .putString("memberName", memberName)
            .putString("colorHex", colorHex)
            .putString("currentResortId", currentResortId)
            .putString("currentResortName", currentResortName)
        if (!resortBoundsJson.isNullOrBlank()) {
            ed.putString("resortBoundsJson", resortBoundsJson)
        }
        ed.apply()
    }

    fun setSharingPausedByNotification(context: Context) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean("enabled", false)
            .apply()
        context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .edit()
            .putBoolean("flutter.cota_friend_sharing_enabled", false)
            .apply()
        cancelPresenceCheck(context)
    }

    fun loadConfig(context: Context): FriendBgConfig {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return FriendBgConfig(
            enabled = prefs.getBoolean("enabled", false),
            dbUrl = prefs.getString("dbUrl", "")?.trim() ?: "",
            groupCode = prefs.getString("groupCode", "")?.trim() ?: "",
            memberId = prefs.getString("memberId", "")?.trim() ?: "",
            memberName = prefs.getString("memberName", "Esquiador")?.trim().orEmpty().ifEmpty { "Esquiador" },
            colorHex = prefs.getString("colorHex", "#06B6D4")?.trim().orEmpty().ifEmpty { "#06B6D4" },
            currentResortId = prefs.getString("currentResortId", "")?.trim() ?: "",
            currentResortName = prefs.getString("currentResortName", "")?.trim() ?: "",
            isRestingInResort = prefs.getBoolean("isRestingInResort", false)
        )
    }

    fun loadBounds(context: Context): List<ResortBound> {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val raw = prefs.getString("resortBoundsJson", null) ?: return emptyList()
        return try {
            val arr = JSONArray(raw)
            val list = ArrayList<ResortBound>(arr.length())
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val id = o.optString("id", "")
                if (id.isEmpty()) continue
                list.add(
                    ResortBound(
                        id = id,
                        name = o.optString("name", id),
                        minLat = o.optDouble("minLat", 0.0),
                        maxLat = o.optDouble("maxLat", 0.0),
                        minLon = o.optDouble("minLon", 0.0),
                        maxLon = o.optDouble("maxLon", 0.0)
                    )
                )
            }
            list
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun hasFineOrCoarseLocation(context: Context): Boolean {
        val fine = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION)
        val coarse = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_COARSE_LOCATION)
        return fine == PackageManager.PERMISSION_GRANTED || coarse == PackageManager.PERMISSION_GRANTED
    }

    fun hasBackgroundLocation(context: Context): Boolean {
        if (!hasFineOrCoarseLocation(context)) return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.ACCESS_BACKGROUND_LOCATION
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    /**
     * Convierte la altitud GPS a altitud real sobre el nivel del mar (MSL):
     * - En Android 14+ usa `mslAltitudeMeters` si el proveedor la aporta.
     * - En versiones anteriores resta la ondulación del geoide en España/Andorra (~49 m)
     *   a la altura elipsoidal WGS84 que devuelve `Location.getAltitude()`.
     */
    fun extractSeaLevelAltitudeM(loc: Location): Double? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                if (loc.hasMslAltitude()) {
                    val msl = loc.mslAltitudeMeters
                    if (msl.isFinite()) return msl
                }
            } catch (_: Exception) {
            }
        }
        if (!loc.hasAltitude()) return null
        val raw = loc.altitude
        if (!raw.isFinite()) return null
        return raw - 49.0
    }

    fun haversineKm(lat1: Double, lon1: Double, lat2: Double, lon2: Double): Double {
        val r = 6371.0
        val dLat = Math.toRadians(lat2 - lat1)
        val dLon = Math.toRadians(lon2 - lon1)
        val a = sin(dLat / 2.0) * sin(dLat / 2.0) +
            cos(Math.toRadians(lat1)) * cos(Math.toRadians(lat2)) *
            sin(dLon / 2.0) * sin(dLon / 2.0)
        return r * 2.0 * atan2(sqrt(a), sqrt(max(0.0, 1.0 - a)))
    }

    fun evaluatePosition(
        lat: Double,
        lon: Double,
        bounds: List<ResortBound>,
        extraMarginKm: Double = 0.0
    ): ResortEvalResult {
        var inside: ResortBound? = null
        var nearest: ResortBound? = null
        var bestDist = Double.POSITIVE_INFINITY
        for (b in bounds) {
            val d = b.distanceToPerimeterKm(lat, lon)
            if (d < bestDist) {
                bestDist = d
                nearest = b
            }
            if (d <= extraMarginKm && inside == null) {
                inside = b
            }
        }
        return ResortEvalResult(inside, nearest, bestDist)
    }

    fun isOvernightNow(): Boolean {
        val hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
        return hour >= 20 || hour < 7
    }

    fun isAfterLiftsCloseNow(): Boolean {
        val cal = Calendar.getInstance()
        val hour = cal.get(Calendar.HOUR_OF_DAY)
        val minute = cal.get(Calendar.MINUTE)
        return (hour == 17 && minute >= 30) || hour >= 18 || hour < 7
    }

    fun computeAdaptiveDelaySeconds(
        distanceKm: Double,
        isStationaryAfterSki: Boolean = false
    ): Long {
        val cal = Calendar.getInstance()
        val hour = cal.get(Calendar.HOUR_OF_DAY)
        val isOvernight = hour >= 20 || hour < 7

        fun secondsUntilMorning0730(): Long {
            val target = Calendar.getInstance().apply {
                set(Calendar.HOUR_OF_DAY, 7)
                set(Calendar.MINUTE, 30)
                set(Calendar.SECOND, 0)
                set(Calendar.MILLISECOND, 0)
                if (!after(cal)) {
                    add(Calendar.DAY_OF_YEAR, 1)
                }
            }
            val diffSec = (target.timeInMillis - cal.timeInMillis) / 1000L
            return diffSec.coerceIn(1800L, 11L * 3600L)
        }

        if (isStationaryAfterSki) {
            return if (isOvernight) secondsUntilMorning0730() else 1800L
        }

        val daySec: Long = when {
            !distanceKm.isFinite() -> 3600L
            distanceKm <= 0.3 -> 45L
            distanceKm <= 1.5 -> 120L
            distanceKm <= 5.0 -> 300L
            distanceKm <= 15.0 -> 600L
            else -> ((distanceKm / 2.0) * 0.65).roundToInt().coerceIn(10, 180) * 60L
        }

        if (isOvernight) {
            val untilMorning = secondsUntilMorning0730()
            if (distanceKm <= 25.0) return untilMorning
            val longer = max(daySec, 7200L)
            return min(longer, untilMorning)
        }
        return daySec
    }

    fun scheduleNextPresenceCheck(context: Context, delaySeconds: Long) {
        try {
            val wm = WorkManager.getInstance(context.applicationContext)
            val safeDelay = delaySeconds.coerceIn(45L, 11L * 3600L)
            val req = OneTimeWorkRequestBuilder<FriendPresenceWorker>()
                .setInitialDelay(safeDelay, TimeUnit.SECONDS)
                .setConstraints(
                    Constraints.Builder()
                        .setRequiredNetworkType(NetworkType.CONNECTED)
                        .build()
                )
                .build()
            wm.enqueueUniqueWork(WORK_UNIQUE_NAME, ExistingWorkPolicy.REPLACE, req)
        } catch (_: Exception) {
        }
    }

    fun cancelPresenceCheck(context: Context) {
        try {
            WorkManager.getInstance(context.applicationContext).cancelUniqueWork(WORK_UNIQUE_NAME)
        } catch (_: Exception) {
        }
    }

    fun patchLocationToFirebase(
        cfg: FriendBgConfig,
        lat: Double,
        lon: Double,
        altitudeM: Double?,
        accuracyM: Double,
        resortId: String,
        resortName: String,
        clearStalePiste: Boolean = false
    ): Boolean {
        if (cfg.dbUrl.isEmpty() || cfg.groupCode.isEmpty() || cfg.memberId.isEmpty()) return false
        return try {
            val cleanBase = cfg.dbUrl.trimEnd('/')
            val url = URL("$cleanBase/groups/${cfg.groupCode}/members/${cfg.memberId}.json")
            val body = JSONObject().apply {
                put("name", cfg.memberName)
                put("colorHex", cfg.colorHex)
                put("lat", lat)
                put("lon", lon)
                if (altitudeM != null && altitudeM.isFinite()) {
                    put("altitudeM", altitudeM)
                }
                if (clearStalePiste) {
                    put("pisteOrLift", JSONObject.NULL)
                }
                put("accuracyM", accuracyM)
                put("resortId", resortId)
                put("resortName", resortName)
                put("updatedAtMs", System.currentTimeMillis())
            }
            val conn = (url.openConnection() as HttpURLConnection).apply {
                connectTimeout = 8000
                readTimeout = 8000
                requestMethod = "POST"
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("X-HTTP-Method-Override", "PATCH")
                doOutput = true
            }
            OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { writer ->
                writer.write(body.toString())
                writer.flush()
            }
            val code = conn.responseCode
            conn.disconnect()
            code in 200..299
        } catch (_: Exception) {
            false
        }
    }
}
