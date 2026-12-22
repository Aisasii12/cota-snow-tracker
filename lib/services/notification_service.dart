import 'dart:async';
import 'dart:io';
import 'package:flutter/painting.dart' show Color;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import '../models/resort.dart';
import 'native_bridge.dart';
import 'update_service.dart';

class NotificationService {
  static const String updateNotificationPayload = '__cota_app_update__';
  static const String androidSmallIcon = 'ic_stat_cota';

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  final StreamController<AlertRecord> _inAppStream = StreamController<AlertRecord>.broadcast();
  final StreamController<String> _openResortStream = StreamController<String>.broadcast();
  final StreamController<void> _openUpdateStream = StreamController<void>.broadcast();
  bool _initialized = false;
  bool pendingOpenUpdate = false;

  Stream<AlertRecord> get inAppAlerts => _inAppStream.stream;
  Stream<String> get openResortRequests => _openResortStream.stream;
  Stream<void> get openUpdateRequests => _openUpdateStream.stream;

  void _handlePayload(String? payload) {
    if (payload == null || payload.isEmpty) return;
    if (payload == updateNotificationPayload) {
      pendingOpenUpdate = true;
      _openUpdateStream.add(null);
    } else {
      _openResortStream.add(payload);
    }
  }

  Future<void> init() async {
    if (_initialized) return;
    const androidInit = AndroidInitializationSettings(androidSmallIcon);
    const darwinInit = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    const settings = InitializationSettings(
      android: androidInit,
      iOS: darwinInit,
    );

    try {
      await _plugin.initialize(
        settings,
        onDidReceiveNotificationResponse: (resp) => _handlePayload(resp.payload),
      );
      final launchDetails = await _plugin.getNotificationAppLaunchDetails();
      if (launchDetails?.didNotificationLaunchApp == true) {
        final payload = launchDetails?.notificationResponse?.payload;
        if (payload == updateNotificationPayload) {
          pendingOpenUpdate = true;
        }
      }
      _initialized = true;
    } catch (_) {
      _initialized = false;
    }
  }

  Future<bool> requestPermission() async {
    await init();
    try {
      if (Platform.isAndroid) {
        final android = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        final granted = await android?.requestNotificationsPermission();
        return granted ?? true;
      } else if (Platform.isIOS) {
        final ios = _plugin.resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>();
        final granted = await ios?.requestPermissions(alert: true, badge: true, sound: true);
        return granted ?? false;
      }
    } catch (_) {}
    return true;
  }

  Future<void> deliver({
    required AlertRecord record,
    required bool vibrate,
    List<int> pattern = const [0, 50, 40, 80],
  }) async {
    _inAppStream.add(record);
    if (vibrate) {
      await NativeBridge.vibrate(pattern);
    }

    if (!_initialized) await init();
    try {
      final channelId = vibrate ? 'cota_snow_alerts_vibrate' : 'cota_snow_alerts_silent';
      final channelName =
          vibrate ? 'Alertas de nevada (con vibración)' : 'Alertas de nevada (sin vibración)';

      final details = NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: 'Avisos de inicio, fin y previsión de nevadas en pistas.',
          icon: androidSmallIcon,
          color: const Color(0xFF09090B),
          importance: Importance.high,
          priority: Priority.high,
          enableVibration: vibrate,
          styleInformation: BigTextStyleInformation(record.body),
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
      );

      await _plugin.show(
        record.id.hashCode & 0x7fffffff,
        record.title,
        record.body,
        details,
        payload: record.resortId,
      );
    } catch (_) {}
  }

  Future<bool> deliverAppUpdate({
    required ReleaseInfo release,
    required bool vibrate,
  }) async {
    if (!_initialized) await init();
    try {
      if (Platform.isAndroid) {
        final android = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        final enabled = await android?.areNotificationsEnabled();
        if (enabled == false) return false;
      }

      if (vibrate) {
        await NativeBridge.vibrate(const [0, 35, 35, 50]);
      }

      final title = 'Nueva actualización de COTA · v${release.version}';
      final body = Platform.isAndroid
          ? 'Ya está disponible COTA v${release.version}. Toca para descargar e instalar.'
          : 'Ya está disponible COTA v${release.version}. Toca para abrir en GitHub Releases.';
      final channelId = vibrate ? 'cota_app_updates_vibrate' : 'cota_app_updates_silent';
      final channelName = vibrate
          ? 'Actualizaciones de la app (con vibración)'
          : 'Actualizaciones de la app (sin vibración)';

      final details = NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: 'Avisos cuando hay una nueva versión de COTA disponible.',
          icon: androidSmallIcon,
          color: const Color(0xFF09090B),
          importance: Importance.high,
          priority: Priority.high,
          enableVibration: vibrate,
          styleInformation: BigTextStyleInformation(body),
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
      );

      await _plugin.show(
        904200,
        title,
        body,
        details,
        payload: updateNotificationPayload,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  void dispose() {
    _inAppStream.close();
    _openResortStream.close();
    _openUpdateStream.close();
  }
}
