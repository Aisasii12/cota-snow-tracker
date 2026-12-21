import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/resort.dart';
import '../services/infonieve_service.dart';
import '../theme/app_theme.dart';

class InteractiveWebcam extends StatefulWidget {
  final Resort resort;
  final InfonieveService infonieveService;
  final VoidCallback? onTapHaptic;

  const InteractiveWebcam({
    super.key,
    required this.resort,
    required this.infonieveService,
    this.onTapHaptic,
  });

  @override
  State<InteractiveWebcam> createState() => InteractiveWebcamState();
}

class InteractiveWebcamState extends State<InteractiveWebcam> {
  List<LiveWebcam> _liveCams = [];
  bool _loadingCams = true;
  bool _camsError = false;

  int _camIndex = 0;
  bool _isLive = true;
  late DateTime _selectedDate;
  late int _selectedHour;

  String? _historicalUrl;
  DateTime? _historicalActualTs;
  bool _loadingHistory = false;
  bool _historyNotFound = false;
  Timer? _historyDebounce;
  int _refreshNonce = 0;

  /// Returns exact Spain/Andorra daylight hours (minHour, maxHour) where the mountain
  /// is clearly visible on outdoor webcams (no dark nighttime hours!).
  static (int, int) daylightRangeForDate(DateTime date) {
    switch (date.month) {
      case 12:
      case 1:
        return (9, 17);
      case 11:
      case 2:
        return (9, 18);
      case 3:
      case 10:
        return (8, 18);
      case 4:
      case 9:
        return (8, 19);
      default:
        return (7, 20);
    }
  }

  bool get _isCurrentlyNight {
    final now = DateTime.now();
    final (minH, maxH) = daylightRangeForDate(now);
    return now.hour < minH || now.hour > maxH;
  }

  (DateTime, int) _latestDaylightSlot() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final (minH, maxH) = daylightRangeForDate(today);
    if (now.hour < minH) {
      // Before sunrise today -> latest clear daylight capture from yesterday
      final yday = today.subtract(const Duration(days: 1));
      final (_, yMaxH) = daylightRangeForDate(yday);
      return (yday, yMaxH);
    }
    if (now.hour > maxH) {
      return (today, maxH);
    }
    return (today, now.hour.clamp(minH, maxH));
  }

  @override
  void initState() {
    super.initState();
    final (d, h) = _latestDaylightSlot();
    _selectedDate = d;
    _selectedHour = h;
    // If opened during pitch-dark night hours, automatically start on the latest daylight
    // archive frame so the user immediately sees the snowy mountain instead of a black image.
    _isLive = !_isCurrentlyNight;
    _loadWebcams();
  }

  @override
  void didUpdateWidget(covariant InteractiveWebcam oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resort.id != widget.resort.id) {
      _camIndex = 0;
      final (d, h) = _latestDaylightSlot();
      _selectedDate = d;
      _selectedHour = h;
      _isLive = !_isCurrentlyNight;
      _historicalUrl = null;
      _historyNotFound = false;
      _loadWebcams();
    }
  }

  @override
  void dispose() {
    _historyDebounce?.cancel();
    super.dispose();
  }

  Future<void> _loadWebcams({bool forceRefresh = false}) async {
    setState(() {
      _loadingCams = true;
      _camsError = false;
    });
    try {
      final cams = await widget.infonieveService.fetchWebcams(
        widget.resort,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _liveCams = cams;
        _loadingCams = false;
        _camsError = false;
        if (_camIndex >= _liveCams.length) _camIndex = 0;
        if (forceRefresh) _refreshNonce++;
      });
      if (!_isLive && _liveCams.isNotEmpty) {
        _fetchHistoryNow();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingCams = false;
        _camsError = true;
      });
    }
  }

  LiveWebcam? get _currentCam =>
      _liveCams.isNotEmpty ? _liveCams[_camIndex % _liveCams.length] : null;

  /// Jumps directly to a real daylight archive frame for [date] and [hour].
  /// Used by the "Ver en webcam" button on the Última Nevada card.
  void jumpToDateTime(DateTime date, int hour, [int minute = 0]) {
    widget.onTapHaptic?.call();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var targetDate = DateTime(date.year, date.month, date.day);
    var (minH, maxH) = daylightRangeForDate(targetDate);
    var targetHour = hour.clamp(minH, maxH);

    // Never request a future hour that hasn't happened yet today
    if (!targetDate.isBefore(today)) {
      if (now.hour < minH) {
        targetDate = today.subtract(const Duration(days: 1));
        final (_, yMax) = daylightRangeForDate(targetDate);
        targetHour = yMax;
      } else if (targetHour > now.hour) {
        targetHour = now.hour.clamp(minH, maxH);
      }
    }

    _historyDebounce?.cancel();
    setState(() {
      _isLive = false;
      _selectedDate = targetDate;
      _selectedHour = targetHour;
      _historicalUrl = null;
      _historyNotFound = false;
    });
    if (_liveCams.isNotEmpty) {
      _fetchHistoryNow();
    } else if (!_loadingCams) {
      _loadWebcams(forceRefresh: true);
    }
  }

  void _setLiveNow() {
    widget.onTapHaptic?.call();
    _historyDebounce?.cancel();
    if (_isCurrentlyNight) {
      // Snap to latest visible daylight hour so the user always sees a lit mountain photo
      final (d, h) = _latestDaylightSlot();
      setState(() {
        _isLive = false;
        _selectedDate = d;
        _selectedHour = h;
        _historicalUrl = null;
        _historyNotFound = false;
      });
      _fetchHistoryNow();
      return;
    }

    final now = DateTime.now();
    final (minH, maxH) = daylightRangeForDate(now);
    setState(() {
      _isLive = true;
      _selectedDate = DateTime(now.year, now.month, now.day);
      _selectedHour = now.hour.clamp(minH, maxH);
      _historicalUrl = null;
      _historicalActualTs = null;
      _historyNotFound = false;
      _loadingHistory = false;
    });
    _loadWebcams(forceRefresh: true);
  }

  void _stepCamera(int delta) {
    final len = _liveCams.length;
    if (len <= 1) return;
    widget.onTapHaptic?.call();
    setState(() {
      _camIndex = (_camIndex + delta + len) % len;
      _historicalUrl = null;
      _historyNotFound = false;
    });
    if (!_isLive) {
      _fetchHistoryNow();
    }
  }

  void _selectCamera(int idx) {
    if (idx == _camIndex) return;
    widget.onTapHaptic?.call();
    setState(() {
      _camIndex = idx;
      _historicalUrl = null;
      _historyNotFound = false;
    });
    if (!_isLive) {
      _fetchHistoryNow();
    }
  }

  void _scheduleHistoryFetch() {
    _historyDebounce?.cancel();
    _historyDebounce = Timer(const Duration(milliseconds: 240), _fetchHistoryNow);
  }

  Future<void> _fetchHistoryNow() async {
    final cam = _currentCam;
    if (cam == null) return;
    setState(() {
      _loadingHistory = true;
      _historyNotFound = false;
    });
    final reqCamId = cam.id;
    final reqDate = _selectedDate;
    final reqHour = _selectedHour;

    // Try requested daylight hour; if missing, probe adjacent daylight hours (+/-1h) automatically
    HistoricalWebcamResult? res = await widget.infonieveService.fetchHistoricalPhoto(
      camId: reqCamId,
      date: reqDate,
      hour: reqHour,
    );
    if (res == null) {
      final (minH, maxH) = daylightRangeForDate(reqDate);
      for (final delta in [-1, 1, -2, 2]) {
        final h = reqHour + delta;
        if (h < minH || h > maxH) continue;
        res = await widget.infonieveService.fetchHistoricalPhoto(
          camId: reqCamId,
          date: reqDate,
          hour: h,
        );
        if (res != null) break;
      }
    }

    if (!mounted) return;
    if (_isLive || _currentCam?.id != reqCamId || _selectedDate != reqDate || _selectedHour != reqHour) {
      return;
    }
    setState(() {
      _loadingHistory = false;
      if (res != null) {
        _historicalUrl = res.imageUrl;
        _historicalActualTs = res.actualTimestamp;
        _historyNotFound = false;
      } else {
        _historicalUrl = null;
        _historicalActualTs = null;
        _historyNotFound = true;
      }
    });
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate.isAfter(now) ? now : _selectedDate,
      firstDate: now.subtract(const Duration(days: 30)),
      lastDate: now,
    );
    if (picked != null) {
      widget.onTapHaptic?.call();
      final (minH, maxH) = daylightRangeForDate(picked);
      setState(() {
        _isLive = false;
        _selectedDate = DateTime(picked.year, picked.month, picked.day);
        _selectedHour = _selectedHour.clamp(minH, maxH);
      });
      _fetchHistoryNow();
    }
  }

  /// Opens a clean daylight-only hour picker sheet (zero dark night hours!).
  Future<void> _pickDaylightHour() async {
    final p = context.cota;
    final (minH, maxH) = daylightRangeForDate(_selectedDate);
    final now = DateTime.now();
    final isToday = _selectedDate.year == now.year &&
        _selectedDate.month == now.month &&
        _selectedDate.day == now.day;
    final effectiveMax = isToday ? now.hour.clamp(minH, maxH) : maxH;
    final hours = [for (int h = minH; h <= effectiveMax; h++) h];
    if (hours.isEmpty) return;

    final chosen = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Horas con luz solar · ${_formatDateShort(_selectedDate)}',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.textPrimary),
              ),
              const SizedBox(height: 4),
              Text(
                'Solo se muestran horas con visibilidad en pistas ($minH:00 – $effectiveMax:00).',
                style: TextStyle(fontSize: 12, color: p.textSecondary),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: hours.map((h) {
                  final active = h == _selectedHour;
                  return GestureDetector(
                    onTap: () => Navigator.of(ctx).pop(h),
                    child: Container(
                      width: 68,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: active ? p.accent : p.bg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: active ? p.accent : p.borderStrong),
                      ),
                      child: Text(
                        '${_pad2(h)}:00',
                        style: monoStyle(
                          ctx,
                          size: 12.5,
                          weight: FontWeight.w700,
                          color: active ? p.accentInk : p.textPrimary,
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ),
    );

    if (chosen != null) {
      widget.onTapHaptic?.call();
      setState(() {
        _isLive = false;
        _selectedHour = chosen;
      });
      _fetchHistoryNow();
    }
  }

  Future<void> _openOfficialPortal() async {
    final uri = Uri.tryParse(widget.resort.officialWebcamUrl);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  void _openFullscreen(String imageUrl, String title, String subtitle) {
    widget.onTapHaptic?.call();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            titleSpacing: 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: Colors.white),
                ),
                Text(
                  subtitle,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 10.5, color: Color(0xFFA1A1AA)),
                ),
              ],
            ),
          ),
          body: Center(
            child: InteractiveViewer(
              minScale: 1.0,
              maxScale: 4.5,
              child: Image.network(
                imageUrl,
                headers: InfonieveService.defaultHeaders,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => const Text(
                  'No se pudo cargar la imagen completa',
                  style: TextStyle(color: Colors.white70),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _pad2(int n) => n.toString().padLeft(2, '0');

  String _formatDate(DateTime d) {
    const months = ['ENE', 'FEB', 'MAR', 'ABR', 'MAY', 'JUN', 'JUL', 'AGO', 'SEP', 'OCT', 'NOV', 'DIC'];
    return '${_pad2(d.day)} ${months[d.month - 1]} ${d.year}';
  }

  String _formatDateShort(DateTime d) {
    const months = ['ENE', 'FEB', 'MAR', 'ABR', 'MAY', 'JUN', 'JUL', 'AGO', 'SEP', 'OCT', 'NOV', 'DIC'];
    return '${_pad2(d.day)} ${months[d.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final cam = _currentCam;
    final (minDayH, maxDayH) = daylightRangeForDate(_selectedDate);
    final clampedHour = _selectedHour.clamp(minDayH, maxDayH);

    final activeUrl = _isLive ? cam?.liveUrl : _historicalUrl;
    final displayTs = _isLive
        ? cam?.capturedAt
        : (_historicalActualTs ??
            DateTime(
              _selectedDate.year,
              _selectedDate.month,
              _selectedDate.day,
              clampedHour,
            ));
    final timeLabel = '${_pad2(clampedHour)}:00';

    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          GestureDetector(
            onHorizontalDragEnd: (details) {
              final v = details.primaryVelocity ?? 0;
              if (v < -180) _stepCamera(1);
              if (v > 180) _stepCamera(-1);
            },
            onTap: activeUrl != null && cam != null
                ? () => _openFullscreen(
                      activeUrl,
                      cam.name,
                      displayTs != null
                          ? '${_formatDate(displayTs)} · ${_pad2(displayTs.hour)}:${_pad2(displayTs.minute)}'
                          : widget.resort.name,
                    )
                : null,
            child: AspectRatio(
              aspectRatio: 16 / 10,
              child: Container(
                color: const Color(0xFF0A0A0D),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_loadingCams)
                      _statusPlaceholder(
                        icon: null,
                        title: 'Conectando con webcams reales…',
                        subtitle: widget.resort.name,
                        showSpinner: true,
                      )
                    else if (_liveCams.isEmpty)
                      _statusPlaceholder(
                        icon: Icons.videocam_off_outlined,
                        title: _camsError
                            ? 'Sin conexión para cargar webcams'
                            : 'Sin webcams públicas en directo',
                        subtitle: 'Pulsa "Portal oficial" abajo para consultar la estación.',
                        actionLabel: _camsError ? 'Reintentar' : 'Portal oficial',
                        onAction: _camsError ? () => _loadWebcams(forceRefresh: true) : _openOfficialPortal,
                      )
                    else if (!_isLive && _loadingHistory)
                      _statusPlaceholder(
                        icon: null,
                        title: 'Cargando foto con luz · ${_formatDateShort(_selectedDate)} $timeLabel',
                        subtitle: cam?.name ?? '',
                        showSpinner: true,
                      )
                    else if (!_isLive && (_historyNotFound || activeUrl == null))
                      _statusPlaceholder(
                        icon: Icons.wb_sunny_outlined,
                        title: 'Sin archivo disponible el ${_formatDateShort(_selectedDate)}',
                        subtitle: 'Esta cámara no guardó archivo para ese día. Prueba otra cámara o fecha.',
                        actionLabel: 'Ver directo',
                        onAction: () => setState(() => _isLive = true),
                      )
                    else if (activeUrl != null)
                      Image.network(
                        activeUrl,
                        key: ValueKey('$activeUrl#$_refreshNonce'),
                        headers: InfonieveService.defaultHeaders,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                        loadingBuilder: (context, child, progress) {
                          if (progress == null) return child;
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              child,
                              const Center(
                                child: SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                        errorBuilder: (_, _, _) => _statusPlaceholder(
                          icon: Icons.broken_image_outlined,
                          title: 'Imagen temporalmente no disponible',
                          subtitle: 'La cámara puede estar en mantenimiento o sin red.',
                          actionLabel: 'Reintentar',
                          onAction: () => _isLive ? _loadWebcams(forceRefresh: true) : _fetchHistoryNow(),
                        ),
                      ),
                    if (_liveCams.isNotEmpty)
                      Positioned(
                        top: 10,
                        left: 10,
                        right: 10,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xCC09090B),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: _isLive
                                      ? Colors.white.withValues(alpha: 0.42)
                                      : Colors.white.withValues(alpha: 0.2),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _isLive ? Icons.sensors_rounded : Icons.wb_sunny_outlined,
                                    size: 11,
                                    color: Colors.white,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    _isLive
                                        ? 'REAL · DIRECTO'
                                        : (_isCurrentlyNight ? 'ÚLTIMA LUZ DIURNA' : 'ARCHIVO CON LUZ'),
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.5,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (activeUrl != null)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: const Color(0xBB09090B),
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
                                      ),
                                      child: const Icon(Icons.zoom_out_map_rounded, size: 12, color: Colors.white),
                                    ),
                                  ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: const Color(0xBB09090B),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
                                  ),
                                  child: Text(
                                    '${_camIndex + 1} / ${_liveCams.length}',
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 10,
                                      color: Color(0xFFE4E4E7),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    if (_liveCams.length > 1) ...[
                      Positioned(
                        left: 10,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: _arrowButton(Icons.chevron_left_rounded, () => _stepCamera(-1)),
                        ),
                      ),
                      Positioned(
                        right: 10,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: _arrowButton(Icons.chevron_right_rounded, () => _stepCamera(1)),
                        ),
                      ),
                    ],
                    if (cam != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(12, 26, 12, 10),
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, Color(0xE809090B)],
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      cam.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                    Text(
                                      '${widget.resort.name} · ${widget.resort.temp.current}°C · Toca para ampliar',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 10,
                                        color: Color(0xFFA1A1AA),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (displayTs != null) ...[
                                const SizedBox(width: 8),
                                Text(
                                  '${_formatDateShort(displayTs)}\n${_pad2(displayTs.hour)}:${_pad2(displayTs.minute)}',
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 10.5,
                                    color: Color(0xFFFAFAFA),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                if (_liveCams.isNotEmpty) ...[
                  SizedBox(
                    height: 30,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _liveCams.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 6),
                      itemBuilder: (context, i) {
                        final active = i == _camIndex;
                        return GestureDetector(
                          onTap: () => _selectCamera(i),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: active ? p.accent : p.bg,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: active ? p.accent : p.border),
                            ),
                            child: Text(
                              _liveCams[i].name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                                color: active ? p.accentInk : p.textSecondary,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _pickerBox(
                          label: 'FECHA',
                          value: _formatDateShort(_selectedDate),
                          icon: Icons.calendar_today_outlined,
                          onTap: _pickDate,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: _pickerBox(
                          label: 'HORA (CON LUZ)',
                          value: timeLabel,
                          icon: Icons.wb_sunny_outlined,
                          onTap: _pickDaylightHour,
                        ),
                      ),
                      const SizedBox(width: 7),
                      GestureDetector(
                        onTap: _setLiveNow,
                        child: Container(
                          height: 44,
                          padding: const EdgeInsets.symmetric(horizontal: 11),
                          decoration: BoxDecoration(
                            color: _isLive ? p.accent : p.surface2,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: _isLive ? p.accent : p.borderStrong),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _isCurrentlyNight ? Icons.wb_sunny_rounded : Icons.sensors_rounded,
                                size: 14,
                                color: _isLive ? p.accentInk : p.textPrimary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                _isCurrentlyNight ? 'Últ. luz' : 'Ahora',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: _isLive ? p.accentInk : p.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Text('${_pad2(minDayH)}h', style: monoStyle(context, size: 10, color: p.textMuted)),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                            activeTrackColor: p.accent,
                            inactiveTrackColor: p.surface3,
                            thumbColor: p.accent,
                            overlayColor: p.accent.withValues(alpha: 0.14),
                          ),
                          child: Slider(
                            min: minDayH.toDouble(),
                            max: maxDayH.toDouble(),
                            divisions: (maxDayH - minDayH).clamp(1, 14),
                            value: clampedHour.toDouble(),
                            onChanged: (v) {
                              setState(() {
                                _isLive = false;
                                _selectedHour = v.round();
                              });
                              _scheduleHistoryFetch();
                            },
                          ),
                        ),
                      ),
                      Text('${_pad2(maxDayH)}h', style: monoStyle(context, size: 10, color: p.textMuted)),
                    ],
                  ),
                  Divider(height: 10, color: p.border),
                ],
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _liveCams.isNotEmpty
                            ? 'Solo horas con luz ($minDayH:00–$maxDayH:00) · ${_liveCams.length} cámaras'
                            : 'Consulta webcams en el portal de la estación',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: p.textMuted),
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: _openOfficialPortal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Portal oficial',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: p.textSecondary,
                            ),
                          ),
                          const SizedBox(width: 3),
                          Icon(Icons.open_in_new_rounded, size: 12, color: p.textSecondary),
                        ],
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

  Widget _statusPlaceholder({
    IconData? icon,
    required String title,
    required String subtitle,
    bool showSpinner = false,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (showSpinner)
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              )
            else if (icon != null)
              Icon(icon, size: 24, color: const Color(0xFF71717A)),
            const SizedBox(height: 6),
            Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFFFAFAFA),
              ),
            ),
            const SizedBox(height: 3),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10.5, color: Color(0xFFA1A1AA), height: 1.3),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.35)),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99)),
                ),
                onPressed: onAction,
                child: Text(actionLabel, style: const TextStyle(fontSize: 11)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _arrowButton(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: const Color(0xBB09090B),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
        ),
        child: Icon(icon, size: 20, color: Colors.white),
      ),
    );
  }

  Widget _pickerBox({
    required String label,
    required String value,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    final p = context.cota;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.borderStrong),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(label, style: monoStyle(context, size: 8, color: p.textMuted)),
            const SizedBox(height: 1),
            Row(
              children: [
                Icon(icon, size: 11, color: p.textSecondary),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: monoStyle(context, size: 11, weight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
