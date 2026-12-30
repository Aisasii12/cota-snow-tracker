import 'dart:convert';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import '../models/resort.dart';
import 'infonieve_service.dart';
import 'live_piste_status_service.dart';
import 'osm_map_service.dart';
import 'traffic_service.dart';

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

typedef ElevationWeatherMap = Map<String, ElevationBandWeather>;

class WeatherService {
  final InfonieveService infonieveService;
  final TrafficService trafficService;
  final LivePisteStatusService livePisteStatusService;
  DateTime? _lastPast30dSyncAt;
  DateTime? _lastWeatherBatchSyncAt;
  DateTime? _openMeteoCooldownUntil;
  bool _isEnrichingCards = false;
  final Map<String, DateTime> _lastResortOm30dSyncAt = {};

  WeatherService({
    InfonieveService? infonieveService,
    TrafficService? trafficService,
    LivePisteStatusService? livePisteStatusService,
  })  : infonieveService = infonieveService ?? InfonieveService(),
        trafficService = trafficService ?? TrafficService(),
        livePisteStatusService = livePisteStatusService ?? LivePisteStatusService();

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
      rd.source = 'meteo';
      rd.isLiveOfficial = false;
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

  Future<void> _resolveMissingKmFromOsm(Resort resort) async {
    if (resort.status.toLowerCase() == 'cerrada' || resort.pistesOpen <= 0) {
      resort.kmOpen = 0.0;
      resort.kmOpenAvailable = true;
      resort.kmOpenEstimated = false;
      resort.kmOpenFromLivePistes = false;
      resort.kmOpenCalcPistesOpen = -1;
      return;
    }
    final hasLivePistes =
        resort.livePisteStatus != null && resort.livePisteStatus!.hasPistes;
    // Si ya tenemos una cifra calculada sobre pistas reales para el mismo nº de pistas abiertas
    // y ahora mismo aún no ha llegado el parte en vivo por pista, conserva el último cálculo bueno.
    if (!hasLivePistes &&
        resort.kmOpenAvailable &&
        resort.kmOpen > 0 &&
        resort.kmOpenFromLivePistes &&
        resort.kmOpenCalcPistesOpen == resort.pistesOpen) {
      return;
    }
    final est = await OsmMapService.estimateOpenKmFromPistes(resort);
    if (est != null && est > 0) {
      resort.kmOpen = est;
      resort.kmOpenAvailable = true;
      resort.kmOpenEstimated = true;
      resort.kmOpenFromLivePistes = hasLivePistes;
      resort.kmOpenCalcPistesOpen = resort.pistesOpen;
    } else if (!(resort.kmOpenAvailable && resort.kmOpen > 0 && resort.kmOpenFromLivePistes)) {
      resort.kmOpen = 0.0;
      resort.kmOpenAvailable = false;
      resort.kmOpenEstimated = false;
      resort.kmOpenFromLivePistes = false;
      resort.kmOpenCalcPistesOpen = -1;
    }
  }

  /// Devuelve `true` si el parte general no trae km oficiales y requiere cálculo desde OSM.
  bool _applyOfficialReport(Resort resort, OfficialSnowReport rep) {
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
    if (rep.kmTotal != null && rep.kmTotal! > 0) {
      resort.kmTotal = rep.kmTotal!;
    }

    // Si tenemos un parte en vivo oficial reciente (p. ej. FGC Open Data), no dejar
    // que la tabla resumen (más lenta) lo pise con cifras antiguas.
    final livePiste = resort.livePisteStatus;
    if (resort.isOpenStatus &&
        livePiste != null &&
        DateTime.now().difference(livePiste.fetchedAt) < const Duration(minutes: 10)) {
      if (livePiste.officialPistesTotal != null &&
          livePiste.officialPistesOpen != null &&
          livePiste.officialPistesTotal == resort.pistesTotal) {
        resort.pistesOpen = livePiste.officialPistesOpen!;
      }
      if (livePiste.officialLiftsTotal != null &&
          livePiste.officialLiftsOpen != null &&
          livePiste.officialLiftsTotal == resort.liftsTotal) {
        resort.liftsOpen = livePiste.officialLiftsOpen!;
      }
    }

    bool needsOsmKm = false;
    if (rep.kmOpen != null) {
      resort.kmOpen = rep.kmOpen!;
      resort.kmOpenAvailable = true;
      resort.kmOpenEstimated = false;
      resort.kmOpenFromLivePistes = false;
      resort.kmOpenCalcPistesOpen = -1;
    } else if (rep.status == 'Cerrada' || resort.pistesOpen <= 0) {
      resort.kmOpen = 0.0;
      resort.kmOpenAvailable = true;
      resort.kmOpenEstimated = false;
      resort.kmOpenFromLivePistes = false;
      resort.kmOpenCalcPistesOpen = -1;
    } else {
      // Estación abierta sin km oficiales en tabla: conserva el último cálculo guardado
      // hasta recalcular con pistas reales en vivo (sin parpadear ni degradar la cifra).
      needsOsmKm = true;
      if (!resort.kmOpenAvailable || resort.kmOpen <= 0) {
        resort.kmOpen = 0.0;
        resort.kmOpenAvailable = false;
        resort.kmOpenEstimated = false;
      }
    }

    if (rep.snowDepthMax != null) {
      final newMax = rep.snowDepthMax!;
      final keepExistingMin = rep.snowDepthMin == null &&
          resort.snowDepthMin > 0 &&
          (resort.hasRealSnowDepthMin || resort.snowDepthMax == newMax);
      resort.snowDepthMax = newMax;
      if (rep.snowDepthMin != null) {
        resort.snowDepthMin = rep.snowDepthMin!;
        resort.hasRealSnowDepthMin = true;
      } else if (keepExistingMin) {
        resort.snowDepthMin = math.min(resort.snowDepthMin, newMax);
      } else {
        resort.snowDepthMin =
            newMax > 0 ? math.max(5, (newMax * 0.55).round()) : 0;
        resort.hasRealSnowDepthMin = false;
      }
    } else if (rep.status == 'Cerrada') {
      resort.snowDepthMin = 0;
      resort.snowDepthMax = 0;
      resort.hasRealSnowDepthMin = true;
    }
    if (rep.snowQuality != null && rep.snowQuality!.isNotEmpty) {
      resort.snowQuality = rep.snowQuality!;
    } else if (rep.status == 'Cerrada') {
      resort.snowQuality = 'Cerrada';
    }
    _syncBreakdownWithOpenTotal(resort);
    resort.normalizeConsistency();
    return needsOsmKm;
  }

  /// Enriquecimiento ligero en segundo plano justo tras cargar la portada para evitar
  /// saltos de cifras (km estimados, espesor mínimo real o pistas abiertas FGC) al entrar
  /// en la ficha de una estación.
  Future<int> enrichCardsWithRealDetails(
    List<Resort> resorts, {
    Set<String> priorityIds = const {},
    bool force = false,
    void Function()? onResortUpdated,
  }) async {
    if (_isEnrichingCards) return 0;
    _isEnrichingCards = true;
    try {
    await OsmMapService.preload();
    final now = DateTime.now();
    final candidates = resorts.where((r) {
      if (!r.isOpenStatus) return false;
      final freshDetail = !force &&
          r.detailReportSyncedAt != null &&
          now.difference(r.detailReportSyncedAt!) < const Duration(minutes: 8);
      if (freshDetail) return false;
      return !r.kmOpenAvailable ||
          r.kmOpenEstimated ||
          !r.hasRealBreakdown ||
          !r.hasRealSnowDepthMin ||
          LivePisteStatusService.isFgcResort(r.id) ||
          priorityIds.contains(r.id);
    }).toList();

    if (candidates.isEmpty) return 0;

    // Prioriza favoritas y estaciones con km estimados/faltantes
    candidates.sort((a, b) {
      final aFav = priorityIds.contains(a.id) ? 0 : 1;
      final bFav = priorityIds.contains(b.id) ? 0 : 1;
      if (aFav != bFav) return aFav.compareTo(bFav);
      final aEst = (!a.kmOpenAvailable || a.kmOpenEstimated) ? 0 : 1;
      final bEst = (!b.kmOpenAvailable || b.kmOpenEstimated) ? 0 : 1;
      return aEst.compareTo(bEst);
    });

    int updated = 0;
    const batchSize = 4;
    for (int i = 0; i < candidates.length; i += batchSize) {
      final chunk = candidates.sublist(i, math.min(i + batchSize, candidates.length));
      await Future.wait(chunk.map((resort) async {
        final needsLivePistes = !resort.kmOpenAvailable ||
            resort.kmOpenEstimated ||
            LivePisteStatusService.isFgcResort(resort.id) ||
            priorityIds.contains(resort.id);

        final detailFut = infonieveService.fetchResortDetailReport(
          resort,
          forceRefresh: force,
        );
        final liveFut = needsLivePistes
            ? livePisteStatusService.fetchForResort(resort.id, forceRefresh: force)
            : Future<LivePisteLiftReport?>.value(null);

        final detail = await detailFut;
        final livePiste = await liveFut;
        bool changed = false;

        if (detail != null) {
          if (detail.snowDepthMin != null) {
            resort.snowDepthMin = detail.snowDepthMin!;
            resort.hasRealSnowDepthMin = true;
          }
          if (detail.snowDepthMax != null) {
            resort.snowDepthMax = detail.snowDepthMax!;
            resort.hasLiveSnowReport = true;
          }
          if (detail.snowQuality != null) resort.snowQuality = detail.snowQuality!;
          if (detail.avalancheLevel != null) resort.avalancheLevel = detail.avalancheLevel;
          if (detail.avalancheText != null) resort.avalancheText = detail.avalancheText;
          if (detail.liftsOpen != null) resort.liftsOpen = detail.liftsOpen!;
          if (detail.liftsTotal != null) resort.liftsTotal = detail.liftsTotal!;
          if (detail.pistesOpen != null) {
            resort.pistesOpen = detail.pistesOpen!;
            resort.hasLiveSnowReport = true;
          }
          if (detail.pistesTotal != null) resort.pistesTotal = detail.pistesTotal!;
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

          if (detail.kmOpen != null) {
            resort.kmOpen = detail.kmOpen!;
            resort.kmOpenAvailable = true;
            resort.kmOpenEstimated = false;
            resort.kmOpenFromLivePistes = false;
            resort.kmOpenCalcPistesOpen = -1;
          } else if (detail.kmOpenMissing) {
            // No marcamos kmOpenAvailable = false si ya teníamos un cálculo previo guardado
            if (!resort.kmOpenEstimated) {
              resort.kmOpenAvailable = false;
            }
          }
          changed = true;
        }

        if (livePiste != null) {
          resort.livePisteStatus = livePiste;
          resort.livePisteStatusVersion++;
          if (resort.isOpenStatus) {
            if (livePiste.officialPistesTotal != null &&
                livePiste.officialPistesOpen != null &&
                livePiste.officialPistesTotal == resort.pistesTotal) {
              resort.pistesOpen = livePiste.officialPistesOpen!;
            }
            if (livePiste.officialLiftsTotal != null &&
                livePiste.officialLiftsOpen != null &&
                livePiste.officialLiftsTotal == resort.liftsTotal) {
              resort.liftsOpen = livePiste.officialLiftsOpen!;
            }
          }
          changed = true;
        }

        if (changed) {
          resort.normalizeConsistency();
          if ((!resort.kmOpenAvailable || resort.kmOpenEstimated) && resort.pistesOpen > 0) {
            await _resolveMissingKmFromOsm(resort);
            resort.normalizeConsistency();
          }
          resort.detailReportSyncedAt = DateTime.now();
          updated++;
        }
      }));
      if (updated > 0) {
        onResortUpdated?.call();
      }
    }
    return updated;
    } finally {
      _isEnrichingCards = false;
    }
  }

  void rebuildConsistentHistory30d(
    Resort resort, {
    required List<double> dailySnowfall30d,
    List<int>? dailySnowDepth30d,
    Map<String, Map<String, dynamic>>? dailyLog,
  }) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final n = 30;
    final hasMeteo = dailySnowfall30d.isNotEmpty || (dailySnowDepth30d != null && dailySnowDepth30d.length >= n);

    final snowfalls = List<double>.filled(n, 0.0);
    for (int i = 0; i < n; i++) {
      final srcIdx = dailySnowfall30d.length - n + i;
      if (srcIdx >= 0 && srcIdx < dailySnowfall30d.length) {
        snowfalls[i] = dailySnowfall30d[srcIdx];
      }
    }

    final depths = List<int>.filled(n, 0);
    final hasHourlyDepths = dailySnowDepth30d != null && dailySnowDepth30d.length >= n;

    if (hasHourlyDepths) {
      final rawToday = dailySnowDepth30d.last;
      final offset = (resort.snowDepthMax > 0 && rawToday >= 5)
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
    } else if (dailySnowfall30d.isNotEmpty) {
      double running = resort.snowDepthMax.toDouble();
      depths[n - 1] = resort.snowDepthMax;
      for (int i = n - 2; i >= 0; i--) {
        final nextFall = snowfalls[i + 1];
        running = (running - nextFall * 0.9).clamp(0.0, 450.0);
        if (resort.snowDepthMax == 0 && nextFall < 0.5) running = 0.0;
        depths[i] = running.round();
      }
    } else {
      // Modo respaldo sin Open-Meteo: hoy usa el espesor oficial y el resto sale de daily_history.json (0 si cerrada)
      depths[n - 1] = resort.snowDepthMax;
    }

    final isClosedNow = resort.status.toLowerCase() == 'cerrada' ||
        (resort.pistesOpen <= 0 && (!resort.kmOpenAvailable || resort.kmOpen <= 0));

    final bool kmMissingToday = !isClosedNow && (!resort.kmOpenAvailable || resort.kmOpen <= 0);
    final double effectiveKmToday = !kmMissingToday
        ? resort.kmOpen
        : (resort.kmTotal > 0 && resort.pistesTotal > 0 && resort.pistesOpen > 0
            ? double.parse(
                ((resort.kmTotal * resort.pistesOpen) / resort.pistesTotal).toStringAsFixed(1),
              )
            : 0.0);

    final pts = <HistoryPoint>[];

    for (int i = 0; i < n; i++) {
      final daysAgo = (n - 1) - i;
      final d = today.subtract(Duration(days: daysAgo));
      final iso =
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

      final logged = dailyLog?[iso];
      if (logged != null && daysAgo > 0) {
        final explicitlyClosed = logged['closed'] == true;
        final loggedDepth = (logged['depth'] as num?)?.round() ?? (explicitlyClosed ? 0 : depths[i]);
        final loggedKm = (logged['km'] as num?)?.toDouble();
        final loggedPistes = (logged['pistes'] as num?)?.round() ?? 0;
        final loggedKmEstimated = logged['kmEstimated'] == true;

        final isSuspiciousZeroKm = (loggedKm == null || loggedKm <= 0.0) &&
            !explicitlyClosed &&
            (loggedPistes > 0 || (!isClosedNow && loggedDepth > 0 && effectiveKmToday > 0));

        if (!isSuspiciousZeroKm) {
          pts.add(HistoryPoint(
            daysAgo: daysAgo,
            snowDepthCm: loggedDepth,
            kmOpen: loggedKm ?? 0.0,
            pistesOpen: loggedPistes,
            snowfallCm: snowfalls[i].round(),
            isEstimated: false,
            kmEstimated: loggedKmEstimated,
          ));
          continue;
        }

        if (loggedPistes > 0) {
          final osmKm = OsmMapService.estimateOpenKmForPisteCountSync(resort, loggedPistes);
          final fallbackKm = osmKm ??
              ((resort.kmTotal > 0 && resort.pistesTotal > 0)
                  ? double.parse(
                      ((resort.kmTotal * loggedPistes) / resort.pistesTotal).toStringAsFixed(1),
                    )
                  : 0.0);
          pts.add(HistoryPoint(
            daysAgo: daysAgo,
            snowDepthCm: loggedDepth,
            kmOpen: fallbackKm,
            pistesOpen: loggedPistes,
            snowfallCm: snowfalls[i].round(),
            isEstimated: false,
            kmEstimated: true,
          ));
          continue;
        }
      }

      if (daysAgo == 0) {
        pts.add(HistoryPoint(
          daysAgo: 0,
          snowDepthCm: resort.snowDepthMax,
          kmOpen: effectiveKmToday,
          pistesOpen: resort.pistesOpen,
          snowfallCm: snowfalls[i].round(),
          isEstimated: false,
          kmEstimated: resort.kmOpenEstimated || kmMissingToday,
        ));
      } else {
        pts.add(HistoryPoint(
          daysAgo: daysAgo,
          snowDepthCm: depths[i],
          kmOpen: 0.0,
          pistesOpen: 0,
          snowfallCm: snowfalls[i].round(),
          isEstimated: true,
          kmEstimated: true,
        ));
      }
    }

    resort.history30d = pts;
    resort.hasRealHistory30d = hasMeteo || (dailyLog != null && dailyLog.isNotEmpty) || resort.hasLiveSnowReport;
  }

  static int _estimateSnowlineStatic(int tempCurrent, int elevationM) {
    final freezingElev = elevationM + (tempCurrent / 0.65) * 100.0;
    final rounded = ((freezingElev - 200.0) / 50.0).round() * 50;
    return rounded.clamp(600, 3400);
  }

  static double? _parseNum(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw.toDouble();
    if (raw is String) return double.tryParse(raw);
    return null;
  }

  static ElevationBandWeather _deriveBandFromMid(
    ElevationBandWeather mid, {
    required String bandKey,
    required String label,
    required int elevM,
    required double windFactor,
  }) {
    final deltaM = elevM - mid.elevationM;
    final tempDelta = (-0.65 * (deltaM / 100.0)).round();
    final adjHourly = mid.hourly.map((pt) {
      final w = (pt.windKmh * windFactor).round().clamp(0, 220);
      final g = math.max(w, (pt.windGustsKmh * windFactor).round().clamp(0, 260));
      return HourlyElevationPoint(
        timeIso: pt.timeIso,
        hour: pt.hour,
        tempC: pt.tempC + tempDelta,
        feelsLikeC: pt.feelsLikeC + tempDelta,
        snowfallCm: pt.snowfallCm,
        windKmh: w,
        windGustsKmh: g,
        cloudCoverPct: pt.cloudCoverPct,
        visibilityKm: pt.visibilityKm,
        uvIndex: pt.uvIndex,
        weatherCode: pt.weatherCode,
        freezingLevelM: pt.freezingLevelM,
      );
    }).toList();

    final curWind = (mid.windKmh * windFactor).round().clamp(0, 220);
    final curGusts = math.max(curWind, (mid.windGustsKmh * windFactor).round().clamp(0, 260));
    return ElevationBandWeather(
      band: bandKey,
      label: label,
      elevationM: elevM,
      tempC: mid.tempC + tempDelta,
      feelsLikeC: mid.feelsLikeC + tempDelta,
      windKmh: curWind,
      windGustsKmh: curGusts,
      cloudCoverPct: mid.cloudCoverPct,
      visibilityKm: mid.visibilityKm,
      uvIndex: mid.uvIndex,
      snowlineM: mid.snowlineM,
      freezingLevelM: mid.freezingLevelM,
      weatherCode: mid.weatherCode,
      currentSnowfallCmH: mid.currentSnowfallCmH,
      isLive: mid.isLive,
      hourly: adjHourly,
    );
  }

  static ({int code, double visibilityKm}) sanitizeMountainFog({
    required int weatherCode,
    required double visibilityKm,
    required int cloudCoverPct,
    required double snowfallCm,
    double? relativeHumidityPct,
    double? cloudCoverLowPct,
  }) {
    final isSnowCode = weatherCode == 71 ||
        weatherCode == 73 ||
        weatherCode == 75 ||
        weatherCode == 77 ||
        weatherCode == 85 ||
        weatherCode == 86;
    final isSnowing = isSnowCode || snowfallCm >= 0.1;

    // En Open-Meteo `visibility` y WMO 45/48 proceden de la cota del valle de la celda del
    // modelo (inversiones térmicas) y NO se corrigen por `&elevation=`. En cotas de esquí solo
    // hay niebla real cuando hay nubosidad abundante, nubes bajas (si el dato existe) y aire
    // casi saturado (>= 90 % HR).
    final hasDenseCloud = cloudCoverPct >= 75;
    final hasLowCloud = cloudCoverLowPct == null || cloudCoverLowPct >= 45.0;
    final hasSaturatedAir = relativeHumidityPct == null || relativeHumidityPct >= 90.0;
    final canHaveRealFog = hasDenseCloud && hasLowCloud && hasSaturatedAir;

    int cleanCode = weatherCode;
    double cleanVisKm = visibilityKm;

    if ((cleanCode == 45 || cleanCode == 48) && !canHaveRealFog) {
      if (cloudCoverPct < 20) {
        cleanCode = 0;
      } else if (cloudCoverPct < 50) {
        cleanCode = 1;
      } else if (cloudCoverPct < 80) {
        cleanCode = 2;
      } else {
        cleanCode = 3;
      }
    }

    if (!canHaveRealFog && !isSnowing && cleanVisKm < 10.0) {
      cleanVisKm = cloudCoverPct >= 80 ? 10.0 : 18.0;
    }

    return (
      code: cleanCode,
      visibilityKm: double.parse(cleanVisKm.clamp(0.0, 40.0).toStringAsFixed(1)),
    );
  }

  /// Parses an Open-Meteo batched 3-elevation payload ([base, mid, summit]) — or a single
  /// mid-elevation fallback payload — into typed [ElevationBandWeather] entries with up to
  /// 24 hourly points starting at the current Europe/Madrid hour.
  static Map<String, ElevationBandWeather> parseElevationWeatherPayload(
    dynamic decoded,
    Resort resort,
  ) {
    final List<dynamic> entries = decoded is List ? decoded : [decoded];
    final isSingleFallback = entries.length == 1;
    final specs = isSingleFallback
        ? [('mid', 'Media', resort.elevationMid)]
        : [
            ('base', 'Base', resort.elevationMin),
            ('mid', 'Media', resort.elevationMid),
            ('summit', 'Cima', resort.elevationMax),
          ];

    final result = <String, ElevationBandWeather>{};
    for (int b = 0; b < specs.length && b < entries.length; b++) {
      final entry = entries[b];
      if (entry is! Map<String, dynamic>) continue;
      if (entry['error'] == true) continue;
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
      final hCloudLow = hourly?['cloud_cover_low'] as List?;
      final hRh = hourly?['relative_humidity_2m'] as List?;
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
      if (hTimes.length > 24 && hTimes.length - startIdx < 12) {
        startIdx = math.max(0, hTimes.length - 24);
      }

      double? numAt(List? list, int idx) {
        if (list == null || idx < 0 || idx >= list.length) return null;
        return _parseNum(list[idx]);
      }

      final hourlyPoints = <HourlyElevationPoint>[];
      final endIdx = math.min(startIdx + 24, hTimes.length);
      for (int i = startIdx; i < endIdx; i++) {
        final iso = hTimes[i];
        int hour = 0;
        if (iso.length >= 13) {
          hour = int.tryParse(iso.substring(11, 13)) ?? 0;
        }
        final tC = (numAt(hTemps, i) ?? _parseNum(cur?['temperature_2m']) ?? 0.0).round();
        final fC = (numAt(hFeels, i) ?? (tC - 2).toDouble()).round();
        final snowCm = double.parse((numAt(hSnow, i) ?? 0.0).toStringAsFixed(1));
        final wKmh = (numAt(hWind, i) ?? 0.0).round().clamp(0, 220);
        final gKmh = math.max(wKmh, (numAt(hGusts, i) ?? (wKmh * 1.35)).round().clamp(0, 260));
        final cloudPct = (numAt(hCloud, i) ?? 0.0).round().clamp(0, 100);
        final cloudLowPct = numAt(hCloudLow, i);
        final rhPct = numAt(hRh, i);
        final visM = numAt(hVis, i) ?? 12000.0;
        final rawVisKm = double.parse((visM / 1000.0).clamp(0.0, 40.0).toStringAsFixed(1));
        final uv = double.parse((numAt(hUv, i) ?? 0.0).clamp(0.0, 15.0).toStringAsFixed(1));
        final rawCode = (numAt(hCode, i) ?? 3.0).round();
        final freezeRaw = numAt(hFreeze, i);
        final clean = sanitizeMountainFog(
          weatherCode: rawCode,
          visibilityKm: rawVisKm,
          cloudCoverPct: cloudPct,
          snowfallCm: snowCm,
          relativeHumidityPct: rhPct,
          cloudCoverLowPct: cloudLowPct,
        );

        hourlyPoints.add(HourlyElevationPoint(
          timeIso: iso,
          hour: hour,
          tempC: tC,
          feelsLikeC: fC,
          snowfallCm: snowCm,
          windKmh: wKmh,
          windGustsKmh: gKmh,
          cloudCoverPct: cloudPct,
          visibilityKm: clean.visibilityKm,
          uvIndex: uv,
          weatherCode: clean.code,
          freezingLevelM: freezeRaw?.round(),
        ));
      }

      final firstPt = hourlyPoints.isNotEmpty ? hourlyPoints.first : null;
      final curTemp = _parseNum(cur?['temperature_2m'])?.round() ??
          (firstPt?.tempC ?? resort.temp.current);
      final curFeels = _parseNum(cur?['apparent_temperature'])?.round() ??
          (firstPt?.feelsLikeC ?? curTemp - 2);
      final curWind = (_parseNum(cur?['wind_speed_10m'])?.round() ??
              (firstPt?.windKmh ?? resort.temp.windKmh))
          .clamp(0, 220);
      final curGusts = math.max(
        curWind,
        (_parseNum(cur?['wind_gusts_10m'])?.round() ??
                (firstPt?.windGustsKmh ?? (curWind * 1.35).round()))
            .clamp(0, 260),
      );
      final curCloud = (_parseNum(cur?['cloud_cover'])?.round() ?? (firstPt?.cloudCoverPct ?? 40))
          .clamp(0, 100);
      final curRh = _parseNum(cur?['relative_humidity_2m']) ?? numAt(hRh, startIdx);
      final curCloudLow = _parseNum(cur?['cloud_cover_low']) ?? numAt(hCloudLow, startIdx);
      final rawCurCode = _parseNum(cur?['weather_code'])?.round() ?? (firstPt?.weatherCode ?? 3);
      final curSnow = _parseNum(cur?['snowfall']) ?? (firstPt?.snowfallCm ?? 0.0);
      final rawCurVisKm = firstPt?.visibilityKm ?? 12.0;
      final curClean = sanitizeMountainFog(
        weatherCode: rawCurCode,
        visibilityKm: rawCurVisKm,
        cloudCoverPct: curCloud,
        snowfallCm: curSnow,
        relativeHumidityPct: curRh,
        cloudCoverLowPct: curCloudLow,
      );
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
        visibilityKm: curClean.visibilityKm,
        uvIndex: curUv,
        snowlineM: snowlineM,
        freezingLevelM: freezeM,
        weatherCode: curClean.code,
        currentSnowfallCmH: double.parse(curSnow.toStringAsFixed(1)),
        isLive: true,
        hourly: hourlyPoints,
      );
    }

    // If only a single mid-elevation payload arrived, derive base & summit cleanly
    if (result.length == 1 && result.containsKey('mid')) {
      final mid = result['mid']!;
      result['base'] = _deriveBandFromMid(
        mid,
        bandKey: 'base',
        label: 'Base',
        elevM: resort.elevationMin,
        windFactor: 0.80,
      );
      result['summit'] = _deriveBandFromMid(
        mid,
        bandKey: 'summit',
        label: 'Cima',
        elevM: resort.elevationMax,
        windFactor: 1.30,
      );
    }

    // Unifica la cota de nieve para toda la estación (no varía entre Base/Media/Cima)
    final midBand = result['mid'];
    if (midBand != null) {
      for (final key in ['base', 'summit']) {
        final b = result[key];
        if (b == null) continue;
        result[key] = ElevationBandWeather(
          band: b.band,
          label: b.label,
          elevationM: b.elevationM,
          tempC: b.tempC,
          feelsLikeC: b.feelsLikeC,
          windKmh: b.windKmh,
          windGustsKmh: b.windGustsKmh,
          cloudCoverPct: b.cloudCoverPct,
          visibilityKm: b.visibilityKm,
          uvIndex: b.uvIndex,
          snowlineM: midBand.snowlineM,
          freezingLevelM: midBand.freezingLevelM,
          weatherCode: b.weatherCode,
          currentSnowfallCmH: b.currentSnowfallCmH,
          isLive: b.isLive,
          hourly: b.hourly,
        );
      }
    }

    return result;
  }


  static LastSnowfall _buildRealLastSnowfall({
    required Resort resort,
    required int daysAgo,
    required int peakHour,
    required int durationHours,
    required int cmRounded,
    required String? startTimeIso,
    required String? endTimeIso,
    Map<String, Map<String, dynamic>>? dailyLog,
  }) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    String fmtIso(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    final todayIso = fmtIso(today);
    final endDayIso = (endTimeIso != null && endTimeIso.length >= 10)
        ? endTimeIso.substring(0, 10)
        : fmtIso(today.subtract(Duration(days: daysAgo)));
    final startDayIso = (startTimeIso != null && startTimeIso.length >= 10)
        ? startTimeIso.substring(0, 10)
        : endDayIso;
    final startDt = DateTime.tryParse(startDayIso) ?? today.subtract(Duration(days: daysAgo));
    final beforeDayIso = fmtIso(startDt.subtract(const Duration(days: 1)));

    HistoryPoint? histForIso(String iso) {
      final dt = DateTime.tryParse(iso);
      if (dt == null) return null;
      final diff = today.difference(DateTime(dt.year, dt.month, dt.day)).inDays;
      for (final pt in resort.history30d) {
        if (pt.daysAgo == diff) return pt;
      }
      return null;
    }

    Map<String, dynamic>? nearestSnapOnOrBefore(String maxIso) {
      String bestDay = '';
      Map<String, dynamic>? bestSnap;
      dailyLog?.forEach((dIso, snap) {
        if (dIso.compareTo(maxIso) <= 0 && dIso.compareTo(bestDay) >= 0) {
          bestDay = dIso;
          bestSnap = snap;
        }
      });
      return bestSnap;
    }

    int? latestLoggedDepth(String maxIso) {
      String bestDay = '';
      int? bestVal;
      dailyLog?.forEach((dIso, snap) {
        if (dIso.compareTo(maxIso) <= 0 && dIso.compareTo(bestDay) >= 0) {
          final v = (snap['depth'] as num?)?.round();
          if (v != null && v > 0) {
            bestDay = dIso;
            bestVal = v;
          }
        }
      });
      return bestVal;
    }

    final afterSnap = nearestSnapOnOrBefore(endDayIso);
    final beforeSnap = nearestSnapOnOrBefore(beforeDayIso);
    final afterHist = histForIso(endDayIso);
    final beforeHist = histForIso(beforeDayIso);

    final loggedAfterDepth =
        (afterSnap?['depth'] as num?)?.round() ?? latestLoggedDepth(endDayIso);
    int depthAfter = endDayIso == todayIso
        ? math.max(resort.snowDepthMax, loggedAfterDepth ?? 0)
        : (loggedAfterDepth ?? afterHist?.snowDepthCm ?? resort.snowDepthMax);
    if (depthAfter < cmRounded) depthAfter = cmRounded;
    final int depthBefore = math.max(0, depthAfter - cmRounded);

    final int pistesAfter = endDayIso == todayIso
        ? resort.pistesOpen
        : ((afterSnap?['pistes'] as num?)?.round() ?? afterHist?.pistesOpen ?? resort.pistesOpen);
    int pistesBefore =
        (beforeSnap?['pistes'] as num?)?.round() ?? beforeHist?.pistesOpen ?? pistesAfter;
    if (pistesBefore > pistesAfter) pistesBefore = pistesAfter;
    final int pistesGained = math.max(0, pistesAfter - pistesBefore);

    final double kmAfter = endDayIso == todayIso
        ? resort.kmOpen
        : ((afterSnap?['km'] as num?)?.toDouble() ?? afterHist?.kmOpen ?? resort.kmOpen);
    double kmBefore =
        (beforeSnap?['km'] as num?)?.toDouble() ?? beforeHist?.kmOpen ?? kmAfter;
    if (kmBefore > kmAfter) kmBefore = kmAfter;
    final double kmGained =
        double.parse(math.max(0.0, kmAfter - kmBefore).toStringAsFixed(1));

    return LastSnowfall(
      daysAgo: daysAgo,
      peakHour: peakHour,
      durationHours: durationHours,
      newSnowCm: cmRounded,
      depthBeforeCm: depthBefore,
      depthAfterCm: depthAfter,
      pistesBefore: pistesBefore,
      pistesAfter: pistesAfter,
      pistesGained: pistesGained,
      kmBefore: double.parse(kmBefore.toStringAsFixed(1)),
      kmAfter: double.parse(kmAfter.toStringAsFixed(1)),
      kmGained: kmGained,
      resultingQuality: resort.snowQuality,
      isRealData: true,
      startTimeIso: startTimeIso,
      endTimeIso: endTimeIso,
    );
  }


  /// Extracts the exact last continuous snowfall episode (start time, end time, duration, cm)
  /// from Open-Meteo 30-day hourly snowfall data.
  static LastSnowfall? parseLastSnowfallFromHourly({
    required List<String> times,
    required List<dynamic> hourlySnowfall,
    required Resort resort,
    Map<String, Map<String, dynamic>>? dailyLog,
  }) {
    final len = math.min(times.length, hourlySnowfall.length);
    if (len < 24) return null;

    final now = DateTime.now();
    // Skip future hours beyond current hour
    int lastPastIdx = len - 1;
    for (int i = len - 1; i >= 0; i--) {
      final dt = DateTime.tryParse(times[i]);
      if (dt != null && !dt.isAfter(now)) {
        lastPastIdx = i;
        break;
      }
    }

    // Walk backwards to locate the most recent meaningful snowfall event (>= 1.5 cm total)
    int i = lastPastIdx;
    while (i >= 0) {
      final v = _parseNum(hourlySnowfall[i]) ?? 0.0;
      if (v < 0.15) {
        i--;
        continue;
      }
      final eventEndIdx = i;
      int eventStartIdx = i;
      double totalCm = 0.0;
      double peakRate = 0.0;
      int peakHour = 12;
      int dryGap = 0;

      int j = i;
      while (j >= 0) {
        final sv = _parseNum(hourlySnowfall[j]) ?? 0.0;
        if (sv >= 0.1) {
          eventStartIdx = j;
          totalCm += sv;
          dryGap = 0;
          if (sv > peakRate) {
            peakRate = sv;
            final t = times[j];
            if (t.length >= 13) {
              peakHour = int.tryParse(t.substring(11, 13)) ?? peakHour;
            }
          }
        } else {
          dryGap++;
          if (dryGap > 3) break;
        }
        j--;
      }

      // Skip tiny active dusting (< 2 cm) still starting right now; look for the previous full snowfall
      final isTinyOngoing = resort.isSnowingNow && (lastPastIdx - eventEndIdx <= 2) && totalCm < 2.0;
      if (totalCm >= 1.5 && !isTinyOngoing) {
        final startIso = times[eventStartIdx];
        final endDt = DateTime.tryParse(times[eventEndIdx])?.add(const Duration(hours: 1));
        final endIso = endDt != null
            ? '${endDt.year.toString().padLeft(4, '0')}-${endDt.month.toString().padLeft(2, '0')}-${endDt.day.toString().padLeft(2, '0')}T${endDt.hour.toString().padLeft(2, '0')}:00'
            : times[eventEndIdx];
        final durationHours = ((eventEndIdx - eventStartIdx) + 1).clamp(1, 96);
        final todayDate = DateTime(now.year, now.month, now.day);
        final endDay = endDt != null ? DateTime(endDt.year, endDt.month, endDt.day) : todayDate;
        final daysAgo = math.max(0, todayDate.difference(endDay).inDays);

        final cmRounded = math.max(2, totalCm.round());
        return _buildRealLastSnowfall(
          resort: resort,
          daysAgo: daysAgo,
          peakHour: peakHour,
          durationHours: durationHours,
          cmRounded: cmRounded,
          startTimeIso: startIso,
          endTimeIso: endIso,
          dailyLog: dailyLog,
        );
      }
      i = j - 1;
    }
    return null;
  }

  Future<ElevationWeatherMap> _fetchElevationWeatherWithFallback(
    Resort resort,
  ) async {
    final latStr = resort.lat.toStringAsFixed(4);
    final lonStr = resort.lon.toStringAsFixed(4);
    final now = DateTime.now();
    final inCooldown =
        _openMeteoCooldownUntil != null && now.isBefore(_openMeteoCooldownUntil!);

    if (!inCooldown) {
      final elevUri = Uri.parse(
        'https://api.open-meteo.com/v1/forecast'
        '?latitude=$latStr,$latStr,$latStr'
        '&longitude=$lonStr,$lonStr,$lonStr'
        '&elevation=${resort.elevationMin},${resort.elevationMid},${resort.elevationMax}'
        '&current=temperature_2m,apparent_temperature,wind_speed_10m,wind_gusts_10m,cloud_cover,cloud_cover_low,relative_humidity_2m,weather_code,snowfall'
        '&hourly=temperature_2m,apparent_temperature,snowfall,wind_speed_10m,wind_gusts_10m,cloud_cover,cloud_cover_low,relative_humidity_2m,visibility,uv_index,weather_code,freezing_level_height'
        '&forecast_days=2&timezone=Europe%2FMadrid',
      );

      final midMinimalUri = Uri.parse(
        'https://api.open-meteo.com/v1/forecast'
        '?latitude=$latStr&longitude=$lonStr&elevation=${resort.elevationMid}'
        '&current=temperature_2m,apparent_temperature,wind_speed_10m,wind_gusts_10m,cloud_cover,relative_humidity_2m,weather_code,snowfall'
        '&hourly=temperature_2m,apparent_temperature,snowfall,wind_speed_10m,wind_gusts_10m,cloud_cover,relative_humidity_2m,uv_index,weather_code'
        '&forecast_days=2&timezone=Europe%2FMadrid',
      );

      final uris = [elevUri, midMinimalUri];
      for (int attempt = 0; attempt < uris.length; attempt++) {
        if (attempt > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
        try {
          final resp = await http.get(uris[attempt]).timeout(const Duration(seconds: 10));
          if (resp.statusCode == 429) {
            _openMeteoCooldownUntil = DateTime.now().add(const Duration(minutes: 2));
            break; // Salta directo al respaldo MET Norway sin insistir contra un 429
          }
          if (resp.statusCode != 200) continue;
          final parsed = parseElevationWeatherPayload(jsonDecode(resp.body), resort);
          if (parsed.isNotEmpty && parsed.values.any((b) => b.hourly.isNotEmpty)) {
            return parsed;
          }
        } catch (_) {}
      }
    }

    // Respaldo independiente (MET Norway / Yr.no) si Open-Meteo devuelve 429 o falla
    return _fetchMetNorwayElevationFallback(resort);
  }

  static int _metSymbolToWmo(String symbol, double snowCm) {
    final s = symbol.toLowerCase();
    if (s.contains('thunder')) return 95;
    if (s.contains('heavysnow') || snowCm >= 1.5) return 75;
    if (s.contains('snow') || snowCm >= 0.2) return 71;
    if (s.contains('sleet')) return 68;
    if (s.contains('fog')) return 45;
    if (s.contains('rain')) return 61;
    if (s.contains('clearsky') || s.contains('fair')) return 0;
    if (s.contains('partlycloudy')) return 2;
    return 3;
  }

  Future<ElevationWeatherMap> _fetchMetNorwayElevationFallback(
    Resort resort,
  ) async {
    final latStr = resort.lat.toStringAsFixed(4);
    final lonStr = resort.lon.toStringAsFixed(4);
    final uri = Uri.parse(
  'https://api.met.no/weatherapi/locationforecast/2.0/complete'
  '?lat=$latStr&lon=$lonStr&altitude=${resort.elevationMid}',
);
    try {
      final resp = await http.get(
        uri,
        headers: const {
          'User-Agent': 'COTA-Snow-App/1.4.17 (https://github.com/Aisasii12/cota-snow-tracker)',
        },
      ).timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) return const {};

      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      final props = decoded['properties'] as Map<String, dynamic>?;
      final series = (props?['timeseries'] as List?) ?? const [];
      if (series.isEmpty) return const {};

      final nowLocal = DateTime.now();
      final cutoff = nowLocal.subtract(const Duration(minutes: 45));
      final hourlyPoints = <HourlyElevationPoint>[];

      for (final rawItem in series) {
        if (hourlyPoints.length >= 24) break;
        if (rawItem is! Map<String, dynamic>) continue;
        final utcDt = DateTime.tryParse(rawItem['time']?.toString() ?? '');
        if (utcDt == null) continue;
        final localDt = utcDt.toLocal();
        if (localDt.isBefore(cutoff)) continue;

        final data = rawItem['data'] as Map<String, dynamic>?;
        final instant = (data?['instant'] as Map<String, dynamic>?)?['details'] as Map<String, dynamic>?;
        if (instant == null) continue;

        final next1h = data?['next_1_hours'] as Map<String, dynamic>?;
        final next6h = data?['next_6_hours'] as Map<String, dynamic>?;
        final summary = (next1h?['summary'] ?? next6h?['summary']) as Map<String, dynamic>?;
        final details = (next1h?['details'] ?? next6h?['details']) as Map<String, dynamic>?;
        final symbol = summary?['symbol_code']?.toString() ?? 'cloudy';

        final tempD = _parseNum(instant['air_temperature']) ?? resort.temp.current.toDouble();
        final tempC = tempD.round();
        final windMs = _parseNum(instant['wind_speed']) ?? 0.0;
        final windKmh = (windMs * 3.6).round().clamp(0, 220);
        final gustMs = _parseNum(instant['wind_speed_of_gust']);
        final gustsKmh = gustMs != null
            ? math.max(windKmh, (gustMs * 3.6).round().clamp(0, 260))
            : math.max(windKmh, (windKmh * 1.35).round().clamp(0, 260));
        final cloudPct = (_parseNum(instant['cloud_area_fraction']) ?? 50.0).round().clamp(0, 100);
        final cloudLowPct = _parseNum(instant['cloud_area_fraction_low']);
        final rhPct = _parseNum(instant['relative_humidity']);
        final uvClear = _parseNum(instant['ultraviolet_index_clear_sky']) ?? 0.0;
        final uv = double.parse(
          (uvClear * (1.0 - 0.6 * (cloudPct / 100.0))).clamp(0.0, 15.0).toStringAsFixed(1),
        );
        final precipMm = _parseNum(details?['precipitation_amount']) ?? 0.0;
        final isSnow = symbol.toLowerCase().contains('snow') || (precipMm > 0 && tempD <= 1.2);
        final snowCm = isSnow
            ? double.parse((next1h != null ? precipMm : precipMm / 6.0).toStringAsFixed(1))
            : 0.0;
        final rawWmo = _metSymbolToWmo(symbol, snowCm);
        final feelsLike = (windKmh >= 8 && tempD <= 10)
            ? (13.12 +
                    0.6215 * tempD -
                    11.37 * math.pow(windKmh, 0.16) +
                    0.3965 * tempD * math.pow(windKmh, 0.16))
                .round()
            : tempC;
        final rawVisKm = rawWmo == 45
            ? 0.6
            : (snowCm >= 1.5 ? 2.2 : (snowCm >= 0.3 ? 5.5 : 14.0));
        final clean = sanitizeMountainFog(
          weatherCode: rawWmo,
          visibilityKm: rawVisKm,
          cloudCoverPct: cloudPct,
          snowfallCm: snowCm,
          relativeHumidityPct: rhPct,
          cloudCoverLowPct: cloudLowPct,
        );
        final wmo = clean.code;
        final visKm = clean.visibilityKm;
        final isoLocal =
            '${localDt.year.toString().padLeft(4, '0')}-${localDt.month.toString().padLeft(2, '0')}-${localDt.day.toString().padLeft(2, '0')}T${localDt.hour.toString().padLeft(2, '0')}:00';

        hourlyPoints.add(HourlyElevationPoint(
          timeIso: isoLocal,
          hour: localDt.hour,
          tempC: tempC,
          feelsLikeC: feelsLike,
          snowfallCm: snowCm,
          windKmh: windKmh,
          windGustsKmh: gustsKmh,
          cloudCoverPct: cloudPct,
          visibilityKm: visKm,
          uvIndex: uv,
          weatherCode: wmo,
          freezingLevelM: null,
        ));
      }

      if (hourlyPoints.isEmpty) return const {};
      final first = hourlyPoints.first;
      final mid = ElevationBandWeather(
        band: 'mid',
        label: 'Media',
        elevationM: resort.elevationMid,
        tempC: first.tempC,
        feelsLikeC: first.feelsLikeC,
        windKmh: first.windKmh,
        windGustsKmh: first.windGustsKmh,
        cloudCoverPct: first.cloudCoverPct,
        visibilityKm: first.visibilityKm,
        uvIndex: first.uvIndex,
        snowlineM: _estimateSnowlineStatic(first.tempC, resort.elevationMid),
        freezingLevelM: null,
        weatherCode: first.weatherCode,
        currentSnowfallCmH: first.snowfallCm,
        isLive: true,
        hourly: hourlyPoints,
      );

      return {
        'base': _deriveBandFromMid(
          mid,
          bandKey: 'base',
          label: 'Base',
          elevM: resort.elevationMin,
          windFactor: 0.80,
        ),
        'mid': mid,
        'summit': _deriveBandFromMid(
          mid,
          bandKey: 'summit',
          label: 'Cima',
          elevM: resort.elevationMax,
          windFactor: 1.30,
        ),
      };
    } catch (_) {
      return const {};
    }
  }

  /// Fetches real live Infonieve per-color piste breakdown, real Open-Meteo 30-day
  /// hourly snow_depth + snowfall (for exact last-snowfall interval), AND 3-elevation
  /// (Base/Media/Cima) current + 24h hourly forecast with immediate partial updates.
  Future<void> refreshResortDetails(
    Resort resort, {
    Map<String, Map<String, dynamic>>? dailyLog,
    bool forceRefresh = false,
    void Function()? onPartialUpdate,
  }) async {
    await OsmMapService.preload();
    final detailFuture = infonieveService.fetchResortDetailReport(
      resort,
      forceRefresh: forceRefresh,
    );
    final livePisteFuture = livePisteStatusService.fetchForResort(
      resort.id,
      forceRefresh: forceRefresh,
    );

    final latStr = resort.lat.toStringAsFixed(4);
    final lonStr = resort.lon.toStringAsFixed(4);

    final needElevFetch = forceRefresh ||
        !resort.hasLiveElevationWeather ||
        resort.elevationWeatherFetchedAt == null ||
        DateTime.now().difference(resort.elevationWeatherFetchedAt!) >= const Duration(minutes: 10);

    if (forceRefresh || resort.roads.any((r) => !r.isLiveOfficial)) {
      final snap = await trafficService.fetchSnapshot(forceRefresh: forceRefresh);
      if (snap.anyLoaded) {
        _updateDynamicRoads(resort);
        trafficService.applyToResort(resort, snap);
        onPartialUpdate?.call();
      }
    }

    // 1) Priorizamos la previsión por horas (Base/Media/Cima) para que no compita con past_days=30
    Future<void> elevTask;
    if (needElevFetch) {
      resort.elevationWeatherLoading = true;
      resort.elevationWeatherFailed = false;
      onPartialUpdate?.call();
      elevTask = _fetchElevationWeatherWithFallback(resort).then((parsed) {
        resort.elevationWeatherLoading = false;
        if (parsed.isNotEmpty) {
          resort.elevationWeather = parsed;
          resort.elevationWeatherFetchedAt = DateTime.now();
          resort.elevationWeatherFailed = false;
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
            if (mid.isLive) {
              if (mid.currentSnowfallCmH > 0.05) {
                resort.isSnowingNow = true;
                resort.currentSnowRateCmH = double.parse(
                  (mid.currentSnowfallCmH < 0.5 ? 0.5 : mid.currentSnowfallCmH)
                      .toStringAsFixed(1),
                );
              } else {
                resort.isSnowingNow = false;
                resort.currentSnowRateCmH = 0.0;
              }
            }
          }
        } else {
          resort.elevationWeatherFailed = !resort.hasLiveElevationWeather;
        }
        onPartialUpdate?.call();
      }).catchError((_) {
        resort.elevationWeatherLoading = false;
        resort.elevationWeatherFailed = !resort.hasLiveElevationWeather;
        onPartialUpdate?.call();
      });
    } else {
      elevTask = Future<void>.value();
    }

    final detail = await detailFuture;
    if (detail != null) {
      if (detail.snowDepthMin != null) {
        resort.snowDepthMin = detail.snowDepthMin!;
        resort.hasRealSnowDepthMin = true;
      }
      if (detail.snowDepthMax != null) {
        resort.snowDepthMax = detail.snowDepthMax!;
        resort.hasLiveSnowReport = true;
      }
      if (detail.snowQuality != null) resort.snowQuality = detail.snowQuality!;
      if (detail.avalancheLevel != null) resort.avalancheLevel = detail.avalancheLevel;
      if (detail.avalancheText != null) resort.avalancheText = detail.avalancheText;
      if (detail.liftsOpen != null) resort.liftsOpen = detail.liftsOpen!;
      if (detail.liftsTotal != null) resort.liftsTotal = detail.liftsTotal!;
      if (detail.pistesOpen != null) {
        resort.pistesOpen = detail.pistesOpen!;
        resort.hasLiveSnowReport = true;
      }
      if (detail.pistesTotal != null) resort.pistesTotal = detail.pistesTotal!;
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

      if (detail.kmOpen != null) {
        resort.kmOpen = detail.kmOpen!;
        resort.kmOpenAvailable = true;
        resort.kmOpenEstimated = false;
        resort.kmOpenFromLivePistes = false;
        resort.kmOpenCalcPistesOpen = -1;
      } else if (detail.kmOpenMissing) {
        // Espera si el parte por pista ya está llegando en paralelo antes de estimar
        final liveWait = await livePisteFuture;
        if (liveWait != null) {
          resort.livePisteStatus = liveWait;
          resort.livePisteStatusVersion++;
        }
        await _resolveMissingKmFromOsm(resort);
      }
      resort.detailReportSyncedAt = DateTime.now();
      resort.normalizeConsistency();
      onPartialUpdate?.call();
    }

    final livePiste = await livePisteFuture;
    if (livePiste != null) {
      resort.livePisteStatus = livePiste;
      resort.livePisteStatusVersion++;
      // Si el parte directo oficial (p. ej. FGC Open Data) coincide en total con la estación,
      // sincroniza también las cifras de abiertas en las tarjetas si Infonieve iba desfasado.
      if (resort.isOpenStatus) {
        if (livePiste.officialPistesTotal != null &&
            livePiste.officialPistesOpen != null &&
            livePiste.officialPistesTotal == resort.pistesTotal) {
          resort.pistesOpen = livePiste.officialPistesOpen!;
        }
        if (livePiste.officialLiftsTotal != null &&
            livePiste.officialLiftsOpen != null &&
            livePiste.officialLiftsTotal == resort.liftsTotal) {
          resort.liftsOpen = livePiste.officialLiftsOpen!;
        }
      }
      resort.normalizeConsistency();
      if ((resort.kmOpenEstimated || !resort.kmOpenAvailable) && resort.pistesOpen > 0) {
        await _resolveMissingKmFromOsm(resort);
        resort.normalizeConsistency();
      }
      onPartialUpdate?.call();
    }

    // Esperamos a que termine la previsión por horas antes de lanzar el histórico horario de 30 días
    await elevTask;

    final lastOmSync = _lastResortOm30dSyncAt[resort.id];
    final needOm30d = forceRefresh ||
        !resort.hasRealHistory30d ||
        lastOmSync == null ||
        DateTime.now().difference(lastOmSync) >= const Duration(minutes: 15);

    if (needOm30d) {
      final omUri = Uri.parse(
        'https://api.open-meteo.com/v1/forecast'
        '?latitude=$latStr'
        '&longitude=$lonStr'
        '&elevation=${resort.elevationMid}'
        '&daily=snowfall_sum'
        '&hourly=snow_depth,snowfall'
        '&past_days=30&forecast_days=1&timezone=Europe%2FMadrid',
      );
      final omResp = await http
          .get(omUri)
          .timeout(const Duration(seconds: 12))
          .then<http.Response?>((r) => r.statusCode == 200 ? r : null)
          .catchError((_) => null);

      if (omResp != null) {
        try {
          final data = jsonDecode(omResp.body) as Map<String, dynamic>;
          final daily = data['daily'] as Map<String, dynamic>?;
          final hourly = data['hourly'] as Map<String, dynamic>?;
          final snowSums = (daily?['snowfall_sum'] as List?)
                  ?.map((e) => _parseNum(e) ?? 0.0)
                  .toList() ??
              [];
          final hTimes =
              (hourly?['time'] as List?)?.map((e) => e.toString()).toList() ?? const <String>[];
          final hDepths = (hourly?['snow_depth'] as List?) ?? [];
          final hSnowfall = (hourly?['snowfall'] as List?) ?? [];

          final dailyDepths = <int>[];
          for (int start = 0; start < hDepths.length; start += 24) {
            double maxM = 0.0;
            final end = math.min(start + 24, hDepths.length);
            for (int k = start; k < end; k++) {
              final v = _parseNum(hDepths[k]) ?? 0.0;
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
            _lastResortOm30dSyncAt[resort.id] = DateTime.now();
          }

          final exactStorm = parseLastSnowfallFromHourly(
            times: hTimes,
            hourlySnowfall: hSnowfall,
            resort: resort,
            dailyLog: dailyLog,
          );
          if (exactStorm != null && exactStorm.isNewerOrMoreDetailedThan(resort.lastSnowfall)) {
            resort.lastSnowfall = exactStorm;
          }
          onPartialUpdate?.call();
        } catch (_) {}
      } else if (!resort.hasRealHistory30d &&
          (resort.hasLiveSnowReport || (dailyLog != null && dailyLog.isNotEmpty))) {
        rebuildConsistentHistory30d(
          resort,
          dailySnowfall30d: const [],
          dailyLog: dailyLog,
        );
        onPartialUpdate?.call();
      }
    }
  }

  /// Consulta ligera (solo forecast_days=1) únicamente para estaciones suscritas
  /// cuya nevada acaba de pausarse, evitando pedir datos horarios para las 44 estaciones.
  Future<Set<String>> fetchSnowExpectedSoonIds(List<Resort> candidates) async {
    if (candidates.isEmpty) return const {};
    final lats = candidates.map((r) => r.lat.toStringAsFixed(4)).join(',');
    final lons = candidates.map((r) => r.lon.toStringAsFixed(4)).join(',');
    final elevs = candidates.map((r) => r.elevationMid.toString()).join(',');
    final uri = Uri.parse(
      'https://api.open-meteo.com/v1/forecast'
      '?latitude=$lats&longitude=$lons&elevation=$elevs'
      '&current=snowfall&hourly=snowfall'
      '&forecast_days=1&timezone=Europe%2FMadrid',
    );
    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return const {};
      final decoded = jsonDecode(resp.body);
      final List<dynamic> entries = decoded is List ? decoded : [decoded];
      final result = <String>{};
      for (int idx = 0; idx < candidates.length && idx < entries.length; idx++) {
        final entry = entries[idx] as Map<String, dynamic>?;
        final cur = entry?['current'] as Map<String, dynamic>?;
        final hourly = entry?['hourly'] as Map<String, dynamic>?;
        final curTimeStr = cur?['time']?.toString() ?? '';
        final hTimes = (hourly?['time'] as List?)?.map((e) => e.toString()).toList();
        final hSnow = hourly?['snowfall'] as List?;
        if (curTimeStr.length >= 13 && hTimes != null && hSnow != null) {
          final hourPrefix = curTimeStr.substring(0, 13);
          final curIdx = hTimes.indexWhere((t) => t.startsWith(hourPrefix));
          if (curIdx >= 0) {
            final endIdx = math.min(curIdx + 3, hSnow.length - 1);
            for (int h = curIdx + 1; h <= endIdx; h++) {
              if ((_parseNum(hSnow[h]) ?? 0.0) > 0.1) {
                result.add(candidates[idx].id);
                break;
              }
            }
          }
        }
      }
      return result;
    } catch (_) {
      return const {};
    }
  }

  Future<WeatherSyncResult> refreshAll(
    List<Resort> resorts, {
    Map<String, Map<String, Map<String, dynamic>>>? allDailyLogs,
    bool forceWeather = false,
  }) async {
    await OsmMapService.preload();
    if (resorts.isEmpty) {
      return WeatherSyncResult(live: false, timestamp: DateTime.now());
    }

    final nowSync = DateTime.now();
    // Si el usuario fuerza manualmente la actualización (tirar para refrescar o pulsar LOCAL),
    // respetamos solo un respiro mínimo de 8 s tras un 429 en lugar de bloquear 2 minutos enteros.
    final bool inCooldown;
    if (_openMeteoCooldownUntil != null && nowSync.isBefore(_openMeteoCooldownUntil!)) {
      if (forceWeather) {
        final since429 = nowSync.difference(_openMeteoCooldownUntil!.subtract(const Duration(minutes: 2)));
        inCooldown = since429 < const Duration(seconds: 8);
      } else {
        inCooldown = true;
      }
    } else {
      inCooldown = false;
    }
    final needWeatherBatch = !inCooldown &&
        (forceWeather ||
            _lastWeatherBatchSyncAt == null ||
            nowSync.difference(_lastWeatherBatchSyncAt!) >= const Duration(minutes: 5));

    final includePast30d = _lastPast30dSyncAt == null ||
        nowSync.difference(_lastPast30dSyncAt!) >= const Duration(minutes: 45);

    final lats = resorts.map((r) => r.lat.toStringAsFixed(4)).join(',');
    final lons = resorts.map((r) => r.lon.toStringAsFixed(4)).join(',');
    final elevs = resorts.map((r) => r.elevationMid.toString()).join(',');

    Uri buildUri(bool withPast30d, {int forecastDays = 8}) => Uri.parse(
      'https://api.open-meteo.com/v1/forecast'
      '?latitude=$lats&longitude=$lons&elevation=$elevs'
      '&current=temperature_2m,apparent_temperature,snowfall,snow_depth,weather_code,wind_speed_10m'
      '&daily=weather_code,temperature_2m_max,temperature_2m_min,snowfall_sum,precipitation_probability_max'
      '${withPast30d ? '&past_days=30' : ''}&forecast_days=$forecastDays&timezone=Europe%2FMadrid',
    );

    final reportsFuture = infonieveService.fetchSnowReports();
    final trafficFuture = trafficService.fetchSnapshot(forceRefresh: forceWeather);
    http.Response? weatherResp;
    String? weatherErr;
    bool gotPast30d = includePast30d;

    if (needWeatherBatch) {
      try {
        weatherResp = await http.get(buildUri(includePast30d)).timeout(const Duration(seconds: 12));
        if (weatherResp.statusCode == 429) {
          _openMeteoCooldownUntil = DateTime.now().add(const Duration(minutes: 2));
          weatherErr = 'HTTP 429';
          weatherResp = null;
        } else if (weatherResp.statusCode != 200) {
          weatherErr = 'HTTP ${weatherResp.statusCode}';
          weatherResp = null;
        } else {
          _openMeteoCooldownUntil = null;
        }
      } catch (e) {
        weatherErr = e.toString();
      }

      // Ante un corte fugaz o timeout en red móvil (no 429), reintenta una vez en modo ligero
      if (weatherResp == null && weatherErr != 'HTTP 429') {
        gotPast30d = false;
        await Future<void>.delayed(const Duration(milliseconds: 350));
        try {
          final lightResp = await http
              .get(buildUri(false, forecastDays: 5))
              .timeout(const Duration(seconds: 9));
          if (lightResp.statusCode == 429) {
            _openMeteoCooldownUntil = DateTime.now().add(const Duration(minutes: 2));
          } else if (lightResp.statusCode == 200) {
            weatherResp = lightResp;
            weatherErr = null;
            _openMeteoCooldownUntil = null;
          }
        } catch (_) {}
      }
    }

    final reports = await reportsFuture;
    int updatedReports = 0;
    final resortsNeedingOsmKm = <Resort>[];

    for (final resort in resorts) {
      final rep = reports[resort.infonieveSlug];
      if (rep != null) {
        final needsOsmKm = _applyOfficialReport(resort, rep);
        if (needsOsmKm && resort.pistesOpen > 0) {
          resortsNeedingOsmKm.add(resort);
        }
        updatedReports++;
      }
    }

    // Para las pocas estaciones abiertas sin km oficiales en Infonieve (p. ej. Ordino Arcalís,
    // Pal Arinsal), descarga en paralelo su parte real por pistas antes de calcular los km
    // para que la tarjeta muestre el dato exacto a la primera y nunca retroceda al refrescar.
    if (resortsNeedingOsmKm.isNotEmpty) {
      await Future.wait(resortsNeedingOsmKm.map((resort) async {
        try {
          final livePiste = await livePisteStatusService
              .fetchForResort(resort.id, forceRefresh: forceWeather)
              .timeout(const Duration(seconds: 7));
          if (livePiste != null) {
            resort.livePisteStatus = livePiste;
            resort.livePisteStatusVersion++;
          }
        } catch (_) {}
        await _resolveMissingKmFromOsm(resort);
        resort.normalizeConsistency();
      }));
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

          final tempNow = _parseNum(cur['temperature_2m'])?.round() ?? resort.temp.current;
          final todayMin =
              (minList != null && todayIdx < minList.length && minList[todayIdx] != null)
                  ? (_parseNum(minList[todayIdx])?.round() ?? resort.temp.min)
                  : resort.temp.min;
          final todayMax =
              (maxList != null && todayIdx < maxList.length && maxList[todayIdx] != null)
                  ? (_parseNum(maxList[todayIdx])?.round() ?? resort.temp.max)
                  : resort.temp.max;
          final feelsLike = _parseNum(cur['apparent_temperature'])?.round() ?? (tempNow - 3);
          final windKmh = _parseNum(cur['wind_speed_10m'])?.round() ?? resort.temp.windKmh;
          final curSnowCm = _parseNum(cur['snowfall']) ?? 0.0;

          // Only use Open-Meteo snow_depth for resorts that have no live Infonieve report at all
          if (!resort.hasLiveSnowReport && cur['snow_depth'] != null) {
            final depthCm = ((_parseNum(cur['snow_depth']) ?? 0.0) * 100.0).round();
            if (depthCm >= 0) {
              resort.snowDepthMax = depthCm;
              resort.snowDepthMin = depthCm > 0 ? math.max(5, (depthCm * 0.6).round()) : 0;
            }
          }

          final liveMid = resort.elevationWeather['mid'];
          final exactSnowline = (liveMid != null &&
                  liveMid.isLive &&
                  liveMid.freezingLevelM != null &&
                  resort.elevationWeatherFetchedAt != null &&
                  DateTime.now().difference(resort.elevationWeatherFetchedAt!) <
                      const Duration(hours: 3))
              ? liveMid.snowlineM
              : null;

          resort.temp = TempInfo(
            current: tempNow,
            min: todayMin < tempNow ? todayMin : tempNow,
            max: todayMax > tempNow ? todayMax : tempNow,
            feelsLike: feelsLike,
            windKmh: windKmh,
            snowline: exactSnowline ?? _estimateSnowline(tempNow, resort.elevationMid),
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
          if (gotPast30d && snowSums != null && todayIdx > 0) {
            final pastSnow = <double>[];
            final startIdx = math.max(0, todayIdx - 29);
            for (int i = startIdx; i <= todayIdx && i < snowSums.length; i++) {
              pastSnow.add(_parseNum(snowSums[i]) ?? 0.0);
            }
            rebuildConsistentHistory30d(
              resort,
              dailySnowfall30d: pastSnow,
              dailyLog: allDailyLogs?[resort.id],
            );

            int lastEventEndIdx = -1;
            int lastEventStartIdx = -1;
            double lastEventCm = 0.0;
            for (int i = todayIdx; i >= startIdx; i--) {
              final s = (i < snowSums.length && snowSums[i] != null)
                  ? (_parseNum(snowSums[i]) ?? 0.0)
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
              final candidate = _buildRealLastSnowfall(
                resort: resort,
                daysAgo: daysAgo,
                peakHour: 12,
                durationHours: (stormDays * 9).clamp(4, 36),
                cmRounded: cmRounded,
                startTimeIso: lastEventStartIdx < times.length ? times[lastEventStartIdx] : null,
                endTimeIso: lastEventEndIdx < times.length ? times[lastEventEndIdx] : null,
                dailyLog: allDailyLogs?[resort.id],
              );
              if (candidate.isNewerOrMoreDetailedThan(resort.lastSnowfall)) {
                resort.lastSnowfall = candidate;
              }
            }
          }

          if (times.length > todayIdx + 1) {
            final daysCount = (times.length - 1 - todayIdx).clamp(1, 7);
            final nextForecast = <ForecastDay>[];
            for (int d = 1; d <= daysCount; d++) {
              final i = todayIdx + d;
              final snowSum = (snowSums != null && i < snowSums.length && snowSums[i] != null)
                  ? (_parseNum(snowSums[i])?.round() ?? 0)
                  : 0;
              final tMin = (minList != null && i < minList.length && minList[i] != null)
                  ? (_parseNum(minList[i])?.round() ?? -5)
                  : -5;
              final tMax = (maxList != null && i < maxList.length && maxList[i] != null)
                  ? (_parseNum(maxList[i])?.round() ?? 1)
                  : 1;
              final rawProb = (probs != null && i < probs.length && probs[i] != null)
                  ? (_parseNum(probs[i])?.round() ?? (snowSum > 0 ? 75 : 15))
                  : (snowSum > 0 ? 75 : 15);
              final code = (codes != null && i < codes.length && codes[i] != null)
                  ? (_parseNum(codes[i])?.round() ?? 3)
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
        _lastWeatherBatchSyncAt = DateTime.now();
        if (gotPast30d) { 
          _lastPast30dSyncAt = DateTime.now(); 
        }
      } catch (e) {
        weatherErr = e.toString();
      }
    }

    // Red de seguridad: si Open-Meteo no devolvió past_days=30, reconstruye igualmente
    // el histórico desde Infonieve + daily_history.json para no mostrar nunca los datos estáticos de resorts.json
    for (final resort in resorts) {
      final log = allDailyLogs?[resort.id];
      if (!resort.hasRealHistory30d && (resort.hasLiveSnowReport || (log != null && log.isNotEmpty))) {
        rebuildConsistentHistory30d(
          resort,
          dailySnowfall30d: const [],
          dailyLog: log,
        );
      }
    }

    final trafficSnapshot = await trafficFuture;
    if (trafficSnapshot.anyLoaded) {
      for (final resort in resorts) {
        trafficService.applyToResort(resort, trafficSnapshot);
      }
    }

    final hasRecentWeatherBatch = _lastWeatherBatchSyncAt != null &&
        DateTime.now().difference(_lastWeatherBatchSyncAt!) < const Duration(minutes: 20);

    return WeatherSyncResult(
      live: weatherLive || updatedReports > 0 || (!needWeatherBatch && hasRecentWeatherBatch),
      snowReportsLive: updatedReports > 0,
      updatedSnowReports: updatedReports,
      timestamp: DateTime.now(),
      error: weatherErr,
    );
  }
}
