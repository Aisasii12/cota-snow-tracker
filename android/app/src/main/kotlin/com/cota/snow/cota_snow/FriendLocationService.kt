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
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import java.util.concurrent.Executors

/**
 * Foreground Service nativo que SOLO corre mientras el usuario está dentro del mapa 3D
 * de una estación de esquí con un grupo activo, permitiendo que sus amigos vean su
 * ubicación en tiempo real aunque el móvil esté bloqueado en el bolsillo.
 * Se detiene automáticamente al salir de pistas o al quedarse parado de noche/apartamento.
 */
class FriendLocationService : Service() {
    companion object {
        const val ACTION_START = "com.cota.snow.action.START_FRIEND_LOCATION"
        const val ACTION_PAUSE = "com.cota.snow.action.PAUSE_FRIEND_LOCATION"
        private const val CHANNEL_ID = "cota_friend_live_location"
        private const val NOTIFICATION_ID = 904310

        private const val EXIT_MARGIN_KM = 0.35
        private const val MIN_MOVING_UPLOAD_MS = 5000L
        private const val STATIONARY_HEARTBEAT_MS = 25000L
        private const val MIN_UPLOAD_MOVE_M = 8.0
        private const val STATIONARY_RADIUS_M = 25.0
        private const val AFTER_SKI_STILL_MS = 20L * 60_000L
    }

    private val uploadExecutor = Executors.newSingleThreadExecutor()
    private var locationManager: LocationManager? = null
    private var listener: LocationListener? = null
    private var bounds: List<ResortBound> = emptyList()

    private var lastUploadLat: Double? = null
    private var lastUploadLon: Double? = null
    private var lastUploadMs: Long = 0L

    private var stationaryLat: Double? = null
    private var stationaryLon: Double? = null
    private var stationarySinceMs: Long = 0L
    private var outsideStreak: Int = 0
    private var activeResortName: String = ""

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
        activeResortName = cfg.currentResortName.ifEmpty { "Pistas" }

        val notif = buildNotification(activeResortName)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        } else {
            startForeground(NOTIFICATION_ID, notif)
        }

        FriendLocationHelper.cancelPresenceCheck(applicationContext)
        startLocationListening()
        return START_STICKY
    }

    override fun onDestroy() {
        stopLocationListening()
        uploadExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun stopTrackingAndSelf() {
        stopLocationListening()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    private fun buildNotification(resortName: String): Notification {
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

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_cota)
            .setColor(0xFF16A34A.toInt())
            .setContentTitle("COTA · En pistas ($resortName)")
            .setContentText("Compartiendo ubicación en directo con tu grupo. Se apaga al salir de pistas.")
            .setOngoing(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_NAVIGATION)
            .setContentIntent(openPi)
            .addAction(0, "Pausar", pausePi)
            .build()
    }

    @Suppress("MissingPermission")
    private fun startLocationListening() {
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

        for (provider in listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)) {
            try {
                if (lm.isProviderEnabled(provider)) {
                    lm.requestLocationUpdates(provider, 3000L, 4f, locListener, Looper.getMainLooper())
                }
            } catch (_: Exception) {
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

        // Detección de fin de jornada (parado en apartamento/hotel a pie de pistas tras cierre)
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
            } else if (FriendLocationHelper.isAfterLiftsCloseNow() &&
                (nowMs - stationarySinceMs) >= AFTER_SKI_STILL_MS
            ) {
                val delaySec = FriendLocationHelper.computeAdaptiveDelaySeconds(
                    distanceKm = 0.0,
                    isStationaryAfterSki = true
                )
                FriendLocationHelper.scheduleNextPresenceCheck(applicationContext, delaySec)
                stopTrackingAndSelf()
                return
            }
        }

        if (inside.name != activeResortName) {
            activeResortName = inside.name
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIFICATION_ID, buildNotification(activeResortName))
        }

        val elapsedMs = nowMs - lastUploadMs
        val movedM = if (lastUploadLat != null && lastUploadLon != null) {
            FriendLocationHelper.haversineKm(lastUploadLat!!, lastUploadLon!!, loc.latitude, loc.longitude) * 1000.0
        } else {
            Double.POSITIVE_INFINITY
        }

        val shouldUpload = lastUploadMs == 0L ||
            (movedM >= MIN_UPLOAD_MOVE_M && elapsedMs >= MIN_MOVING_UPLOAD_MS) ||
            elapsedMs >= STATIONARY_HEARTBEAT_MS
        if (!shouldUpload) return

        lastUploadMs = nowMs
        lastUploadLat = loc.latitude
        lastUploadLon = loc.longitude

        val lat = loc.latitude
        val lon = loc.longitude
        val alt = FriendLocationHelper.extractSeaLevelAltitudeM(loc)
        val acc = if (loc.hasAccuracy()) loc.accuracy.toDouble() else 25.0
        val resortId = inside.id
        val resortName = inside.name

        uploadExecutor.execute {
            FriendLocationHelper.patchLocationToFirebase(
                cfg = cfg,
                lat = lat,
                lon = lon,
                altitudeM = alt,
                accuracyM = acc,
                resortId = resortId,
                resortName = resortName
            )
        }
    }
}
