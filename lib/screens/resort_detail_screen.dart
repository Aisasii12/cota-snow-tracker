import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/resort.dart';
import '../services/app_controller.dart';
import '../services/forfait_service.dart';
import '../theme/app_theme.dart';
import '../widgets/elevation_weather_card.dart';
import '../widgets/history_chart.dart';
import '../widgets/interactive_webcam.dart';
import '../widgets/resort_logo.dart';
import '../widgets/road_status_card.dart';
import '../widgets/share_report_sheet.dart';
import '../widgets/ski_map_3d.dart';
import '../widgets/snowfall_ambient.dart';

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
  final GlobalKey _weatherSectionKey = GlobalKey();
  final GlobalKey<SkiMap3DState> _mapKey = GlobalKey<SkiMap3DState>();
  final GlobalKey _mapSectionKey = GlobalKey();
  final ScrollController _scrollCtrl = ScrollController();

  bool _showAppBarTitle = false;
  bool _showHistory30d = false;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    // Fetch live exact per-color pistes breakdown (Verdes/Azules/Rojas/Negras),
    // avalanche danger, and real 30-day Open-Meteo snow depth history for this resort.
    widget.controller.refreshResortDetail(widget.resortId);
    _refreshDynamicForfait();
  }
  
  Future<void> _refreshDynamicForfait() async {
    final updated = await ForfaitService.instance
        .refreshLiveResortForfait(widget.resortId);
    if (updated && mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    final shouldShow = _scrollCtrl.hasClients && _scrollCtrl.offset > 56;
    if (shouldShow != _showAppBarTitle) {
      setState(() => _showAppBarTitle = shouldShow);
    }
  }

  void _scrollToSection(GlobalKey key) {
    final ctx = key.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.05,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _openMapFilteredOpen() {
    widget.controller.triggerTapFeedback();
    _mapKey.currentState?.filterOpenPistesAndLifts();
    _scrollToSection(_mapSectionKey);
  }

  Future<void> _openForfaitBuyPage(Resort resort, ForfaitQuote quote) async {
    widget.controller.triggerTapFeedback();
    final uri = widget.controller.forfaitBuyUriForResort(resort);
    if (uri == null) return;

    final now = DateTime.now();
    final todayStr =
        '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
    final tierText = quote.userAge != null
        ? '${quote.tierLabel} (${quote.userAge} años)'
        : quote.tierLabel;
    final p = context.cota;
    final snackMsg = quote.isOffSeasonStandard
        ? 'Web oficial · $tierText (fuera de temporada)'
        : 'Compra 1 día · $tierText · $todayStr';

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 3),
          behavior: SnackBarBehavior.floating,
          backgroundColor: p.surface2,
          content: Text(
            snackMsg,
            style: TextStyle(color: p.textPrimary, fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        ),
      );

    try {
      final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched) {
        await launchUrl(uri, mode: LaunchMode.platformDefault);
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: p.surface2,
            content: Text(
              'No se pudo abrir el navegador para ${resort.name}.',
              style: TextStyle(color: p.textPrimary, fontSize: 12.5),
            ),
          ),
        );
    }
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

  bool _isSnowfallOngoing(Resort resort, LastSnowfall ls) {
    if (!resort.isSnowingNow) return false;
    final endRaw = ls.endTimeIso;
    if (endRaw == null || !endRaw.contains('T')) return false;
    final eDt = DateTime.tryParse(endRaw);
    if (eDt == null) return false;
    return DateTime.now().difference(eDt).inMinutes <= 90;
  }

  String _formatLastSnowfallInterval(Resort resort, LastSnowfall ls) {
    const monthsLower = [
      'ene', 'feb', 'mar', 'abr', 'may', 'jun',
      'jul', 'ago', 'sep', 'oct', 'nov', 'dic',
    ];
    String fmtDate(DateTime d) => '${d.day} ${monthsLower[d.month - 1]}';
    String fmtHm(DateTime d) =>
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

    final ongoing = _isSnowfallOngoing(resort, ls);
    final startRaw = ls.startTimeIso;
    final endRaw = ls.endTimeIso;
    if (startRaw != null && endRaw != null) {
      final hasTime = startRaw.contains('T') && endRaw.contains('T');
      final sDt = DateTime.tryParse(startRaw);
      final eDt = DateTime.tryParse(endRaw);
      if (sDt != null && eDt != null) {
        final sameDay = sDt.year == eDt.year && sDt.month == eDt.month && sDt.day == eDt.day;
        if (hasTime) {
          if (ongoing) {
            final now = DateTime.now();
            final startedToday =
                sDt.year == now.year && sDt.month == now.month && sDt.day == now.day;
            if (startedToday) {
              return 'Hoy desde las ${fmtHm(sDt)} · En curso';
            }
            return 'Desde el ${fmtDate(sDt)} ${fmtHm(sDt)} · En curso';
          }
          if (sameDay) {
            return '${fmtDate(sDt)}, de ${fmtHm(sDt)} a ${fmtHm(eDt)}';
          }
          return 'Del ${fmtDate(sDt)} ${fmtHm(sDt)} al ${fmtDate(eDt)} ${fmtHm(eDt)}';
        }
        if (sameDay) {
          return '${fmtDate(sDt)} · aprox. ${ls.durationHours} h';
        }
        return 'Del ${fmtDate(sDt)} al ${fmtDate(eDt)}';
      }
    }

    final endDay = DateTime.now().subtract(Duration(days: ls.effectiveDaysAgo));
    return '${fmtDate(endDay)} · aprox. ${ls.durationHours} h';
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
        final isOpen = resort.isOpenStatus;
        const openGreen = Color(0xFF22C55E);
        const closedRed = Color(0xFFEF4444);
        final statusTone = isOpen ? openGreen : closedRed;

        final kmPct = (resort.kmOpenAvailable && resort.kmTotal > 0)
            ? (resort.kmOpen / resort.kmTotal).clamp(0.0, 1.0)
            : 0.0;
        final pistesPct = resort.pistesTotal > 0
            ? (resort.pistesOpen / resort.pistesTotal).clamp(0.0, 1.0)
            : 0.0;
        final liftsPct = resort.liftsTotal > 0
            ? (resort.liftsOpen / resort.liftsTotal).clamp(0.0, 1.0)
            : 0.0;

        final forfaitQuote = widget.controller.forfaitForResort(resort);
        final ls = resort.lastSnowfall;
        final isOngoingStorm = _isSnowfallOngoing(resort, ls);
        final shownDepthAfter = math.max(ls.depthAfterCm, ls.newSnowCm);
        final shownDepthBefore = math.max(0, shownDepthAfter - ls.newSnowCm);
        final maxBar = math.max(shownDepthAfter, 50);
        final beforeFrac = (shownDepthBefore / maxBar).clamp(0.0, 1.0);
        final rawGainFrac =
            ((shownDepthAfter - shownDepthBefore) / maxBar).clamp(0.0, 1.0 - beforeFrac);
        final gainFrac = shownDepthAfter > shownDepthBefore
            ? math.min(1.0 - beforeFrac, math.max(0.04, rawGainFrac))
            : 0.0;

        final gainTiles = <Widget>[
          if (ls.pistesGained > 0)
            Expanded(
              child: _gainTile(
                context,
                delta: '+${ls.pistesGained} pistas',
                label: 'Nuevas pistas abiertas',
                range: '${ls.pistesBefore} → ${ls.pistesAfter} pistas',
              ),
            ),
          if (resort.kmOpenAvailable && ls.kmGained > 0)
            Expanded(
              child: _gainTile(
                context,
                delta: '+${_formatKm(ls.kmGained)} km',
                label: 'Más km esquiables',
                range: '${_formatKm(ls.kmBefore)} → ${_formatKm(ls.kmAfter)} km',
              ),
            ),
        ];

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
        final hasOfficialTraffic = resort.roads.any((r) => r.isLiveOfficial);

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: AnimatedOpacity(
              duration: const Duration(milliseconds: 160),
              opacity: _showAppBarTitle ? 1.0 : 0.0,
              child: Text(
                resort.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: p.textPrimary),
              ),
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
          body: Stack(
            children: [
              RefreshIndicator(
                color: p.accent,
                backgroundColor: p.surface,
                onRefresh: () async {
                  await widget.controller.refreshResortDetail(resort.id, forceRefresh: true);
                  await widget.controller.syncNow();
                },
                child: SingleChildScrollView(
                  controller: _scrollCtrl,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 36),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Cabecera principal de la estación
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
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: statusTone.withValues(alpha: p.isDark ? 0.16 : 0.12),
                                        borderRadius: BorderRadius.circular(99),
                                        border: Border.all(
                                          color: statusTone.withValues(alpha: 0.55),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Container(
                                            width: 5.5,
                                            height: 5.5,
                                            decoration: BoxDecoration(
                                              color: statusTone,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            resort.statusBadgeLabel,
                                            style: monoStyle(
                                              context,
                                              size: 8.5,
                                              weight: FontWeight.w700,
                                              color: isOpen
                                                  ? (p.isDark
                                                      ? const Color(0xFF4ADE80)
                                                      : const Color(0xFF15803D))
                                                  : (p.isDark
                                                      ? const Color(0xFFF87171)
                                                      : const Color(0xFFB91C1C)),
                                            ),
                                          ),
                                        ],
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
                      const SizedBox(height: 12),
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
                        const SizedBox(height: 10),
                      ],

                      // 1. ESPESOR DE NIEVE + COTA DE NIEVE
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                        decoration: BoxDecoration(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(15),
                          border: Border.all(color: p.border),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'ESPESOR NIEVE',
                                    style: Theme.of(context).textTheme.labelSmall,
                                  ),
                                  const SizedBox(height: 3),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.baseline,
                                      textBaseline: TextBaseline.alphabetic,
                                      children: [
                                        Text(
                                          '${resort.snowDepthMax}',
                                          style: monoStyle(context, size: 24, weight: FontWeight.w700),
                                        ),
                                        const SizedBox(width: 5),
                                        Text(
                                          'cm máx',
                                          style: monoStyle(context, size: 11.5, color: p.textMuted),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.ac_unit_rounded, size: 12, color: p.textMuted),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          'Cota de nieve ${resort.temp.snowline} m',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: monoStyle(
                                            context,
                                            size: 10.5,
                                            color: p.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: p.surface2,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(color: p.border),
                                  ),
                                  child: Text(
                                    resort.snowQuality,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: monoStyle(
                                      context,
                                      size: 10,
                                      weight: FontWeight.w600,
                                      color: p.textPrimary,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 5),
                                Text(
                                  'Mín. ${resort.snowDepthMin} cm',
                                  style: monoStyle(context, size: 11, color: p.textSecondary),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      // 1B. TIEMPO HOY (TEMPERATURA Y VIENTO) -> SALTA A PREVISIÓN 24 H
                      Material(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(15),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(15),
                          onTap: () {
                            widget.controller.triggerTapFeedback();
                            _scrollToSection(_weatherSectionKey);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(15),
                              border: Border.all(color: p.border),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'TIEMPO HOY',
                                        style: Theme.of(context).textTheme.labelSmall,
                                      ),
                                      const SizedBox(height: 3),
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        alignment: Alignment.centerLeft,
                                        child: Row(
                                          crossAxisAlignment: CrossAxisAlignment.baseline,
                                          textBaseline: TextBaseline.alphabetic,
                                          children: [
                                            Text(
                                              '${resort.temp.current}°',
                                              style: monoStyle(
                                                context,
                                                size: 24,
                                                weight: FontWeight.w700,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              'Sens. ${resort.temp.feelsLike}°',
                                              style: monoStyle(
                                                context,
                                                size: 11.5,
                                                color: p.textMuted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 5),
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.air_rounded, size: 12, color: p.textMuted),
                                          const SizedBox(width: 4),
                                          Flexible(
                                            child: Text(
                                              'Viento ${resort.temp.windKmh} km/h',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: monoStyle(
                                                context,
                                                size: 10.5,
                                                color: p.textSecondary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: p.surface2,
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(color: p.border),
                                      ),
                                      child: Text(
                                        '${resort.temp.min}° / ${resort.temp.max}°',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: monoStyle(
                                          context,
                                          size: 10,
                                          weight: FontWeight.w600,
                                          color: p.textPrimary,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 5),
                                    Text(
                                      'Previsión 24 h ↓',
                                      style: monoStyle(
                                        context,
                                        size: 10.5,
                                        color: p.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),

                      // 2. LOS 4 RECUADROS (KM · PISTAS · REMONTES · TIEMPO HOY)
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: _statCard(
                                context,
                                label: 'KM ESQUIABLES',
                                onTap: _openMapFilteredOpen,
                                big: resort.kmOpenAvailable
                                    ? '${resort.kmOpenEstimated ? '~' : ''}${_formatKm(resort.kmOpen)}'
                                    : '—',
                                denom: '/ ${_formatKm(resort.kmTotal)} km',
                                progress: resort.kmOpenAvailable ? kmPct : null,
                                footLeft: resort.kmOpenAvailable
                                    ? (resort.kmOpenEstimated ? 'Est. por pistas' : 'Abiertos')
                                    : 'Sin datos',
                                footRight:
                                    resort.kmOpenAvailable ? '${(kmPct * 100).round()}%' : '—',
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: _statCard(
                                context,
                                label: 'PISTAS ABIERTAS',
                                onTap: _openMapFilteredOpen,
                                big: '${resort.pistesOpen}',
                                denom: '/ ${resort.pistesTotal}',
                                progress: pistesPct,
                                footLeft: 'Abiertas',
                                footRight: '${(pistesPct * 100).round()}%',
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: _statCard(
                                context,
                                label: 'REMONTES ABIERTOS',
                                onTap: _openMapFilteredOpen,
                                big: resort.liftsTotal > 0 ? '${resort.liftsOpen}' : '—',
                                denom: resort.liftsTotal > 0 ? '/ ${resort.liftsTotal}' : '',
                                progress: resort.liftsTotal > 0 ? liftsPct : null,
                                footLeft: resort.liftsTotal > 0 ? 'Abiertos' : 'Dominio nórdico',
                                footRight:
                                    resort.liftsTotal > 0 ? '${(liftsPct * 100).round()}%' : '—',
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: _statCard(
                                context,
                                label: forfaitQuote != null
                                    ? 'FORFAIT · ${forfaitQuote.tierLabel.toUpperCase()}'
                                    : 'FORFAIT 1 DÍA',
                                onTap: forfaitQuote != null
                                    ? () => _openForfaitBuyPage(resort, forfaitQuote)
                                    : null,
                                big: forfaitQuote != null
                                    ? ForfaitService.formatEuroCompact(forfaitQuote.priceNoCard)
                                    : '—',
                                denom: forfaitQuote != null
                                    ? (forfaitQuote.hasCardFee ? 'sin tarj.' : '1 día')
                                    : '',
                                footLeft: forfaitQuote != null
                                    ? (forfaitQuote.hasCardFee
                                        ? 'Tarj. ${ForfaitService.formatEuroCompact(forfaitQuote.priceWithCard)}'
                                        : 'Sin tarjeta')
                                    : 'Sin tarifa',
                                footRight: forfaitQuote != null
                                    ? (forfaitQuote.isOffSeasonStandard
                                        ? 'Temp. ant.'
                                        : '${forfaitQuote.isLiveDaily ? (forfaitQuote.isForTomorrow ? 'Mañ. · ' : 'Hoy · ') : ''}${forfaitQuote.insuranceIncludedInPass ? 'Seg. incl.' : (forfaitQuote.insuranceRequested && forfaitQuote.insurancePrice > 0 ? 'Con seg.' : 'Sin seg.')}')
                                    : '—',
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),

                      // 3. COLORES DE PISTAS ABIERTAS -> SALTA AL MAPA 3D FILTRADO EN ABIERTOS
                      Material(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          onTap: _openMapFilteredOpen,
                          borderRadius: BorderRadius.circular(14),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            decoration: BoxDecoration(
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
                                    const Color(0xFF09090B),
                                    resort.pistesBreakdown.black,
                                    outlinedOnDark: true,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),

                      const SizedBox(height: 22),

                      // 4. CARRETERAS Y ACCESOS
                      _sectionHeader(
                        context,
                        'CARRETERAS Y ACCESOS',
                        resort.roads.any((r) => r.isLiveOfficial)
                            ? '${resort.roads.firstWhere((r) => r.isLiveOfficial).source.toUpperCase()} oficial'
                            : 'Estimado meteo',
                      ),
                      RoadStatusCard(
                        roads: resort.roads,
                        lastSyncedAt: widget.controller.lastSyncedAt,
                      ),
                      const SizedBox(height: 22),

                      // 5. MAPA 3D
                      Container(
                        key: _mapSectionKey,
                        child: _sectionHeader(
                          context,
                          'MAPA 3D · PISTAS Y SERVICIOS',
                          'Satélite · Pistas y remontes',
                        ),
                      ),
                      SkiMap3D(
                        key: _mapKey,
                        resort: resort,
                        onTapHaptic: widget.controller.triggerTapFeedback,
                      ),
                      const SizedBox(height: 22),

                      // 6. WEBCAMS EN DIRECTO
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

                      // 7. PREVISIÓN 24 H (BASE · MEDIA · CIMA)
                      Container(
                        key: _weatherSectionKey,
                        child: _sectionHeader(context, 'PREVISIÓN 24 H', 'Base · Media · Cima'),
                      ),
                      ElevationWeatherCard(
                        resort: resort,
                        onTapHaptic: widget.controller.triggerTapFeedback,
                        onRetryHourly: () =>
                            widget.controller.refreshResortDetail(resort.id, forceRefresh: true),
                      ),
                      const SizedBox(height: 22),

                      // 8. PREVISIÓN 7 DÍAS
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
                                      'Previsto 24 h: +${resort.forecastNext24hCm} cm',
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
                      const SizedBox(height: 22),

                      // 9. ÚLTIMA NEVADA / NEVADA EN CURSO
                      _sectionHeader(
                        context,
                        isOngoingStorm ? 'NEVADA EN CURSO' : 'ÚLTIMA NEVADA',
                        isOngoingStorm
                            ? 'Nevando ahora'
                            : (!ls.isRealData && (resort.hasLiveWeather || resort.hasLiveSnowReport)
                                ? 'Sin registros'
                                : _formatLastSnowfallDate(ls.effectiveDaysAgo)),
                      ),
                      if (!ls.isRealData && (resort.hasLiveWeather || resort.hasLiveSnowReport))
                        Container(
                          padding: const EdgeInsets.all(15),
                          decoration: BoxDecoration(
                            color: p.surface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: p.border),
                          ),
                          child: Text(
                            'Sin nevadas significativas registradas recientemente.',
                            style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                          ),
                        )
                      else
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
                                        isOngoingStorm
                                            ? 'En curso'
                                            : _formatLastSnowfallDate(ls.effectiveDaysAgo),
                                        style: monoStyle(context, size: 11, color: p.textMuted),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: p.bg,
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(color: p.border),
                                ),
                                child: Row(
                                  children: [
                                    Icon(Icons.schedule_rounded, size: 13, color: p.textMuted),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        _formatLastSnowfallInterval(resort, ls),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: monoStyle(
                                          context,
                                          size: 11,
                                          weight: FontWeight.w600,
                                          color: p.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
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
                                          '$shownDepthBefore → $shownDepthAfter cm',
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
                              if (gainTiles.isNotEmpty) ...[
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    gainTiles.first,
                                    if (gainTiles.length > 1) ...[
                                      const SizedBox(width: 8),
                                      gainTiles[1],
                                    ],
                                  ],
                                ),
                              ],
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
                                      final d = DateTime.now()
                                          .subtract(Duration(days: ls.effectiveDaysAgo));
                                      _webcamKey.currentState?.jumpToDateTime(d, 13);
                                      _scrollToSection(_webcamSectionKey);
                                    },
                                    icon: const Icon(Icons.videocam_outlined, size: 15),
                                    label: const Text('Ver en webcam', style: TextStyle(fontSize: 12)),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 18),

                      // 10. EVOLUCIÓN (30 DÍAS) — PLEGABLE
                      Material(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () {
                            widget.controller.triggerTapFeedback();
                            setState(() => _showHistory30d = !_showHistory30d);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: p.border),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.show_chart_rounded, size: 17, color: p.textSecondary),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'EVOLUCIÓN (30 DÍAS)',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: 0.9,
                                          color: p.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 1),
                                      Text(
                                        'Espesor · Km · Pistas',
                                        style: monoStyle(context, size: 10, color: p.textMuted),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  _showHistory30d
                                      ? Icons.expand_less_rounded
                                      : Icons.expand_more_rounded,
                                  size: 20,
                                  color: p.textSecondary,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (_showHistory30d) ...[
                        const SizedBox(height: 10),
                        HistoryChart(
                          resort: resort,
                          onTapHaptic: widget.controller.triggerTapFeedback,
                        ),
                      ],
                      const SizedBox(height: 18),

                      // 11. FUENTES DE DATOS (PIE DISCRETO)
                      Divider(height: 1, color: p.border),
                      const SizedBox(height: 10),
                      Text(
                        resort.hasLiveSnowReport
                            ? 'Fuentes: Infonieve (${resort.reportDateLabel ?? 'hoy'}) · Colores: ${resort.hasRealBreakdown ? 'Oficial' : 'Sincronizado'} · Meteo y 30d: Open-Meteo · Tráfico: ${hasOfficialTraffic ? 'DGT/SCT oficial' : 'Estimado meteo'}'
                            : 'Fuentes: Open-Meteo (ECMWF/ICON) · Sin parte oficial Infonieve · Tráfico: ${hasOfficialTraffic ? 'DGT/SCT oficial' : 'Estimado meteo'}',
                        style: TextStyle(fontSize: 10.5, color: p.textMuted, height: 1.4),
                      ),
                    ],
                  ),
                ),
              ),
              if (resort.isSnowingNow)
                Positioned.fill(
                  child: SnowfallAmbient(
                    active: true,
                    flakeCount: 22,
                    seed: resort.id.hashCode + 17,
                    maxOpacity: p.isDark ? 0.22 : 0.26,
                    maxRadius: 2.1,
                  ),
                ),
            ],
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
          Expanded(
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
    VoidCallback? onTap,
  }) {
    final p = context.cota;
    final content = Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: onTap == null ? p.surface : null,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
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
              ] else
                const SizedBox(height: 13),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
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
          ),
        ],
      ),
    );

    if (onTap == null) return content;
    return Material(
      color: p.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: content,
      ),
    );
  }

  Widget _pisteTier(
    String label,
    Color dot,
    List<int> counts, {
    bool outlinedOnDark = false,
  }) {
    final p = context.cota;
    return Column(
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: dot,
                shape: BoxShape.circle,
                border: outlinedOnDark && p.isDark
                    ? Border.all(color: Colors.white.withValues(alpha: 0.78), width: 1.2)
                    : null,
              ),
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