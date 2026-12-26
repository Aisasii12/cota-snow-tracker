import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import '../config/app_config.dart';

class GpsPosition {
  final double lat;
  final double lon;
  final double? altitudeM;
  final double accuracyM;
  final double speedKmh;
  final DateTime timestamp;

  const GpsPosition({
    required this.lat,
    required this.lon,
    this.altitudeM,
    this.accuracyM = 25.0,
    this.speedKmh = 0.0,
    required this.timestamp,
  });
}

class NativeBridge {
  static const _channel = MethodChannel('com.cota.snow/native');
  static bool _handlerRegistered = false;
  static void Function(double progress)? _progressListener;
  static final Set<String> _locationOwners = <String>{};

  static final StreamController<GpsPosition> _locationController =
      StreamController<GpsPosition>.broadcast();
  static final StreamController<String> _locationErrorController =
      StreamController<String>.broadcast();
  static final StreamController<void> _openUpdateController =
      StreamController<void>.broadcast();

  static Stream<GpsPosition> get locationStream => _locationController.stream;
  static Stream<String> get locationErrorStream => _locationErrorController.stream;
  static Stream<void> get openUpdateStream {
    _ensureHandlerRegistered();
    return _openUpdateController.stream;
  }


  static void _ensureHandlerRegistered() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onUpdateDownloadProgress') {
        final pct = (call.arguments as num?)?.toDouble() ?? 0.0;
        _progressListener?.call(pct.clamp(0.0, 1.0));
      } else if (call.method == 'onLocationUpdate') {
        final raw = call.arguments;
        if (raw is Map) {
          final lat = (raw['lat'] as num?)?.toDouble();
          final lon = (raw['lon'] as num?)?.toDouble();
          if (lat != null && lon != null) {
            _locationController.add(
              GpsPosition(
                lat: lat,
                lon: lon,
                altitudeM: (raw['altitude'] as num?)?.toDouble(),
                accuracyM: (raw['accuracy'] as num?)?.toDouble() ?? 25.0,
                speedKmh: (raw['speedKmh'] as num?)?.toDouble() ?? 0.0,
                timestamp: DateTime.now(),
              ),
            );
          }
        }
      } else if (call.method == 'onLocationError') {
        final code = call.arguments?.toString() ?? 'ERROR';
        _locationErrorController.add(code);
      } else if (call.method == 'onOpenUpdateRequested') {
        _openUpdateController.add(null);
      }
    });
  }

  static void setUpdateProgressListener(void Function(double progress)? listener) {
    _ensureHandlerRegistered();
    _progressListener = listener;
  }

  static Future<String> getAppVersion() async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final v = await _channel.invokeMethod<String>('getAppVersion');
        if (v != null && v.isNotEmpty) return v;
      } catch (_) {}
    }
    return AppConfig.fallbackVersion;
  }

  static Future<String> getStorageDir() async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final dir = await _channel.invokeMethod<String>('getStorageDir');
        if (dir != null && dir.isNotEmpty) return dir;
      } catch (_) {}
    }
    return Directory.systemTemp.path;
  }

  static Future<bool> shareImage({
    required Uint8List pngBytes,
    required String fileName,
    String caption = '',
  }) async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final ok = await _channel.invokeMethod<bool>('shareImage', {
          'bytes': pngBytes,
          'fileName': fileName,
          'caption': caption,
        });
        return ok == true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  static Future<bool> hasLocationPermission() async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final ok = await _channel.invokeMethod<bool>('hasLocationPermission');
        return ok == true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  static Future<bool> hasBackgroundLocationPermission() async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final ok = await _channel.invokeMethod<bool>('hasBackgroundLocationPermission');
        return ok == true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  static Future<bool> requestBackgroundLocationPermission() async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final ok = await _channel.invokeMethod<bool>('requestBackgroundLocationPermission');
        return ok == true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  /// Sincroniza la configuración del rastreo nativo en segundo plano (Android Foreground
  /// Service + WorkManager con retardo ETA por distancia; iOS CoreLocation en segundo plano).
  static Future<void> configureFriendBackgroundTracking({
    required bool enabled,
    required String dbUrl,
    required String groupCode,
    required String memberId,
    required String memberName,
    required String colorHex,
    required bool inResort,
    bool isRestingInResort = false,
    String? currentResortId,
    String? currentResortName,
    required int nextCheckDelaySeconds,
    String? resortBoundsJson,
  }) async {
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        await _channel.invokeMethod('configureFriendBackgroundTracking', {
          'enabled': enabled,
          'dbUrl': dbUrl,
          'groupCode': groupCode,
          'memberId': memberId,
          'memberName': memberName,
          'colorHex': colorHex,
          'inResort': inResort,
          'isRestingInResort': isRestingInResort,
          'currentResortId': currentResortId ?? '',
          'currentResortName': currentResortName ?? '',
          'nextCheckDelaySeconds': nextCheckDelaySeconds,
          'resortBoundsJson': ?resortBoundsJson,
        });
      } catch (_) {}
    }
  }

  /// Obtiene una única lectura de ubicación de bajo consumo (red / última conocida)
  /// sin dejar el chip GPS encendido, ideal para comprobar si estás en una estación.
  static Future<GpsPosition?> getSingleCoarseLocation({
    bool requestPermissionIfNeeded = false,
  }) async {
    _ensureHandlerRegistered();
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final raw = await _channel.invokeMethod<dynamic>('getSingleCoarseLocation', {
          'requestPermission': requestPermissionIfNeeded,
        });
        if (raw is Map) {
          final lat = (raw['lat'] as num?)?.toDouble();
          final lon = (raw['lon'] as num?)?.toDouble();
          if (lat != null && lon != null) {
            return GpsPosition(
              lat: lat,
              lon: lon,
              altitudeM: (raw['altitude'] as num?)?.toDouble(),
              accuracyM: (raw['accuracy'] as num?)?.toDouble() ?? 100.0,
              speedKmh: (raw['speedKmh'] as num?)?.toDouble() ?? 0.0,
              timestamp: DateTime.now(),
            );
          }
        }
      } catch (_) {}
    }
    return null;
  }

  static Future<bool> acquireLocationUpdates(String owner) async {
    _ensureHandlerRegistered();
    final alreadyRunning = _locationOwners.isNotEmpty;
    _locationOwners.add(owner);
    if (alreadyRunning) return true;
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final ok = await _channel.invokeMethod<bool>('startLocationUpdates');
        if (ok != true) {
          _locationOwners.remove(owner);
          return false;
        }
        return true;
      } catch (_) {
        _locationOwners.remove(owner);
        return false;
      }
    }
    _locationOwners.remove(owner);
    return false;
  }

  static Future<void> releaseLocationUpdates(String owner) async {
    _locationOwners.remove(owner);
    if (_locationOwners.isNotEmpty) return;
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        await _channel.invokeMethod('stopLocationUpdates');
      } catch (_) {}
    }
  }

  static Future<bool> startLocationUpdates() => acquireLocationUpdates('map3d');

  static Future<void> stopLocationUpdates() => releaseLocationUpdates('map3d');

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

  static Future<void> downloadAndShareIpa({
    required String url,
    required String fileName,
    String token = '',
  }) async {
    if (!Platform.isIOS) {
      throw UnsupportedError('Descarga directa de IPA solo disponible en iOS');
    }
    await _channel.invokeMethod('downloadAndShareIpa', {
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
    String githubRepo = '',
    String githubToken = '',
    bool autoCheckUpdates = true,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      await _channel.invokeMethod('scheduleBackgroundSync', {
        'enabled': enabled,
        'intervalMinutes': intervalMinutes,
        'githubRepo': githubRepo,
        'githubToken': githubToken,
        'autoCheckUpdates': autoCheckUpdates,
      });
    } catch (_) {}
  }
}
