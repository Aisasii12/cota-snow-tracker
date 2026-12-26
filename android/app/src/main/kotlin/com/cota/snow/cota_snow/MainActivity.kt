package com.cota.snow.cota_snow

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FirebaseMessaging
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    companion object {
        private const val LOCATION_PERMISSION_REQUEST_CODE = 4201
        private const val SINGLE_COORDINATE_PERMISSION_REQUEST_CODE = 4202
        private const val BACKGROUND_LOCATION_PERMISSION_REQUEST_CODE = 4203
    }

    private val channelName = "com.cota.snow/native"
    private var methodChannel: MethodChannel? = null
    private var locationManager: LocationManager? = null
    private var locationListener: LocationListener? = null
    private var pendingLocationResult: MethodChannel.Result? = null
    private var pendingSingleLocationResult: MethodChannel.Result? = null
    private var pendingBackgroundPermResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel = channel

        try {
            if (FirebaseApp.getApps(applicationContext).isNotEmpty()) {
                FirebaseMessaging.getInstance().subscribeToTopic("cota_updates")
            }
        } catch (_: Exception) {
        }

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "vibrate" -> {
                    val patternList = call.argument<List<Int>>("pattern") ?: listOf(0, 35)
                    triggerVibration(patternList.map { it.toLong() }.toLongArray())
                    result.success(true)
                }
                "scheduleBackgroundSync" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    val intervalMinutes = (call.argument<Int>("intervalMinutes") ?: 15).coerceAtLeast(15)
                    configureBackgroundWorker(enabled, intervalMinutes.toLong())
                    result.success(true)
                }
                "getAppVersion" -> {
                    try {
                        val pInfo = packageManager.getPackageInfo(packageName, 0)
                        result.success(pInfo.versionName ?: "1.4.12")
                    } catch (_: Exception) {
                        result.success("1.4.12")
                    }
                }
                "hasLocationPermission" -> {
                    result.success(hasLocationPermission())
                }
                "hasBackgroundLocationPermission" -> {
                    result.success(FriendLocationHelper.hasBackgroundLocation(applicationContext))
                }
                "requestBackgroundLocationPermission" -> {
                    requestBackgroundLocationPermission(result)
                }
                "configureFriendBackgroundTracking" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    val dbUrl = call.argument<String>("dbUrl") ?: ""
                    val groupCode = call.argument<String>("groupCode") ?: ""
                    val memberId = call.argument<String>("memberId") ?: ""
                    val memberName = call.argument<String>("memberName") ?: "Esquiador"
                    val colorHex = call.argument<String>("colorHex") ?: "#06B6D4"
                    val inResort = call.argument<Boolean>("inResort") ?: false
                    val isRestingInResort = call.argument<Boolean>("isRestingInResort") ?: false
                    val currentResortId = call.argument<String>("currentResortId") ?: ""
                    val currentResortName = call.argument<String>("currentResortName") ?: ""
                    val nextDelaySec = (call.argument<Int>("nextCheckDelaySeconds") ?: 300).toLong()
                    val boundsJson = call.argument<String>("resortBoundsJson")
                    configureFriendBackgroundTracking(
                        enabled = enabled,
                        dbUrl = dbUrl,
                        groupCode = groupCode,
                        memberId = memberId,
                        memberName = memberName,
                        colorHex = colorHex,
                        inResort = inResort,
                        isRestingInResort = isRestingInResort,
                        currentResortId = currentResortId,
                        currentResortName = currentResortName,
                        nextDelaySec = nextDelaySec,
                        boundsJson = boundsJson
                    )
                    result.success(true)
                }
                "getSingleCoarseLocation" -> {
                    val reqPerm = call.argument<Boolean>("requestPermission") ?: false
                    getSingleCoarseLocation(reqPerm, result)
                }
                "getStorageDir" -> {
                    result.success(filesDir.absolutePath)
                }
                "shareImage" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val fileName = call.argument<String>("fileName") ?: "cota-parte.png"
                    val caption = call.argument<String>("caption") ?: ""
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("INVALID_IMAGE", "Imagen vacía", null)
                        return@setMethodCallHandler
                    }
                    shareImage(bytes, fileName, caption, result)
                }
                "startLocationUpdates" -> {
                    startLocationUpdates(result)
                }
                "stopLocationUpdates" -> {
                    stopLocationUpdates()
                    result.success(true)
                }
                "downloadAndInstallApk" -> {
                    val urlStr = call.argument<String>("url")
                    val token = call.argument<String>("token") ?: ""
                    val fileName = call.argument<String>("fileName") ?: "cota-update.apk"
                    if (urlStr.isNullOrBlank()) {
                        result.error("INVALID_URL", "URL vacía", null)
                        return@setMethodCallHandler
                    }
                    downloadAndInstallApk(urlStr, token, fileName, result)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.getBooleanExtra("cota_open_update", false)) {
            intent.removeExtra("cota_open_update")
            methodChannel?.invokeMethod("onOpenUpdateRequested", null)
        }
    }

    override fun onDestroy() {
        stopLocationUpdates()
        super.onDestroy()
    }

    private fun shareImage(
        bytes: ByteArray,
        fileName: String,
        caption: String,
        result: MethodChannel.Result
    ) {
        try {
            val safeName = fileName.replace(Regex("[^a-zA-Z0-9._-]"), "_")
            val sharesDir = File(cacheDir, "shares").apply { mkdirs() }
            val outFile = File(sharesDir, safeName)
            FileOutputStream(outFile).use { it.write(bytes) }

            val uri = FileProvider.getUriForFile(
                applicationContext,
                "${applicationContext.packageName}.fileprovider",
                outFile
            )
            val shareIntent = Intent(Intent.ACTION_SEND).apply {
                type = "image/png"
                putExtra(Intent.EXTRA_STREAM, uri)
                if (caption.isNotBlank()) {
                    putExtra(Intent.EXTRA_TEXT, caption)
                }
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(shareIntent, "Compartir parte · COTA")
            startActivity(chooser)
            result.success(true)
        } catch (e: Exception) {
            result.error("SHARE_ERROR", e.message ?: "No se pudo compartir la imagen", null)
        }
    }

    private fun hasLocationPermission(): Boolean {
        val fine = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION)
        val coarse = ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION)
        return fine == PackageManager.PERMISSION_GRANTED || coarse == PackageManager.PERMISSION_GRANTED
    }

    private fun requestBackgroundLocationPermission(result: MethodChannel.Result) {
        if (!hasLocationPermission()) {
            pendingBackgroundPermResult = result
            ActivityCompat.requestPermissions(
                this,
                arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ),
                BACKGROUND_LOCATION_PERMISSION_REQUEST_CODE
            )
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            if (FriendLocationHelper.hasBackgroundLocation(applicationContext)) {
                result.success(true)
                return
            }
            pendingBackgroundPermResult = result
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
                BACKGROUND_LOCATION_PERMISSION_REQUEST_CODE
            )
            return
        }
        result.success(true)
    }

    private fun configureFriendBackgroundTracking(
        enabled: Boolean,
        dbUrl: String,
        groupCode: String,
        memberId: String,
        memberName: String,
        colorHex: String,
        inResort: Boolean,
        isRestingInResort: Boolean,
        currentResortId: String,
        currentResortName: String,
        nextDelaySec: Long,
        boundsJson: String?
    ) {
        try {
            FriendLocationHelper.saveConfig(
                context = applicationContext,
                enabled = enabled,
                dbUrl = dbUrl,
                groupCode = groupCode,
                memberId = memberId,
                memberName = memberName,
                colorHex = colorHex,
                currentResortId = currentResortId,
                currentResortName = currentResortName,
                resortBoundsJson = boundsJson,
                isRestingInResort = isRestingInResort
            )
            val svcIntent = Intent(applicationContext, FriendLocationService::class.java)
            if (!enabled || dbUrl.isBlank() || groupCode.isBlank()) {
                FriendLocationHelper.cancelPresenceCheck(applicationContext)
                applicationContext.stopService(svcIntent)
                return
            }
            if (inResort && hasLocationPermission()) {
                FriendLocationHelper.cancelPresenceCheck(applicationContext)
                svcIntent.action = FriendLocationService.ACTION_START
                ContextCompat.startForegroundService(applicationContext, svcIntent)
            } else {
                applicationContext.stopService(svcIntent)
                FriendLocationHelper.scheduleNextPresenceCheck(applicationContext, nextDelaySec)
            }
        } catch (_: Exception) {
        }
    }

    private fun startLocationUpdates(result: MethodChannel.Result) {
        if (!hasLocationPermission()) {
            pendingLocationResult = result
            ActivityCompat.requestPermissions(
                this,
                arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ),
                LOCATION_PERMISSION_REQUEST_CODE
            )
            return
        }
        beginNativeLocationListening(result)
    }

    private fun getSingleCoarseLocation(requestPermission: Boolean, result: MethodChannel.Result) {
        if (!hasLocationPermission()) {
            if (!requestPermission) {
                result.success(null)
                return
            }
            pendingSingleLocationResult = result
            ActivityCompat.requestPermissions(
                this,
                arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ),
                SINGLE_COORDINATE_PERMISSION_REQUEST_CODE
            )
            return
        }
        fetchSingleCoarseLocation(result)
    }

    @Suppress("MissingPermission")
    private fun fetchSingleCoarseLocation(result: MethodChannel.Result) {
        try {
            val lm = getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            if (lm == null) {
                result.success(null)
                return
            }
            val nowMs = System.currentTimeMillis()
            val maxAgeMs = 10 * 60 * 1000L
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
            if (bestLast != null) {
                result.success(locationToMap(bestLast))
                return
            }

            val provider = when {
                lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER) -> LocationManager.NETWORK_PROVIDER
                lm.isProviderEnabled(LocationManager.GPS_PROVIDER) -> LocationManager.GPS_PROVIDER
                else -> null
            }
            if (provider == null) {
                result.success(null)
                return
            }

            val mainHandler = Handler(Looper.getMainLooper())
            var replied = false
            lateinit var oneShot: LocationListener
            val timeoutTask = Runnable {
                if (!replied) {
                    replied = true
                    try {
                        lm.removeUpdates(oneShot)
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }
            }
            oneShot = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    if (!replied) {
                        replied = true
                        mainHandler.removeCallbacks(timeoutTask)
                        try {
                            lm.removeUpdates(this)
                        } catch (_: Exception) {
                        }
                        result.success(locationToMap(location))
                    }
                }

                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            lm.requestLocationUpdates(provider, 0L, 0f, oneShot, Looper.getMainLooper())
            mainHandler.postDelayed(timeoutTask, 6000L)
        } catch (_: Exception) {
            result.success(null)
        }
    }

    private fun locationToMap(loc: Location): Map<String, Any?> = mapOf(
        "lat" to loc.latitude,
        "lon" to loc.longitude,
        "altitude" to FriendLocationHelper.extractSeaLevelAltitudeM(loc),
        "accuracy" to if (loc.hasAccuracy()) loc.accuracy.toDouble() else 100.0,
        "speedKmh" to if (loc.hasSpeed()) (loc.speed * 3.6).toDouble() else 0.0
    )

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == LOCATION_PERMISSION_REQUEST_CODE) {
            val pending = pendingLocationResult
            pendingLocationResult = null
            val granted = grantResults.any { it == PackageManager.PERMISSION_GRANTED }
            if (granted) {
                beginNativeLocationListening(pending)
            } else {
                pending?.success(false)
                methodChannel?.invokeMethod("onLocationError", "PERMISSION_DENIED")
            }
        } else if (requestCode == SINGLE_COORDINATE_PERMISSION_REQUEST_CODE) {
            val pending = pendingSingleLocationResult
            pendingSingleLocationResult = null
            val granted = grantResults.any { it == PackageManager.PERMISSION_GRANTED }
            if (granted && pending != null) {
                fetchSingleCoarseLocation(pending)
            } else {
                pending?.success(null)
            }
        } else if (requestCode == BACKGROUND_LOCATION_PERMISSION_REQUEST_CODE) {
            val pending = pendingBackgroundPermResult
            pendingBackgroundPermResult = null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
                hasLocationPermission() &&
                !FriendLocationHelper.hasBackgroundLocation(applicationContext) &&
                permissions.none { it == Manifest.permission.ACCESS_BACKGROUND_LOCATION }
            ) {
                // Acabamos de conceder permiso en primer plano: solicitamos ahora el de segundo plano
                pendingBackgroundPermResult = pending
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
                    BACKGROUND_LOCATION_PERMISSION_REQUEST_CODE
                )
            } else {
                pending?.success(FriendLocationHelper.hasBackgroundLocation(applicationContext))
            }
        }
    }

    @Suppress("MissingPermission")
    private fun beginNativeLocationListening(result: MethodChannel.Result?) {
        try {
            stopLocationUpdates()
            val lm = getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            if (lm == null) {
                result?.success(false)
                methodChannel?.invokeMethod("onLocationError", "UNAVAILABLE")
                return
            }
            locationManager = lm
            val mainHandler = Handler(Looper.getMainLooper())
            val listener = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    emitLocation(mainHandler, location)
                }

                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            locationListener = listener

            val providers = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)
            var startedAny = false
            var bestLast: Location? = null
            for (provider in providers) {
                try {
                    if (lm.isProviderEnabled(provider)) {
                        lm.requestLocationUpdates(provider, 2500L, 3f, listener, Looper.getMainLooper())
                        startedAny = true
                    }
                    val last = lm.getLastKnownLocation(provider)
                    if (last != null && (bestLast == null || last.time > bestLast.time)) {
                        bestLast = last
                    }
                } catch (_: Exception) {
                }
            }

            if (bestLast != null) {
                emitLocation(mainHandler, bestLast)
            }

            if (!startedAny && bestLast == null) {
                result?.success(false)
                methodChannel?.invokeMethod("onLocationError", "GPS_DISABLED")
                return
            }
            result?.success(true)
        } catch (_: Exception) {
            result?.success(false)
            methodChannel?.invokeMethod("onLocationError", "ERROR")
        }
    }

    private fun emitLocation(handler: Handler, loc: Location) {
        val payload = mapOf(
            "lat" to loc.latitude,
            "lon" to loc.longitude,
            "altitude" to FriendLocationHelper.extractSeaLevelAltitudeM(loc),
            "accuracy" to if (loc.hasAccuracy()) loc.accuracy.toDouble() else 25.0,
            "speedKmh" to if (loc.hasSpeed()) (loc.speed * 3.6).toDouble() else 0.0
        )
        handler.post {
            methodChannel?.invokeMethod("onLocationUpdate", payload)
        }
    }

    private fun stopLocationUpdates() {
        try {
            val lm = locationManager
            val listener = locationListener
            if (lm != null && listener != null) {
                lm.removeUpdates(listener)
            }
        } catch (_: Exception) {
        }
        locationListener = null
    }

    private fun downloadAndInstallApk(
        urlStr: String,
        token: String,
        fileName: String,
        result: MethodChannel.Result
    ) {
        val mainHandler = Handler(Looper.getMainLooper())
        thread(start = true) {
            try {
                val updatesDir = File(cacheDir, "updates").apply { mkdirs() }
                val apkFile = File(updatesDir, fileName)
                if (apkFile.exists()) apkFile.delete()

                var currentUrl = urlStr
                var conn: HttpURLConnection? = null
                var redirects = 0

                while (redirects < 6) {
                    val c = (URL(currentUrl).openConnection() as HttpURLConnection).apply {
                        instanceFollowRedirects = false
                        connectTimeout = 15000
                        readTimeout = 30000
                        setRequestProperty("User-Agent", "COTA-Snow-App")
                        if (currentUrl.contains("api.github.com")) {
                            setRequestProperty("Accept", "application/octet-stream")
                            if (token.isNotBlank()) {
                                setRequestProperty("Authorization", "Bearer $token")
                            }
                        } else if (token.isNotBlank() && currentUrl.contains("github.com")) {
                            setRequestProperty("Authorization", "Bearer $token")
                        }
                    }
                    val code = c.responseCode
                    if (code in 300..399) {
                        val loc = c.getHeaderField("Location")
                        c.disconnect()
                        if (loc.isNullOrBlank()) throw IllegalStateException("Redirección sin destino")
                        currentUrl = loc
                        redirects++
                    } else {
                        conn = c
                        break
                    }
                }

                val activeConn = conn ?: throw IllegalStateException("Demasiadas redirecciones")
                if (activeConn.responseCode != 200) {
                    val code = activeConn.responseCode
                    activeConn.disconnect()
                    throw IllegalStateException("Error descargando actualización (HTTP $code)")
                }

                val totalBytes = activeConn.contentLengthLong
                var downloadedBytes = 0L
                var lastReportedPct = -1

                activeConn.inputStream.use { input ->
                    FileOutputStream(apkFile).use { output ->
                        val buffer = ByteArray(16 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read <= 0) break
                            output.write(buffer, 0, read)
                            downloadedBytes += read
                            if (totalBytes > 0) {
                                val pct = ((downloadedBytes * 100) / totalBytes).toInt().coerceIn(0, 100)
                                if (pct != lastReportedPct) {
                                    lastReportedPct = pct
                                    mainHandler.post {
                                        methodChannel?.invokeMethod("onUpdateDownloadProgress", pct / 100.0)
                                    }
                                }
                            }
                        }
                    }
                }
                activeConn.disconnect()

                mainHandler.post {
                    try {
                        val uri = FileProvider.getUriForFile(
                            applicationContext,
                            "${applicationContext.packageName}.fileprovider",
                            apkFile
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INSTALL_ERROR", e.message, null)
                    }
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("DOWNLOAD_ERROR", e.message ?: "Error al descargar APK", null)
                }
            }
        }
    }

    private fun triggerVibration(pattern: LongArray) {
        try {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val manager = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                manager?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            if (vibrator == null || !vibrator.hasVibrator()) return

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                if (pattern.size <= 2) {
                    val dur = pattern.lastOrNull()?.coerceAtLeast(10L) ?: 25L
                    vibrator.vibrate(VibrationEffect.createOneShot(dur, VibrationEffect.DEFAULT_AMPLITUDE))
                } else {
                    vibrator.vibrate(VibrationEffect.createWaveform(pattern, -1))
                }
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(pattern, -1)
            }
        } catch (_: Exception) {
        }
    }

    private fun configureBackgroundWorker(enabled: Boolean, intervalMinutes: Long) {
        try {
            val wm = WorkManager.getInstance(applicationContext)
            val uniqueName = "cota_live_snow_monitor"
            if (!enabled) {
                wm.cancelUniqueWork(uniqueName)
                return
            }
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()

            val request = PeriodicWorkRequestBuilder<SnowCheckWorker>(intervalMinutes, TimeUnit.MINUTES)
                .setConstraints(constraints)
                .build()

            wm.enqueueUniquePeriodicWork(
                uniqueName,
                ExistingPeriodicWorkPolicy.UPDATE,
                request
            )
        } catch (_: Exception) {
            // Never crash UI thread if WorkManager cannot be scheduled on OEM device
        }
    }
}
