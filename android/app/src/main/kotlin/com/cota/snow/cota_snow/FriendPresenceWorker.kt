package com.cota.snow.cota_snow

import android.content.Context
import android.content.Intent
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Worker ligero de bajo consumo programado con retardo dinámico según distancia (ETA)
 * al borde del mapa 3D de la estación más cercana (p. ej. ~98 min a 300 km, ~45 s a 100 m,
 * o dormido hasta las 07:30 durante la noche en el apartamento).
 * Si detecta entrada en pistas durante horario de esquí, arranca FriendLocationService
 * automáticamente aunque el usuario no haya abierto la app.
 */
class FriendPresenceWorker(
    context: Context,
    params: WorkerParameters
) : Worker(context, params) {

    override fun doWork(): Result {
        val ctx = applicationContext
        val cfg = FriendLocationHelper.loadConfig(ctx)
        if (!cfg.enabled || cfg.dbUrl.isEmpty() || cfg.groupCode.isEmpty()) {
            return Result.success()
        }
        if (!FriendLocationHelper.hasFineOrCoarseLocation(ctx)) {
            return Result.success()
        }
        val bounds = FriendLocationHelper.loadBounds(ctx)
        if (bounds.isEmpty()) {
            return Result.success()
        }

        val loc = fetchSingleLowPowerLocation(ctx)
        if (loc == null) {
            FriendLocationHelper.scheduleNextPresenceCheck(ctx, 600L)
            return Result.success()
        }

        val eval = FriendLocationHelper.evaluatePosition(loc.latitude, loc.longitude, bounds)
        val inside = eval.insideResort

        if (inside != null && !FriendLocationHelper.isOvernightNow()) {
            // Actualiza ya la ubicación en Firebase para que tus amigos te vean de inmediato
            FriendLocationHelper.patchLocationToFirebase(
                cfg = cfg,
                lat = loc.latitude,
                lon = loc.longitude,
                altitudeM = FriendLocationHelper.extractSeaLevelAltitudeM(loc),
                accuracyM = if (loc.hasAccuracy()) loc.accuracy.toDouble() else 50.0,
                resortId = inside.id,
                resortName = inside.name
            )
            FriendLocationHelper.saveConfig(
                context = ctx,
                enabled = cfg.enabled,
                dbUrl = cfg.dbUrl,
                groupCode = cfg.groupCode,
                memberId = cfg.memberId,
                memberName = cfg.memberName,
                colorHex = cfg.colorHex,
                currentResortId = inside.id,
                currentResortName = inside.name,
                resortBoundsJson = null
            )

            // Si Android permite arrancar FGS desde segundo plano (permiso "Todo el tiempo"),
            // pasamos a seguimiento continuo en pistas; si no, reintentamos en 3 min.
            if (FriendLocationHelper.hasBackgroundLocation(ctx)) {
                try {
                    val intent = Intent(ctx, FriendLocationService::class.java).apply {
                        action = FriendLocationService.ACTION_START
                    }
                    ContextCompat.startForegroundService(ctx, intent)
                    return Result.success()
                } catch (_: Exception) {
                    // Android 12+ puede restringir FGS en segundo plano: seguimos en modo ligero
                }
            }
            FriendLocationHelper.scheduleNextPresenceCheck(ctx, 180L)
            return Result.success()
        }

        val delaySec = FriendLocationHelper.computeAdaptiveDelaySeconds(
            distanceKm = eval.distanceToMapKm,
            isStationaryAfterSki = inside != null && FriendLocationHelper.isOvernightNow()
        )
        FriendLocationHelper.scheduleNextPresenceCheck(ctx, delaySec)
        return Result.success()
    }

    @Suppress("MissingPermission")
    private fun fetchSingleLowPowerLocation(ctx: Context): Location? {
        return try {
            val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return null
            val nowMs = System.currentTimeMillis()
            val maxAgeMs = 10L * 60_000L
            var bestLast: Location? = null
            for (provider in listOf(
                LocationManager.NETWORK_PROVIDER,
                LocationManager.PASSIVE_PROVIDER,
                LocationManager.GPS_PROVIDER
            )) {
                try {
                    val last = lm.getLastKnownLocation(provider)
                    if (last != null && (nowMs - last.time) <= maxAgeMs) {
                        if (bestLast == null || last.time > bestLast.time) {
                            bestLast = last
                        }
                    }
                } catch (_: Exception) {
                }
            }
            if (bestLast != null) return bestLast

            val provider = when {
                lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) -> LocationManager.NETWORK_PROVIDER
                lm.isProviderEnabled(LocationManager.PASSIVE_PROVIDER) -> LocationManager.PASSIVE_PROVIDER
                else -> return null
            }

            var resultLoc: Location? = null
            val latch = CountDownLatch(1)
            val mainHandler = Handler(Looper.getMainLooper())
            var oneShot: LocationListener? = null

            mainHandler.post {
                try {
                    val l = object : LocationListener {
                        override fun onLocationChanged(location: Location) {
                            resultLoc = location
                            try {
                                lm.removeUpdates(this)
                            } catch (_: Exception) {
                            }
                            latch.countDown()
                        }

                        @Deprecated("Deprecated in Java")
                        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                        override fun onProviderEnabled(provider: String) {}
                        override fun onProviderDisabled(provider: String) {}
                    }
                    oneShot = l
                    lm.requestLocationUpdates(provider, 0L, 0f, l, Looper.getMainLooper())
                } catch (_: Exception) {
                    latch.countDown()
                }
            }

            latch.await(6, TimeUnit.SECONDS)
            mainHandler.post {
                try {
                    oneShot?.let { lm.removeUpdates(it) }
                } catch (_: Exception) {
                }
            }
            resultLoc
        } catch (_: Exception) {
            null
        }
    }
}
