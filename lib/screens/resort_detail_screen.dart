import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/history_chart.dart';
import '../widgets/interactive_webcam.dart';
import '../widgets/resort_logo.dart';
import '../widgets/road_status_card.dart';
import '../widgets/share_report_sheet.dart';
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
  final ScrollController _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    // Fetch live exact per-color pistes breakdown (Verdes/Azules/Rojas/Negras),
    // avalanche danger, and real 30-day Open-Meteo snow depth history for this resort.
    widget.controller.refreshResortDetail(widget.resortId);
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _openShareSheet(Resort resort) {
    widget.controller.triggerTapFeedback();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ShareReportSheet(
        resort: resort,
        onTapHaptic: widget.controller.triggerTapFeedback,
      ),
    );
  }

  String _formatKm(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  String _formatLastSnowfallDate(int daysAgo) {
    if (daysAgo <= 0) return 'Hoy';
    final d = DateTime.now().subtract(Duration(days: daysAgo));
    const months = [
      'Ene', 'Feb', 'Mar', 'Abr', 'May', 'Jun',
      'Jul', 'Ago', 'Sep', 'Oct', 'Nov', 'Dic',
    ];
    return daysAgo == 1
        ? 'Ayer · ${d.day} ${months[d.month - 1]}'
        : '${d.day} ${months[d.month - 1]}';
  }

  (String, String) _forecastDayLabels(ForecastDay day) {
    final d = day.dateIso != null
        ? (DateTime.tryParse('${day.dateIso}T12:00:00') ??
            DateTime.now().add(Duration(days: day.offsetDays)))
        : DateTime.now().add(Duration(days: day.offsetDays));
    const days = ['Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb', 'Dom'];
    const months = [
      'Ene', 'Feb', 'Mar', 'Abr', 'May', 'Jun',
      'Jul', 'Ago', 'Sep', 'Oct', 'Nov', 'Dic',
    ];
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
        final isOpen = resort.status.toLowerCase() != 'cerrada';

        final kmPct = resort.kmTotal > 0 ? (resort.kmOpen / resort.kmTotal).clamp(0.0, 1.0) : 0.0;
        final pistesPct = resort.pistesTotal > 0
            ? (resort.pistesOpen / resort.pistesTotal).clamp(0.0, 1.0)
            : 0.0;

        final ls = resort.lastSnowfall;
        final maxBar = math.max(ls.depthAfterCm, 50);
        final beforeFrac = (ls.depthBeforeCm / maxBar).clamp(0.0, 1.0);
        final gainFrac =
            ((ls.depthAfterCm - ls.depthBeforeCm) / maxBar).clamp(0.04, 1.0 - beforeFrac);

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
                active: false,
                icon: Icons.ios_share_rounded,
                tooltip: 'Compartir parte',
                onTap: () => _openShareSheet(resort),
              ),
              const SizedBox(width: 6),
              _headerActionBtn(
                context,
                active: isSub,
                dimmed: isSub && !globalNotif,
                icon: isSub
                    ? Icons.notifications_active_rounded
                    : Icons.notifications_off_outlined,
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
            onRefresh: () async {
              await widget.controller.syncNow();
              await widget.controller.refreshResortDetail(resort.id, forceRefresh: true);
            },
            child: SingleChildScrollView(
              controller: _scrollCtrl,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 36),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ResortLogo(resort: resort, size: 58, borderRadius: 15),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                '${resort.country.toUpperCase()} · ${resort.elevationMin}–${resort.elevationMax} m',
                                style: monoStyle(
                                  context,
                                  size: 10,
                                  color: p.textMuted,
                                  letterSpacing: 0.6,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: isOpen ? p.accent : p.surface2,
                                  borderRadius: BorderRadius.circular(99),
                                  border: Border.all(
                                    color: isOpen ? p.accent : p.borderStrong,
                                  ),
                                ),
                                child: Text(
                                  isOpen ? 'ABIERTA' : 'CERRADA',
                                  style: monoStyle(
                                    context,
                                    size: 8.5,
                                    weight: FontWeight.w700,
                                    color: isOpen ? p.accentInk : p.textMuted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            resort.name,
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            resort.location,
                            style: TextStyle(fontSize: 13, color: p.textSecondary),
                          ),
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
                      children: [
                        Icon(Icons.ac_unit_rounded, size: 15, color: p.accentInk),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Nevando ahora · ~${resort.currentSnowRateCmH.toStringAsFixed(1)} cm/h',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: p.accentInk,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Cota ${resort.temp.snowline} m',
                          style: monoStyle(
                            context,
                            size: 11,
                            weight: FontWeight.w700,
                            color: p.accentInk,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                // Responsive Temperature Hero Card (never overflows on 360dp screens)
                Container(
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: p.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Text(
                            '${resort.temp.current}°',
                            style: monoStyle(context, size: 40, weight: FontWeight.w500),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Actual · cota ${resort.elevationMid} m',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: p.textSecondary),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Sensación ${resort.temp.feelsLike}°',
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
                                'Máx ${resort.temp.max}°',
                                style: monoStyle(context, size: 12.5, weight: FontWeight.w700),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Mín ${resort.temp.min}°',
                                style: monoStyle(context, size: 12.5, color: p.textSecondary),
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Divider(height: 1, color: p.border),
                      const SizedBox(height: 9),
                      Wrap(
                        spacing: 14,
                        runSpacing: 4,
                        children: [
                          _tempChip(context, Icons.air_rounded, 'Viento ${resort.temp.windKmh} km/h'),
                          _tempChip(
                            context,
                            Icons.height_rounded,
                            'Cota nieve ${resort.temp.snowline} m',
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
                        label: 'PREVISIÓN 7 DÍAS',
                        big: '+${resort.forecastNext7dCm}',
                        denom: 'cm',
                        footLeft: 'Próx. 48 h',
                        footRight: '+${resort.forecastNext48hCm} cm',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: p.border),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: _pisteTier(
                          'Verdes',
                          const Color(0xFF34D399),
                          resort.pistesBreakdown.green,
                        ),
                      ),
                      Expanded(
                        child: _pisteTier(
                          'Azules',
                          const Color(0xFF60A5FA),
                          resort.pistesBreakdown.blue,
                        ),
                      ),
                      Expanded(
                        child: _pisteTier(
                          'Rojas',
                          const Color(0xFFF87171),
                          resort.pistesBreakdown.red,
                        ),
                      ),
                      Expanded(
                        child: _pisteTier(
                          'Negras',
                          p.textPrimary,
                          resort.pistesBreakdown.black,
                        ),
                      ),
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
                  'MAPA 3D · PISTAS Y SERVICIOS',
                  'Satélite · Relieve',
                ),
                SkiMap3D(
                  resort: resort,
                  onTapHaptic: widget.controller.triggerTapFeedback,
                ),
                const SizedBox(height: 22),
                Container(
                  key: _webcamSectionKey,
                  child: _sectionHeader(context, 'WEBCAMS EN DIRECTO', 'Foto real · Archivo'),
                ),
                InteractiveWebcam(
                  key: _webcamKey,
                  resort: resort,
                  infonieveService: widget.controller.infonieveService,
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
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '+${ls.newSnowCm} cm',
                                  style: monoStyle(context, size: 30, weight: FontWeight.w700),
                                ),
                                Text(
                                  'Nieve nueva acumulada',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: p.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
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
                              children: [
                                Expanded(
                                  child: Text(
                                    'Salto de espesor en pistas',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${ls.depthBeforeCm} → ${ls.depthAfterCm} cm',
                                  style: monoStyle(context, size: 12, weight: FontWeight.w700),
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
                        children: [
                          Expanded(
                            child: Text(
                              ls.resultingQuality,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: monoStyle(context, size: 11, color: p.textSecondary),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: p.textPrimary,
                              side: BorderSide(color: p.borderStrong),
                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () {
                              final d = DateTime.now().subtract(Duration(days: ls.daysAgo));
                              _webcamKey.currentState?.jumpToDateTime(d, 13);
                              final ctx = _webcamSectionKey.currentContext;
                              if (ctx != null) {
                                Scrollable.ensureVisible(
                                  ctx,
                                  alignment: 0.05,
                                  duration: const Duration(milliseconds: 420),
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
                _sectionHeader(context, 'EVOLUCIÓN (30 DÍAS)', 'Espesor · Km · Pistas'),
                HistoryChart(
                  resort: resort,
                  onTapHaptic: widget.controller.triggerTapFeedback,
                ),
                const SizedBox(height: 22),
                _sectionHeader(context, 'PREVISIÓN 7 DÍAS', 'Mín / Máx °C'),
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
                          children: [
                            Expanded(
                              child: Text(
                                'Previsto 48 h: +${resort.forecastNext48hCm} cm',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: p.textSecondary),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '+${resort.forecastNext7dCm} cm (7d)',
                              style: monoStyle(context, size: 12, weight: FontWeight.w700),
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
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: p.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'FUENTES DE DATOS',
                        style: monoStyle(context, size: 9.5, weight: FontWeight.w700, color: p.textMuted),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        resort.hasLiveSnowReport
                            ? 'Parte oficial: Infonieve (${resort.reportDateLabel ?? 'hoy'}) · Desglose colores: ${resort.hasRealBreakdown ? 'oficial' : 'sincronizado'} · Meteo y gráfica 30d: Open-Meteo'
                            : 'Meteo y nieve 30d: Open-Meteo (ECMWF/ICON) · Parte oficial sin cobertura para esta estación',
                        style: TextStyle(fontSize: 11, color: p.textSecondary, height: 1.35),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            ),
          ),
        );
      },
    );
  }

  Widget _tempChip(BuildContext context, IconData icon, String label) {
    final p = context.cota;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: p.textMuted),
        const SizedBox(width: 5),
        Text(label, style: monoStyle(context, size: 10.5, color: p.textSecondary)),
      ],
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
        children: [
          Expanded(
            flex: 3,
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.0,
                color: p.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            flex: 2,
            child: Text(
              meta,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: monoStyle(context, size: 10, color: p.textMuted),
            ),
          ),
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
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall,
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(big, style: monoStyle(context, size: 21, weight: FontWeight.w700)),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  denom,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(context, size: 11, color: p.textMuted),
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
            children: [
              Expanded(
                child: Text(
                  footLeft,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: p.textSecondary),
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  footRight,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: monoStyle(context, size: 10.5, color: p.textSecondary),
                ),
              ),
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
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: p.textMuted),
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          '${counts[0]}/${counts[1]}',
          style: monoStyle(context, size: 11.5, weight: FontWeight.w600),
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
          Text(
            delta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: monoStyle(context, size: 16, weight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10.5, color: p.textSecondary),
          ),
          const SizedBox(height: 3),
          Text(
            range,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: monoStyle(context, size: 9.5, color: p.textMuted),
          ),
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
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      child: Row(
        children: [
          SizedBox(
            width: 58,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  dayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.textPrimary),
                ),
                Text(
                  dateLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(context, size: 9.5, color: p.textMuted),
                ),
              ],
            ),
          ),
          Icon(_condIcon(day.condition), size: 16, color: p.textPrimary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      day.snowCm > 0 ? '+${day.snowCm} cm' : '0 cm',
                      style: monoStyle(
                        context,
                        size: 11.5,
                        weight: day.snowCm > 0 ? FontWeight.w700 : FontWeight.w400,
                        color: day.snowCm > 0 ? p.textPrimary : p.textMuted,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '${day.probSnow}% · ${day.snowline}m',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: monoStyle(context, size: 9.5, color: p.textMuted),
                      ),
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
          const SizedBox(width: 10),
          SizedBox(
            width: 66,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text('${day.tempMin}°', style: monoStyle(context, size: 11.5, color: p.textMuted)),
                      const SizedBox(width: 6),
                      Text(
                        '${day.tempMax}°',
                        style: monoStyle(context, size: 11.5, weight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: SizedBox(
                    width: 60,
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
