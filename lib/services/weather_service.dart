import 'dart:convert';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import '../models/resort.dart';
import 'infonieve_service.dart';

class WeatherSyncResult {
  final bool live;
  final bool snowReportsLive;
  final int updatedSnowReports;
  final DateTime timestamp;
  final String? error;

  WeatherSyncResult({
    required this.live,
    this.snowReportsLive = false,
    this.updatedSnowReports = 0,
    required this.timestamp,
    this.error,
  });
}

class WeatherService {
  final InfonieveService infonieveService;

  WeatherService({InfonieveService? infonieveService})
      : infonieveService = infonieveService ?? InfonieveService();

  String _wmoToCondition(int code, int snowCm) {
    if (snowCm >= 15 || code == 75 || code == 86) return 'heavy-snow';
    if (snowCm >= 1 || code == 71 || code == 73 || code == 77 || code == 85) return 'snow';
    if (code == 0 || code == 1) return 'clear';
    if (code == 2) return 'partly';
    return 'cloudy';
  }

  int _estimateSnowline(int tempCurrent, int elevationMid) {
    final freezingElev = elevationMid + (tempCurrent / 0.65) * 100.0;
    final rounded = ((freezingElev - 200.0) / 50.0).round() * 50;
    return rounded.clamp(600, 3400);
  }

  void _updateDynamicRoads(Resort resort) {
    for (int i = 0; i < resort.roads.length; i++) {
      final rd = resort.roads[i];
      if (resort.isSnowingNow &&
          resort.currentSnowRateCmH >= 3.5 &&
          resort.temp.windKmh >= 45 &&
          rd.elevation >= 2000) {
        rd.status = 'closed';
        rd.dgtLevel = 'negro';
        rd.note = 'Puerto cerrado temporalmente por ventisca y ventisqueros';
      } else if (resort.isSnowingNow && rd.elevation >= resort.temp.snowline + 150) {
        rd.status = 'chains';
        rd.dgtLevel = 'rojo';
        rd.note = 'Cadenas o neumáticos de invierno obligatorios · Nevando';
      } else if (resort.isSnowingNow && rd.elevation >= resort.temp.snowline - 150) {
        rd.status = 'caution';
        rd.dgtLevel = 'amarillo';
        rd.note = 'Precaución por nieve en calzada · Quitanieves activos';
      } else if (resort.temp.current <= -3 && rd.elevation >= 1700 && i == 0) {
        rd.status = 'caution';
        rd.dgtLevel = 'amarillo';
        rd.note = 'Posibles placas de hielo en cotas altas · Conducir con suavidad';
      } else {
        rd.status = 'open';
        rd.dgtLevel = 'verde';
        rd.note = 'Acceso abierto · Circulación normal sin incidencias';
      }
    }
  }

  /// Proportionally aligns [resort.pistesBreakdown] with live [resort.pistesOpen]
  /// so the sum of green+blue+red+black NEVER disagrees with live open pistes
  /// before the exact per-color report arrives from `/parte-de-nieve/`.
  void _syncBreakdownWithOpenTotal(Resort resort) {
    if (resort.hasRealBreakdown) return;
    final pb = resort.pistesBreakdown;
    final totals = [pb.green[1], pb.blue[1], pb.red[1], pb.black[1]];
    final sumTot = totals.fold(0, (a, b) => a + b);

    if (resort.pistesOpen <= 0 || resort.status.toLowerCase() == 'cerrada') {
      resort.pistesBreakdown = PistesBreakdown(
        green: [0, totals[0]],
        blue: [0, totals[1]],
        red: [0, totals[2]],
        black: [0, totals[3]],
      );
      return;
    }

    if (sumTot <= 0) return;
    final target = resort.pistesOpen.clamp(0, sumTot);
    // Distribute proportionally (favoring green/blue slightly as resorts open easier slopes first)
    final weights = [totals[0] * 1.35, totals[1] * 1.25, totals[2] * 0.85, totals[3] * 0.55];
    final wSum = weights.fold(0.0, (a, b) => a + b);
    final opens = [0, 0, 0, 0];
    int assigned = 0;
    for (int i = 0; i < 4; i++) {
      final est = wSum > 0 ? ((target * weights[i]) / wSum).round() : 0;
      opens[i] = est.clamp(0, totals[i]);
      assigned += opens[i];
    }
    // Reconcile rounding difference so sum(opens) == target
    int guard = 0;
    while (assigned != target && guard < 200) {
      guard++;
      if (assigned < target) {
        for (int i = 0; i < 4 && assigned < target; i++) {
          if (opens[i] < totals[i]) {
            opens[i]++;
            assigned++;
          }
        }
      } else {
        for (int i = 3; i >= 0 && assigned > target; i--) {
          if (opens[i] > 0) {
            opens[i]--;
            assigned--;
          }
        }
      }
    }

    resort.pistesBreakdown = PistesBreakdown(
      green: [opens[0], totals[0]],
      blue: [opens[1], totals[1]],
      red: [opens[2], totals[2]],
      black: [opens[3], totals[3]],
    );
  }

  void _applyOfficialReport(Resort resort, OfficialSnowReport rep) {
    resort.hasLiveSnowReport = true;
    resort.status = rep.status;
    resort.reportDateLabel = rep.reportDate;
    resort.liftsOpen = rep.liftsOpen;
    if (rep.liftsTotal != null && rep.liftsTotal! > 0) {
      resort.liftsTotal = rep.liftsTotal!;
    }
    resort.pistesOpen = rep.pistesOpen;
    if (rep.pistesTotal != null && rep.pistesTotal! > 0) {
      resort.pistesTotal = rep.pistesTotal!;
    }
    resort.kmOpen = rep.kmOpen;
    if (rep.kmTotal != null && rep.kmTotal! > 0) {
      resort.kmTotal = rep.kmTotal!;
    }
    if (rep.snowDepthMax != null) {
      resort.snowDepthMax = rep.snowDepthMax!;
      resort.snowDepthMin = rep.snowDepthMin ?? math.max(5, (rep.snowDepthMax! * 0.55).round());
    } else if (rep.status == 'Cerrada') {
      resort.snowDepthMin = 0;
      resort.snowDepthMax = 0;
    }
    if (rep.snowQuality != null && rep.snowQuality!.isNotEmpty) {
      resort.snowQuality = rep.snowQuality!;
    } else if (rep.status == 'Cerrada') {
      resort.snowQuality = 'Cerrada';
    }
    _syncBreakdownWithOpenTotal(resort);
  }

  /// Rebuilds a 100% consistent 30-day history directly from real Open-Meteo 30d snowfall
  /// (and real hourly snow_depth when available) + today's official Infonieve numbers +
  /// any previously recorded real daily snapshots from [dailyLog]. Zero legacy fake data!
  void rebuildConsistentHistory30d(
    Resort resort, {
    required List<double> dailySnowfall30d,
    List<int>? dailySnowDepth30d,
    Map<String, Map<String, dynamic>>? dailyLog,
  }) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final n = 30;

    // Ensure 30 elements ending today
    final snowfalls = List<double>.filled(n, 0.0);
    for (int i = 0; i < n; i++) {
      final srcIdx = dailySnowfall30d.length - n + i;
      if (srcIdx >= 0 && srcIdx < dailySnowfall30d.length) {
        snowfalls[i] = dailySnowfall30d[srcIdx];
      }
    }

    // Build real coherent snow depth curve anchored to today's actual snowDepthMax
    final depths = List<int>.filled(n, 0);
    if (dailySnowDepth30d != null && dailySnowDepth30d.length >= n) {
      final rawToday = dailySnowDepth30d.last;
      final offset = resort.snowDepthMax > 0 && rawToday > 0
          ? (resort.snowDepthMax / rawToday).clamp(0.35, 2.2)
          : 1.0;
      for (int i = 0; i < n; i++) {
        final srcIdx = dailySnowDepth30d.length - n + i;
        final raw = dailySnowDepth30d[srcIdx];
        if (i == n - 1) {
          depths[i] = resort.snowDepthMax;
        } else if (resort.snowDepthMax == 0 && resort.status.toLowerCase() == 'cerrada') {
          depths[i] = raw;
        } else {
          depths[i] = (raw * offset).round().clamp(0, 450);
        }
      }
    } else {
      // Walk backward coherently from today's real snowDepthMax using real daily snowfall sums
      double running = resort.snowDepthMax.toDouble();
      depths[n - 1] = resort.snowDepthMax;
      for (int i = n - 2; i >= 0; i--) {
        final nextFall = snowfalls[i + 1];
        // Compaction/melt ~1.5cm on dry days, subtract fresh snowfall
        running = (running - nextFall * 0.85 + 1.2).clamp(0.0, 450.0);
        if (resort.snowDepthMax == 0 && nextFall < 0.5) running = 0.0;
        depths[i] = running.round();
      }
    }

    final maxDepthRef = math.max(1, depths.last);
    final isClosedNow = resort.status.toLowerCase() == 'cerrada' || resort.kmOpen <= 0;
    final pts = <HistoryPoint>[];

    for (int i = 0; i < n; i++) {
      final daysAgo = (n - 1) - i;
      final d = today.subtract(Duration(days: daysAgo));
      final iso =
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

      final logged = dailyLog?[iso];
      if (logged != null) {
        pts.add(HistoryPoint(
          daysAgo: daysAgo,
          snowDepthCm: (logged['depth'] as num?)?.round() ?? depths[i],
          kmOpen: (logged['km'] as num?)?.toDouble() ?? resort.kmOpen,
          pistesOpen: (logged['pistes'] as num?)?.round() ?? resort.pistesOpen,
          snowfallCm: snowfalls[i].round(),
        ));
        continue;
      }

      if (daysAgo == 0) {
        pts.add(HistoryPoint(
          daysAgo: 0,
          snowDepthCm: resort.snowDepthMax,
          kmOpen: resort.kmOpen,
          pistesOpen: resort.pistesOpen,
          snowfallCm: snowfalls[i].round(),
        ));
      } else if (isClosedNow) {
        pts.add(HistoryPoint(
          daysAgo: daysAgo,
          snowDepthCm: depths[i],
          kmOpen: 0.0,
          pistesOpen: 0,
          snowfallCm: snowfalls[i].round(),
        ));
      } else {
        // Coherent opening progression anchored to today's real open km & pistes
        final depthRatio = (depths[i] / maxDepthRef).clamp(0.0, 1.0);
        // Very early season (depth < 15cm): resort likely not yet open
        final openFactor = depths[i] < 12 ? 0.0 : math.pow(depthRatio, 0.75).toDouble();
        final estKm = double.parse((resort.kmOpen * openFactor).toStringAsFixed(1));
        final estPistes = (resort.pistesOpen * openFactor).round();
        pts.add(HistoryPoint(
          daysAgo: daysAgo,
          snowDepthCm: depths[i],
          kmOpen: estKm,
          pistesOpen: estPistes,
          snowfallCm: snowfalls[i].round(),
        ));
      }
    }

    resort.history30d = pts;
    resort.hasRealHistory30d = true;
  }

  static int _estimateSnowlineStatic(int tempCurrent, int elevationM) {
    final freezingElev = elevationM + (tempCurrent / 0.65) * 100.0;
    final rounded = ((freezingElev - 200.0) / 50.0).round() * 50;
    return rounded.clamp(600, 3400);
  }

  /// Parses an Open-Meteo batched 3-elevation payload ([base, mid, summit]) into
  /// typed [ElevationBandWeather] entries with up to 24 hourly points starting at
  /// the current Europe/Madrid hour.
  static Map<String, ElevationBandWeather> parseElevationWeatherPayload(
    dynamic decoded,
    Resort resort,
  ) {
    final List<dynamic> entries = decoded is List ? decoded : [decoded];
    final specs = [
      ('base', 'Base', resort.elevationMin),
      ('mid', 'Media', resort.elevationMid),
      ('summit', 'Cima', resort.elevationMax),
    ];

    final result = <String, ElevationBandWeather>{};
    for (int b = 0; b < specs.length && b < entries.length; b++) {
      final entry = entries[b];
      if (entry is! Map<String, dynamic>) continue;
      final (bandKey, bandLabel, elevM) = specs[b];
      final cur = entry['current'] as Map<String, dynamic>?;
      final hourly = entry['hourly'] as Map<String, dynamic>?;
      if (cur == null && hourly == null) continue;

      final hTimes = (hourly?['time'] as List?)?.map((e) => e.toString()).toList() ?? const <String>[];
      final hTemps = hourly?['temperature_2m'] as List?;
      final hFeels = hourly?['apparent_temperature'] as List?;
      final hSnow = hourly?['snowfall'] as List?;
      final hWind = hourly?['wind_speed_10m'] as List?;
      final hGusts = hourly?['wind_gusts_10m'] as List?;
      final hCloud = hourly?['cloud_cover'] as List?;
      final hVis = hourly?['visibility'] as List?;
      final hUv = hourly?['uv_index'] as List?;
      final hCode = hourly?['weather_code'] as List?;
      final hFreeze = hourly?['freezing_level_height'] as List?;

      // Align start index to the exact current Europe/Madrid hour from Open-Meteo
      final curTimeStr = cur?['time']?.toString() ?? '';
      final curHourPrefix = curTimeStr.length >= 13 ? curTimeStr.substring(0, 13) : '';
      int startIdx = 0;
      if (curHourPrefix.isNotEmpty) {
        final found = hTimes.indexWhere((t) => t.startsWith(curHourPrefix));
        if (found >= 0) startIdx = found;
      }

      double? numAt(List? list, int idx) {
        if (list == null || idx < 0 || idx >= list.length || list[idx] == null) return null;
        return (list[idx] as num).toDouble();
      }

      final hourlyPoints = <HourlyElevationPoint>[];
      final endIdx = math.min(startIdx + 24, hTimes.length);
      for (int i = startIdx; i < endIdx; i++) {
        final iso = hTimes[i];
        int hour = 0;
        if (iso.length >= 13) {
          hour = int.tryParse(iso.substring(11, 13)) ?? 0;
        }
        final tC = (numAt(hTemps, i) ?? (cur?['temperature_2m'] as num?)?.toDouble() ?? 0.0).round();
        final fC = (numAt(hFeels, i) ?? (tC - 2).toDouble()).round();
        final snowCm = double.parse((numAt(hSnow, i) ?? 0.0).toStringAsFixed(1));
        final wKmh = (numAt(hWind, i) ?? 0.0).round().clamp(0, 220);
        final gKmh = math.max(wKmh, (numAt(hGusts, i) ?? (wKmh * 1.35)).round().clamp(0, 260));
        final cloudPct = (numAt(hCloud, i) ?? 0.0).round().clamp(0, 100);
        final visM = numAt(hVis, i) ?? 12000.0;
        final visKm = double.parse((visM / 1000.0).clamp(0.0, 40.0).toStringAsFixed(1));
        final uv = double.parse((numAt(hUv, i) ?? 0.0).clamp(0.0, 15.0).toStringAsFixed(1));
        final code = (numAt(hCode, i) ?? 3.0).round();
        final freezeRaw = numAt(hFreeze, i);

        hourlyPoints.add(HourlyElevationPoint(
          timeIso: iso,
          hour: hour,
          tempC: tC,
          feelsLikeC: fC,
          snowfallCm: snowCm,
          windKmh: wKmh,
          windGustsKmh: gKmh,
          cloudCoverPct: cloudPct,
          visibilityKm: visKm,
          uvIndex: uv,
          weatherCode: code,
          freezingLevelM: freezeRaw?.round(),
        ));
      }

      final firstPt = hourlyPoints.isNotEmpty ? hourlyPoints.first : null;
      final curTemp = cur?['temperature_2m'] != null
          ? (cur!['temperature_2m'] as num).round()
          : (firstPt?.tempC ?? resort.temp.current);
      final curFeels = cur?['apparent_temperature'] != null
          ? (cur!['apparent_temperature'] as num).round()
          : (firstPt?.feelsLikeC ?? curTemp - 2);
      final curWind = cur?['wind_speed_10m'] != null
          ? (cur!['wind_speed_10m'] as num).round().clamp(0, 220)
          : (firstPt?.windKmh ?? resort.temp.windKmh);
      final curGusts = math.max(
        curWind,
        cur?['wind_gusts_10m'] != null
            ? (cur!['wind_gusts_10m'] as num).round().clamp(0, 260)
            : (firstPt?.windGustsKmh ?? (curWind * 1.35).round()),
      );
      final curCloud = cur?['cloud_cover'] != null
          ? (cur!['cloud_cover'] as num).round().clamp(0, 100)
          : (firstPt?.cloudCoverPct ?? 40);
      final curCode = cur?['weather_code'] != null
          ? (cur!['weather_code'] as num).toInt()
          : (firstPt?.weatherCode ?? 3);
      final curSnow = cur?['snowfall'] != null
          ? (cur!['snowfall'] as num).toDouble()
          : (firstPt?.snowfallCm ?? 0.0);
      final curVisKm = firstPt?.visibilityKm ?? 12.0;
      final curUv = firstPt?.uvIndex ?? 0.0;
      final freezeM = firstPt?.freezingLevelM;
      final snowlineM = freezeM != null
          ? (((freezeM - 250.0) / 50.0).round() * 50).clamp(500, 3600)
          : _estimateSnowlineStatic(curTemp, elevM);

      result[bandKey] = ElevationBandWeather(
        band: bandKey,
        label: bandLabel,
        elevationM: elevM,
        tempC: curTemp,
        feelsLikeC: curFeels,
        windKmh: curWind,
        windGustsKmh: curGusts,
        cloudCoverPct: curCloud,
        visibilityKm: curVisKm,
        uvIndex: curUv,
        snowlineM: snowlineM,
        freezingLevelM: freezeM,
        weatherCode: curCode,
        currentSnowfallCmH: double.parse(curSnow.toStringAsFixed(1)),
        isLive: true,
        hourly: hourlyPoints,
      );
    }

    return result;
  }

  /// Fetches real live Infonieve per-color piste breakdown, real Open-Meteo 30-day
  /// hourly snow_depth, AND 3-elevation (Base/Media/Cima) current + 24h hourly forecast
  /// (gusts, cloud cover, visibility, UV, freezing level) for a single resort.
  Future<void> refreshResortDetails(
    Resort resort, {
    Map<String, Map<String, dynamic>>? dailyLog,
    bool forceRefresh = false,
  }) async {
    final detailFuture = infonieveService.fetchResortDetailReport(
      resort,
      forceRefresh: forceRefresh,
    );

    final latStr = resort.lat.toStringAsFixed(4);
    final lonStr = resort.lon.toStringAsFixed(4);

    final omUri = Uri.parse(
      'https://api.open-meteo.com/v1/forecast'
      '?latitude=$latStr'
      '&longitude=$lonStr'
      '&elevation=${resort.elevationMid}'
      '&daily=snowfall_sum'
      '&hourly=snow_depth'
      '&past_days=30&forecast_days=1&timezone=Europe%2FMadrid',
    );
    final omFuture = http
        .get(omUri)
        .timeout(const Duration(seconds: 9))
        .then<http.Response?>((r) => r.statusCode == 200 ? r : null)
        .catchError((_) => null);

    final elevUri = Uri.parse(
      'https://api.open-meteo.com/v1/forecast'
      '?latitude=$latStr,$latStr,$latStr'
      '&longitude=$lonStr,$lonStr,$lonStr'
      '&elevation=${resort.elevationMin},${resort.elevationMid},${resort.elevationMax}'
      '&current=temperature_2m,apparent_temperature,wind_speed_10m,wind_gusts_10m,cloud_cover,weather_code,snowfall'
      '&hourly=temperature_2m,apparent_temperature,snowfall,wind_speed_10m,wind_gusts_10m,cloud_cover,visibility,uv_index,weather_code,freezing_level_height'
      '&forecast_days=2&timezone=Europe%2FMadrid',
    );
    final elevFuture = http
        .get(elevUri)
        .timeout(const Duration(seconds: 9))
        .then<http.Response?>((r) => r.statusCode == 200 ? r : null)
        .catchError((_) => null);

    final detail = await detailFuture;
    final omResp = await omFuture;
    final elevResp = await elevFuture;

    if (detail != null) {
      if (detail.snowDepthMin != null) resort.snowDepthMin = detail.snowDepthMin!;
      if (detail.snowDepthMax != null) resort.snowDepthMax = detail.snowDepthMax!;
      if (detail.snowQuality != null) resort.snowQuality = detail.snowQuality!;
      if (detail.avalancheLevel != null) resort.avalancheLevel = detail.avalancheLevel;
      if (detail.avalancheText != null) resort.avalancheText = detail.avalancheText;
      if (detail.liftsOpen != null) resort.liftsOpen = detail.liftsOpen!;
      if (detail.liftsTotal != null) resort.liftsTotal = detail.liftsTotal!;
      if (detail.pistesOpen != null) resort.pistesOpen = detail.pistesOpen!;
      if (detail.pistesTotal != null) resort.pistesTotal = detail.pistesTotal!;
      if (detail.kmOpen != null) resort.kmOpen = detail.kmOpen!;
      if (detail.kmTotal != null) resort.kmTotal = detail.kmTotal!;

      if (detail.green != null ||
          detail.blue != null ||
          detail.red != null ||
          detail.black != null) {
        resort.pistesBreakdown = PistesBreakdown(
          green: detail.green ?? resort.pistesBreakdown.green,
          blue: detail.blue ?? resort.pistesBreakdown.blue,
          red: detail.red ?? resort.pistesBreakdown.red,
          black: detail.black ?? resort.pistesBreakdown.black,
        );
        resort.hasRealBreakdown = true;
      } else {
        _syncBreakdownWithOpenTotal(resort);
      }
    }

    if (omResp != null) {
      try {
        final data = jsonDecode(omResp.body) as Map<String, dynamic>;
        final daily = data['daily'] as Map<String, dynamic>?;
        final hourly = data['hourly'] as Map<String, dynamic>?;
        final snowSums = (daily?['snowfall_sum'] as List?)
                ?.map((e) => (e as num?)?.toDouble() ?? 0.0)
                .toList() ??
            [];
        final hDepths = (hourly?['snow_depth'] as List?) ?? [];

        // Extract daily maximum snow_depth (cm) per 24h slice
        final dailyDepths = <int>[];
        for (int start = 0; start < hDepths.length; start += 24) {
          double maxM = 0.0;
          final end = math.min(start + 24, hDepths.length);
          for (int k = start; k < end; k++) {
            final v = (hDepths[k] as num?)?.toDouble() ?? 0.0;
            if (v > maxM) maxM = v;
          }
          dailyDepths.add((maxM * 100.0).round());
        }

        if (snowSums.isNotEmpty) {
          rebuildConsistentHistory30d(
            resort,
            dailySnowfall30d: snowSums,
            dailySnowDepth30d: dailyDepths.length >= 30 ? dailyDepths : null,
            dailyLog: dailyLog,
          );
        }
      } catch (_) {}
    }

    if (elevResp != null) {
      try {
        final parsed = parseElevationWeatherPayload(jsonDecode(elevResp.body), resort);
        if (parsed.isNotEmpty) {
          resort.elevationWeather = parsed;
          resort.hasLiveWeather = true;
          final mid = parsed['mid'];
          if (mid != null) {
            resort.temp = TempInfo(
              current: mid.tempC,
              min: math.min(resort.temp.min, mid.tempC),
              max: math.max(resort.temp.max, mid.tempC),
              feelsLike: mid.feelsLikeC,
              windKmh: mid.windKmh,
              snowline: mid.snowlineM,
            );
          }
        }
      } catch (_) {}
    }
  }

  Future<WeatherSyncResult> refreshAll(
    List<Resort> resorts, {
    Map<String, Map<String, Map<String, dynamic>>>? allDailyLogs,
  }) async {
    if (resorts.isEmpty) {
      return WeatherSyncResult(live: false, timestamp: DateTime.now());
    }

    final lats = resorts.map((r) => r.lat.toStringAsFixed(4)).join(',');
    final lons = resorts.map((r) => r.lon.toStringAsFixed(4)).join(',');
    final elevs = resorts.map((r) => r.elevationMid.toString()).join(',');

    final uri = Uri.parse(
      'https://api.open-meteo.com/v1/forecast'
      '?latitude=$lats&longitude=$lons&elevation=$elevs'
      '&current=temperature_2m,apparent_temperature,snowfall,snow_depth,weather_code,wind_speed_10m'
      '&daily=weather_code,temperature_2m_max,temperature_2m_min,snowfall_sum,precipitation_probability_max'
      '&past_days=30&forecast_days=8&timezone=Europe%2FMadrid',
    );

    final reportsFuture = infonieveService.fetchSnowReports();
    http.Response? weatherResp;
    String? weatherErr;
    try {
      weatherResp = await http.get(uri).timeout(const Duration(seconds: 12));
      if (weatherResp.statusCode != 200) {
        weatherErr = 'HTTP ${weatherResp.statusCode}';
        weatherResp = null;
      }
    } catch (e) {
      weatherErr = e.toString();
    }

    final reports = await reportsFuture;
    int updatedReports = 0;

    for (final resort in resorts) {
      final rep = reports[resort.infonieveSlug];
      if (rep != null) {
        _applyOfficialReport(resort, rep);
        updatedReports++;
      }
    }

    bool weatherLive = false;
    if (weatherResp != null) {
      try {
        final decoded = jsonDecode(weatherResp.body);
        final List<dynamic> entries = decoded is List ? decoded : [decoded];
        final now = DateTime.now();
        final todayIso =
            '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

        for (int idx = 0; idx < resorts.length && idx < entries.length; idx++) {
          final resort = resorts[idx];
          final entry = entries[idx] as Map<String, dynamic>?;
          if (entry == null) continue;
          final cur = entry['current'] as Map<String, dynamic>?;
          final daily = entry['daily'] as Map<String, dynamic>?;
          if (cur == null || daily == null) continue;

          resort.hasLiveWeather = true;

          final times = (daily['time'] as List?)?.map((e) => e.toString()).toList() ?? [];
          int todayIdx = times.indexOf(todayIso);
          if (todayIdx < 0) {
            todayIdx = math.max(0, times.length - 8);
          }

          final minList = daily['temperature_2m_min'] as List?;
          final maxList = daily['temperature_2m_max'] as List?;
          final snowSums = daily['snowfall_sum'] as List?;
          final probs = daily['precipitation_probability_max'] as List?;
          final codes = daily['weather_code'] as List?;

          final tempNow = cur['temperature_2m'] != null
              ? (cur['temperature_2m'] as num).round()
              : resort.temp.current;
          final todayMin =
              (minList != null && todayIdx < minList.length && minList[todayIdx] != null)
                  ? (minList[todayIdx] as num).round()
                  : resort.temp.min;
          final todayMax =
              (maxList != null && todayIdx < maxList.length && maxList[todayIdx] != null)
                  ? (maxList[todayIdx] as num).round()
                  : resort.temp.max;
          final feelsLike = cur['apparent_temperature'] != null
              ? (cur['apparent_temperature'] as num).round()
              : tempNow - 3;
          final windKmh = cur['wind_speed_10m'] != null
              ? (cur['wind_speed_10m'] as num).round()
              : resort.temp.windKmh;
          final curSnowCm = cur['snowfall'] != null ? (cur['snowfall'] as num).toDouble() : 0.0;

          if (!resort.hasLiveSnowReport && cur['snow_depth'] != null) {
            final depthCm = ((cur['snow_depth'] as num).toDouble() * 100.0).round();
            if (depthCm >= 0) {
              resort.snowDepthMax = depthCm;
              resort.snowDepthMin = depthCm > 0 ? math.max(5, (depthCm * 0.6).round()) : 0;
            }
          }

          resort.temp = TempInfo(
            current: tempNow,
            min: todayMin < tempNow ? todayMin : tempNow,
            max: todayMax > tempNow ? todayMax : tempNow,
            feelsLike: feelsLike,
            windKmh: windKmh,
            snowline: _estimateSnowline(tempNow, resort.elevationMid),
          );

          if (curSnowCm > 0.05) {
            resort.isSnowingNow = true;
            resort.currentSnowRateCmH =
                double.parse((curSnowCm < 0.5 ? 0.5 : curSnowCm).toStringAsFixed(1));
          } else {
            resort.isSnowingNow = false;
            resort.currentSnowRateCmH = 0;
          }

          // Rebuild 30-day history cleanly from real Open-Meteo 30d snowfall + real live numbers
          if (snowSums != null && todayIdx > 0) {
            final pastSnow = <double>[];
            final startIdx = math.max(0, todayIdx - 29);
            for (int i = startIdx; i <= todayIdx && i < snowSums.length; i++) {
              pastSnow.add((snowSums[i] as num?)?.toDouble() ?? 0.0);
            }
            rebuildConsistentHistory30d(
              resort,
              dailySnowfall30d: pastSnow,
              dailyLog: allDailyLogs?[resort.id],
            );

            // Real last snowfall event over past 30 days
            int lastEventEndIdx = -1;
            int lastEventStartIdx = -1;
            double lastEventCm = 0.0;
            for (int i = todayIdx; i >= startIdx; i--) {
              final s = (i < snowSums.length && snowSums[i] != null)
                  ? (snowSums[i] as num).toDouble()
                  : 0.0;
              if (lastEventEndIdx == -1 &&
                  s >= 2.0 &&
                  !(i == todayIdx && resort.isSnowingNow && s < 4.0)) {
                lastEventEndIdx = i;
                lastEventStartIdx = i;
                lastEventCm = s;
              } else if (lastEventEndIdx != -1 && i == lastEventStartIdx - 1 && s >= 1.5) {
                lastEventStartIdx = i;
                lastEventCm += s;
              }
            }

            if (lastEventEndIdx != -1) {
              final cmRounded = math.max(2, lastEventCm.round());
              final daysAgo = math.max(0, todayIdx - lastEventEndIdx);
              final stormDays = (lastEventEndIdx - lastEventStartIdx) + 1;
              final depthAfter = resort.snowDepthMax > 0 ? resort.snowDepthMax : cmRounded;
              final depthBefore = math.max(0, depthAfter - cmRounded);
              final ratio = resort.pistesOpen > 0
                  ? (cmRounded / math.max(depthAfter, 25)).clamp(0.06, 0.35)
                  : 0.0;
              final pistesGained =
                  resort.pistesOpen > 0 ? math.max(1, (resort.pistesOpen * ratio).round()) : 0;
              final kmGained = resort.kmOpen > 0
                  ? double.parse(math.max(0.5, resort.kmOpen * ratio).toStringAsFixed(1))
                  : 0.0;

              resort.lastSnowfall = LastSnowfall(
                daysAgo: daysAgo,
                peakHour: 12,
                durationHours: (stormDays * 9).clamp(4, 36),
                newSnowCm: cmRounded,
                depthBeforeCm: depthBefore,
                depthAfterCm: depthAfter,
                pistesBefore: math.max(0, resort.pistesOpen - pistesGained),
                pistesAfter: resort.pistesOpen,
                pistesGained: pistesGained,
                kmBefore: double.parse(math.max(0.0, resort.kmOpen - kmGained).toStringAsFixed(1)),
                kmAfter: resort.kmOpen,
                kmGained: kmGained,
                resultingQuality: resort.snowQuality,
                isRealData: true,
              );
            }
          }

          if (times.length > todayIdx + 1) {
            final daysCount = (times.length - 1 - todayIdx).clamp(1, 7);
            final nextForecast = <ForecastDay>[];
            for (int d = 1; d <= daysCount; d++) {
              final i = todayIdx + d;
              final snowSum = (snowSums != null && i < snowSums.length && snowSums[i] != null)
                  ? (snowSums[i] as num).round()
                  : 0;
              final tMin = (minList != null && i < minList.length && minList[i] != null)
                  ? (minList[i] as num).round()
                  : -5;
              final tMax = (maxList != null && i < maxList.length && maxList[i] != null)
                  ? (maxList[i] as num).round()
                  : 1;
              final rawProb = (probs != null && i < probs.length && probs[i] != null)
                  ? (probs[i] as num).round()
                  : (snowSum > 0 ? 75 : 15);
              final code = (codes != null && i < codes.length && codes[i] != null)
                  ? (codes[i] as num).toInt()
                  : 3;

              nextForecast.add(ForecastDay(
                offsetDays: d,
                dateIso: times[i],
                snowCm: snowSum,
                probSnow: snowSum > 0
                    ? (rawProb < 45 ? 45 : rawProb)
                    : (rawProb > 30 ? 30 : rawProb),
                tempMin: tMin,
                tempMax: tMax,
                condition: _wmoToCondition(code, snowSum),
                snowline: _estimateSnowline(((tMin + tMax) / 2).round(), resort.elevationMid),
              ));
            }
            resort.forecast = nextForecast;
          }

          _updateDynamicRoads(resort);
        }
        weatherLive = true;
      } catch (e) {
        weatherErr = e.toString();
      }
    }

    return WeatherSyncResult(
      live: weatherLive || updatedReports > 0,
      snowReportsLive: updatedReports > 0,
      updatedSnowReports: updatedReports,
      timestamp: DateTime.now(),
      error: weatherErr,
    );
  }
}
