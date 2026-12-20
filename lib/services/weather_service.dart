import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/resort.dart';

class WeatherSyncResult {
  final bool live;
  final DateTime timestamp;
  final String? error;

  WeatherSyncResult({
    required this.live,
    required this.timestamp,
    this.error,
  });
}

class WeatherService {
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
      '&current=temperature_2m,apparent_temperature,snowfall,weather_code,wind_speed_10m'
      '&daily=weather_code,temperature_2m_max,temperature_2m_min,snowfall_sum,precipitation_probability_max'
      '&forecast_days=8&timezone=Europe%2FMadrid',
    );

    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) {
        return WeatherSyncResult(
          live: false,
          timestamp: DateTime.now(),
          error: 'HTTP ${resp.statusCode}',
        );
      }

      final decoded = jsonDecode(resp.body);
      final List<dynamic> entries = decoded is List ? decoded : [decoded];

      for (int idx = 0; idx < resorts.length && idx < entries.length; idx++) {
        final resort = resorts[idx];
        final entry = entries[idx] as Map<String, dynamic>?;
        if (entry == null) continue;
        final cur = entry['current'] as Map<String, dynamic>?;
        final daily = entry['daily'] as Map<String, dynamic>?;
        if (cur == null || daily == null) continue;

        final tempNow = cur['temperature_2m'] != null
            ? (cur['temperature_2m'] as num).round()
            : resort.temp.current;
        final minList = daily['temperature_2m_min'] as List?;
        final maxList = daily['temperature_2m_max'] as List?;
        final todayMin = (minList != null && minList.isNotEmpty && minList[0] != null)
            ? (minList[0] as num).round()
            : resort.temp.min;
        final todayMax = (maxList != null && maxList.isNotEmpty && maxList[0] != null)
            ? (maxList[0] as num).round()
            : resort.temp.max;
        final feelsLike = cur['apparent_temperature'] != null
            ? (cur['apparent_temperature'] as num).round()
            : tempNow - 3;
        final windKmh = cur['wind_speed_10m'] != null
            ? (cur['wind_speed_10m'] as num).round()
            : resort.temp.windKmh;
        final curSnowCm = cur['snowfall'] != null ? (cur['snowfall'] as num).toDouble() : 0.0;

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

        final times = daily['time'] as List?;
        final snowSums = daily['snowfall_sum'] as List?;
        final probs = daily['precipitation_probability_max'] as List?;
        final codes = daily['weather_code'] as List?;

        if (times != null && times.length > 1) {
          final daysCount = (times.length - 1).clamp(1, 7);
          final nextForecast = <ForecastDay>[];
          for (int d = 1; d <= daysCount; d++) {
            final snowSum = (snowSums != null && d < snowSums.length && snowSums[d] != null)
                ? (snowSums[d] as num).round()
                : 0;
            final tMin = (minList != null && d < minList.length && minList[d] != null)
                ? (minList[d] as num).round()
                : -5;
            final tMax = (maxList != null && d < maxList.length && maxList[d] != null)
                ? (maxList[d] as num).round()
                : 1;
            final rawProb = (probs != null && d < probs.length && probs[d] != null)
                ? (probs[d] as num).round()
                : (snowSum > 0 ? 75 : 15);
            final code = (codes != null && d < codes.length && codes[d] != null)
                ? (codes[d] as num).toInt()
                : 3;

            nextForecast.add(ForecastDay(
              offsetDays: d,
              dateIso: times[d].toString(),
              snowCm: snowSum,
              probSnow:
                  snowSum > 0 ? (rawProb < 45 ? 45 : rawProb) : (rawProb > 30 ? 30 : rawProb),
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

      return WeatherSyncResult(live: true, timestamp: DateTime.now());
    } catch (e) {
      return WeatherSyncResult(
        live: false,
        timestamp: DateTime.now(),
        error: e.toString(),
      );
    }
  }
}
