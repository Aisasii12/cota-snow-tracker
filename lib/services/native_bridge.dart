import 'dart:io';
import 'package:flutter/services.dart';
import '../config/app_config.dart';

class NativeBridge {
  static const _channel = MethodChannel('com.cota.snow/native');
  static void Function(double progress)? _progressListener;

  static void setUpdateProgressListener(void Function(double progress)? listener) {
    _progressListener = listener;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onUpdateDownloadProgress') {
        final pct = (call.arguments as num?)?.toDouble() ?? 0.0;
        _progressListener?.call(pct.clamp(0.0, 1.0));
      }
    });
  }

  static Future<String> getAppVersion() async {
    if (Platform.isAndroid) {
      try {
        final v = await _channel.invokeMethod<String>('getAppVersion');
        if (v != null && v.isNotEmpty) return v;
      } catch (_) {}
    }
    return AppConfig.fallbackVersion;
  }

  static Future<void> downloadAndInstallApk({
    required String url,
    required String fileName,
    String token = '',
  }) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Instalación directa de APK solo disponible en Android');
    }
    await _channel.invokeMethod('downloadAndInstallApk', {
      'url': url,
      'token': token,
      'fileName': fileName,
    });
  }

  static Future<void> vibrate(List<int> pattern) async {
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod('vibrate', {'pattern': pattern});
        return;
      } catch (_) {}
    }
    await HapticFeedback.mediumImpact();
  }

  static Future<void> tapHaptic() async {
    await HapticFeedback.selectionClick();
  }

  static Future<void> scheduleBackgroundSync({
    required bool enabled,
    int intervalMinutes = 15,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('scheduleBackgroundSync', {
        'enabled': enabled,
        'intervalMinutes': intervalMinutes,
      });
    } catch (_) {}
  }
}
