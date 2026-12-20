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

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selectedDate = DateTime(now.year, now.month, now.day);
    _selectedHour = now.hour;
    _loadWebcams();
  }

  @override
  void didUpdateWidget(covariant InteractiveWebcam oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resort.id != widget.resort.id) {
      _camIndex = 0;
      _isLive = true;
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

  void jumpToDateTime(DateTime date, int hour, [int minute = 0]) {
    widget.onTapHaptic?.call();
    setState(() {
      _isLive = false;
      _selectedDate = DateTime(date.year, date.month, date.day);
      _selectedHour = hour.clamp(0, 23);
    });
    _fetchHistoryNow();
  }

  void _setLiveNow() {
    widget.onTapHaptic?.call();
    final now = DateTime.now();
    _historyDebounce?.cancel();
    setState(() {
      _isLive = true;
      _selectedDate = DateTime(now.year, now.month, now.day);
      _selectedHour = now.hour;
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
    _historyDebounce = Timer(const Duration(milliseconds: 260), _fetchHistoryNow);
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

    final res = await widget.infonieveService.fetchHistoricalPhoto(
      camId: reqCamId,
      date: reqDate,
      hour: reqHour,
    );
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
      setState(() {
        _isLive = false;
        _selectedDate = DateTime(picked.year, picked.month, picked.day);
      });
      _fetchHistoryNow();
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _selectedHour, minute: 0),
    );
    if (picked != null) {
      widget.onTapHaptic?.call();
      setState(() {
        _isLive = false;
        _selectedHour = picked.hour;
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
    final activeUrl = _isLive ? cam?.liveUrl : _historicalUrl;
    final displayTs = _isLive ? cam?.capturedAt : (_historicalActualTs ?? DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _selectedHour,
    ));
    final timeLabel = '${_pad2(_selectedHour)}:00';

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
                        title: 'Buscando archivo ${_formatDateShort(_selectedDate)} · $timeLabel',
                        subtitle: cam?.name ?? '',
                        showSpinner: true,
                      )
                    else if (!_isLive && (_historyNotFound || activeUrl == null))
                      _statusPlaceholder(
                        icon: Icons.history_toggle_off_rounded,
                        title: 'Sin captura guardada a las $timeLabel',
                        subtitle: 'El archivo conserva capturas diurnas por hora. Prueba otra hora o vuelve a directo.',
                        actionLabel: 'Ver en directo',
                        onAction: _setLiveNow,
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
                    // Top status bar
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
                                  if (_isLive)
                                    Container(
                                      width: 6,
                                      height: 6,
                                      margin: const EdgeInsets.only(right: 6),
                                      decoration: const BoxDecoration(
                                        color: Colors.white,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  Text(
                                    _isLive ? 'REAL · DIRECTO' : 'ARCHIVO REAL',
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.6,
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
                    // Prev / Next arrows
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
                    // Bottom camera metadata gradient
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
                          label: 'HORA',
                          value: timeLabel,
                          icon: Icons.schedule_rounded,
                          onTap: _pickTime,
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
                                Icons.sensors_rounded,
                                size: 14,
                                color: _isLive ? p.accentInk : p.textPrimary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Ahora',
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
                      Text('00h', style: monoStyle(context, size: 10, color: p.textMuted)),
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
                            min: 0,
                            max: 23,
                            divisions: 23,
                            value: _selectedHour.toDouble(),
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
                      Text('23h', style: monoStyle(context, size: 10, color: p.textMuted)),
                    ],
                  ),
                  Divider(height: 10, color: p.border),
                ],
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _liveCams.isNotEmpty
                            ? 'Cámaras reales vía Infonieve (${_liveCams.length} disp.)'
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
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (showSpinner)
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
            )
          else if (icon != null)
            Icon(icon, size: 28, color: const Color(0xFF71717A)),
          const SizedBox(height: 10),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Color(0xFFFAFAFA),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: Color(0xFFA1A1AA), height: 1.35),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 10),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: BorderSide(color: Colors.white.withValues(alpha: 0.35)),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                minimumSize: const Size(0, 32),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99)),
              ),
              onPressed: onAction,
              child: Text(actionLabel, style: const TextStyle(fontSize: 11.5)),
            ),
          ],
        ],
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
            Text(label, style: monoStyle(context, size: 8.5, color: p.textMuted)),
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
