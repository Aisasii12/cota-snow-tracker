package com.cota.snow.cota_snow

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.core.content.FileProvider
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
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
    private val channelName = "com.cota.snow/native"
    private var methodChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel = channel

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
                        result.success(pInfo.versionName ?: "1.0.0")
                    } catch (_: Exception) {
                        result.success("1.0.0")
                    }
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
