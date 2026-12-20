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

    // Align the latest history point ("Hoy") with live official data
    if (resort.history30d.isNotEmpty) {
      final latest = resort.history30d.last;
      latest.snowDepthCm = resort.snowDepthMax;
      latest.kmOpen = resort.kmOpen;
      latest.pistesOpen = resort.pistesOpen;
    }
  }

  Future<WeatherSyncResult> refreshAll(List<Resort> resorts) async {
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
      '&past_days=14&forecast_days=8&timezone=Europe%2FMadrid',
    );

    // Run Open-Meteo weather and Infonieve official snow reports in parallel
    final reportsFuture = infonieveService.fetchSnowReports();
    http.Response? weatherResp;
    String? weatherErr;
    try {
      weatherResp = await http.get(uri).timeout(const Duration(seconds: 10));
      if (weatherResp.statusCode != 200) {
        weatherErr = 'HTTP ${weatherResp.statusCode}';
        weatherResp = null;
      }
    } catch (e) {
      weatherErr = e.toString();
    }

    final reports = await reportsFuture;
    int updatedReports = 0;

    // 1. Apply official snow reports first so weather/history aligns with real open depth/km/pistes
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
          final todayMin = (minList != null && todayIdx < minList.length && minList[todayIdx] != null)
              ? (minList[todayIdx] as num).round()
              : resort.temp.min;
          final todayMax = (maxList != null && todayIdx < maxList.length && maxList[todayIdx] != null)
              ? (maxList[todayIdx] as num).round()
              : resort.temp.max;
          final feelsLike = cur['apparent_temperature'] != null
              ? (cur['apparent_temperature'] as num).round()
              : tempNow - 3;
          final windKmh = cur['wind_speed_10m'] != null
              ? (cur['wind_speed_10m'] as num).round()
              : resort.temp.windKmh;
          final curSnowCm = cur['snowfall'] != null ? (cur['snowfall'] as num).toDouble() : 0.0;

          // Use Open-Meteo live snow_depth only if resort had no official Infonieve report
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

          // Update real past 14-day snowfall & compute real last snowfall event
          if (snowSums != null && todayIdx > 0) {
            int lastEventEndIdx = -1;
            int lastEventStartIdx = -1;
            double lastEventCm = 0.0;

            for (int i = todayIdx; i >= 0; i--) {
              final s = (i < snowSums.length && snowSums[i] != null)
                  ? (snowSums[i] as num).toDouble()
                  : 0.0;
              final daysAgo = todayIdx - i;
              final histIdx = resort.history30d.length - 1 - daysAgo;
              if (histIdx >= 0 && histIdx < resort.history30d.length) {
                resort.history30d[histIdx].snowfallCm = s.round();
              }

              // Locate most recent significant snowfall (>= 2 cm; include today if >= 4 cm already fell)
              if (lastEventEndIdx == -1 && s >= 2.0 && !(i == todayIdx && resort.isSnowingNow && s < 4.0)) {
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
                peakHour: 11,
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

          // Build next 7-day forecast from todayIdx + 1 .. todayIdx + 7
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
