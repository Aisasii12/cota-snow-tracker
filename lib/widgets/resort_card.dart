import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../models/resort.dart';
import '../theme/app_theme.dart';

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

  String _formatKm(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final roadWarn = resort.worstRoadStatus != 'open';

    return Material(
      color: p.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: p.border),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 46,
                  height: 46,
                  child: SvgPicture.asset(
                    resort.logo,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
              const SizedBox(width: 12),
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
                                fontSize: 9,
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
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _metric(
                          context,
                          '${resort.snowDepthMax} cm',
                          highlight: activeSort == ResortSortKey.snowDepth,
                        ),
                        _metric(
                          context,
                          '${resort.snowDensity} kg/m³',
                          highlight: activeSort == ResortSortKey.snowDensity,
                        ),
                        _metric(
                          context,
                          '${_formatKm(resort.kmOpen)}/${_formatKm(resort.kmTotal)} km',
                          highlight:
                              activeSort == ResortSortKey.kmOpen || activeSort == ResortSortKey.kmTotal,
                        ),
                        _metric(context, '${resort.temp.current}°C'),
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
                                size: 9,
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
