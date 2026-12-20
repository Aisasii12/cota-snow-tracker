import 'dart:async';
import 'dart:io';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import '../models/resort.dart';
import 'native_bridge.dart';

class NotificationService {
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  final StreamController<AlertRecord> _inAppStream = StreamController<AlertRecord>.broadcast();
  final StreamController<String> _openResortStream = StreamController<String>.broadcast();
  bool _initialized = false;

  Stream<AlertRecord> get inAppAlerts => _inAppStream.stream;
  Stream<String> get openResortRequests => _openResortStream.stream;

  Future<void> init() async {
    if (_initialized) return;
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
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
        onDidReceiveNotificationResponse: (resp) {
          final payload = resp.payload;
          if (payload != null && payload.isNotEmpty) {
            _openResortStream.add(payload);
          }
        },
      );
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

  void dispose() {
    _inAppStream.close();
    _openResortStream.close();
  }
}
