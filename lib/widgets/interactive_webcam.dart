import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/resort.dart';
import '../theme/app_theme.dart';

class InteractiveWebcam extends StatefulWidget {
  final Resort resort;
  final VoidCallback? onTapHaptic;

  const InteractiveWebcam({
    super.key,
    required this.resort,
    this.onTapHaptic,
  });

  @override
  State<InteractiveWebcam> createState() => InteractiveWebcamState();
}

class InteractiveWebcamState extends State<InteractiveWebcam>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  int _camIndex = 0;
  bool _isLive = true;
  late DateTime _selectedDate;
  late int _selectedMinutes;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selectedDate = DateTime(now.year, now.month, now.day);
    _selectedMinutes = now.hour * 60 + now.minute;
    _anim = AnimationController(vsync: this, duration: const Duration(seconds: 20))
      ..repeat();
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  WebcamInfo get _camera {
    if (widget.resort.webcams.isEmpty) {
      return WebcamInfo(
        id: 'default',
        name: 'Cota Principal',
        sector: 'Cota ${widget.resort.elevationMid}',
        elevation: widget.resort.elevationMid,
        orientation: 'N',
        seed: 100,
        terrainStyle: 'peaks',
        hasLift: true,
        hasTrees: true,
      );
    }
    return widget.resort.webcams[_camIndex % widget.resort.webcams.length];
  }

  void jumpToDateTime(DateTime date, int hour, [int minute = 0]) {
    widget.onTapHaptic?.call();
    setState(() {
      _isLive = false;
      _selectedDate = DateTime(date.year, date.month, date.day);
      _selectedMinutes = hour * 60 + minute;
    });
  }

  void _setLiveNow() {
    widget.onTapHaptic?.call();
    final now = DateTime.now();
    setState(() {
      _isLive = true;
      _selectedDate = DateTime(now.year, now.month, now.day);
      _selectedMinutes = now.hour * 60 + now.minute;
    });
  }

  void _stepCamera(int delta) {
    final len = widget.resort.webcams.length;
    if (len <= 1) return;
    widget.onTapHaptic?.call();
    setState(() {
      _camIndex = (_camIndex + delta + len) % len;
    });
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: now.subtract(const Duration(days: 14)),
      lastDate: now,
    );
    if (picked != null) {
      widget.onTapHaptic?.call();
      setState(() {
        _isLive = false;
        _selectedDate = DateTime(picked.year, picked.month, picked.day);
      });
    }
  }

  Future<void> _pickTime() async {
    final initial = TimeOfDay(hour: _selectedMinutes ~/ 60, minute: _selectedMinutes % 60);
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked != null) {
      widget.onTapHaptic?.call();
      setState(() {
        _isLive = false;
        _selectedMinutes = picked.hour * 60 + picked.minute;
      });
    }
  }

  Future<void> _openOfficialPortal() async {
    final uri = Uri.tryParse(widget.resort.officialWebcamUrl);
    if (uri != null) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  String _pad2(int n) => n.toString().padLeft(2, '0');

  String _formatDate(DateTime d) {
    const months = ['ENE', 'FEB', 'MAR', 'ABR', 'MAY', 'JUN', 'JUL', 'AGO', 'SEP', 'OCT', 'NOV', 'DIC'];
    return '${_pad2(d.day)} ${months[d.month - 1]} ${d.year}';
  }

  _CamAtmosphere _atmosphere() {
    final now = DateTime.now();
    final date = _isLive ? DateTime(now.year, now.month, now.day) : _selectedDate;
    final mins = _isLive ? (now.hour * 60 + now.minute) : _selectedMinutes;
    final secs = _isLive ? now.second : 0;
    final hourFloat = mins / 60.0;

    double daylight = 0.0;
    if (hourFloat >= 6.5 && hourFloat <= 19.5) {
      final norm = (hourFloat - 6.5) / 13.0;
      daylight = math.pow(math.max(0.0, math.sin(norm * math.pi)), 0.72).toDouble();
    }

    final today = DateTime(now.year, now.month, now.day);
    final lsDate = today.subtract(Duration(days: widget.resort.lastSnowfall.daysAgo));
    double snowIntensity = 0.0;
    double cloudCover = 0.25;
    String weatherNote = 'Despejado · Buena visibilidad';

    if (_isLive) {
      if (widget.resort.isSnowingNow) {
        snowIntensity = (widget.resort.currentSnowRateCmH / 3.5).clamp(0.45, 1.0);
        cloudCover = 0.85;
        weatherNote = 'Nevando ahora · ~${widget.resort.currentSnowRateCmH.toStringAsFixed(1)} cm/h';
      } else {
        cloudCover = 0.30;
        weatherNote = 'Sin precipitación · Visibilidad alta';
      }
    } else if (date == lsDate) {
      final dist = (hourFloat - widget.resort.lastSnowfall.peakHour).abs();
      if (dist <= 6) {
        snowIntensity = (1.0 - dist / 7.5).clamp(0.35, 1.0);
        cloudCover = 0.92;
        weatherNote = 'Episodio última nevada (+${widget.resort.lastSnowfall.newSnowCm} cm)';
      } else {
        snowIntensity = 0.18;
        cloudCover = 0.68;
        weatherNote = 'Nuboso · Restos de nevada';
      }
    } else {
      final h = (date.year * 31 + date.month * 17 + date.day * 7 + _camera.seed + (hourFloat ~/ 4));
      final r = math.Random(h).nextDouble();
      if (r > 0.76) {
        snowIntensity = 0.35 + (r - 0.76) * 2.1;
        cloudCover = 0.8;
        weatherNote = 'Chubascos de nieve en archivo';
      } else if (r > 0.45) {
        cloudCover = 0.55;
        weatherNote = 'Intervalos nubosos';
      }
    }

    final elevDiff = (_camera.elevation - widget.resort.elevationMid) / 100.0;
    final diurnal = math.sin(((hourFloat - 5) / 24.0) * math.pi * 2) * 2.5;
    final camTemp = (widget.resort.temp.current - elevDiff * 0.65 + (_isLive ? 0 : diurnal)).round();

    return _CamAtmosphere(
      date: date,
      minutes: mins,
      seconds: secs,
      hourFloat: hourFloat,
      daylight: daylight,
      snowIntensity: snowIntensity,
      cloudCover: cloudCover,
      camTemp: camTemp,
      weatherNote: weatherNote,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final cams = widget.resort.webcams;
    final atm = _atmosphere();
    final timeStr = '${_pad2(atm.minutes ~/ 60)}:${_pad2(atm.minutes % 60)}';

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
            child: AspectRatio(
              aspectRatio: 16 / 10,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedBuilder(
                    animation: _anim,
                    builder: (context, _) {
                      return CustomPaint(
                        painter: _AlpineWebcamPainter(
                          camera: _camera,
                          atm: _atmosphere(),
                          tick: _anim.value,
                        ),
                      );
                    },
                  ),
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
                                  ? Colors.white.withValues(alpha: 0.35)
                                  : Colors.white.withValues(alpha: 0.16),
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
                                _isLive ? 'EN DIRECTO' : 'ARCHIVO',
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.7,
                                  color: Colors.white,
                                ),
                              ),
                            ],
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
                            '${_camIndex + 1} / ${cams.length}',
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 10,
                              color: Color(0xFFD4D4D8),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (cams.length > 1) ...[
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
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 24, 12, 10),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xE009090B)],
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _camera.name,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                              Text(
                                '${_camera.elevation} m · ${_camera.orientation} · ${atm.camTemp}°C',
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 10.5,
                                  color: Color(0xFFA1A1AA),
                                ),
                              ),
                            ],
                          ),
                          AnimatedBuilder(
                            animation: _anim,
                            builder: (context, _) {
                              final liveAtm = _atmosphere();
                              final t =
                                  '${_pad2(liveAtm.minutes ~/ 60)}:${_pad2(liveAtm.minutes % 60)}${_isLive ? ':${_pad2(liveAtm.seconds)}' : ''}';
                              return Text(
                                '${_formatDate(liveAtm.date)}\n$t',
                                textAlign: TextAlign.right,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 10.5,
                                  color: Color(0xFFFAFAFA),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                SizedBox(
                  height: 30,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: cams.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (context, i) {
                      final active = i == _camIndex;
                      return GestureDetector(
                        onTap: () {
                          widget.onTapHaptic?.call();
                          setState(() => _camIndex = i);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: active ? p.accent : p.bg,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: active ? p.accent : p.border),
                          ),
                          child: Text(
                            cams[i].name,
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
                        value: _formatDate(atm.date),
                        icon: Icons.calendar_today_outlined,
                        onTap: _pickDate,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _pickerBox(
                        label: 'HORA',
                        value: timeStr,
                        icon: Icons.schedule_rounded,
                        onTap: _pickTime,
                      ),
                    ),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: _setLiveNow,
                      child: Container(
                        height: 44,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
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
                            const SizedBox(width: 5),
                            Text(
                              'Ahora',
                              style: TextStyle(
                                fontSize: 12,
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
                const SizedBox(height: 6),
                Row(
                  children: [
                    Text('00:00', style: monoStyle(context, size: 10, color: p.textMuted)),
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
                          max: 1425,
                          divisions: 95,
                          value: ((atm.minutes ~/ 15) * 15).clamp(0, 1425).toDouble(),
                          onChanged: (v) {
                            setState(() {
                              _isLive = false;
                              _selectedMinutes = v.round();
                            });
                          },
                        ),
                      ),
                    ),
                    Text('23:45', style: monoStyle(context, size: 10, color: p.textMuted)),
                  ],
                ),
                Divider(height: 12, color: p.border),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        atm.weatherNote,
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

  Widget _arrowButton(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: const Color(0xBB09090B),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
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
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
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
                const SizedBox(width: 5),
                Flexible(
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

class _CamAtmosphere {
  final DateTime date;
  final int minutes;
  final int seconds;
  final double hourFloat;
  final double daylight;
  final double snowIntensity;
  final double cloudCover;
  final int camTemp;
  final String weatherNote;

  _CamAtmosphere({
    required this.date,
    required this.minutes,
    required this.seconds,
    required this.hourFloat,
    required this.daylight,
    required this.snowIntensity,
    required this.cloudCover,
    required this.camTemp,
    required this.weatherNote,
  });
}

class _AlpineWebcamPainter extends CustomPainter {
  final WebcamInfo camera;
  final _CamAtmosphere atm;
  final double tick;

  _AlpineWebcamPainter({
    required this.camera,
    required this.atm,
    required this.tick,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final d = atm.daylight;
    final rand = math.Random(camera.seed * 97 + 13);

    final skyTop = (8 + d * (108 - atm.cloudCover * 32)).round().clamp(6, 220);
    final skyBot = (16 + d * (186 - atm.cloudCover * 48)).round().clamp(12, 240);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, w, h),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.fromARGB(255, skyTop, skyTop, (skyTop + 4).clamp(0, 255)),
            Color.fromARGB(255, skyBot, skyBot, (skyBot + 5).clamp(0, 255)),
          ],
        ).createShader(Rect.fromLTWH(0, 0, w, h * 0.68)),
    );

    if (d < 0.25 && atm.cloudCover < 0.72) {
      final alpha = ((0.25 - d) * 3.0 * (1 - atm.cloudCover)).clamp(0.0, 1.0);
      final sp = Paint()..color = Colors.white.withValues(alpha: alpha);
      for (int i = 0; i < 34; i++) {
        canvas.drawRect(
          Rect.fromLTWH(rand.nextDouble() * w, rand.nextDouble() * h * 0.42, 1.3, 1.3),
          sp,
        );
      }
    }

    if (atm.cloudCover > 0.2) {
      final cloudL = (30 + d * 190).round().clamp(24, 240);
      final cp = Paint()
        ..color = Color.fromARGB(
          ((0.12 + atm.cloudCover * 0.2) * 255).round(),
          cloudL,
          cloudL,
          (cloudL + 4).clamp(0, 255),
        );
      for (int i = 0; i < 6; i++) {
        final cx =
            ((rand.nextDouble() * w * 1.2 + tick * w * 0.35 * (i.isEven ? 1 : 0.6)) % (w + 160)) - 80;
        final cy = 18 + rand.nextDouble() * h * 0.26;
        canvas.drawOval(
            Rect.fromCenter(center: Offset(cx, cy), width: 120 + rand.nextDouble() * 80, height: 26), cp);
      }
    }

    _drawRidge(canvas, size, h * 0.48, 34, 0.55, (24 + d * 112).round(), (80 + d * 168).round(),
        camera.seed + 11);
    _drawRidge(canvas, size, h * 0.60, 24, 0.42, (34 + d * 142).round(), (92 + d * 160).round(),
        camera.seed + 29);

    final slopeTop = (38 + d * 184 - atm.snowIntensity * 22).round().clamp(20, 245);
    final slopeBot = (24 + d * 148 - atm.snowIntensity * 18).round().clamp(14, 225);
    final slopePath = Path()
      ..moveTo(0, h * 0.68)
      ..quadraticBezierTo(w * 0.44, h * 0.60, w, h * 0.70)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(
      slopePath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.fromARGB(255, slopeTop, slopeTop, (slopeTop + 4).clamp(0, 255)),
            Color.fromARGB(255, slopeBot, slopeBot, (slopeBot + 4).clamp(0, 255)),
          ],
        ).createShader(Rect.fromLTWH(0, h * 0.60, w, h * 0.40)),
    );

    final pylonL = (30 + d * 46).round().clamp(20, 120);
    if (camera.hasLift) {
      final pPaint = Paint()
        ..color = Color.fromARGB(210, pylonL, pylonL, pylonL + 4)
        ..strokeWidth = 2.0;
      final pylons = [
        [w * 0.62, h * 0.67, 36.0],
        [w * 0.48, h * 0.64, 22.0],
        [w * 0.38, h * 0.62, 14.0],
      ];
      final cable = Path()..moveTo(w * 0.76, h * 0.56);
      for (final py in pylons) {
        canvas.drawLine(Offset(py[0], py[1]), Offset(py[0], py[1] - py[2]), pPaint);
        canvas.drawLine(
          Offset(py[0] - py[2] * 0.25, py[1] - py[2] + 2),
          Offset(py[0] + py[2] * 0.25, py[1] - py[2] + 2),
          pPaint,
        );
        cable.lineTo(py[0], py[1] - py[2]);
      }
      canvas.drawPath(
        cable,
        Paint()
          ..color = Color.fromARGB(135, pylonL, pylonL, pylonL)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1,
      );
    }

    if (d < 0.22) {
      final nStrength = (0.22 - d) / 0.22;
      final gx = w * (0.44 + math.sin(tick * math.pi * 2) * 0.12);
      final gy = h * 0.73;
      canvas.drawCircle(
        Offset(gx, gy + 6),
        68,
        Paint()
          ..shader = RadialGradient(
            colors: [
              Colors.white.withValues(alpha: 0.62 * nStrength),
              Colors.white.withValues(alpha: 0.0),
            ],
          ).createShader(Rect.fromCircle(center: Offset(gx, gy + 6), radius: 68)),
      );
      canvas.drawCircle(
          Offset(gx, gy), 2.2, Paint()..color = Colors.white.withValues(alpha: 0.85 * nStrength));
    }

    if (atm.snowIntensity > 0.06) {
      final hazeL = (32 + d * 175).round().clamp(24, 230);
      canvas.drawRect(
        Rect.fromLTWH(0, 0, w, h),
        Paint()
          ..color = Color.fromARGB(
            (atm.snowIntensity * 0.30 * 255).round(),
            hazeL,
            hazeL,
            (hazeL + 4).clamp(0, 255),
          ),
      );

      final flakeCount = (atm.snowIntensity * 85).round();
      final fRand = math.Random(42);
      final flakePaint = Paint()..color = const Color(0xD8FAFAFF);
      for (int i = 0; i < flakeCount; i++) {
        final sx = fRand.nextDouble();
        final sy = fRand.nextDouble();
        final speed = 1.2 + fRand.nextDouble() * 2.2;
        final x = ((sx - tick * speed * 0.55) % 1.0 + 1.0) % 1.0 * w;
        final y = ((sy + tick * speed * 2.4) % 1.0) * h;
        final r = 0.8 + fRand.nextDouble() * 1.6;
        canvas.drawCircle(Offset(x, y), r, flakePaint);
      }
    }
  }

  void _drawRidge(
    Canvas canvas,
    Size size,
    double baseY,
    double amp,
    double freq,
    int shade,
    int capShade,
    int seed,
  ) {
    final w = size.width;
    final h = size.height;
    final r = math.Random(seed);
    final pts = <Offset>[];
    const steps = 16;
    for (int i = 0; i <= steps; i++) {
      final x = (i / steps) * w;
      double yOff = math.sin(i * freq + camera.seed) * amp + math.cos(i * freq * 1.7) * amp * 0.45;
      if (camera.terrainStyle == 'bowl') {
        yOff -= (i / steps - 0.5).abs() * 2 * amp * 0.8;
      } else if (camera.terrainStyle == 'peaks') {
        yOff -= math.sin(i * 0.9 + camera.seed).abs() * amp * 0.7;
      }
      yOff += (r.nextDouble() - 0.5) * 14;
      pts.add(Offset(x, baseY + yOff));
    }

    final fillPath = Path()..moveTo(0, h);
    for (final pt in pts) {
      fillPath.lineTo(pt.dx, pt.dy);
    }
    fillPath
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(
      fillPath,
      Paint()
        ..color = Color.fromARGB(
          255,
          shade.clamp(10, 235),
          shade.clamp(10, 235),
          (shade + 3).clamp(12, 240),
        ),
    );

    final crest = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (int i = 1; i < pts.length; i++) {
      crest.lineTo(pts[i].dx, pts[i].dy);
    }
    canvas.drawPath(
      crest,
      Paint()
        ..color = Color.fromARGB(
          160,
          capShade.clamp(40, 252),
          capShade.clamp(40, 252),
          (capShade + 3).clamp(40, 255),
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
  }

  @override
  bool shouldRepaint(covariant _AlpineWebcamPainter oldDelegate) => true;
}
