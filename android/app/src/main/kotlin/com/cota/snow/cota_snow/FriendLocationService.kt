package com.cota.snow.cota_snow

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import java.util.concurrent.Executors

/**
 * Foreground Service nativo que SOLO corre mientras el usuario está dentro del mapa 3D
 * de una estación de esquí con un grupo activo:
 * - Esquiando: GPS cada 2.5 s / 3 m y subida cada 3 s (>= 5 m).
 * - Parado en cafetería (>= 4 min quieto o todos juntos): GPS relajado (20 s / 15 m)
 *   y latido cada 90 s para ahorrar batería; despierta al instante al moverse >= 20 m.
 * - Al salir de pistas o tras cierre de remontes: se apaga por completo (0% GPS).
 */
class FriendLocationService : Service() {
    companion object {
        const val ACTION_START = "com.cota.snow.action.START_FRIEND_LOCATION"
        const val ACTION_PAUSE = "com.cota.snow.action.PAUSE_FRIEND_LOCATION"
        private const val CHANNEL_ID = "cota_friend_live_location"
        private const val NOTIFICATION_ID = 904310

        private const val EXIT_MARGIN_KM = 0.35
        private const val MIN_MOVING_UPLOAD_MS = 3000L
        private const val BRIEF_STOP_HEARTBEAT_MS = 30000L
        private const val CAFE_BREAK_HEARTBEAT_MS = 90000L
        private const val MIN_UPLOAD_MOVE_M = 5.0
        private const val STATIONARY_RADIUS_M = 20.0
        private const val CAFE_STILL_MS = 4L * 60_000L
        private const val AFTER_SKI_STILL_MS = 20L * 60_000L
    }

    private val uploadExecutor = Executors.newSingleThreadExecutor()
    private val heartbeatHandler = Handler(Looper.getMainLooper())
    private var locationManager: LocationManager? = null
    private var listener: LocationListener? = null
    private var bounds: List<ResortBound> = emptyList()

    private var lastUploadLat: Double? = null
    private var lastUploadLon: Double? = null
    private var lastUploadAlt: Double? = null
    private var lastUploadAcc: Double = 25.0
    private var lastUploadMs: Long = 0L

    private var stationaryLat: Double? = null
    private var stationaryLon: Double? = null
    private var stationarySinceMs: Long = 0L
    private var outsideStreak: Int = 0
    private var activeResortId: String = ""
    private var activeResortName: String = ""
    private var isRestingPowerMode: Boolean = false
    private var clearedExternalRestByMotion: Boolean = false

    private val heartbeatRunnable = object : Runnable {
        override fun run() {
            onHeartbeatTick()
            heartbeatHandler.postDelayed(this, CAFE_BREAK_HEARTBEAT_MS)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_PAUSE) {
            FriendLocationHelper.setSharingPausedByNotification(applicationContext)
            stopTrackingAndSelf()
            return START_NOT_STICKY
        }

        val cfg = FriendLocationHelper.loadConfig(applicationContext)
        if (!cfg.enabled || cfg.dbUrl.isEmpty() || cfg.groupCode.isEmpty() ||
            !FriendLocationHelper.hasFineOrCoarseLocation(applicationContext)
        ) {
            stopTrackingAndSelf()
            return START_NOT_STICKY
        }

        bounds = FriendLocationHelper.loadBounds(applicationContext)
        activeResortId = cfg.currentResortId
        activeResortName = cfg.currentResortName.ifEmpty { "Pistas" }
        val wantsResting = cfg.isRestingInResort
        clearedExternalRestByMotion = false

        val notif = buildNotification(activeResortName, wantsResting)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        } else {
            startForeground(NOTIFICATION_ID, notif)
        }

        FriendLocationHelper.cancelPresenceCheck(applicationContext)
        seedInitialLastKnownIfInsideResort()
        if (listener == null || wantsResting != isRestingPowerMode) {
            isRestingPowerMode = wantsResting
            startLocationListening(resting = isRestingPowerMode)
        }
        heartbeatHandler.removeCallbacks(heartbeatRunnable)
        heartbeatHandler.postDelayed(heartbeatRunnable, CAFE_BREAK_HEARTBEAT_MS)
        return START_STICKY
    }

    @Suppress("MissingPermission")
    private fun seedInitialLastKnownIfInsideResort() {
        if (lastUploadLat != null) return
        try {
            val lm = getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return
            val nowMs = System.currentTimeMillis()
            var best: Location? = null
            for (p in listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)) {
                val cand = try { lm.getLastKnownLocation(p) } catch (_: Exception) { null } ?: continue
                if (nowMs - cand.time <= 5L * 60_000L && (best == null || cand.time > best.time)) {
                    best = cand
                }
            }
            val loc = best ?: return
            val eval = FriendLocationHelper.evaluatePosition(loc.latitude, loc.longitude, bounds, EXIT_MARGIN_KM)
            val inside = eval.insideResort ?: return
            lastUploadLat = loc.latitude
            lastUploadLon = loc.longitude
            lastUploadAlt = FriendLocationHelper.extractSeaLevelAltitudeM(loc)
            lastUploadAcc = if (loc.hasAccuracy()) loc.accuracy.toDouble() else 25.0
            lastUploadMs = nowMs
            activeResortId = inside.id
            activeResortName = inside.name
            if (stationaryLat == null) {
                stationaryLat = loc.latitude
                stationaryLon = loc.longitude
                stationarySinceMs = nowMs
            }
        } catch (_: Exception) {
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Mantiene el servicio activo al cerrar la app desde Recientes mientras estás en pistas.
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        heartbeatHandler.removeCallbacks(heartbeatRunnable)
        stopLocationListening()
        uploadExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun stopTrackingAndSelf() {
        heartbeatHandler.removeCallbacks(heartbeatRunnable)
        stopLocationListening()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    private fun buildNotification(resortName: String, resting: Boolean): Notification {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Ubicación en pistas (Grupo de amigos)",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Mantiene activa tu ubicación solo mientras esquías en una estación"
                setShowBadge(false)
                enableVibration(false)
                setSound(null, null)
            }
            manager.createNotificationChannel(channel)
        }

        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val openPi = PendingIntent.getActivity(this, 1001, openIntent, piFlags)

        val pauseIntent = Intent(this, FriendLocationService::class.java).apply {
            action = ACTION_PAUSE
        }
        val pausePi = PendingIntent.getService(this, 1002, pauseIntent, piFlags)

        val title = if (resting) {
            "COTA · Descanso en $resortName"
        } else {
            "COTA · En pistas ($resortName)"
        }
        val text = if (resting) {
            "Modo ahorro en cafetería/pausa. Vuelve a directo al moverte."
        } else {
            "Compartiendo ubicación en directo. Se apaga al salir de pistas."
        }

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_cota)
            .setColor(0xFF16A34A.toInt())
            .setContentTitle(title)
            .setContentText(text)
            .setOngoing(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_NAVIGATION)
            .setContentIntent(openPi)
            .addAction(0, "Pausar", pausePi)
            .build()
    }

    @Suppress("MissingPermission")
    private fun startLocationListening(resting: Boolean) {
        stopLocationListening()
        val lm = getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return
        locationManager = lm

        val locListener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                handleLocation(location)
            }

            @Deprecated("Deprecated in Java")
            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
            override fun onProviderEnabled(provider: String) {}
            override fun onProviderDisabled(provider: String) {}
        }
        listener = locListener

        val gpsTimeMs = if (resting) 30_000L else 2_500L
        val gpsDistM = if (resting) 20f else 3f
        val netTimeMs = if (resting) 20_000L else 5_000L
        val netDistM = if (resting) 20f else 5f

        try {
            if (lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                lm.requestLocationUpdates(
                    LocationManager.GPS_PROVIDER,
                    gpsTimeMs,
                    gpsDistM,
                    locListener,
                    Looper.getMainLooper()
                )
            }
        } catch (_: Exception) {
        }
        try {
            if (lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
                lm.requestLocationUpdates(
                    LocationManager.NETWORK_PROVIDER,
                    netTimeMs,
                    netDistM,
                    locListener,
                    Looper.getMainLooper()
                )
            }
        } catch (_: Exception) {
        }
    }

    /**
     * Latido de 90 s sin encender el chip GPS:
     * 1) Si llega la noche o llevas >= 20 min quieto tras el cierre (17:30), apaga el servicio (0% GPS).
     * 2) Si llevas >= 4 min quieto en cafetería, baja a modo ahorro automáticamente.
     * 3) Reenvía la última posición conocida para no pasar a "Última vez" estando en cafetería/cola.
     */
    private fun onHeartbeatTick() {
        val cfg = FriendLocationHelper.loadConfig(applicationContext)
        if (!cfg.enabled || cfg.dbUrl.isEmpty() || cfg.groupCode.isEmpty()) {
            stopTrackingAndSelf()
            return
        }
        val nowMs = System.currentTimeMillis()
        val stillMs = if (stationarySinceMs > 0L) (nowMs - stationarySinceMs) else 0L

        if (FriendLocationHelper.isOvernightNow() ||
            (FriendLocationHelper.isAfterLiftsCloseNow() && stillMs >= AFTER_SKI_STILL_MS)
        ) {
            val delaySec = FriendLocationHelper.computeAdaptiveDelaySeconds(
                distanceKm = 0.0,
                isStationaryAfterSki = true
            )
            FriendLocationHelper.scheduleNextPresenceCheck(applicationContext, delaySec)
            stopTrackingAndSelf()
            return
        }

        if (!isRestingPowerMode && stillMs >= CAFE_STILL_MS) {
            isRestingPowerMode = true
            startLocationListening(resting = true)
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIFICATION_ID, buildNotification(activeResortName, true))
        }

        val lat = lastUploadLat ?: return
        val lon = lastUploadLon ?: return
        val rId = activeResortId.ifEmpty { cfg.currentResortId }
        if (rId.isEmpty()) return
        if (nowMs - lastUploadMs >= 85_000L) {
            lastUploadMs = nowMs
            val alt = lastUploadAlt
            val acc = lastUploadAcc
            val rName = activeResortName.ifEmpty { cfg.currentResortName }
            uploadExecutor.execute {
                FriendLocationHelper.patchLocationToFirebase(
                    cfg = cfg,
                    lat = lat,
                    lon = lon,
                    altitudeM = alt,
                    accuracyM = acc,
                    resortId = rId,
                    resortName = rName,
                    clearStalePiste = false
                )
            }
        }
    }

    private fun stopLocationListening() {
        try {
            val lm = locationManager
            val l = listener
            if (lm != null && l != null) {
                lm.removeUpdates(l)
            }
        } catch (_: Exception) {
        }
        listener = null
    }

    private fun handleLocation(loc: Location) {
        val cfg = FriendLocationHelper.loadConfig(applicationContext)
        if (!cfg.enabled || cfg.dbUrl.isEmpty() || cfg.groupCode.isEmpty()) {
            stopTrackingAndSelf()
            return
        }

        val nowMs = System.currentTimeMillis()
        // Descarta lecturas GPS muy ruidosas (>40 m) si ya tenemos una fijación precisa reciente (<30 s)
        if (loc.hasAccuracy() && loc.accuracy > 40f && lastUploadMs > 0L && (nowMs - lastUploadMs) < 30_000L) {
            return
        }
        val eval = FriendLocationHelper.evaluatePosition(
            lat = loc.latitude,
            lon = loc.longitude,
            bounds = bounds,
            extraMarginKm = EXIT_MARGIN_KM
        )
        val inside = eval.insideResort
        if (inside == null) {
            outsideStreak++
            if (outsideStreak >= 3) {
                val delaySec = FriendLocationHelper.computeAdaptiveDelaySeconds(eval.distanceToMapKm)
                FriendLocationHelper.scheduleNextPresenceCheck(applicationContext, delaySec)
                stopTrackingAndSelf()
            }
            return
        }
        outsideStreak = 0

        // Detección de parada (cafetería >= 4 min -> modo ahorro; tras cierre >= 20 min -> dormir hasta mañana)
        var stillMs = 0L
        val anchorLat = stationaryLat
        val anchorLon = stationaryLon
        if (anchorLat == null || anchorLon == null) {
            stationaryLat = loc.latitude
            stationaryLon = loc.longitude
            stationarySinceMs = nowMs
        } else {
            val driftM = FriendLocationHelper.haversineKm(anchorLat, anchorLon, loc.latitude, loc.longitude) * 1000.0
            if (driftM >= STATIONARY_RADIUS_M) {
                stationaryLat = loc.latitude
                stationaryLon = loc.longitude
                stationarySinceMs = nowMs
                stillMs = 0L
                clearedExternalRestByMotion = true
            } else {
                stillMs = nowMs - stationarySinceMs
                if (FriendLocationHelper.isAfterLiftsCloseNow() && stillMs >= AFTER_SKI_STILL_MS) {
                    val delaySec = FriendLocationHelper.computeAdaptiveDelaySeconds(
                        distanceKm = 0.0,
                        isStationaryAfterSki = true
                    )
                    FriendLocationHelper.scheduleNextPresenceCheck(applicationContext, delaySec)
                    stopTrackingAndSelf()
                    return
                }
            }
        }

        val shouldRest = stillMs >= CAFE_STILL_MS || (cfg.isRestingInResort && !clearedExternalRestByMotion)
        var needNotifUpdate = false
        if (shouldRest != isRestingPowerMode) {
            isRestingPowerMode = shouldRest
            startLocationListening(resting = isRestingPowerMode)
            needNotifUpdate = true
        }
        if (inside.name != activeResortName || inside.id != activeResortId) {
            activeResortId = inside.id
            activeResortName = inside.name
            needNotifUpdate = true
        }
        if (needNotifUpdate) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIFICATION_ID, buildNotification(activeResortName, isRestingPowerMode))
        }

        val elapsedMs = nowMs - lastUploadMs
        val movedM = if (lastUploadLat != null && lastUploadLon != null) {
            FriendLocationHelper.haversineKm(lastUploadLat!!, lastUploadLon!!, loc.latitude, loc.longitude) * 1000.0
        } else {
            Double.POSITIVE_INFINITY
        }

        val requiredMs = when {
            isRestingPowerMode -> if (movedM >= STATIONARY_RADIUS_M) MIN_MOVING_UPLOAD_MS else CAFE_BREAK_HEARTBEAT_MS
            movedM >= MIN_UPLOAD_MOVE_M -> MIN_MOVING_UPLOAD_MS
            else -> BRIEF_STOP_HEARTBEAT_MS
        }
        if (lastUploadMs != 0L && elapsedMs < requiredMs) return

        val lat = loc.latitude
        val lon = loc.longitude
        val alt = FriendLocationHelper.extractSeaLevelAltitudeM(loc)
        val acc = if (loc.hasAccuracy()) loc.accuracy.toDouble() else 25.0
        val resortId = inside.id
        val resortName = inside.name
        val clearStalePiste = movedM >= 80.0

        lastUploadMs = nowMs
        lastUploadLat = lat
        lastUploadLon = lon
        lastUploadAlt = alt
        lastUploadAcc = acc

        uploadExecutor.execute {
            FriendLocationHelper.patchLocationToFirebase(
                cfg = cfg,
                lat = lat,
                lon = lon,
                altitudeM = alt,
                accuracyM = acc,
                resortId = resortId,
                resortName = resortName,
                clearStalePiste = clearStalePiste
            )
        }
    }
}
