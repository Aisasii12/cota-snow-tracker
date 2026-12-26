import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../services/native_bridge.dart';
import '../theme/app_theme.dart';
import 'resort_logo.dart';

enum _ShareCardFormat { post, story }

class ShareReportSheet extends StatefulWidget {
  final Resort resort;
  final VoidCallback? onTapHaptic;

  const ShareReportSheet({
    super.key,
    required this.resort,
    this.onTapHaptic,
  });

  /// Builds a concise, WhatsApp-ready text summary of the resort snow report.
  static String buildShareText(Resort r) {
    final kmOpen = !r.kmOpenAvailable
        ? '—'
        : '${r.kmOpenEstimated ? '~' : ''}${r.kmOpen == r.kmOpen.roundToDouble() ? r.kmOpen.toInt().toString() : r.kmOpen.toStringAsFixed(1)}';
    final kmTot = r.kmTotal == r.kmTotal.roundToDouble()
        ? r.kmTotal.toInt().toString()
        : r.kmTotal.toStringAsFixed(1);
    final statusStr = r.isSnowingNow
        ? 'Nevando ahora (~${r.currentSnowRateCmH.toStringAsFixed(1)} cm/h)'
        : r.status;
    final roadStr = switch (r.worstRoadStatus) {
      'closed' => 'Puerto cerrado',
      'chains' => 'Cadenas obligatorias',
      'caution' => 'Precaución hielo/nieve',
      _ => 'Accesos abiertos',
    };

    final liftsPart = r.liftsTotal > 0 ? ' · Remontes ${r.liftsOpen}/${r.liftsTotal}' : '';
    return 'COTA · ${r.name} (${r.location})\n'
        'Estado: $statusStr\n'
        'Espesor: ${r.snowDepthMin}–${r.snowDepthMax} cm (${r.snowQuality})\n'
        'Pistas: ${r.pistesOpen}/${r.pistesTotal} · $kmOpen/$kmTot km$liftsPart\n'
        'Temp: ${r.temp.current}°C · Viento ${r.temp.windKmh} km/h · Cota ${r.temp.snowline} m\n'
        'Previsión: +${r.forecastNext24hCm} cm (24 h) · +${r.forecastNext7dCm} cm (7 d)\n'
        'Carreteras: $roadStr';
  }

  @override
  State<ShareReportSheet> createState() => _ShareReportSheetState();
}

class _ShareReportSheetState extends State<ShareReportSheet> {
  final GlobalKey _cardKey = GlobalKey();
  _ShareCardFormat _format = _ShareCardFormat.post;
  late bool _cardDark;
  bool _initializedTheme = false;
  bool _isExporting = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initializedTheme) {
      _cardDark = Theme.of(context).brightness == Brightness.dark;
      _initializedTheme = true;
    }
  }

  String _formatKm(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  String _todayLabel() {
    final now = DateTime.now();
    const months = [
      'ENE', 'FEB', 'MAR', 'ABR', 'MAY', 'JUN',
      'JUL', 'AGO', 'SEP', 'OCT', 'NOV', 'DIC',
    ];
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    return '${now.day.toString().padLeft(2, '0')} ${months[now.month - 1]} · $hh:$mm';
  }

  String _roadLabel(String worst) {
    switch (worst) {
      case 'closed':
        return 'Puerto cerrado';
      case 'chains':
        return 'Cadenas obligatorias';
      case 'caution':
        return 'Precaución hielo';
      default:
        return 'Accesos abiertos';
    }
  }

  String _shortDayName(ForecastDay day) {
    final d = day.dateIso != null
        ? (DateTime.tryParse('${day.dateIso}T12:00:00') ??
            DateTime.now().add(Duration(days: day.offsetDays)))
        : DateTime.now().add(Duration(days: day.offsetDays));
    const days = ['L', 'M', 'X', 'J', 'V', 'S', 'D'];
    return days[(d.weekday - 1).clamp(0, 6)];
  }

  Future<void> _shareCardImage() async {
    if (_isExporting) return;
    widget.onTapHaptic?.call();
    setState(() => _isExporting = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      final boundary = _cardKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        _showFeedback('No se pudo generar la imagen.');
        return;
      }
      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) {
        _showFeedback('Error al codificar la imagen PNG.');
        return;
      }
      final pngBytes = byteData.buffer.asUint8List();
      final fmtTag = _format == _ShareCardFormat.story ? 'story' : 'parte';
      final ok = await NativeBridge.shareImage(
        pngBytes: pngBytes,
        fileName: 'cota-${widget.resort.id}-$fmtTag.png',
        caption: ShareReportSheet.buildShareText(widget.resort),
      );
      if (!ok && mounted) {
        await Clipboard.setData(ClipboardData(text: ShareReportSheet.buildShareText(widget.resort)));
        _showFeedback('Resumen copiado al portapapeles.');
      }
    } catch (_) {
      _showFeedback('No se pudo compartir la tarjeta.');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _copyTextSummary() async {
    widget.onTapHaptic?.call();
    await Clipboard.setData(ClipboardData(text: ShareReportSheet.buildShareText(widget.resort)));
    _showFeedback('Parte copiado para pegar en WhatsApp.');
  }

  void _showFeedback(String msg) {
    if (!mounted) return;
    final p = context.cota;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: p.accent,
          content: Text(msg, style: TextStyle(color: p.accentInk, fontWeight: FontWeight.w500)),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final isStory = _format == _ShareCardFormat.story;

    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.90),
      decoration: BoxDecoration(
        color: p.bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: p.borderStrong)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.only(top: 10, bottom: 6),
              decoration: BoxDecoration(
                color: p.surface3,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 12, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Compartir parte', style: Theme.of(context).textTheme.titleLarge),
                        const SizedBox(height: 2),
                        Text(
                          'Imagen lista para WhatsApp o Stories',
                          style: TextStyle(fontSize: 12, color: p.textMuted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, size: 20, color: p.textSecondary),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: _toggleChip(
                      label: 'Postal 4:5',
                      icon: Icons.crop_portrait_rounded,
                      active: !isStory,
                      onTap: () {
                        widget.onTapHaptic?.call();
                        setState(() => _format = _ShareCardFormat.post);
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: _toggleChip(
                      label: 'Story 9:16',
                      icon: Icons.smartphone_rounded,
                      active: isStory,
                      onTap: () {
                        widget.onTapHaptic?.call();
                        setState(() => _format = _ShareCardFormat.story);
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  _toggleChip(
                    label: _cardDark ? 'Oscuro' : 'Nieve',
                    icon: _cardDark ? Icons.dark_mode_outlined : Icons.light_mode_outlined,
                    active: false,
                    onTap: () {
                      widget.onTapHaptic?.call();
                      setState(() => _cardDark = !_cardDark);
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: MediaQuery(
                      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
                      child: RepaintBoundary(
                        key: _cardKey,
                        child: _buildExportableCard(
                          palette: _cardDark ? CotaPalette.dark : CotaPalette.light,
                          isStory: isStory,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: SizedBox(
                      height: 44,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: p.textPrimary,
                          side: BorderSide(color: p.borderStrong),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: _copyTextSummary,
                        icon: const Icon(Icons.copy_rounded, size: 15),
                        label: const Text(
                          'Texto',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: SizedBox(
                      height: 44,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: p.accentInk,
                          elevation: 0,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: _isExporting ? null : _shareCardImage,
                        icon: _isExporting
                            ? SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: p.accentInk,
                                ),
                              )
                            : const Icon(Icons.ios_share_rounded, size: 16),
                        label: Text(
                          _isExporting ? 'Generando…' : 'Compartir imagen',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toggleChip({
    required String label,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    final p = context.cota;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: active ? p.accent : p.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: active ? p.accent : p.borderStrong),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: active ? p.accentInk : p.textSecondary),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? p.accentInk : p.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExportableCard({required CotaPalette palette, required bool isStory}) {
    final r = widget.resort;
    final isOpen = r.isOpenStatus;
    final kmPct = r.kmTotal > 0 ? (r.kmOpen / r.kmTotal).clamp(0.0, 1.0) : 0.0;
    final pistesPct = r.pistesTotal > 0 ? (r.pistesOpen / r.pistesTotal).clamp(0.0, 1.0) : 0.0;
    final previewDays = r.forecast.take(5).toList();
    final maxDayCm = previewDays.isEmpty
        ? 10
        : math.max(10, previewDays.map((e) => e.snowCm).reduce(math.max));

    final cardW = isStory ? 320.0 : 360.0;
    final cardH = isStory ? 568.0 : 450.0;

    TextStyle mono(double size, {FontWeight w = FontWeight.w600, Color? c, double? ls}) {
      return TextStyle(
        fontFamily: 'monospace',
        fontSize: size,
        fontWeight: w,
        color: c ?? palette.textPrimary,
        letterSpacing: ls,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
    }

    return Container(
      width: cardW,
      height: cardH,
      decoration: BoxDecoration(
        color: palette.bg,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: palette.borderStrong, width: 1.2),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _ShareCardBackdropPainter(palette: palette),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(18, isStory ? 22 : 16, 18, isStory ? 18 : 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Brand + timestamp header
                Row(
                  children: [
                    Text(
                      'COTA',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 3.0,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        r.reportDateLabel != null ? r.reportDateLabel!.toUpperCase() : _todayLabel(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: mono(9.5, w: FontWeight.w500, c: palette.textMuted),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: isStory ? 16 : 11),
                // Resort identity row
                Row(
                  children: [
                    ResortLogo(resort: r, size: 46, borderRadius: 12),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: r.isSnowingNow || isOpen ? palette.accent : palette.surface2,
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: Text(
                                  r.isSnowingNow
                                      ? 'NEVANDO'
                                      : (isOpen ? 'ABIERTA' : 'CERRADA'),
                                  style: mono(
                                    8,
                                    w: FontWeight.w700,
                                    c: r.isSnowingNow || isOpen
                                        ? palette.accentInk
                                        : palette.textMuted,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '${r.elevationMin}–${r.elevationMax} m',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: mono(9, w: FontWeight.w500, c: palette.textMuted),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            r.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.4,
                              color: palette.textPrimary,
                            ),
                          ),
                          Text(
                            r.location,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: palette.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                SizedBox(height: isStory ? 16 : 11),
                // Hero snow & temp metrics
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: palette.border),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 5,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'ESPESOR NIEVE',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: mono(8.5, w: FontWeight.w700, c: palette.textMuted, ls: 0.6),
                            ),
                            const SizedBox(height: 2),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.baseline,
                                textBaseline: TextBaseline.alphabetic,
                                children: [
                                  Text('${r.snowDepthMax}', style: mono(28, w: FontWeight.w700)),
                                  const SizedBox(width: 4),
                                  Text(
                                    'cm',
                                    style: mono(11.5, w: FontWeight.w500, c: palette.textSecondary),
                                  ),
                                ],
                              ),
                            ),
                            Text(
                              'Mín ${r.snowDepthMin} cm · ${r.snowQuality}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 10, color: palette.textSecondary),
                            ),
                          ],
                        ),
                      ),
                      Container(width: 1, height: 48, color: palette.border),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 4,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerRight,
                              child: Text(
                                '${r.temp.current}°C',
                                style: mono(23, w: FontWeight.w700),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${r.temp.windKmh} km/h',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: mono(9.5, w: FontWeight.w500, c: palette.textSecondary),
                            ),
                            Text(
                              'Cota ${r.temp.snowline} m',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: mono(9.5, w: FontWeight.w500, c: palette.textMuted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 9),
                // Km & Pistes cards
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: palette.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: palette.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'KM ABIERTOS',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: mono(8, w: FontWeight.w700, c: palette.textMuted),
                            ),
                            const SizedBox(height: 3),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                r.kmOpenAvailable
                                    ? '${r.kmOpenEstimated ? '~' : ''}${_formatKm(r.kmOpen)} / ${_formatKm(r.kmTotal)}'
                                    : '— / ${_formatKm(r.kmTotal)}',
                                style: mono(14, w: FontWeight.w700),
                              ),
                            ),
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(99),
                              child: LinearProgressIndicator(
                                value: r.kmOpenAvailable ? kmPct : 0.0,
                                minHeight: 3.5,
                                backgroundColor: palette.surface3,
                                valueColor: AlwaysStoppedAnimation(palette.accent),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: palette.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: palette.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'PISTAS',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: mono(8, w: FontWeight.w700, c: palette.textMuted),
                            ),
                            const SizedBox(height: 3),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                '${r.pistesOpen} / ${r.pistesTotal}',
                                style: mono(14, w: FontWeight.w700),
                              ),
                            ),
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(99),
                              child: LinearProgressIndicator(
                                value: pistesPct,
                                minHeight: 3.5,
                                backgroundColor: palette.surface3,
                                valueColor: AlwaysStoppedAnimation(palette.accent),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                // Color breakdown + Forecast card
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.border),
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(child: _miniColorCount(const Color(0xFF22C55E), r.pistesBreakdown.green, mono)),
                          Expanded(child: _miniColorCount(const Color(0xFF3B82F6), r.pistesBreakdown.blue, mono)),
                          Expanded(child: _miniColorCount(const Color(0xFFEF4444), r.pistesBreakdown.red, mono)),
                          Expanded(
                            child: _miniColorCount(
                              const Color(0xFF09090B),
                              r.pistesBreakdown.black,
                              mono,
                              borderColor: palette.isDark ? Colors.white.withValues(alpha: 0.78) : null,
                            ),
                          ),
                        ],
                      ),
                      if (previewDays.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          child: Divider(height: 1, color: palette.border),
                        ),
                        Row(
                          children: [
                            Text(
                              'PREV.',
                              style: mono(8.5, w: FontWeight.w700, c: palette.textMuted),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '+${r.forecastNext24hCm} cm (24h) · +${r.forecastNext7dCm} cm (7d)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.right,
                                style: mono(9, w: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: isStory ? 10 : 6),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: previewDays.map((d) {
                            final barH = d.snowCm > 0
                                ? (d.snowCm / maxDayCm).clamp(0.18, 1.0) * (isStory ? 34.0 : 20.0)
                                : 3.0;
                            return Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      d.snowCm > 0 ? '+${d.snowCm}' : '0',
                                      style: mono(
                                        8.5,
                                        w: d.snowCm > 0 ? FontWeight.w700 : FontWeight.w400,
                                        c: d.snowCm > 0 ? palette.textPrimary : palette.textMuted,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Container(
                                    width: 14,
                                    height: barH,
                                    decoration: BoxDecoration(
                                      color: d.snowCm > 0 ? palette.accent : palette.surface3,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    _shortDayName(d),
                                    style: mono(8.5, w: FontWeight.w600, c: palette.textMuted),
                                  ),
                                ],
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ],
                  ),
                ),
                if (isStory) ...[
                  const SizedBox(height: 9),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                    decoration: BoxDecoration(
                      color: palette.surface,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: palette.border),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.directions_car_outlined, size: 13, color: palette.textSecondary),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            _roadLabel(r.worstRoadStatus),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${r.liftsOpen}/${r.liftsTotal} rem.',
                          style: mono(9.5, w: FontWeight.w600, c: palette.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ],
                const Spacer(),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        'ESPAÑA · ANDORRA',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: mono(8, w: FontWeight.w600, c: palette.textMuted, ls: 0.6),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        isStory ? 'COTA SNOW TRACKER' : _roadLabel(r.worstRoadStatus).toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: mono(8, w: FontWeight.w600, c: palette.textMuted),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniColorCount(
    Color dot,
    List<int> counts,
    TextStyle Function(double size, {FontWeight w, Color? c, double? ls}) mono, {
    Color? borderColor,
  }) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: dot,
              shape: BoxShape.circle,
              border: borderColor != null ? Border.all(color: borderColor, width: 1.2) : null,
            ),
          ),
          const SizedBox(width: 4),
          Text('${counts[0]}/${counts[1]}', style: mono(9.5, w: FontWeight.w700)),
        ],
      ),
    );
  }
}

class _ShareCardBackdropPainter extends CustomPainter {
  final CotaPalette palette;

  const _ShareCardBackdropPainter({required this.palette});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final ridge = Path()
      ..moveTo(0, h)
      ..lineTo(0, h * 0.84)
      ..lineTo(w * 0.24, h * 0.72)
      ..lineTo(w * 0.48, h * 0.80)
      ..lineTo(w * 0.78, h * 0.66)
      ..lineTo(w, h * 0.78)
      ..lineTo(w, h)
      ..close();

    canvas.drawPath(
      ridge,
      Paint()
        ..color = palette.isDark
            ? Colors.white.withValues(alpha: 0.03)
            : Colors.black.withValues(alpha: 0.03),
    );
  }

  @override
  bool shouldRepaint(covariant _ShareCardBackdropPainter oldDelegate) =>
      oldDelegate.palette != palette;
}
