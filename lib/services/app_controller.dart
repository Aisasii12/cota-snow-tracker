import 'dart:async';
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/app_config.dart';
import '../models/resort.dart';
import 'native_bridge.dart';
import 'notification_service.dart';
import 'update_service.dart';
import 'weather_service.dart';

class AppController extends ChangeNotifier with WidgetsBindingObserver {
  final WeatherService weatherService = WeatherService();
  final NotificationService notificationService = NotificationService();
  final UpdateService updateService = UpdateService();

  SharedPreferences? _prefs;
  Timer? _liveTimer;

  bool isLoaded = false;
  bool isSyncing = false;
  bool isLiveConnected = false;
  DateTime? lastSyncedAt;

  List<Resort> resorts = [];
  Set<String> favorites = {'baqueira-beret', 'grandvalira', 'sierra-nevada'};
  Set<String> subscribedResorts = {'baqueira-beret', 'grandvalira'};
  List<AlertRecord> alerts = [];

  bool notificationsEnabled = true;
  bool vibrationEnabled = true;
  bool forecastAlertsEnabled = true;
  int forecastThresholdCm = 15;
  int livePollSeconds = 60;
  bool backgroundSyncEnabled = true;
  AppThemePreference themePreference = AppThemePreference.dark;

  // In-app auto-updater state
  String currentVersion = AppConfig.fallbackVersion;
  String githubRepo = AppConfig.defaultGithubRepo;
  String githubToken = '';
  bool autoCheckUpdates = true;
  UpdateCheckResult? updateResult;
  bool isCheckingUpdate = false;
  bool isDownloadingUpdate = false;
  double updateDownloadProgress = 0.0;
  String? updateDownloadError;
  bool updateBannerDismissed = false;

  ResortSortKey favSortKey = ResortSortKey.snowDensity;
  bool favSortAsc = false;
  ResortSortKey allSortKey = ResortSortKey.country;
  bool allSortAsc = true;

  final Map<String, Map<String, dynamic>> _snowSnapshots = {};

  ThemeMode get themeMode {
    switch (themePreference) {
      case AppThemePreference.dark:
        return ThemeMode.dark;
      case AppThemePreference.light:
        return ThemeMode.light;
      case AppThemePreference.system:
        return ThemeMode.system;
    }
  }

  int get unreadAlertsCount => alerts.where((a) => !a.read).length;

  Future<void> init() async {
    WidgetsBinding.instance.addObserver(this);
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (_) {}
    try {
      await notificationService.init();
    } catch (_) {}

    final rawJson = await rootBundle.loadString('assets/data/resorts.json');
    final decoded = jsonDecode(rawJson) as List<dynamic>;
    resorts = decoded.map((e) => Resort.fromJson(e as Map<String, dynamic>)).toList();

    _restorePreferences();
    try {
      currentVersion = await NativeBridge.getAppVersion();
    } catch (_) {}
    isLoaded = true;
    notifyListeners();

    try {
      await _syncBackgroundWorkerConfig();
    } catch (_) {}
    await syncNow(silent: true);
    if (autoCheckUpdates) {
      checkForUpdates(silent: true);
    }
    _restartLiveTimer();
  }

  void _restorePreferences() {
    final p = _prefs;
    if (p == null) return;

    final savedFavs = p.getStringList('cota_favorites');
    if (savedFavs != null) favorites = savedFavs.toSet();

    final savedSubs = p.getStringList('cota_subscribed_resorts');
    if (savedSubs != null) subscribedResorts = savedSubs.toSet();

    notificationsEnabled = p.getBool('cota_notifications_enabled') ?? true;
    vibrationEnabled = p.getBool('cota_vibration_enabled') ?? true;
    forecastAlertsEnabled = p.getBool('cota_forecast_alerts_enabled') ?? true;
    forecastThresholdCm = p.getInt('cota_forecast_threshold_cm') ?? 15;
    livePollSeconds = p.getInt('cota_live_poll_seconds') ?? 60;
    backgroundSyncEnabled = p.getBool('cota_bg_sync_enabled') ?? true;
    autoCheckUpdates = p.getBool('cota_auto_check_updates') ?? true;
    githubRepo = p.getString('cota_github_repo') ?? AppConfig.defaultGithubRepo;
    githubToken = p.getString('cota_github_token') ?? '';

    final themeStr = p.getString('cota_theme_pref') ?? 'dark';
    themePreference = AppThemePreference.values.firstWhere(
      (e) => e.name == themeStr,
      orElse: () => AppThemePreference.dark,
    );

    final favSortStr = p.getString('cota_fav_sort_key') ?? 'snowDensity';
    favSortKey = ResortSortKey.values.firstWhere(
      (e) => e.name == favSortStr,
      orElse: () => ResortSortKey.snowDensity,
    );
    favSortAsc = p.getBool('cota_fav_sort_asc') ?? false;

    final allSortStr = p.getString('cota_all_sort_key') ?? 'country';
    allSortKey = ResortSortKey.values.firstWhere(
      (e) => e.name == allSortStr,
      orElse: () => ResortSortKey.country,
    );
    allSortAsc = p.getBool('cota_all_sort_asc') ?? true;

    final savedAlerts = p.getString('cota_alerts_inbox');
    if (savedAlerts != null) {
      try {
        final list = jsonDecode(savedAlerts) as List<dynamic>;
        alerts = list.map((e) => AlertRecord.fromJson(e as Map<String, dynamic>)).toList();
      } catch (_) {
        alerts = _seedAlerts();
      }
    } else {
      alerts = _seedAlerts();
    }

    final savedSnaps = p.getString('cota_bg_snow_states');
    if (savedSnaps != null) {
      try {
        final map = jsonDecode(savedSnaps) as Map<String, dynamic>;
        map.forEach((k, v) {
          if (v is Map<String, dynamic>) _snowSnapshots[k] = v;
        });
      } catch (_) {}
    }
  }

  List<AlertRecord> _seedAlerts() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return [
      AlertRecord(
        id: 'seed-end-baqueira',
        kind: 'snow_end',
        resortId: 'baqueira-beret',
        resortName: 'Baqueira Beret',
        title: 'Nevada finalizada · Baqueira Beret (+35 cm)',
        body:
            'Se han acumulado +35 cm de nieve nueva. Espesor en pistas: 153 cm → 188 cm. Gracias a esta nevada se han abierto +16 pistas y +22.0 km esquiables más.',
        metrics: ['+35 cm nuevos', '153 → 188 cm', '+16 pistas', '+22.0 km'],
        timestampMs: now - 1000 * 60 * 60 * 4,
        read: false,
      ),
      AlertRecord(
        id: 'seed-forecast-grandvalira',
        kind: 'forecast',
        resortId: 'grandvalira',
        resortName: 'Grandvalira',
        title: 'Previsión de nevada · Grandvalira (+35 cm en 48 h)',
        body:
            'Se acerca un frente importante a Encamp · Canillo: +35 cm previstos en las próximas 48 h (supera tu umbral de 15 cm).',
        metrics: ['+35 cm / 48 h', 'Cota 1.300 m', 'Mín -11°C'],
        timestampMs: now - 1000 * 60 * 45,
        read: false,
      ),
    ];
  }

  Future<void> _persist() async {
    final p = _prefs;
    if (p == null) return;
    await p.setStringList('cota_favorites', favorites.toList());
    await p.setStringList('cota_subscribed_resorts', subscribedResorts.toList());
    await p.setBool('cota_notifications_enabled', notificationsEnabled);
    await p.setBool('cota_vibration_enabled', vibrationEnabled);
    await p.setBool('cota_forecast_alerts_enabled', forecastAlertsEnabled);
    await p.setInt('cota_forecast_threshold_cm', forecastThresholdCm);
    await p.setInt('cota_live_poll_seconds', livePollSeconds);
    await p.setBool('cota_bg_sync_enabled', backgroundSyncEnabled);
    await p.setBool('cota_auto_check_updates', autoCheckUpdates);
    await p.setString('cota_github_repo', githubRepo);
    await p.setString('cota_github_token', githubToken);
    await p.setString('cota_theme_pref', themePreference.name);
    await p.setString('cota_fav_sort_key', favSortKey.name);
    await p.setBool('cota_fav_sort_asc', favSortAsc);
    await p.setString('cota_all_sort_key', allSortKey.name);
    await p.setBool('cota_all_sort_asc', allSortAsc);
    await p.setString('cota_alerts_inbox', jsonEncode(alerts.map((a) => a.toJson()).toList()));
    await p.setString('cota_bg_snow_states', jsonEncode(_snowSnapshots));

    final watchedList = resorts
        .where((r) => subscribedResorts.contains(r.id))
        .map((r) => {
              'id': r.id,
              'name': r.name,
              'location': r.location,
              'lat': r.lat,
              'lon': r.lon,
              'elevationMid': r.elevationMid,
              'depthMax': r.snowDepthMax,
              'pistesOpen': r.pistesOpen,
              'kmOpen': r.kmOpen,
              'lastNewCm': r.lastSnowfall.newSnowCm,
              'lastPistesGained': r.lastSnowfall.pistesGained,
              'lastKmGained': r.lastSnowfall.kmGained,
            })
        .toList();
    await p.setString('cota_bg_watched_resorts', jsonEncode(watchedList));
  }

  Future<void> _syncBackgroundWorkerConfig() async {
    await _persist();
    await NativeBridge.scheduleBackgroundSync(
      enabled: backgroundSyncEnabled && notificationsEnabled && subscribedResorts.isNotEmpty,
      intervalMinutes: 15,
    );
  }

  void _restartLiveTimer() {
    _liveTimer?.cancel();
    _liveTimer = Timer.periodic(Duration(seconds: livePollSeconds), (_) {
      syncNow(silent: true);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      syncNow(silent: true);
      _restartLiveTimer();
    } else if (state == AppLifecycleState.paused) {
      _liveTimer?.cancel();
    }
  }

  Future<bool> syncNow({bool silent = false}) async {
    if (isSyncing) return isLiveConnected;
    isSyncing = true;
    if (!silent) notifyListeners();

    final res = await weatherService.refreshAll(resorts);
    isSyncing = false;
    isLiveConnected = res.live;
    lastSyncedAt = res.timestamp;

    if (res.live) {
      await _evaluateAlertTransitions();
    }

    await _persist();
    notifyListeners();
    return res.live;
  }

  Future<void> _evaluateAlertTransitions() async {
    if (!notificationsEnabled) return;
    final todayEpochDay = DateTime.now().millisecondsSinceEpoch ~/ 86400000;

    for (final resort in resorts) {
      if (!subscribedResorts.contains(resort.id)) continue;

      final prev = _snowSnapshots[resort.id];
      if (prev == null) {
        _snowSnapshots[resort.id] = {
          'wasSnowing': resort.isSnowingNow,
          'depthBefore': resort.snowDepthMax,
          'pistesBefore': resort.pistesOpen,
          'kmBefore': resort.kmOpen,
          'lastForecastAlertDay': todayEpochDay,
        };
        continue;
      }

      final wasSnowing = prev['wasSnowing'] == true;
      final depthBefore = (prev['depthBefore'] as num?)?.toInt() ?? resort.snowDepthMax;
      final pistesBefore = (prev['pistesBefore'] as num?)?.toInt() ?? resort.pistesOpen;
      final kmBefore = (prev['kmBefore'] as num?)?.toDouble() ?? resort.kmOpen;
      final lastForecastDay = (prev['lastForecastAlertDay'] as num?)?.toInt() ?? 0;

      if (!wasSnowing && resort.isSnowingNow) {
        await _dispatchSnowStart(resort);
      } else if (wasSnowing && !resort.isSnowingNow) {
        final gainedCm = (resort.snowDepthMax - depthBefore) > 0
            ? (resort.snowDepthMax - depthBefore)
            : resort.lastSnowfall.newSnowCm;
        final depthAfter = depthBefore + gainedCm;
        final pistesGained = (resort.pistesOpen - pistesBefore) > 0
            ? (resort.pistesOpen - pistesBefore)
            : resort.lastSnowfall.pistesGained;
        final kmGained = (resort.kmOpen - kmBefore) > 0
            ? double.parse((resort.kmOpen - kmBefore).toStringAsFixed(1))
            : resort.lastSnowfall.kmGained;
        await _dispatchSnowEnd(
          resort,
          newCm: gainedCm,
          depthBefore: depthBefore,
          depthAfter: depthAfter,
          pistesGained: pistesGained,
          kmGained: kmGained,
        );
      }

      int updatedForecastDay = lastForecastDay;
      if (forecastAlertsEnabled &&
          resort.forecastNext48hCm >= forecastThresholdCm &&
          lastForecastDay != todayEpochDay) {
        await _dispatchForecastAlert(resort);
        updatedForecastDay = todayEpochDay;
      }

      _snowSnapshots[resort.id] = {
        'wasSnowing': resort.isSnowingNow,
        'depthBefore': resort.isSnowingNow ? depthBefore : resort.snowDepthMax,
        'pistesBefore': resort.pistesOpen,
        'kmBefore': resort.kmOpen,
        'lastForecastAlertDay': updatedForecastDay,
      };
    }
  }

  Future<bool> simulateSnowStart(Resort resort) async {
    if (!notificationsEnabled) return false;
    await _dispatchSnowStart(resort);
    return true;
  }

  Future<bool> simulateSnowEnd(Resort resort) async {
    if (!notificationsEnabled) return false;
    final ls = resort.lastSnowfall;
    await _dispatchSnowEnd(
      resort,
      newCm: ls.newSnowCm,
      depthBefore: ls.depthBeforeCm,
      depthAfter: ls.depthAfterCm,
      pistesGained: ls.pistesGained,
      kmGained: ls.kmGained,
    );
    return true;
  }

  Future<bool> simulateForecastAlert(Resort resort) async {
    if (!notificationsEnabled) return false;
    await _dispatchForecastAlert(resort);
    return true;
  }

  Future<void> _dispatchSnowStart(Resort resort) async {
    final rate = resort.currentSnowRateCmH > 0 ? resort.currentSnowRateCmH : 2.6;
    final next48 = resort.forecastNext48hCm > 0 ? resort.forecastNext48hCm : 24;
    final rec = AlertRecord(
      id: 'start-${resort.id}-${DateTime.now().millisecondsSinceEpoch}',
      kind: 'snow_start',
      resortId: resort.id,
      resortName: resort.name,
      title: 'Empieza a nevar · ${resort.name}',
      body:
          'Precipitación activa en ${resort.location} (${resort.temp.current}°C · ~${rate.toStringAsFixed(1)} cm/h). Se prevén +$next48 cm en las próximas 48 h.',
      metrics: [
        '${resort.temp.current}°C actual',
        'Cota ${resort.temp.snowline} m',
        'Prev. +$next48 cm',
      ],
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _storeAndDeliver(rec, [0, 45, 35, 45]);
  }

  Future<void> _dispatchSnowEnd(
    Resort resort, {
    required int newCm,
    required int depthBefore,
    required int depthAfter,
    required int pistesGained,
    required double kmGained,
  }) async {
    final kmStr = kmGained.toStringAsFixed(1);
    final rec = AlertRecord(
      id: 'end-${resort.id}-${DateTime.now().millisecondsSinceEpoch}',
      kind: 'snow_end',
      resortId: resort.id,
      resortName: resort.name,
      title: 'Nevada finalizada · ${resort.name} (+$newCm cm)',
      body:
          'Se han acumulado +$newCm cm nuevos. Salto en pistas: $depthBefore cm → $depthAfter cm. Gracias a esta nevada se han abierto +$pistesGained pistas y +$kmStr km esquiables más.',
      metrics: [
        '+$newCm cm nuevos',
        '$depthBefore → $depthAfter cm',
        '+$pistesGained pistas',
        '+$kmStr km',
      ],
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _storeAndDeliver(rec, [0, 60, 45, 95]);
  }

  Future<void> _dispatchForecastAlert(Resort resort) async {
    final cm48 = resort.forecastNext48hCm > 0 ? resort.forecastNext48hCm : forecastThresholdCm + 8;
    final snowline =
        resort.forecast.isNotEmpty ? resort.forecast.first.snowline : resort.temp.snowline;
    final rec = AlertRecord(
      id: 'forecast-${resort.id}-${DateTime.now().millisecondsSinceEpoch}',
      kind: 'forecast',
      resortId: resort.id,
      resortName: resort.name,
      title: 'Previsión de nevada · ${resort.name} (+$cm48 cm)',
      body:
          'Frente importante en camino hacia ${resort.location}: +$cm48 cm previstos en 48 h (supera tu umbral de $forecastThresholdCm cm). Cota aproximada: $snowline m.',
      metrics: [
        '+$cm48 cm / 48 h',
        'Umbral $forecastThresholdCm cm',
        'Cota $snowline m',
      ],
      timestampMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _storeAndDeliver(rec, [0, 40, 50, 60]);
  }

  Future<void> _storeAndDeliver(AlertRecord record, List<int> pattern) async {
    alerts.insert(0, record);
    if (alerts.length > 50) alerts = alerts.sublist(0, 50);
    await _persist();
    notifyListeners();
    await notificationService.deliver(
      record: record,
      vibrate: vibrationEnabled,
      pattern: pattern,
    );
  }

  void triggerTapFeedback() {
    if (vibrationEnabled) {
      NativeBridge.tapHaptic();
    }
  }

  bool isFavorite(String id) => favorites.contains(id);
  bool isSubscribed(String id) => subscribedResorts.contains(id);

  Resort? resortById(String id) {
    for (final r in resorts) {
      if (r.id == id) return r;
    }
    return null;
  }

  Future<void> addFavorite(String id) async {
    favorites.add(id);
    triggerTapFeedback();
    await _persist();
    notifyListeners();
  }

  Future<void> removeFavorite(String id) async {
    favorites.remove(id);
    triggerTapFeedback();
    await _persist();
    notifyListeners();
  }

  Future<bool> toggleSubscription(String id) async {
    final bool enabledNow;
    if (subscribedResorts.contains(id)) {
      subscribedResorts.remove(id);
      enabledNow = false;
    } else {
      subscribedResorts.add(id);
      enabledNow = true;
      final r = resortById(id);
      if (r != null) {
        _snowSnapshots[id] = {
          'wasSnowing': r.isSnowingNow,
          'depthBefore': r.snowDepthMax,
          'pistesBefore': r.pistesOpen,
          'kmBefore': r.kmOpen,
          'lastForecastAlertDay': DateTime.now().millisecondsSinceEpoch ~/ 86400000,
        };
      }
    }
    triggerTapFeedback();
    await _syncBackgroundWorkerConfig();
    notifyListeners();
    return enabledNow;
  }

  Future<void> setNotificationsEnabled(bool value) async {
    notificationsEnabled = value;
    triggerTapFeedback();
    if (value) {
      await notificationService.requestPermission();
    }
    await _syncBackgroundWorkerConfig();
    notifyListeners();
  }

  Future<void> setVibrationEnabled(bool value) async {
    vibrationEnabled = value;
    if (value) {
      await NativeBridge.vibrate([0, 30, 30, 30]);
    }
    await _persist();
    notifyListeners();
  }

  Future<void> setForecastAlertsEnabled(bool value) async {
    forecastAlertsEnabled = value;
    triggerTapFeedback();
    await _persist();
    notifyListeners();
  }

  Future<void> setForecastThresholdCm(int cm) async {
    forecastThresholdCm = cm;
    triggerTapFeedback();
    await _persist();
    notifyListeners();
  }

  Future<void> setLivePollSeconds(int seconds) async {
    livePollSeconds = seconds;
    triggerTapFeedback();
    _restartLiveTimer();
    await _persist();
    notifyListeners();
  }

  Future<void> setBackgroundSyncEnabled(bool value) async {
    backgroundSyncEnabled = value;
    triggerTapFeedback();
    await _syncBackgroundWorkerConfig();
    notifyListeners();
  }

  Future<void> setThemePreference(AppThemePreference pref) async {
    themePreference = pref;
    triggerTapFeedback();
    await _persist();
    notifyListeners();
  }

  // ===================== In-App Auto-Updater =====================

  Future<void> setAutoCheckUpdates(bool value) async {
    autoCheckUpdates = value;
    triggerTapFeedback();
    await _persist();
    notifyListeners();
  }

  Future<void> setGithubConfig({required String repo, required String token}) async {
    githubRepo = repo.trim().isEmpty ? AppConfig.defaultGithubRepo : repo.trim();
    githubToken = token.trim();
    triggerTapFeedback();
    await _persist();
    notifyListeners();
  }

  void dismissUpdateBanner() {
    updateBannerDismissed = true;
    notifyListeners();
  }

  Future<UpdateCheckResult> checkForUpdates({bool silent = false}) async {
    isCheckingUpdate = true;
    updateDownloadError = null;
    if (!silent) notifyListeners();

    final res = await updateService.checkForUpdate(
      repoSlug: githubRepo,
      githubToken: githubToken,
    );
    currentVersion = res.currentVersion;
    updateResult = res;
    isCheckingUpdate = false;
    if (res.status == UpdateStatus.updateAvailable) {
      updateBannerDismissed = false;
    }
    notifyListeners();
    return res;
  }

  Future<bool> installLatestAndroidApk() async {
    final rel = updateResult?.release;
    if (rel == null) return false;
    final url = (githubToken.isNotEmpty ? rel.apkApiUrl : rel.apkBrowserUrl) ??
        rel.apkBrowserUrl ??
        rel.apkApiUrl;
    if (url == null) {
      updateDownloadError = 'Esta release no incluye un archivo .apk adjunto.';
      notifyListeners();
      return false;
    }

    isDownloadingUpdate = true;
    updateDownloadProgress = 0.0;
    updateDownloadError = null;
    notifyListeners();

    NativeBridge.setUpdateProgressListener((pct) {
      updateDownloadProgress = pct;
      notifyListeners();
    });

    try {
      await NativeBridge.downloadAndInstallApk(
        url: url,
        token: githubToken,
        fileName: rel.apkFileName ?? 'cota-v${rel.version}.apk',
      );
      isDownloadingUpdate = false;
      updateDownloadProgress = 1.0;
      notifyListeners();
      return true;
    } catch (e) {
      isDownloadingUpdate = false;
      updateDownloadError = e.toString().replaceFirst('PlatformException(', '').split(',').last.trim();
      notifyListeners();
      return false;
    } finally {
      NativeBridge.setUpdateProgressListener(null);
    }
  }

  Future<void> setSort({
    required bool forFavorites,
    required ResortSortKey key,
    bool? asc,
  }) async {
    triggerTapFeedback();
    if (forFavorites) {
      if (asc != null) {
        favSortKey = key;
        favSortAsc = asc;
      } else if (favSortKey == key) {
        favSortAsc = !favSortAsc;
      } else {
        favSortKey = key;
        favSortAsc = key == ResortSortKey.name || key == ResortSortKey.country;
      }
    } else {
      if (asc != null) {
        allSortKey = key;
        allSortAsc = asc;
      } else if (allSortKey == key) {
        allSortAsc = !allSortAsc;
      } else {
        allSortKey = key;
        allSortAsc = key == ResortSortKey.name || key == ResortSortKey.country;
      }
    }
    await _persist();
    notifyListeners();
  }

  Future<void> markAllAlertsRead() async {
    for (final a in alerts) {
      a.read = true;
    }
    await _persist();
    notifyListeners();
  }

  Future<void> clearAlerts() async {
    alerts.clear();
    triggerTapFeedback();
    await _persist();
    notifyListeners();
  }

  List<Resort> sortedResorts(List<Resort> input, ResortSortKey key, bool asc) {
    final mult = asc ? 1 : -1;
    final list = List<Resort>.from(input);
    list.sort((a, b) {
      int cmp = 0;
      switch (key) {
        case ResortSortKey.snowDensity:
          cmp = a.snowDensity.compareTo(b.snowDensity);
          break;
        case ResortSortKey.snowDepth:
          cmp = a.snowDepthMax.compareTo(b.snowDepthMax);
          break;
        case ResortSortKey.kmOpen:
          cmp = a.kmOpen.compareTo(b.kmOpen);
          break;
        case ResortSortKey.kmTotal:
          cmp = a.kmTotal.compareTo(b.kmTotal);
          break;
        case ResortSortKey.name:
        case ResortSortKey.country:
          cmp = a.name.toLowerCase().compareTo(b.name.toLowerCase());
          break;
      }
      if (cmp == 0) {
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      }
      return cmp * mult;
    });
    return list;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _liveTimer?.cancel();
    notificationService.dispose();
    super.dispose();
  }
}
