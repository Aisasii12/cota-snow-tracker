import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../theme/app_theme.dart';
import 'resort_logo.dart';
import 'snowfall_ambient.dart';

class ResortCard extends StatelessWidget {
  final Resort resort;
  final bool isFavorite;
  final bool isSubscribed;
  final bool globalNotificationsEnabled;
  final ResortSortKey activeSort;
  final VoidCallback onTap;
  final VoidCallback onFavoriteTap;
  final VoidCallback onNotificationTap;

  const ResortCard({
    super.key,
    required this.resort,
    required this.isFavorite,
    required this.isSubscribed,
    required this.globalNotificationsEnabled,
    required this.activeSort,
    required this.onTap,
    required this.onFavoriteTap,
    required this.onNotificationTap,
  });

  String _formatKm(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  String _formatKmPair() {
    final tot = _formatKm(resort.kmTotal);
    if (!resort.kmOpenAvailable) {
      return '—/$tot km';
    }
    final open = _formatKm(resort.kmOpen);
    return '${resort.kmOpenEstimated ? '~' : ''}$open/$tot km';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final roadWarn = resort.worstRoadStatus != 'open';
    final statusLower = resort.status.toLowerCase();
    final isOpen = statusLower != 'cerrada' && statusLower != 'closed';

    const openGreen = Color(0xFF22C55E);
    const closedRed = Color(0xFFEF4444);
    final statusTone = isOpen ? openGreen : closedRed;

    return Material(
      color: p.surface,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          children: [
            if (resort.isSnowingNow)
              Positioned.fill(
                child: SnowfallAmbient(
                  active: true,
                  flakeCount: 14,
                  seed: resort.id.hashCode,
                  maxOpacity: p.isDark ? 0.24 : 0.30,
                  maxRadius: 1.9,
                ),
              ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: p.border),
              ),
              child: Row(
                children: [
                  ResortLogo(resort: resort, size: 46, borderRadius: 12),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                resort.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: -0.2,
                                  color: p.textPrimary,
                                ),
                              ),
                            ),
                            if (resort.isSnowingNow) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: p.accent,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  'NEVANDO',
                                  style: TextStyle(
                                    fontSize: 8.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.4,
                                    color: p.accentInk,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 1),
                        Text(
                          resort.location,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: p.textSecondary),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: statusTone.withValues(alpha: p.isDark ? 0.16 : 0.12),
                                borderRadius: BorderRadius.circular(999),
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
                                    isOpen ? 'ABIERTA' : 'CERRADA',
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
                            _metric(
                              context,
                              '${resort.snowDepthMax} cm',
                              highlight: activeSort == ResortSortKey.snowDepth,
                            ),
                            _metric(
                              context,
                              _formatKmPair(),
                              highlight: activeSort == ResortSortKey.kmOpen ||
                                  activeSort == ResortSortKey.kmTotal,
                            ),
                            _metric(
                              context,
                              '${resort.pistesOpen}/${resort.pistesTotal} pistas',
                            ),
                            if (roadWarn)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(color: p.borderStrong),
                                ),
                                child: Text(
                                  resort.worstRoadStatus == 'closed'
                                      ? 'PUERTO CERRADO'
                                      : resort.worstRoadStatus == 'chains'
                                          ? 'CADENAS'
                                          : 'HIELO',
                                  style: monoStyle(
                                    context,
                                    size: 8.5,
                                    weight: FontWeight.w600,
                                    color: p.textPrimary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _ActionIconButton(
                        active: isSubscribed,
                        dimmedActive: isSubscribed && !globalNotificationsEnabled,
                        tooltip: isSubscribed ? 'Desactivar notificaciones' : 'Activar notificaciones',
                        icon: isSubscribed
                            ? Icons.notifications_active_rounded
                            : Icons.notifications_off_outlined,
                        onTap: onNotificationTap,
                      ),
                      const SizedBox(width: 6),
                      _ActionIconButton(
                        active: isFavorite,
                        tooltip: isFavorite ? 'Quitar de favoritos' : 'Añadir a favoritos',
                        icon: isFavorite ? Icons.star_rounded : Icons.star_outline_rounded,
                        onTap: onFavoriteTap,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metric(BuildContext context, String text, {bool highlight = false}) {
    final p = context.cota;
    return Text(
      text,
      style: monoStyle(
        context,
        size: 11,
        weight: highlight ? FontWeight.w700 : FontWeight.w400,
        color: highlight ? p.textPrimary : p.textMuted,
      ),
    );
  }
}

class _ActionIconButton extends StatelessWidget {
  final bool active;
  final bool dimmedActive;
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  const _ActionIconButton({
    required this.active,
    this.dimmedActive = false,
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final bg = active ? (dimmedActive ? p.surface3 : p.accent) : p.bg;
    final fg = active ? (dimmedActive ? p.textSecondary : p.accentInk) : p.textMuted;
    final border = active ? (dimmedActive ? p.borderStrong : p.accent) : p.border;

    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: border),
            ),
            child: Icon(icon, size: 18, color: fg),
          ),
        ),
      ),
    );
  }
}
