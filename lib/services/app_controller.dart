import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../config/app_config.dart';
import '../models/resort.dart';
import 'forfait_service.dart';
import 'friend_group_service.dart';
import 'infonieve_service.dart';
import 'native_bridge.dart';
import 'notification_service.dart';
import 'update_service.dart';
import 'weather_service.dart';

class AppController extends ChangeNotifier with WidgetsBindingObserver {
  final InfonieveService infonieveService = InfonieveService();
  late final WeatherService weatherService = WeatherService(infonieveService: infonieveService);
  final NotificationService notificationService = NotificationService();
  final UpdateService updateService = UpdateService();
  final ForfaitService forfaitService = ForfaitService();
  final FriendGroupService friendGroupService = FriendGroupService();

  SharedPreferences? _prefs;
  Timer? _liveTimer;
  Timer? _syncRetryTimer;
  int _consecutiveSyncFailures = 0;

  bool isLoaded = false;
  bool isSyncing = false;
  bool isLiveConnected = false;
  bool isSnowReportsLive = false;
  int updatedSnowReportsCount = 0;
  DateTime? lastSyncedAt;

  List<Resort> resorts = [];
  Set<String> favorites = {'baqueira-beret', 'grandvalira', 'sierra-nevada'};
  Set<String> subscribedResorts = {'baqueira-beret', 'grandvalira'};
  List<AlertRecord> alerts = [];

  bool notificationsEnabled = true;
  bool vibrationEnabled = true;
  int livePollSeconds = 60;
  bool backgroundSyncEnabled = true;
  AppThemePreference themePreference = AppThemePreference.dark;

  DateTime? userBirthDate;
  bool includeForfaitInsurance = true;
  DateTime? _lastRemoteForfaitsSyncAt;
  String? _lastRemoteForfaitsTargetDateIso;
  DateTime? _lastLiveDynamicForfaitsSyncAt;
  String? _lastLiveDynamicForfaitsTargetDateIso;

  int? get userAge => userBirthDate != null ? ForfaitService.calculateAge(userBirthDate!) : null;

  ForfaitQuote? forfaitForResort(Resort resort) => forfaitService.quoteForResort(
        resort.id,
        birthDate: userBirthDate,
        includeInsurance: includeForfaitInsurance,
        isOffSeason: resort.isOffSeason,
      );

  Uri? forfaitBuyUriForResort(Resort resort) {
    final quote = forfaitForResort(resort);
    if (quote == null) return null;
    return forfaitService.buyUriForResort(resort.id, quote);
  }

  Future<bool> refreshLiveResortForfait(String resortId, {bool forceRefresh = false}) async {
    final updated = await forfaitService.refreshLiveResortForfait(
      resortId,
      forceRefresh: forceRefresh,
    );
    if (updated) {
      unawaited(
        _prefs?.setString(
          'cota_cached_daily_forfaits',
          jsonEncode(forfaitService.exportCachedPayload()),
        ),
      );
      notifyListeners();
    }
    return updated;
  }

  Future<void> _refreshAllLiveDynamicForfaits({bool force = false}) async {
    final now = DateTime.now();
    final (targetDate, _) = ForfaitService.resolveTargetDate(now);
    final targetIso =
        '${targetDate.year.toString().padLeft(4, '0')}-${targetDate.month.toString().padLeft(2, '0')}-${targetDate.day.toString().padLeft(2, '0')}';

    final sameTarget = _lastLiveDynamicForfaitsTargetDateIso == targetIso;
    if (!force &&
        sameTarget &&
        _lastLiveDynamicForfaitsSyncAt != null &&
        now.difference(_lastLiveDynamicForfaitsSyncAt!) < const Duration(minutes: 25)) {
      return;
    }

    final updatedCount = await forfaitService.refreshAllLiveDynamicForfaits(
      priorityIds: favorites,
      onDate: now,
      forceRefresh: force,
      onResortUpdated: notifyListeners,
    );
    if (updatedCount > 0) {
      _lastLiveDynamicForfaitsSyncAt = DateTime.now();
      _lastLiveDynamicForfaitsTargetDateIso = targetIso;
      await _prefs?.setString(
        'cota_cached_daily_forfaits',
        jsonEncode(forfaitService.exportCachedPayload()),
      );
      notifyListeners();
    }
  }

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
  bool updateDownloadCompleted = false;
  IosInstallerApp? detectedIosInstaller;
  DateTime? _lastUpdateCheckAt;
  String _lastNotifiedUpdateTag = '';
  String _lastBannerUpdateTag = '';

  ResortSortKey favSortKey = ResortSortKey.snowDepth;
  bool favSortAsc = false;
  ResortSortKey allSortKey = ResortSortKey.country;
  bool allSortAsc = true;

  final Map<String, Map<String, dynamic>> _snowSnapshots = {};
  final Map<String, Map<String, Map<String, dynamic>>> _dailyHistoryLog = {};
  final Map<String, LastSnowfall> _savedLastSnowfalls = {};
  final Map<String, Map<String, String>> _seasonDates = {};
  final Map<String, Map<String, String>> _savedResortStatuses = {};
  final Map<String, Map<String, dynamic>> _cachedResortsState = {};
  DateTime? _lastRemoteHistorySyncAt;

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
    friendGroupService.addListener(notifyListeners);
    unawaited(friendGroupService.init(prefs: _prefs, resorts: resorts));
    if (notificationsEnabled) {
      unawaited(notificationService.requestPermission());
    }
    try {
      currentVersion = await NativeBridge.getAppVersion();
    } catch (_) {}
    isLoaded = true;
    notifyListeners();

    try {
      await _syncBackgroundWorkerConfig();
    } catch (_) {}
    if (autoCheckUpdates) {
      unawaited(checkForUpdates(silent: true));
    }
    await syncNow(silent: true);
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
    livePollSeconds = p.getInt('cota_live_poll_seconds') ?? 60;
    backgroundSyncEnabled = p.getBool('cota_bg_sync_enabled') ?? true;
    autoCheckUpdates = p.getBool('cota_auto_check_updates') ?? true;
    githubRepo = p.getString('cota_github_repo') ?? AppConfig.defaultGithubRepo;
    githubToken = p.getString('cota_github_token') ?? '';
    _lastNotifiedUpdateTag = p.getString('cota_last_notified_update_tag') ?? '';

    final themeStr = p.getString('cota_theme_pref') ?? 'dark';
    themePreference = AppThemePreference.values.firstWhere(
      (e) => e.name == themeStr,
      orElse: () => AppThemePreference.dark,
    );

    final favSortStr = p.getString('cota_fav_sort_key') ?? 'snowDepth';
    favSortKey = ResortSortKey.values.firstWhere(
      (e) => e.name == favSortStr,
      orElse: () => ResortSortKey.snowDepth,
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

    final savedHistLog = p.getString('cota_daily_history_log');
    if (savedHistLog != null) {
      try {
        final map = jsonDecode(savedHistLog) as Map<String, dynamic>;
        map.forEach((resortId, days) {
          if (days is Map<String, dynamic>) {
            final cleanDays = <String, Map<String, dynamic>>{};
            days.forEach((iso, entry) {
              if (entry is Map<String, dynamic>) cleanDays[iso] = entry;
            });
            _dailyHistoryLog[resortId] = cleanDays;
          }
        });
      } catch (_) {}
    }

    final savedSnowfallsRaw = p.getString('cota_last_snowfalls');
    if (savedSnowfallsRaw != null) {
      try {
        final map = jsonDecode(savedSnowfallsRaw) as Map<String, dynamic>;
        map.forEach((resortId, entry) {
          if (entry is Map<String, dynamic>) {
            _savedLastSnowfalls[resortId] = LastSnowfall.fromJson(entry);
          }
        });
      } catch (_) {}
    }

    final cachedResortsRaw = p.getString('cota_cached_resorts_state');
      if (cachedResortsRaw != null) {
        try {
          final map = jsonDecode(cachedResortsRaw) as Map<String, dynamic>;
          map.forEach((resortId, snap) {
            if (snap is Map<String, dynamic>) {
              _cachedResortsState[resortId] = snap;
            }
          });
        } catch (_) {}
      }
    _applyCachedResortsState();

    final savedSyncMs = p.getInt('cota_last_synced_at_ms');
    if (savedSyncMs != null && savedSyncMs > 0) {
      lastSyncedAt = DateTime.fromMillisecondsSinceEpoch(savedSyncMs);
    }

    _applySavedLastSnowfalls();

    final savedSeasonRaw = p.getString('cota_season_dates');
    if (savedSeasonRaw != null) {
      try {
        final map = jsonDecode(savedSeasonRaw) as Map<String, dynamic>;
        map.forEach((id, val) {
          if (val is Map<String, dynamic>) {
            _seasonDates[id] = val.map((k, v) => MapEntry(k, v.toString()));
          }
        });
      } catch (_) {}
    }
    final savedStatusesRaw = p.getString('cota_last_resort_statuses');
    if (savedStatusesRaw != null) {
      try {
        final map = jsonDecode(savedStatusesRaw) as Map<String, dynamic>;
        map.forEach((id, val) {
          if (val is Map<String, dynamic>) {
            _savedResortStatuses[id] = val.map((k, v) => MapEntry(k, v.toString()));
          }
        });
      } catch (_) {}
    }
    _applySavedSeasonAndStatuses();

    final birthIso = p.getString('cota_user_birth_date');
    if (birthIso != null && birthIso.isNotEmpty) {
      userBirthDate = DateTime.tryParse(birthIso);
    }
    includeForfaitInsurance = p.getBool('cota_forfait_insurance') ?? true;

    final cachedForfaitsRaw = p.getString('cota_cached_daily_forfaits');
    if (cachedForfaitsRaw != null && cachedForfaitsRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(cachedForfaitsRaw);
        if (decoded is Map<String, dynamic>) {
          forfaitService.loadRemoteData(decoded);
        }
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
        title: 'Nevada finalizada · Baqueira Beret (+20 cm)',
        body:
            'Ejemplo de alerta: al finalizar una nevada verás los cm nuevos acumulados, el salto de espesor en pistas y las pistas y km esquiables abiertos tras el episodio.',
        metrics: ['+20 cm nuevos', '20 → 40 cm', '+6 pistas', '+12.0 km'],
        timestampMs: now - 1000 * 60 * 60 * 4,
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
    await p.setInt('cota_live_poll_seconds', livePollSeconds);
    await p.setBool('cota_bg_sync_enabled', backgroundSyncEnabled);
    await p.setBool('cota_auto_check_updates', autoCheckUpdates);
    await p.setString('cota_github_repo', githubRepo);
    await p.setString('cota_github_token', githubToken);
    await p.setString('cota_theme_pref', themePreference.name);
    if (userBirthDate != null) {
      final b = userBirthDate!;
      final iso =
          '${b.year.toString().padLeft(4, '0')}-${b.month.toString().padLeft(2, '0')}-${b.day.toString().padLeft(2, '0')}';
      await p.setString('cota_user_birth_date', iso);
    } else {
      await p.remove('cota_user_birth_date');
    }
    await p.setBool('cota_forfait_insurance', includeForfaitInsurance);
    await p.setString('cota_fav_sort_key', favSortKey.name);
    await p.setBool('cota_fav_sort_asc', favSortAsc);
    await p.setString('cota_all_sort_key', allSortKey.name);
    await p.setBool('cota_all_sort_asc', allSortAsc);
    await p.setString('cota_alerts_inbox', jsonEncode(alerts.map((a) => a.toJson()).toList()));
    await p.setString('cota_bg_snow_states', jsonEncode(_snowSnapshots));
    await p.setString('cota_daily_history_log', jsonEncode(_dailyHistoryLog));
    await p.setString(
      'cota_last_snowfalls',
      jsonEncode(_savedLastSnowfalls.map((k, v) => MapEntry(k, v.toJson()))),
    );
    await p.setString('cota_season_dates', jsonEncode(_seasonDates));
    await p.setString('cota_last_resort_statuses', jsonEncode(_savedResortStatuses));
    if (_cachedResortsState.isNotEmpty) {
      await p.setString('cota_cached_resorts_state', jsonEncode(_cachedResortsState));
    }
    if (lastSyncedAt != null) {
      await p.setInt('cota_last_synced_at_ms', lastSyncedAt!.millisecondsSinceEpoch);
    }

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
      enabled: backgroundSyncEnabled &&
          notificationsEnabled &&
          (subscribedResorts.isNotEmpty || autoCheckUpdates),
      intervalMinutes: 15,
      githubRepo: githubRepo,
      githubToken: githubToken,
      autoCheckUpdates: autoCheckUpdates,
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
      friendGroupService.onAppResumed();
      syncNow(silent: true);
      if (autoCheckUpdates) {
        final now = DateTime.now();
        final stale = _lastUpdateCheckAt == null ||
            now.difference(_lastUpdateCheckAt!) >= const Duration(minutes: 15);
        if (stale && !isCheckingUpdate) {
          unawaited(checkForUpdates(silent: true));
        }
      }
      _restartLiveTimer();
    } else if (state == AppLifecycleState.paused) {
      friendGroupService.onAppPaused();
      _liveTimer?.cancel();
      _syncRetryTimer?.cancel();
      _syncRetryTimer = null;
    }
  }

  Future<void> _syncRemoteDailyHistory() async {
    final now = DateTime.now();
    if (_lastRemoteHistorySyncAt != null &&
        now.difference(_lastRemoteHistorySyncAt!) < const Duration(hours: 2)) {
      return;
    }

    final slug = githubRepo.trim().isEmpty ? AppConfig.defaultGithubRepo : githubRepo.trim();
    final uri = Uri.parse('https://raw.githubusercontent.com/$slug/main/data/daily_history.json');
    final headers = <String, String>{
      'User-Agent': 'COTA-Snow-App/$currentVersion',
    };
    if (githubToken.trim().isNotEmpty) {
      headers['Authorization'] = 'Bearer ${githubToken.trim()}';
    }

    try {
      var resp = await http.get(uri, headers: headers).timeout(const Duration(seconds: 10));
      if ((resp.statusCode == 401 || resp.statusCode == 403) &&
          headers.containsKey('Authorization')) {
        final publicHeaders = Map<String, String>.from(headers)..remove('Authorization');
        resp = await http.get(uri, headers: publicHeaders).timeout(const Duration(seconds: 10));
      }
      if (resp.statusCode != 200) return;

      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      final remoteResorts = decoded['resorts'];
      if (remoteResorts is! Map<String, dynamic>) return;

      final todayIso =
          '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

      remoteResorts.forEach((resortId, daysRaw) {
        if (daysRaw is! Map<String, dynamic>) return;
        final target = _dailyHistoryLog.putIfAbsent(resortId, () => {});
        daysRaw.forEach((iso, entryRaw) {
          if (entryRaw is! Map<String, dynamic>) return;
          if (iso != todayIso || !target.containsKey(iso)) {
            target[iso] = Map<String, dynamic>.from(entryRaw);
          }
        });
        if (target.length > 35) {
          final keys = target.keys.toList()..sort();
          while (target.length > 35) {
            target.remove(keys.removeAt(0));
          }
        }
      });

      final remoteSnowfalls = decoded['lastSnowfalls'];
      if (remoteSnowfalls is Map<String, dynamic>) {
        remoteSnowfalls.forEach((resortId, raw) {
          if (raw is! Map<String, dynamic>) return;
          try {
            final remoteLs = LastSnowfall.fromJson({...raw, 'isRealData': true});
            final prev = _savedLastSnowfalls[resortId];
            if (prev == null || remoteLs.isNewerOrMoreDetailedThan(prev)) {
              _savedLastSnowfalls[resortId] = remoteLs;
            }
          } catch (_) {}
        });
        _applySavedLastSnowfalls();
      }

      final remoteSeasons = decoded['seasonDates'];
      if (remoteSeasons is Map<String, dynamic>) {
        remoteSeasons.forEach((resortId, raw) {
          if (raw is! Map<String, dynamic>) return;
          final clean = <String, String>{};
          if (raw['open'] != null) clean['open'] = raw['open'].toString();
          if (raw['close'] != null) clean['close'] = raw['close'].toString();
          if (clean.isNotEmpty) _seasonDates[resortId] = clean;
        });
        _applySavedSeasonAndStatuses();
      }

      _lastRemoteHistorySyncAt = now;
    } catch (_) {
      // Si no hay conexión o aún no existe el archivo en el repo, sigue con el log local
    }
  }

  Future<void> _syncRemoteDailyForfaits({bool force = false}) async {
    final now = DateTime.now();
    final (targetDate, _) = ForfaitService.resolveTargetDate(now);
    final targetIso =
        '${targetDate.year.toString().padLeft(4, '0')}-${targetDate.month.toString().padLeft(2, '0')}-${targetDate.day.toString().padLeft(2, '0')}';
    final sameTarget = _lastRemoteForfaitsTargetDateIso == targetIso;
    if (!force &&
        sameTarget &&
        _lastRemoteForfaitsSyncAt != null &&
        now.difference(_lastRemoteForfaitsSyncAt!) < const Duration(minutes: 30)) {
      return;
    }
    final slug = githubRepo.trim().isEmpty ? AppConfig.defaultGithubRepo : githubRepo.trim();
    final decoded = await forfaitService.fetchRemoteDailyForfaits(
      repoSlug: slug,
      githubToken: githubToken,
      appVersion: currentVersion,
    );
    if (decoded != null) {
      _lastRemoteForfaitsSyncAt = now;
      _lastRemoteForfaitsTargetDateIso = targetIso;
      await _prefs?.setString(
        'cota_cached_daily_forfaits',
        jsonEncode(forfaitService.exportCachedPayload()),
      );
      notifyListeners();
    }
  }

  void _scheduleQuickSyncRetry() {
    _syncRetryTimer?.cancel();
    _syncRetryTimer = null;
    if (_consecutiveSyncFailures <= 0 || _consecutiveSyncFailures > 3) return;
    final delaySec = _consecutiveSyncFailures == 1
        ? 10
        : (_consecutiveSyncFailures == 2 ? 20 : 35);
    _syncRetryTimer = Timer(Duration(seconds: delaySec), () {
      _syncRetryTimer = null;
      if (!isLiveConnected && !isSyncing) {
        unawaited(syncNow(silent: true));
      }
    });
  }

  Future<bool> syncNow({bool silent = false}) async {
    if (isSyncing) return isLiveConnected;
    isSyncing = true;
    _syncRetryTimer?.cancel();
    _syncRetryTimer = null;
    if (!silent) notifyListeners();

    WeatherSyncResult res = WeatherSyncResult(
      live: false,
      timestamp: DateTime.now(),
    );

    try {
      // Lanza en paralelo los forfaits diarios (GitHub + tarifas dinámicas FGC en directo)
      // para que nunca bloqueen ni retrasen el refresco principal de partes y meteo.
      unawaited(_refreshAllLiveDynamicForfaits(force: !silent));
      unawaited(_syncRemoteDailyForfaits(force: !silent));
      await _syncRemoteDailyHistory()
          .timeout(const Duration(seconds: 7))
          .catchError((_) {});

      res = await weatherService
          .refreshAll(
            resorts,
            allDailyLogs: _dailyHistoryLog,
            forceWeather: !silent,
          )
          .timeout(
            const Duration(seconds: 28),
            onTimeout: () => WeatherSyncResult(
              live: false,
              timestamp: DateTime.now(),
              error: 'Timeout de sincronización',
            ),
          );

      isLiveConnected = res.live;
      isSnowReportsLive = res.snowReportsLive;
      updatedSnowReportsCount = res.updatedSnowReports;
      if (res.live) {
        lastSyncedAt = res.timestamp;
        _consecutiveSyncFailures = 0;
        _recordTodaySnapshots();
        _captureRealLastSnowfalls();
        _captureResortStatuses();
        _captureCachedResortsState();
        await _evaluateAlertTransitions();
      } else {
        _consecutiveSyncFailures++;
      }

      await _persist();
    } catch (_) {
      isLiveConnected = false;
      _consecutiveSyncFailures++;
    } finally {
      isSyncing = false;
      notifyListeners();
    }

    if (!isLiveConnected) {
      _scheduleQuickSyncRetry();
    }

    // Enriquecimiento en segundo plano para tarjetas (km estimados con pistas reales,
    // espesor mínimo real y feed oficial FGC) para que no salten cifras al abrir detalles.
    if (res.snowReportsLive) {
      unawaited(
        weatherService
            .enrichCardsWithRealDetails(
              resorts,
              priorityIds: favorites,
              force: !silent,
              onResortUpdated: () {
                _recordTodaySnapshots();
                _captureCachedResortsState();
                notifyListeners();
              },
            )
            .then((n) async {
          if (n > 0) {
            _recordTodaySnapshots();
            _captureCachedResortsState();
            await _persist();
            notifyListeners();
          }
        }).catchError((_) {}),
      );
    }
    return isLiveConnected;
  }

  void _recordTodaySnapshots() {
    final now = DateTime.now();
    final iso =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    for (final r in resorts) {
      if (!r.hasLiveSnowReport) continue;
      final map = _dailyHistoryLog.putIfAbsent(r.id, () => {});
      final prev = map[iso];

      final isClosed = r.status.toLowerCase() == 'cerrada';
      final prevDepth = (prev?['depth'] as num?)?.round() ?? 0;
      final prevKm = (prev?['km'] as num?)?.toDouble() ?? 0.0;
      final prevPistes = (prev?['pistes'] as num?)?.round() ?? 0;

      // Conserva el mejor dato real del día: evita que un "-" temporal de Infonieve
      // o el cierre de última hora pise con 0 una jornada que estuvo abierta.
      final bestDepth = math.max(prevDepth, r.snowDepthMax);
      final bestPistes = math.max(prevPistes, r.pistesOpen);
      final bestKm = r.kmOpenAvailable
          ? math.max(prevKm, r.kmOpen)
          : (prevKm > 0 ? prevKm : null);

      // Si hoy no hay dato válido de km ni pistas abiertas y tampoco consta cerrada, no guardes un 0 falso.
      if (!isClosed && bestKm == null && bestPistes == 0 && prev == null) {
        continue;
      }

      final prevKmEstimated = prev?['kmEstimated'] == true;
      final kmEstimatedNow = r.kmOpenAvailable
          ? (r.kmOpen > prevKm ? r.kmOpenEstimated : (prevKm > 0 ? prevKmEstimated : r.kmOpenEstimated))
          : true;

      map[iso] = {
        'depth': bestDepth,
        'km': ?bestKm,
        'pistes': bestPistes,
        'kmEstimated': kmEstimatedNow,
        'closed': isClosed && bestPistes == 0 && (bestKm ?? 0.0) <= 0.0,
      };

      // Retain at most 35 days per resort
      if (map.length > 35) {
        final keys = map.keys.toList()..sort();
        while (map.length > 35) {
          map.remove(keys.removeAt(0));
        }
      }
    }
  }

  void _applySavedLastSnowfalls() {
    for (final r in resorts) {
      final saved = _savedLastSnowfalls[r.id];
      if (saved != null && saved.isNewerOrMoreDetailedThan(r.lastSnowfall)) {
        r.lastSnowfall = saved;
      }
    }
  }

  void _captureRealLastSnowfalls() {
    for (final r in resorts) {
      final cur = r.lastSnowfall;
      final saved = _savedLastSnowfalls[r.id];
      if (cur.isRealData && (saved == null || cur.isNewerOrMoreDetailedThan(saved))) {
        _savedLastSnowfalls[r.id] = cur;
      } else if (saved != null && saved.isNewerOrMoreDetailedThan(cur)) {
        r.lastSnowfall = saved;
      }
    }
  }

  void _applySavedSeasonAndStatuses() {
    for (final r in resorts) {
      final dates = _seasonDates[r.id];
      if (dates != null) {
        r.seasonOpenIso = dates['open'];
        r.seasonCloseIso = dates['close'];
      }
      final st = _savedResortStatuses[r.id];
      if (st != null && !r.hasLiveSnowReport) {
        final savedStatus = st['status'];
        if (savedStatus != null && savedStatus.isNotEmpty) {
          r.status = savedStatus;
          r.reportDateLabel = st['reportDate'];
          r.hasSavedStatus = true;
        }
      }
    }
  }

  void _captureResortStatuses() {
    for (final r in resorts) {
      if (!r.hasLiveSnowReport) continue;
      _savedResortStatuses[r.id] = {
        'status': r.status,
        if (r.reportDateLabel != null && r.reportDateLabel!.isNotEmpty)
          'reportDate': r.reportDateLabel!,
      };
    }
  }

  void _applyCachedResortsState() {
    for (final r in resorts) {
      final snap = _cachedResortsState[r.id];
      if (snap != null) {
        r.applyCachedSnapshot(snap);
      }
    }
  }

  void _captureCachedResortsState() {
    for (final r in resorts) {
      if (!r.hasLiveSnowReport && !r.hasLiveWeather) continue;
      _cachedResortsState[r.id] = r.toCachedSnapshot();
    }
  }

  /// Fetches live per-color pistes breakdown (Verdes/Azules/Rojas/Negras), avalanche danger,
  /// and real 30-day Open-Meteo snow_depth history when opening a resort detail screen.
  Future<void> refreshResortDetail(String resortId, {bool forceRefresh = false}) async {
    final resort = resortById(resortId);
    if (resort == null) return;
    await weatherService.refreshResortDetails(
      resort,
      dailyLog: _dailyHistoryLog[resort.id],
      forceRefresh: forceRefresh,
      onPartialUpdate: notifyListeners,
    );
    _recordTodaySnapshots();
    _captureRealLastSnowfalls();
    _captureResortStatuses();
    _captureCachedResortsState();
    await _persist();
    notifyListeners();
  }

  /// Evaluates real snowfall start/end transitions with shared worker state and
  /// real-time dry confirmation (>= 2 dry checks AND >= 45 min without snowfall).
  Future<void> _evaluateAlertTransitions() async {
    if (!notificationsEnabled) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    const minDryDurationMs = 45 * 60 * 1000; // 45 min reales sin nieve

    // 1. Recarga desde disco lo que haya escrito SnowCheckWorker.kt en segundo plano
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    _prefs ??= prefs;
    try {
      await prefs.reload();
    } catch (_) {}
    final diskRaw = prefs.getString('cota_bg_snow_states');
    if (diskRaw != null && diskRaw.isNotEmpty) {
      try {
        final diskMap = jsonDecode(diskRaw) as Map<String, dynamic>;
        diskMap.forEach((id, value) {
          if (value is! Map<String, dynamic>) return;
          final mem = _snowSnapshots[id];
          final diskCheckMs = (value['lastCheckMs'] as num?)?.toInt() ?? 0;
          final memCheckMs = (mem?['lastCheckMs'] as num?)?.toInt() ?? 0;
          if (mem == null || diskCheckMs >= memCheckMs) {
            _snowSnapshots[id] = Map<String, dynamic>.from(value);
          }
        });
      } catch (_) {}
    }

    final pausingResorts = resorts.where((r) {
      if (!subscribedResorts.contains(r.id) || r.isSnowingNow) return false;
      return _snowSnapshots[r.id]?['wasSnowing'] == true;
    }).toList();
    final snowExpectedSoonIds = pausingResorts.isNotEmpty
        ? await weatherService.fetchSnowExpectedSoonIds(pausingResorts)
        : const <String>{};

    for (final resort in resorts) {
      if (!subscribedResorts.contains(resort.id)) continue;

      final prev = _snowSnapshots[resort.id];
      if (prev == null) {
        _snowSnapshots[resort.id] = {
          'wasSnowing': resort.isSnowingNow,
          'dryStreak': 0,
          'drySinceMs': 0,
          'stormAccumCm': resort.isSnowingNow ? resort.currentSnowRateCmH : 0.0,
          'lastCheckMs': nowMs,
          'depthBefore': resort.snowDepthMax,
          'pistesBefore': resort.pistesOpen,
          'kmBefore': resort.kmOpen,
        };
        continue;
      }

      var wasSnowing = prev['wasSnowing'] == true;
      var dryStreak = (prev['dryStreak'] as num?)?.toInt() ?? 0;
      var drySinceMs = (prev['drySinceMs'] as num?)?.toInt() ?? 0;
      var stormAccumCm = (prev['stormAccumCm'] as num?)?.toDouble() ?? 0.0;
      final lastCheckMs = (prev['lastCheckMs'] as num?)?.toInt() ?? nowMs;
      var depthBefore = (prev['depthBefore'] as num?)?.toInt() ?? resort.snowDepthMax;
      var pistesBefore = (prev['pistesBefore'] as num?)?.toInt() ?? resort.pistesOpen;
      var kmBefore = (prev['kmBefore'] as num?)?.toDouble() ?? resort.kmOpen;

      final elapsedHours = ((nowMs - lastCheckMs) / 3600000.0).clamp(0.01, 2.0);

      var sendStart = false;
      var sendEnd = false;
      var endNewCm = 0;
      var endDepthBefore = depthBefore;
      var endDepthAfter = resort.snowDepthMax;
      var endPistesGained = 0;
      var endKmGained = 0.0;

      if (!wasSnowing && resort.isSnowingNow) {
        // Storm starts
        wasSnowing = true;
        dryStreak = 0;
        drySinceMs = 0;
        stormAccumCm = math.max(0.5, resort.currentSnowRateCmH * elapsedHours);
        depthBefore = resort.snowDepthMax;
        pistesBefore = resort.pistesOpen;
        kmBefore = resort.kmOpen;
        sendStart = true;
      } else if (wasSnowing && resort.isSnowingNow) {
        // Storm continues
        dryStreak = 0;
        drySinceMs = 0;
        stormAccumCm += resort.currentSnowRateCmH * elapsedHours;
      } else if (wasSnowing && !resort.isSnowingNow) {
        if (snowExpectedSoonIds.contains(resort.id)) {
          // Pausa breve dentro de la misma borrasca: no darla por terminada aún
          dryStreak = 0;
          drySinceMs = 0;
        } else {
          // Posible pausa o fin: exigir >= 2 lecturas secas Y >= 45 min reales sin nieve
          if (drySinceMs <= 0) {
            drySinceMs = nowMs;
            dryStreak = 1;
          } else {
            dryStreak += 1;
          }
          if (dryStreak >= 2 && (nowMs - drySinceMs) >= minDryDurationMs) {
            final depthDiff = resort.snowDepthMax - depthBefore;
            endNewCm = math.max(
              1,
              math.max(depthDiff, stormAccumCm.round()),
            );
            endDepthBefore = depthBefore;
            endDepthAfter = math.max(resort.snowDepthMax, depthBefore + endNewCm);
            endPistesGained = math.max(0, resort.pistesOpen - pistesBefore);
            endKmGained = double.parse(
              math.max(0.0, resort.kmOpen - kmBefore).toStringAsFixed(1),
            );
            sendEnd = true;

            wasSnowing = false;
            dryStreak = 0;
            drySinceMs = 0;
            stormAccumCm = 0.0;
            depthBefore = resort.snowDepthMax;
            pistesBefore = resort.pistesOpen;
            kmBefore = resort.kmOpen;
          }
        }
      } else {
        // Not snowing
        dryStreak = 0;
        drySinceMs = 0;
        depthBefore = resort.snowDepthMax;
        pistesBefore = resort.pistesOpen;
        kmBefore = resort.kmOpen;
      }

      // Guarda el nuevo estado ANTES de despachar (porque _storeAndDeliver llama a _persist)
      _snowSnapshots[resort.id] = {
        'wasSnowing': wasSnowing,
        'dryStreak': dryStreak,
        'drySinceMs': drySinceMs,
        'stormAccumCm': double.parse(stormAccumCm.toStringAsFixed(2)),
        'lastCheckMs': nowMs,
        'depthBefore': depthBefore,
        'pistesBefore': pistesBefore,
        'kmBefore': kmBefore,
      };

      if (sendStart) {
        await _dispatchSnowStart(resort);
      } else if (sendEnd) {
        await _dispatchSnowEnd(
          resort,
          newCm: endNewCm,
          depthBefore: endDepthBefore,
          depthAfter: endDepthAfter,
          pistesGained: endPistesGained,
          kmGained: endKmGained,
        );
      }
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


  Future<void> _dispatchSnowStart(Resort resort) async {
    final rate = resort.currentSnowRateCmH > 0 ? resort.currentSnowRateCmH : 2.2;
    final next48 = resort.forecastNext48hCm > 0 ? resort.forecastNext48hCm : 18;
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
    final openText = (pistesGained > 0 || kmGained > 0)
        ? 'Se han abierto +$pistesGained pistas y +$kmStr km esquiables más.'
        : 'Parte oficial pendiente de abrir nuevas pistas tras la nevada.';
    final rec = AlertRecord(
      id: 'end-${resort.id}-${DateTime.now().millisecondsSinceEpoch}',
      kind: 'snow_end',
      resortId: resort.id,
      resortName: resort.name,
      title: 'Nevada finalizada · ${resort.name} (+$newCm cm)',
      body:
          'Se han acumulado +$newCm cm nuevos. Salto en pistas: $depthBefore cm → $depthAfter cm. $openText',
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
          'dryStreak': 0,
          'stormAccumCm': 0.0,
          'lastCheckMs': DateTime.now().millisecondsSinceEpoch,
          'depthBefore': r.snowDepthMax,
          'pistesBefore': r.pistesOpen,
          'kmBefore': r.kmOpen,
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

  Future<void> setUserBirthDate(DateTime? date) async {
    userBirthDate = date == null ? null : DateTime(date.year, date.month, date.day);
    triggerTapFeedback();
    await _persist();
    notifyListeners();
  }

  Future<void> setIncludeForfaitInsurance(bool value) async {
    includeForfaitInsurance = value;
    triggerTapFeedback();
    await _persist();
    notifyListeners();
  }

  // ===================== In-App Auto-Updater =====================

  Future<void> setAutoCheckUpdates(bool value) async {
    autoCheckUpdates = value;
    triggerTapFeedback();
    await _syncBackgroundWorkerConfig();
    notifyListeners();
  }

  Future<void> setGithubConfig({required String repo, required String token}) async {
    githubRepo = repo.trim().isEmpty ? AppConfig.defaultGithubRepo : repo.trim();
    githubToken = token.trim();
    triggerTapFeedback();
    await _syncBackgroundWorkerConfig();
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
    if (Platform.isIOS) {
      detectedIosInstaller = await updateService.detectInstalledIosInstaller();
    }
    _lastUpdateCheckAt = DateTime.now();

    currentVersion = res.currentVersion;
    updateResult = res;
    isCheckingUpdate = false;

    final rel = res.release;
    if (res.status == UpdateStatus.updateAvailable && rel != null) {
      if (!silent || rel.tagName != _lastBannerUpdateTag) {
        updateBannerDismissed = false;
        if (rel.tagName != _lastBannerUpdateTag) {
          updateDownloadCompleted = false;
        }
        _lastBannerUpdateTag = rel.tagName;
      }
      try {
        await _prefs?.reload();
      } catch (_) {}
      final storedTag = _prefs?.getString('cota_last_notified_update_tag');
      if (storedTag != null && storedTag.isNotEmpty) {
        _lastNotifiedUpdateTag = storedTag;
      }
      // Ya estás dentro de la app viendo el banner: no disparamos notificación del sistema,
      // solo marcamos el tag como visto para que el worker en segundo plano no lo repita después.
      if (rel.tagName.isNotEmpty && rel.tagName != _lastNotifiedUpdateTag) {
        _lastNotifiedUpdateTag = rel.tagName;
        await _prefs?.setString('cota_last_notified_update_tag', _lastNotifiedUpdateTag);
      }
    } else {
      updateDownloadCompleted = false;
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
    updateDownloadCompleted = false;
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
      updateDownloadCompleted = true;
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

  String get altStoreSourceUrl => UpdateService.altStoreSourceUrl(githubRepo);

  Future<bool> openIosSourceIn(IosInstallerApp app) async {
    final uri = app == IosInstallerApp.altStore
        ? UpdateService.altStoreSourceUri(githubRepo)
        : UpdateService.sideStoreSourceUri(githubRepo);
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  Future<bool> installLatestIosIn(IosInstallerApp app) async {
    final rel = updateResult?.release;
    final ipaUrl = rel?.ipaBrowserUrl;
    if (rel == null || ipaUrl == null || ipaUrl.isEmpty) {
      updateDownloadError = 'Esta release todavía no tiene un archivo .ipa listo.';
      notifyListeners();
      return false;
    }
    final uri = UpdateService.iosInstallUriFor(app, ipaUrl);
    try {
      final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (launched) {
        updateDownloadError = null;
        notifyListeners();
      }
      return launched;
    } catch (_) {
      return false;
    }
  }

  Future<bool> downloadAndShareLatestIosIpa() async {
    final rel = updateResult?.release;
    if (rel == null) return false;
    final url = (githubToken.isNotEmpty ? rel.ipaApiUrl : rel.ipaBrowserUrl) ??
        rel.ipaBrowserUrl ??
        rel.ipaApiUrl;
    if (url == null || url.isEmpty) {
      updateDownloadError = 'Esta release no incluye un archivo .ipa adjunto.';
      notifyListeners();
      return false;
    }

    isDownloadingUpdate = true;
    updateDownloadCompleted = false;
    updateDownloadProgress = 0.0;
    updateDownloadError = null;
    notifyListeners();

    NativeBridge.setUpdateProgressListener((pct) {
      updateDownloadProgress = pct;
      notifyListeners();
    });

    try {
      await NativeBridge.downloadAndShareIpa(
        url: url,
        token: githubToken,
        fileName: rel.ipaFileName ?? 'cota-ios-v${rel.version}.ipa',
      );
      isDownloadingUpdate = false;
      updateDownloadProgress = 1.0;
      updateDownloadCompleted = true;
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
        favSortAsc = key == ResortSortKey.name ||
            key == ResortSortKey.country ||
            key == ResortSortKey.forfaitPrice;
      }
    } else {
      if (asc != null) {
        allSortKey = key;
        allSortAsc = asc;
      } else if (allSortKey == key) {
        allSortAsc = !allSortAsc;
      } else {
        allSortKey = key;
        allSortAsc = key == ResortSortKey.name ||
            key == ResortSortKey.country ||
            key == ResortSortKey.forfaitPrice;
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
        case ResortSortKey.forfaitPrice:
          final pa = forfaitForResort(a)?.priceNoCard;
          final pb = forfaitForResort(b)?.priceNoCard;
          if (pa == null && pb == null) {
            return a.name.toLowerCase().compareTo(b.name.toLowerCase());
          }
          if (pa == null) return 1;
          if (pb == null) return -1;
          cmp = pa.compareTo(pb);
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
    _syncRetryTimer?.cancel();
    friendGroupService.removeListener(notifyListeners);
    friendGroupService.dispose();
    notificationService.dispose();
    super.dispose();
  }
}
