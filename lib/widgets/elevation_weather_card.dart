import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../theme/app_theme.dart';

/// Interactive 3-elevation (Base / Media / Cima) weather card showing real Open-Meteo
/// temperature, feels-like, wind gusts (with lift-closure risk alert), cloud cover,
/// visibility / fog, UV index, freezing level, and a 24-hour scrollable forecast strip.
class ElevationWeatherCard extends StatefulWidget {
  final Resort resort;
  final VoidCallback? onTapHaptic;
  final VoidCallback? onRetryHourly;

  const ElevationWeatherCard({
    super.key,
    required this.resort,
    this.onTapHaptic,
    this.onRetryHourly,
  });

  static bool isSnowCode(int code) =>
      code == 71 || code == 73 || code == 75 || code == 77 || code == 85 || code == 86;

  static String visibilityCategory(double km, int weatherCode, {int cloudCoverPct = 100}) {
    if (weatherCode == 45 ||
        weatherCode == 48 ||
        (km < 0.8 && (cloudCoverPct >= 75 || isSnowCode(weatherCode)))) {
      return 'Muy baja';
    }
    if (km < 2.0 && (cloudCoverPct >= 70 || isSnowCode(weatherCode))) return 'Reducida';
    if (km < 5.0) return 'Moderada';
    if (km < 10.0) return 'Buena';
    return 'Excelente';
  }

  static String skyConditionLabel(int cloudCoverPct, double visKm, int weatherCode) {
    if (weatherCode == 45 ||
        weatherCode == 48 ||
        (!isSnowCode(weatherCode) && visKm < 0.8 && cloudCoverPct >= 75)) {
      return 'Niebla densa';
    }
    if (!isSnowCode(weatherCode) && visKm < 1.0 && cloudCoverPct >= 75) return 'Niebla';
    if (isSnowCode(weatherCode) && visKm < 2.0) return 'Visibilidad reducida por nieve';
    if (visKm < 2.0 && cloudCoverPct >= 70) return 'Bruma';
    if (cloudCoverPct >= 85) return 'Muy nublado';
    if (cloudCoverPct >= 55) return 'Nublado';
    if (cloudCoverPct >= 25) return 'Poco nublado';
    return 'Despejado';
  }

  static String hourlyConditionTitle(HourlyElevationPoint pt) {
    if (pt.snowfallCm >= 1.5 || pt.weatherCode == 75 || pt.weatherCode == 86) {
      return 'Nevada intensa';
    }
    if (pt.snowfallCm >= 0.1 || isSnowCode(pt.weatherCode)) {
      return 'Nieve';
    }
    if (pt.weatherCode == 45 ||
        pt.weatherCode == 48 ||
        (pt.visibilityKm < 0.8 && pt.cloudCoverPct >= 75)) {
      return 'Niebla densa';
    }
    if (pt.visibilityKm < 1.0 && pt.cloudCoverPct >= 75) {
      return 'Niebla';
    }
    if ((pt.weatherCode >= 51 && pt.weatherCode <= 67) ||
        (pt.weatherCode >= 80 && pt.weatherCode <= 82)) {
      return 'Lluvia o aguanieve';
    }
    if (pt.weatherCode >= 95) return 'Tormenta';
    return skyConditionLabel(pt.cloudCoverPct, pt.visibilityKm, pt.weatherCode);
  }

  @override
  State<ElevationWeatherCard> createState() => _ElevationWeatherCardState();
}

class _ElevationWeatherCardState extends State<ElevationWeatherCard> {
  String _selectedBand = 'mid'; // 'base' | 'mid' | 'summit'
  int? _selectedHourIdx;

  @override
  void didUpdateWidget(covariant ElevationWeatherCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resort.id != widget.resort.id) {
      _selectedBand = 'mid';
      _selectedHourIdx = null;
    }
  }

  void _selectBand(String band) {
    if (_selectedBand == band) return;
    widget.onTapHaptic?.call();
    setState(() {
      _selectedBand = band;
      _selectedHourIdx = null;
    });
  }

  (int, int) _minMaxForBand(ElevationBandWeather band) {
    if (band.hourly.isNotEmpty) {
      int minT = band.tempC;
      int maxT = band.tempC;
      final limit = math.min(24, band.hourly.length);
      for (int i = 0; i < limit; i++) {
        final t = band.hourly[i].tempC;
        if (t < minT) minT = t;
        if (t > maxT) maxT = t;
      }
      return (minT, maxT);
    }
    final delta = (-0.65 * ((band.elevationM - widget.resort.elevationMid) / 100.0)).round();
    final estMin = math.min(band.tempC, widget.resort.temp.min + delta);
    final estMax = math.max(band.tempC, widget.resort.temp.max + delta);
    return (estMin, estMax);
  }

  double _snow24hForBand(ElevationBandWeather band) {
    if (band.hourly.isNotEmpty) {
      double sum = 0.0;
      final limit = math.min(24, band.hourly.length);
      for (int i = 0; i < limit; i++) {
        sum += band.hourly[i].snowfallCm;
      }
      return double.parse(sum.toStringAsFixed(1));
    }
    return widget.resort.forecastNext24hCm.toDouble();
  }

  String _formatSnow24h(double cm) {
    if (cm <= 0.05) return '0 cm';
    if (cm < 10 && cm != cm.roundToDouble()) {
      return '+${cm.toStringAsFixed(1)} cm';
    }
    return '+${cm.round()} cm';
  }

  IconData _wmoIcon(int code, double snowCm, double visKm, int cloudCoverPct) {
    if (snowCm >= 0.1 || code == 71 || code == 73 || code == 75 || code == 77 || code == 85 || code == 86) {
      return snowCm >= 1.5 || code == 75 || code == 86
          ? Icons.cloudy_snowing
          : Icons.ac_unit_rounded;
    }
    if (code == 45 || code == 48 || (visKm < 1.0 && cloudCoverPct >= 75)) {
      return Icons.foggy;
    }
    if (code == 0 || code == 1) return Icons.wb_sunny_outlined;
    if (code == 2) return Icons.wb_cloudy_outlined;
    if ((code >= 51 && code <= 67) || (code >= 80 && code <= 82)) {
      return Icons.grain_rounded;
    }
    if (code >= 95) return Icons.thunderstorm_outlined;
    return Icons.cloud_outlined;
  }

  static String visibilityCategory(double km, int weatherCode, {int cloudCoverPct = 100}) =>
      ElevationWeatherCard.visibilityCategory(km, weatherCode, cloudCoverPct: cloudCoverPct);

  static String skyConditionLabel(int cloudCoverPct, double visKm, int weatherCode) =>
      ElevationWeatherCard.skyConditionLabel(cloudCoverPct, visKm, weatherCode);

  static String hourlyConditionTitle(HourlyElevationPoint pt) =>
      ElevationWeatherCard.hourlyConditionTitle(pt);

  String _formatHourLabel(HourlyElevationPoint pt, int idx) {
    if (idx == 0) return 'Ahora';
    return '${pt.hour.toString().padLeft(2, '0')}h';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final band = widget.resort.elevationBandOrEstimate(_selectedBand);
    final (dayMin, dayMax) = _minMaxForBand(band);
    final snow24h = _snow24hForBand(band);
    final hasHighWind = band.windRiskLevel == 'high';
    final hasModWind = band.windRiskLevel == 'moderate';
    final hasFog = band.hasFogWarning;
    final visText = visibilityCategory(
      band.visibilityKm,
      band.weatherCode,
      cloudCoverPct: band.cloudCoverPct,
    );
    final skyText = skyConditionLabel(band.cloudCoverPct, band.visibilityKm, band.weatherCode);

    final selectedHour = (_selectedHourIdx != null &&
            _selectedHourIdx! >= 0 &&
            _selectedHourIdx! < band.hourly.length)
        ? band.hourly[_selectedHourIdx!]
        : null;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 3-elevation segmented control: Base · Media · Cima
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: p.bg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.border),
            ),
            child: Row(
              children: [
                _bandTab(
                  context,
                  bandKey: 'base',
                  label: 'Base',
                  elevationM: widget.resort.elevationMin,
                ),
                const SizedBox(width: 4),
                _bandTab(
                  context,
                  bandKey: 'mid',
                  label: 'Media',
                  elevationM: widget.resort.elevationMid,
                ),
                const SizedBox(width: 4),
                _bandTab(
                  context,
                  bandKey: 'summit',
                  label: 'Cima',
                  elevationM: widget.resort.elevationMax,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          // Hero temperature & day range for the selected elevation
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                '${band.tempC}°',
                style: monoStyle(context, size: 38, weight: FontWeight.w500),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Cota ${band.label} · ${band.elevationM} m',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: p.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Sensación ${band.feelsLikeC}° · $skyText',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: p.textMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    'Máx $dayMax°',
                    style: monoStyle(context, size: 12, weight: FontWeight.w700),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Mín $dayMin°',
                    style: monoStyle(context, size: 12, color: p.textSecondary),
                  ),
                ],
              ),
            ],
          ),
          // Wind-hold or fog advisory banner when relevant
          if (hasHighWind || hasModWind || hasFog) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (hasHighWind || hasModWind)
                  _advisoryChip(
                    context,
                    icon: hasHighWind ? Icons.warning_amber_rounded : Icons.air_rounded,
                    text: hasHighWind
                        ? 'Rachas ${band.windGustsKmh} km/h · Riesgo cierre remontes'
                        : 'Rachas ${band.windGustsKmh} km/h · Viento moderado',
                    strong: hasHighWind,
                  ),
                if (hasFog)
                  _advisoryChip(
                    context,
                    icon: Icons.foggy,
                    text: band.visibilityKm < 0.8 || band.weatherCode == 45 || band.weatherCode == 48
                        ? 'Niebla densa · Visibilidad muy baja'
                        : 'Niebla · Visibilidad reducida',
                    strong: band.visibilityKm < 0.8 || band.weatherCode == 45 || band.weatherCode == 48,
                  ),
              ],
            ),
          ],
          const SizedBox(height: 11),
          // 2x2 simplified live mountain weather metrics grid
          Row(
            children: [
              Expanded(
                child: _metricTile(
                  context,
                  icon: Icons.air_rounded,
                  label: 'VIENTO',
                  value: '${band.windKmh} km/h',
                  sub: 'Rachas ${band.windGustsKmh} km/h',
                  emphasize: hasHighWind,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _metricTile(
                  context,
                  icon: hasFog ? Icons.foggy : Icons.visibility_outlined,
                  label: 'VISIBILIDAD',
                  value: visText,
                  sub: skyText,
                  emphasize: hasFog,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _metricTile(
                  context,
                  icon: Icons.wb_sunny_outlined,
                  label: 'ÍNDICE UV',
                  value: '${band.uvIndex.round()}',
                  emphasize: band.uvIndex >= 6.0,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _metricTile(
                  context,
                  icon: Icons.ac_unit_rounded,
                  label: 'NEVADA 24 H',
                  value: _formatSnow24h(snow24h),
                  emphasize: snow24h >= 2.0,
                ),
              ),
            ],
          ),
          // Hourly 24h forecast strip for the chosen elevation
          const SizedBox(height: 12),
          Divider(height: 1, color: p.border),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  'PREVISIÓN POR HORAS',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(
                    context,
                    size: 9.5,
                    weight: FontWeight.w700,
                    color: p.textSecondary,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                band.hourly.isNotEmpty
                    ? 'Próx. ${band.hourly.length} h'
                    : (widget.resort.elevationWeatherFailed &&
                            !widget.resort.elevationWeatherLoading
                        ? 'Sin datos'
                        : (band.isLive ? 'Sin datos horarios' : 'Cargando…')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: monoStyle(context, size: 9, color: p.textMuted),
              ),
            ],
          ),
          if (band.hourly.isNotEmpty) ...[
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (int i = 0; i < band.hourly.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    _hourlyCell(context, band.hourly[i], i),
                  ],
                ],
              ),
            ),
            if (selectedHour != null) ...[
              const SizedBox(height: 10),
              _selectedHourSummary(context, selectedHour),
            ],
          ] else if (widget.resort.elevationWeatherFailed &&
              !widget.resort.elevationWeatherLoading) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'No se pudo cargar la previsión por horas.',
                    style: TextStyle(fontSize: 11.5, color: p.textMuted),
                  ),
                ),
                if (widget.onRetryHourly != null) ...[
                  const SizedBox(width: 8),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: p.textPrimary,
                      side: BorderSide(color: p.borderStrong),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      minimumSize: const Size(0, 28),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    onPressed: () {
                      widget.onTapHaptic?.call();
                      widget.onRetryHourly?.call();
                    },
                    child: const Text('Reintentar', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ],
            ),
          ] else ...[
            const SizedBox(height: 8),
            Row(
              children: [
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: p.textMuted,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Cargando previsión por horas…',
                    style: TextStyle(fontSize: 11.5, color: p.textMuted),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _bandTab(
    BuildContext context, {
    required String bandKey,
    required String label,
    required int elevationM,
  }) {
    final p = context.cota;
    final active = _selectedBand == bandKey;
    return Expanded(
      child: GestureDetector(
        onTap: () => _selectBand(bandKey),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
          decoration: BoxDecoration(
            color: active ? p.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? p.accentInk : p.textSecondary,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '$elevationM m',
                  style: monoStyle(
                    context,
                    size: 9.5,
                    weight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? p.accentInk : p.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _advisoryChip(
    BuildContext context, {
    required IconData icon,
    required String text,
    required bool strong,
  }) {
    final p = context.cota;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: strong ? p.accent : p.surface2,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: strong ? p.accent : p.borderStrong),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: strong ? p.accentInk : p.textPrimary),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: monoStyle(
                context,
                size: 9.5,
                weight: FontWeight.w700,
                color: strong ? p.accentInk : p.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricTile(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
    String? sub,
    required bool emphasize,
  }) {
    final p = context.cota;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: emphasize ? p.borderStrong : p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 12, color: emphasize ? p.textPrimary : p.textMuted),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(
                    context,
                    size: 8.5,
                    weight: FontWeight.w700,
                    color: p.textMuted,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: monoStyle(context, size: 14.5, weight: FontWeight.w700),
          ),
          if (sub != null) ...[
            const SizedBox(height: 2),
            Text(
              sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: p.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  Widget _hourlyCell(BuildContext context, HourlyElevationPoint pt, int idx) {
    final p = context.cota;
    final isSelected = _selectedHourIdx == idx;
    final isNow = idx == 0;
    final highGust = pt.windGustsKmh >= 65;
    final modGust = pt.windGustsKmh >= 45;

    return GestureDetector(
      onTap: () {
        widget.onTapHaptic?.call();
        setState(() {
          _selectedHourIdx = isSelected ? null : idx;
        });
      },
      child: Container(
        width: 58,
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? p.accent : (isNow ? p.surface2 : p.bg),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: isSelected ? p.accent : (isNow || highGust ? p.borderStrong : p.border),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                _formatHourLabel(pt, idx),
                style: monoStyle(
                  context,
                  size: 10,
                  weight: isNow || isSelected ? FontWeight.w700 : FontWeight.w500,
                  color: isSelected ? p.accentInk : p.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Icon(
              _wmoIcon(pt.weatherCode, pt.snowfallCm, pt.visibilityKm, pt.cloudCoverPct),
              size: 16,
              color: isSelected ? p.accentInk : p.textPrimary,
            ),
            const SizedBox(height: 6),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${pt.tempC}°',
                style: monoStyle(
                  context,
                  size: 13,
                  weight: FontWeight.w700,
                  color: isSelected ? p.accentInk : p.textPrimary,
                ),
              ),
            ),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${pt.windGustsKmh}km/h',
                style: monoStyle(
                  context,
                  size: 8.5,
                  weight: (highGust || modGust) ? FontWeight.w700 : FontWeight.w500,
                  color: isSelected
                      ? p.accentInk
                      : (highGust ? p.textPrimary : p.textMuted),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _selectedHourSummary(BuildContext context, HourlyElevationPoint pt) {
    final p = context.cota;
    final hh = '${pt.hour.toString().padLeft(2, '0')}:00';
    final condTitle = hourlyConditionTitle(pt);
    final visText = visibilityCategory(
      pt.visibilityKm,
      pt.weatherCode,
      cloudCoverPct: pt.cloudCoverPct,
    );
    final skyText = skyConditionLabel(pt.cloudCoverPct, pt.visibilityKm, pt.weatherCode);
    final hasSnow = pt.snowfallCm >= 0.1;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.borderStrong),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                _wmoIcon(pt.weatherCode, pt.snowfallCm, pt.visibilityKm, pt.cloudCoverPct),
                size: 18,
                color: p.textPrimary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$hh · $condTitle',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
              ),
              GestureDetector(
                onTap: () => setState(() => _selectedHourIdx = null),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(Icons.close_rounded, size: 17, color: p.textMuted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Divider(height: 1, color: p.border),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _hourDetailItem(
                  context,
                  label: 'Temperatura',
                  value: '${pt.tempC}°',
                  sub: 'Sensación ${pt.feelsLikeC}°',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _hourDetailItem(
                  context,
                  label: 'Viento',
                  value: '${pt.windKmh} km/h',
                  sub: 'Rachas de ${pt.windGustsKmh} km/h',
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _hourDetailItem(
                  context,
                  label: 'Visibilidad',
                  value: visText,
                  sub: skyText,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _hourDetailItem(
                  context,
                  label: 'Nieve prevista',
                  value: hasSnow ? '+${pt.snowfallCm.toStringAsFixed(1)} cm' : '0 cm',
                  sub: 'Índice UV ${pt.uvIndex.round()}',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _hourDetailItem(
    BuildContext context, {
    required String label,
    required String value,
    String? sub,
  }) {
    final p = context.cota;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: p.textMuted,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: p.textPrimary,
          ),
        ),
        if (sub != null) ...[
          const SizedBox(height: 1),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: p.textSecondary,
            ),
          ),
        ],
      ],
    );
  }
}
