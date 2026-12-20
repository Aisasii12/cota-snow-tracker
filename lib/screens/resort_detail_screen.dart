import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../models/resort.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/history_chart.dart';
import '../widgets/interactive_webcam.dart';
import '../widgets/road_status_card.dart';
import '../widgets/ski_map_3d.dart';

class ResortDetailScreen extends StatefulWidget {
  final AppController controller;
  final String resortId;
  final Future<void> Function(Resort resort) onRequestFavoriteToggle;

  const ResortDetailScreen({
    super.key,
    required this.controller,
    required this.resortId,
    required this.onRequestFavoriteToggle,
  });

  @override
  State<ResortDetailScreen> createState() => _ResortDetailScreenState();
}

class _ResortDetailScreenState extends State<ResortDetailScreen> {
  final GlobalKey<InteractiveWebcamState> _webcamKey = GlobalKey<InteractiveWebcamState>();
  final GlobalKey _webcamSectionKey = GlobalKey();

  String _formatKm(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  String _formatLastSnowfallDate(int daysAgo) {
    final d = DateTime.now().subtract(Duration(days: daysAgo));
    const months = ['Ene', 'Feb', 'Mar', 'Abr', 'May', 'Jun', 'Jul', 'Ago', 'Sep', 'Oct', 'Nov', 'Dic'];
    return daysAgo == 1 ? 'Ayer · ${d.day} ${months[d.month - 1]}' : '${d.day} ${months[d.month - 1]}';
  }

  (String, String) _forecastDayLabels(ForecastDay day) {
    final d = day.dateIso != null
        ? (DateTime.tryParse('${day.dateIso}T12:00:00') ??
            DateTime.now().add(Duration(days: day.offsetDays)))
        : DateTime.now().add(Duration(days: day.offsetDays));
    const days = ['Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb', 'Dom'];
    const months = ['Ene', 'Feb', 'Mar', 'Abr', 'May', 'Jun', 'Jul', 'Ago', 'Sep', 'Oct', 'Nov', 'Dic'];
    final name = day.offsetDays == 1 ? 'Mañana' : days[d.weekday - 1];
    return (name, '${d.day} ${months[d.month - 1]}');
  }

  IconData _condIcon(String c) {
    switch (c) {
      case 'heavy-snow':
        return Icons.cloudy_snowing;
      case 'snow':
        return Icons.ac_unit_rounded;
      case 'clear':
        return Icons.wb_sunny_outlined;
      default:
        return Icons.cloud_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final resort = widget.controller.resortById(widget.resortId);
        if (resort == null) {
          return const Scaffold(body: Center(child: Text('Estación no encontrada')));
        }
        final p = context.cota;
        final isFav = widget.controller.isFavorite(resort.id);
        final isSub = widget.controller.isSubscribed(resort.id);
        final globalNotif = widget.controller.notificationsEnabled;

        final kmPct = resort.kmTotal > 0 ? (resort.kmOpen / resort.kmTotal).clamp(0.0, 1.0) : 0.0;
        final pistesPct =
            resort.pistesTotal > 0 ? (resort.pistesOpen / resort.pistesTotal).clamp(0.0, 1.0) : 0.0;

        final ls = resort.lastSnowfall;
        final maxBar = math.max(ls.depthAfterCm, 100);
        final beforeFrac = (ls.depthBeforeCm / maxBar).clamp(0.0, 1.0);
        final gainFrac = ((ls.depthAfterCm - ls.depthBeforeCm) / maxBar).clamp(0.04, 1.0 - beforeFrac);

        final maxDaySnow = resort.forecast.isEmpty
            ? 15
            : math.max(15, resort.forecast.map((e) => e.snowCm).reduce(math.max));
        final weekMinT = resort.forecast.isEmpty
            ? -8
            : resort.forecast.map((e) => e.tempMin).reduce(math.min);
        final weekMaxT = resort.forecast.isEmpty
            ? 4
            : resort.forecast.map((e) => e.tempMax).reduce(math.max);
        final weekSpan = math.max(1, weekMaxT - weekMinT);

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: Text(
              resort.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: p.textPrimary),
            ),
            actions: [
              _headerActionBtn(
                context,
                active: isSub,
                dimmed: isSub && !globalNotif,
                icon: isSub ? Icons.notifications_active_rounded : Icons.notifications_off_outlined,
                tooltip: isSub ? 'Desactivar notificaciones' : 'Activar notificaciones',
                onTap: () => widget.controller.toggleSubscription(resort.id),
              ),
              const SizedBox(width: 6),
              _headerActionBtn(
                context,
                active: isFav,
                icon: isFav ? Icons.star_rounded : Icons.star_outline_rounded,
                tooltip: isFav ? 'Quitar de favoritos' : 'Añadir a favoritos',
                onTap: () => widget.onRequestFavoriteToggle(resort),
              ),
              const SizedBox(width: 12),
            ],
          ),
          body: RefreshIndicator(
            color: p.accent,
            backgroundColor: p.surface,
            onRefresh: () => widget.controller.syncNow(),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 36),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(15),
                      child: SizedBox(
                        width: 58,
                        height: 58,
                        child: SvgPicture.asset(resort.logo),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${resort.country.toUpperCase()} · ${resort.elevationMin}–${resort.elevationMax} m',
                            style: monoStyle(context, size: 10.5, color: p.textMuted, letterSpacing: 0.8),
                          ),
                          const SizedBox(height: 2),
                          Text(resort.name, style: Theme.of(context).textTheme.headlineMedium),
                          const SizedBox(height: 2),
                          Text(resort.location, style: TextStyle(fontSize: 13, color: p.textSecondary)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (resort.isSnowingNow) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: p.accent,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.ac_unit_rounded, size: 15, color: p.accentInk),
                            const SizedBox(width: 8),
                            Text(
                              'Nevando ahora · ~${resort.currentSnowRateCmH.toStringAsFixed(1)} cm/h',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: p.accentInk,
                              ),
                            ),
                          ],
                        ),
                        Text(
                          'Cota ${resort.temp.snowline} m',
                          style: monoStyle(context, size: 11, weight: FontWeight.w700, color: p.accentInk),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: p.border),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            '${resort.temp.current}°',
                            style: monoStyle(context, size: 42, weight: FontWeight.w500),
                          ),
                          const SizedBox(width: 10),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Actual · cota ${resort.elevationMid} m',
                                style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                              ),
                              Text(
                                'Sensación ${resort.temp.feelsLike}° · Viento ${resort.temp.windKmh} km/h',
                                style: TextStyle(fontSize: 11, color: p.textMuted),
                              ),
                            ],
                          ),
                        ],
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Row(
                            children: [
                              Text(
                                'Máx ${resort.temp.max}°',
                                style: monoStyle(context, size: 13, weight: FontWeight.w700),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                'Mín ${resort.temp.min}°',
                                style: monoStyle(context, size: 13, color: p.textSecondary),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Cota nieve ${resort.temp.snowline} m',
                            style: monoStyle(context, size: 10.5, color: p.textMuted),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _statCard(
                        context,
                        label: 'KM ESQUIABLES',
                        big: _formatKm(resort.kmOpen),
                        denom: '/ ${_formatKm(resort.kmTotal)} km',
                        progress: kmPct,
                        footLeft: 'Abiertos',
                        footRight: '${(kmPct * 100).round()}%',
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _statCard(
                        context,
                        label: 'PISTAS ABIERTAS',
                        big: '${resort.pistesOpen}',
                        denom: '/ ${resort.pistesTotal}',
                        progress: pistesPct,
                        footLeft: resort.liftsTotal > 0
                            ? 'Remontes ${resort.liftsOpen}/${resort.liftsTotal}'
                            : 'Dominio nórdico',
                        footRight: '${(pistesPct * 100).round()}%',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _statCard(
                        context,
                        label: 'ESPESOR NIEVE',
                        big: '${resort.snowDepthMax}',
                        denom: 'cm máx',
                        footLeft: 'Mín. ${resort.snowDepthMin} cm',
                        footRight: resort.snowQuality,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _statCard(
                        context,
                        label: 'DENSIDAD NIEVE',
                        big: '${resort.snowDensity}',
                        denom: 'kg/m³',
                        footLeft: 'Calidad',
                        footRight: resort.snowQuality,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: p.border),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _pisteTier('Verdes', const Color(0xFF34D399), resort.pistesBreakdown.green),
                      _pisteTier('Azules', const Color(0xFF60A5FA), resort.pistesBreakdown.blue),
                      _pisteTier('Rojas', const Color(0xFFF87171), resort.pistesBreakdown.red),
                      _pisteTier('Negras', p.textPrimary, resort.pistesBreakdown.black),
                    ],
                  ),
                ),
                const SizedBox(height: 22),
                _sectionHeader(context, 'CARRETERAS Y ACCESOS', '${resort.roads.length} accesos'),
                RoadStatusCard(
                  roads: resort.roads,
                  lastSyncedAt: widget.controller.lastSyncedAt,
                ),
                const SizedBox(height: 22),
                _sectionHeader(
                  context,
                  'MAPA INTERACTIVO 3D · PISTAS Y SERVICIOS',
                  '${resort.map3d.pistes.length} pistas · ${resort.map3d.pois.length} POI',
                ),
                SkiMap3D(
                  resort: resort,
                  onTapHaptic: widget.controller.triggerTapFeedback,
                ),
                const SizedBox(height: 22),
                Container(
                  key: _webcamSectionKey,
                  child: _sectionHeader(context, 'WEBCAMS', '${resort.webcams.length} cámaras'),
                ),
                InteractiveWebcam(
                  key: _webcamKey,
                  resort: resort,
                  onTapHaptic: widget.controller.triggerTapFeedback,
                ),
                const SizedBox(height: 22),
                _sectionHeader(context, 'ÚLTIMA NEVADA', _formatLastSnowfallDate(ls.daysAgo)),
                Container(
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: p.borderStrong),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '+${ls.newSnowCm} cm',
                                style: monoStyle(context, size: 32, weight: FontWeight.w700),
                              ),
                              Text(
                                'Nieve nueva acumulada',
                                style: TextStyle(fontSize: 12, color: p.textSecondary),
                              ),
                            ],
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                '${ls.durationHours} h de nevada',
                                style: monoStyle(context, size: 11, color: p.textSecondary),
                              ),
                              Text(
                                _formatLastSnowfallDate(ls.daysAgo),
                                style: monoStyle(context, size: 11, color: p.textMuted),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: p.bg,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: p.border),
                        ),
                        child: Column(
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Salto de espesor en pistas',
                                  style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                                ),
                                Text(
                                  '${ls.depthBeforeCm} cm → ${ls.depthAfterCm} cm',
                                  style: monoStyle(context, size: 12.5, weight: FontWeight.w700),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(99),
                              child: SizedBox(
                                height: 8,
                                child: LayoutBuilder(
                                  builder: (context, c) => Stack(
                                    children: [
                                      Container(color: p.surface3),
                                      Positioned(
                                        left: 0,
                                        top: 0,
                                        bottom: 0,
                                        width: c.maxWidth * beforeFrac,
                                        child: Container(color: p.textMuted),
                                      ),
                                      Positioned(
                                        left: c.maxWidth * beforeFrac,
                                        top: 0,
                                        bottom: 0,
                                        width: c.maxWidth * gainFrac,
                                        child: Container(color: p.accent),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _gainTile(
                              context,
                              delta: '+${ls.pistesGained} pistas',
                              label: 'Nuevas pistas abiertas',
                              range: '${ls.pistesBefore} → ${ls.pistesAfter} pistas',
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _gainTile(
                              context,
                              delta: '+${_formatKm(ls.kmGained)} km',
                              label: 'Más km esquiables',
                              range: '${_formatKm(ls.kmBefore)} → ${_formatKm(ls.kmAfter)} km',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            ls.resultingQuality,
                            style: monoStyle(context, size: 11, color: p.textSecondary),
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: p.textPrimary,
                              side: BorderSide(color: p.borderStrong),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: () {
                              final d = DateTime.now().subtract(Duration(days: ls.daysAgo));
                              _webcamKey.currentState?.jumpToDateTime(d, ls.peakHour);
                              final ctx = _webcamSectionKey.currentContext;
                              if (ctx != null) {
                                Scrollable.ensureVisible(
                                  ctx,
                                  duration: const Duration(milliseconds: 350),
                                  curve: Curves.easeOutCubic,
                                );
                              }
                            },
                            icon: const Icon(Icons.videocam_outlined, size: 15),
                            label: const Text('Ver en webcam', style: TextStyle(fontSize: 12)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 22),
                _sectionHeader(context, 'GRÁFICA DE EVOLUCIÓN (30 DÍAS)', 'Espesor · Km · Pistas'),
                HistoryChart(
                  resort: resort,
                  onTapHaptic: widget.controller.triggerTapFeedback,
                ),
                const SizedBox(height: 22),
                _sectionHeader(context, 'PREVISIÓN PRÓXIMOS 7 DÍAS', 'Mín / Máx °C'),
                Container(
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: p.border),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                        color: p.surface2,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Acumulado previsto · 48 h: +${resort.forecastNext48hCm} cm',
                              style: TextStyle(fontSize: 12, color: p.textSecondary),
                            ),
                            Text(
                              '+${resort.forecastNext7dCm} cm (7d)',
                              style: monoStyle(context, size: 12.5, weight: FontWeight.w700),
                            ),
                          ],
                        ),
                      ),
                      for (int i = 0; i < resort.forecast.length; i++) ...[
                        if (i > 0) Divider(height: 1, color: p.border),
                        _forecastRow(
                          context,
                          resort.forecast[i],
                          maxDaySnow: maxDaySnow,
                          weekMinT: weekMinT,
                          weekSpan: weekSpan,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _headerActionBtn(
    BuildContext context, {
    required bool active,
    bool dimmed = false,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final p = context.cota;
    final bg = active ? (dimmed ? p.surface3 : p.accent) : p.surface;
    final fg = active ? (dimmed ? p.textSecondary : p.accentInk) : p.textSecondary;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: active ? bg : p.border),
            ),
            child: Icon(icon, size: 18, color: fg),
          ),
        ),
      ),
    );
  }

  Widget _sectionHeader(BuildContext context, String title, String meta) {
    final p = context.cota;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.1,
              color: p.textSecondary,
            ),
          ),
          Text(meta, style: monoStyle(context, size: 10.5, color: p.textMuted)),
        ],
      ),
    );
  }

  Widget _statCard(
    BuildContext context, {
    required String label,
    required String big,
    required String denom,
    double? progress,
    required String footLeft,
    required String footRight,
  }) {
    final p = context.cota;
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelSmall),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(big, style: monoStyle(context, size: 22, weight: FontWeight.w700)),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  denom,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(context, size: 11.5, color: p.textMuted),
                ),
              ),
            ],
          ),
          if (progress != null) ...[
            const SizedBox(height: 9),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 4,
                backgroundColor: p.surface3,
                valueColor: AlwaysStoppedAnimation(p.accent),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  footLeft,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: p.textSecondary),
                ),
              ),
              Text(footRight, style: monoStyle(context, size: 11, color: p.textSecondary)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pisteTier(String label, Color dot, List<int> counts) {
    final p = context.cota;
    return Column(
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(fontSize: 10.5, color: p.textMuted)),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          '${counts[0]}/${counts[1]}',
          style: monoStyle(context, size: 12, weight: FontWeight.w600),
        ),
      ],
    );
  }

  Widget _gainTile(
    BuildContext context, {
    required String delta,
    required String label,
    required String range,
  }) {
    final p = context.cota;
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(delta, style: monoStyle(context, size: 17, weight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(fontSize: 11, color: p.textSecondary)),
          const SizedBox(height: 3),
          Text(range, style: monoStyle(context, size: 10, color: p.textMuted)),
        ],
      ),
    );
  }

  Widget _forecastRow(
    BuildContext context,
    ForecastDay day, {
    required int maxDaySnow,
    required int weekMinT,
    required int weekSpan,
  }) {
    final p = context.cota;
    final (dayName, dateLabel) = _forecastDayLabels(day);
    final snowFrac = day.snowCm > 0 ? (day.snowCm / maxDaySnow).clamp(0.08, 1.0) : 0.0;
    final leftFrac = ((day.tempMin - weekMinT) / weekSpan).clamp(0.0, 0.85);
    final widthFrac = ((day.tempMax - day.tempMin) / weekSpan).clamp(0.14, 1.0 - leftFrac);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        children: [
          SizedBox(
            width: 64,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  dayName,
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.textPrimary),
                ),
                Text(dateLabel, style: monoStyle(context, size: 10, color: p.textMuted)),
              ],
            ),
          ),
          Icon(_condIcon(day.condition), size: 17, color: p.textPrimary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      day.snowCm > 0 ? '+${day.snowCm} cm' : '0 cm',
                      style: monoStyle(
                        context,
                        size: 12,
                        weight: day.snowCm > 0 ? FontWeight.w700 : FontWeight.w400,
                        color: day.snowCm > 0 ? p.textPrimary : p.textMuted,
                      ),
                    ),
                    Text(
                      '${day.probSnow}% · ${day.snowline} m',
                      style: monoStyle(context, size: 10, color: p.textMuted),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: snowFrac,
                    minHeight: 4,
                    backgroundColor: p.surface3,
                    valueColor: AlwaysStoppedAnimation(p.accent),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          SizedBox(
            width: 72,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text('${day.tempMin}°', style: monoStyle(context, size: 12, color: p.textMuted)),
                    const SizedBox(width: 7),
                    Text('${day.tempMax}°', style: monoStyle(context, size: 12, weight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: SizedBox(
                    width: 64,
                    height: 3.5,
                    child: LayoutBuilder(
                      builder: (context, c) => Stack(
                        children: [
                          Container(color: p.surface3),
                          Positioned(
                            left: c.maxWidth * leftFrac,
                            top: 0,
                            bottom: 0,
                            width: c.maxWidth * widthFrac,
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [p.textMuted, p.accent],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
