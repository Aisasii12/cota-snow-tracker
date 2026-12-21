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

  const ElevationWeatherCard({
    super.key,
    required this.resort,
    this.onTapHaptic,
  });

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

  IconData _wmoIcon(int code, double snowCm, double visKm) {
    if (snowCm >= 0.4 || code == 71 || code == 73 || code == 75 || code == 77 || code == 85 || code == 86) {
      return snowCm >= 1.5 || code == 75 || code == 86
          ? Icons.cloudy_snowing
          : Icons.ac_unit_rounded;
    }
    if (visKm < 1.2 || code == 45 || code == 48) {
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

  String _formatVisibility(double km) {
    if (km >= 10.0) return '>10 km';
    if (km < 1.0) return '${(km * 1000).round()} m';
    return '${km.toStringAsFixed(1)} km';
  }

  String _formatHourLabel(HourlyElevationPoint pt, int idx) {
    if (idx == 0) return 'Ahora';
    return '${pt.hour.toString().padLeft(2, '0')}h';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final band = widget.resort.elevationBandOrEstimate(_selectedBand);
    final (dayMin, dayMax) = _minMaxForBand(band);
    final hasHighWind = band.windRiskLevel == 'high';
    final hasModWind = band.windRiskLevel == 'moderate';
    final hasFog = band.hasFogWarning;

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
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: p.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Sensación ${band.feelsLikeC}° · ${band.visibilityLabel}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: p.textMuted),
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
                    text: '${band.visibilityLabel} · Vis. ${_formatVisibility(band.visibilityKm)}',
                    strong: band.visibilityKm < 0.8,
                  ),
              ],
            ),
          ],
          const SizedBox(height: 11),
          // 2x2 live mountain weather metrics grid
          Row(
            children: [
              Expanded(
                child: _metricTile(
                  context,
                  icon: Icons.air_rounded,
                  label: 'VIENTO / RACHAS',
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
                  label: 'NUBES / VISIBILIDAD',
                  value: _formatVisibility(band.visibilityKm),
                  sub: '${band.cloudCoverPct}% nubes · ${band.visibilityLabel}',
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
                  value: 'UV ${band.uvIndex.toStringAsFixed(band.uvIndex >= 10 ? 0 : 1)}',
                  sub: band.peakUvNext12h > band.uvIndex + 0.5
                      ? '${band.uvRiskLabel} · máx ${band.peakUvNext12h.toStringAsFixed(0)}'
                      : band.uvRiskLabel,
                  emphasize: band.uvIndex >= 6.0,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _metricTile(
                  context,
                  icon: Icons.height_rounded,
                  label: 'COTA NIEVE / ISO 0°',
                  value: '${band.snowlineM} m',
                  sub: 'Iso 0° ${band.freezingLevelM ?? (band.snowlineM + 250)} m',
                  emphasize: false,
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
                  'POR HORAS · ${band.label.toUpperCase()} (${band.elevationM} m)',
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
              Flexible(
                child: Text(
                  band.hourly.isNotEmpty
                      ? 'Próx. ${band.hourly.length} h'
                      : (band.isLive ? 'Sin datos horarios' : 'Sincronizando…'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: monoStyle(context, size: 9, color: p.textMuted),
                ),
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
              const SizedBox(height: 8),
              _selectedHourSummary(context, selectedHour),
            ],
          ] else ...[
            const SizedBox(height: 6),
            Text(
              'Actualizando previsión horaria por cotas con rachas, niebla y UV…',
              style: TextStyle(fontSize: 11, color: p.textMuted),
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
    required String sub,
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
            style: monoStyle(context, size: 14, weight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10, color: p.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _hourlyCell(BuildContext context, HourlyElevationPoint pt, int idx) {
    final p = context.cota;
    final isSelected = _selectedHourIdx == idx;
    final isNow = idx == 0;
    final hasSnow = pt.snowfallCm >= 0.1;
    final highGust = pt.windGustsKmh >= 65;
    final modGust = pt.windGustsKmh >= 45;
    final lowVis = pt.visibilityKm < 2.0;

    final bottomMeta = lowVis
        ? 'Niebla'
        : (pt.uvIndex >= 1.0 ? 'UV ${pt.uvIndex.round()}' : '${pt.cloudCoverPct}%');

    return GestureDetector(
      onTap: () {
        widget.onTapHaptic?.call();
        setState(() {
          _selectedHourIdx = isSelected ? null : idx;
        });
      },
      child: Container(
        width: 58,
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 7),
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
                  size: 9.5,
                  weight: isNow || isSelected ? FontWeight.w700 : FontWeight.w500,
                  color: isSelected ? p.accentInk : p.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: 5),
            Icon(
              _wmoIcon(pt.weatherCode, pt.snowfallCm, pt.visibilityKm),
              size: 15,
              color: isSelected ? p.accentInk : p.textPrimary,
            ),
            const SizedBox(height: 5),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${pt.tempC}°',
                style: monoStyle(
                  context,
                  size: 12.5,
                  weight: FontWeight.w700,
                  color: isSelected ? p.accentInk : p.textPrimary,
                ),
              ),
            ),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                hasSnow
                    ? '+${pt.snowfallCm >= 1 ? pt.snowfallCm.toStringAsFixed(0) : pt.snowfallCm.toStringAsFixed(1)}cm'
                    : '${pt.windGustsKmh}km/h',
                style: monoStyle(
                  context,
                  size: 8.5,
                  weight: (hasSnow || highGust || modGust) ? FontWeight.w700 : FontWeight.w500,
                  color: isSelected
                      ? p.accentInk
                      : (hasSnow || highGust ? p.textPrimary : p.textMuted),
                ),
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                bottomMeta,
                style: monoStyle(
                  context,
                  size: 8,
                  color: isSelected
                      ? p.accentInk.withValues(alpha: 0.85)
                      : (lowVis ? p.textPrimary : p.textMuted),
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
    final snowPart = pt.snowfallCm >= 0.1 ? ' · Nieve +${pt.snowfallCm.toStringAsFixed(1)} cm' : '';
    final freezePart = pt.freezingLevelM != null ? ' · Iso 0° ${pt.freezingLevelM} m' : '';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.borderStrong),
      ),
      child: Text(
        '$hh · ${pt.tempC}° (sens. ${pt.feelsLikeC}°) · Viento ${pt.windKmh} / rachas ${pt.windGustsKmh} km/h · Nubes ${pt.cloudCoverPct}% · Vis. ${_formatVisibility(pt.visibilityKm)} · UV ${pt.uvIndex.toStringAsFixed(1)}$snowPart$freezePart',
        style: monoStyle(context, size: 9.5, color: p.textSecondary),
      ),
    );
  }
}
