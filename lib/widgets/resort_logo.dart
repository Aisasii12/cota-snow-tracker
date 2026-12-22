import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../theme/app_theme.dart';

/// Displays the official ski resort logo image (bundled in assets/logos_png/)
/// framed in a clean minimalist rounded tile, with an alpine monogram crest fallback
/// for small local/Nordic domains without an official raster logo.
class ResortLogo extends StatelessWidget {
  final Resort resort;
  final double size;
  final double? borderRadius;

  const ResortLogo({
    super.key,
    required this.resort,
    this.size = 46,
    this.borderRadius,
  });

  static const Set<String> _availableOfficialLogos = {
    'alto-campoo',
    'aransa',
    'astun',
    'balneario-panticosa',
    'baqueira-beret',
    'boi-taull',
    'candanchu',
    'cerler',
    'espot-esqui',
    'formigal-panticosa',
    'fuentes-de-invierno',
    'grandvalira',
    'guils-fontanera',
    'javalambre',
    'la-molina',
    'la-pinilla',
    'larra-belagua',
    'llanos-del-hospital',
    'llessui-lles',
    'lunada',
    'manzaneda',
    'masella',
    'navafria',
    'ordino-arcalis',
    'pal-arinsal',
    'pineta',
    'port-aine',
    'port-del-comte',
    'puerto-la-ragua',
    'puerto-navacerrada',
    'punto-nieve-santa-ines',
    'san-isidro',
    'sierra-bejar',
    'sierra-nevada',
    'somport-candanchu',
    'tavascan',
    'tuixent-la-vansa',
    'valdelinares',
    'valdesqui',
    'valdezcaray',
    'valgrande-pajares',
    'vall-de-nuria',
    'valle-laciana-leitariegos',
    'vallter-2000',
  };

  int _stableHash(String s) {
    int h = 2166136261;
    for (int i = 0; i < s.length; i++) {
      h ^= s.codeUnitAt(i);
      h = (h * 16777619) & 0x7FFFFFFF;
    }
    return h;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final radius = borderRadius ?? (size * 0.25);
    final hasOfficial = _availableOfficialLogos.contains(resort.id);

    if (hasOfficial) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Container(
          width: size,
          height: size,
          padding: EdgeInsets.all(size * 0.10),
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: p.isDark
                  ? Colors.white.withValues(alpha: 0.22)
                  : Colors.black.withValues(alpha: 0.12),
              width: 1,
            ),
          ),
          child: Image.asset(
            'assets/logos_png/${resort.id}.png',
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
            errorBuilder: (_, _, _) => _buildFallbackCrest(context, radius),
          ),
        ),
      );
    }

    return _buildFallbackCrest(context, radius);
  }

  Widget _buildFallbackCrest(BuildContext context, double radius) {
    final p = context.cota;
    final hash = _stableHash(resort.id);
    final variant = hash % 5;
    final isAndorra = resort.country == 'Andorra';

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: p.isDark
                ? Colors.white.withValues(alpha: isAndorra ? 0.28 : 0.16)
                : Colors.black.withValues(alpha: isAndorra ? 0.28 : 0.14),
            width: 1,
          ),
        ),
        child: CustomPaint(
          painter: _AlpineLogoPainter(
            isDark: p.isDark,
            variant: variant,
            seed: hash,
          ),
          child: Center(
            child: Padding(
              padding: EdgeInsets.only(bottom: size * 0.08),
              child: Text(
                resort.monogram,
                maxLines: 1,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: size * 0.34,
                  fontWeight: FontWeight.w800,
                  letterSpacing: size * 0.015,
                  color: p.isDark ? const Color(0xFFFAFAFA) : const Color(0xFF09090B),
                  height: 1.0,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AlpineLogoPainter extends CustomPainter {
  final bool isDark;
  final int variant;
  final int seed;

  const _AlpineLogoPainter({
    required this.isDark,
    required this.variant,
    required this.seed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final topTone = isDark
        ? Color.fromARGB(255, 22 + (seed % 10), 22 + (seed % 10), 26 + (seed % 10))
        : Color.fromARGB(255, 244 - (seed % 10), 244 - (seed % 10), 248 - (seed % 10));
    final botTone = isDark ? const Color(0xFF0A0A0D) : const Color(0xFFE3E4EA);

    canvas.drawRect(
      Rect.fromLTWH(0, 0, w, h),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [topTone, botTone],
        ).createShader(Rect.fromLTWH(0, 0, w, h)),
    );

    final ridgeColor = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.black.withValues(alpha: 0.08);
    final lineColor = isDark
        ? Colors.white.withValues(alpha: 0.24)
        : Colors.black.withValues(alpha: 0.18);

    final mountainPath = Path();
    switch (variant) {
      case 0:
        mountainPath
          ..moveTo(0, h)
          ..lineTo(0, h * 0.80)
          ..lineTo(w * 0.30, h * 0.56)
          ..lineTo(w * 0.50, h * 0.72)
          ..lineTo(w * 0.74, h * 0.48)
          ..lineTo(w, h * 0.74)
          ..lineTo(w, h)
          ..close();
        break;
      case 1:
        mountainPath
          ..moveTo(0, h)
          ..lineTo(0, h * 0.84)
          ..lineTo(w * 0.50, h * 0.52)
          ..lineTo(w, h * 0.84)
          ..lineTo(w, h)
          ..close();
        break;
      default:
        mountainPath
          ..moveTo(0, h)
          ..lineTo(0, h * 0.70)
          ..lineTo(w * 0.28, h * 0.54)
          ..lineTo(w * 0.62, h * 0.74)
          ..lineTo(w * 0.86, h * 0.58)
          ..lineTo(w, h * 0.72)
          ..lineTo(w, h)
          ..close();
    }

    canvas.drawPath(mountainPath, Paint()..color = ridgeColor);
    canvas.drawLine(
      Offset(w * 0.16, h * 0.84),
      Offset(w * 0.84, h * 0.84),
      Paint()
        ..color = lineColor
        ..strokeWidth = math.max(1.0, w * 0.028)
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _AlpineLogoPainter oldDelegate) =>
      oldDelegate.isDark != isDark ||
      oldDelegate.variant != variant ||
      oldDelegate.seed != seed;
}
