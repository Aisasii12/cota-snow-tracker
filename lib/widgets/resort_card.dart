import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../services/forfait_service.dart';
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
  final ForfaitQuote? forfait;

  const ResortCard({
    super.key,
    required this.resort,
    this.forfait,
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
      return '—/$tot';
    }
    final open = _formatKm(resort.kmOpen);
    return '${resort.kmOpenEstimated ? '~' : ''}$open/$tot';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    final roadWarn = resort.worstRoadStatus != 'open';
    final isOpen = resort.isOpenStatus;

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
              padding: const EdgeInsets.fromLTRB(12, 11, 12, 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: p.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Fila 1: Logo + Nombre/Ubicación + Acciones
                  Row(
                    children: [
                      ResortLogo(resort: resort, size: 42, borderRadius: 11),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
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
                            const SizedBox(height: 2),
                            Text(
                              resort.location,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: p.textSecondary),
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
                            tooltip: isSubscribed
                                ? 'Desactivar notificaciones'
                                : 'Activar notificaciones',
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
                  const SizedBox(height: 8),
                  // Fila 2: Estado + avisos en una sola línea de altura fija
                  Row(
                    children: [
                      Flexible(
                        child: _statusBadge(context, statusTone, isOpen),
                      ),
                      if (resort.isSnowingNow) ...[
                        const SizedBox(width: 6),
                        _pillBadge(
                          context,
                          label: 'NEVANDO',
                          bg: p.accent,
                          fg: p.accentInk,
                          border: p.accent,
                        ),
                      ],
                      if (roadWarn) ...[
                        const SizedBox(width: 6),
                        _pillBadge(
                          context,
                          label: resort.worstRoadStatus == 'closed'
                              ? 'PUERTO CERRADO'
                              : resort.worstRoadStatus == 'chains'
                                  ? 'CADENAS'
                                  : 'PRECAUCIÓN',
                          bg: Colors.transparent,
                          fg: p.textPrimary,
                          border: p.borderStrong,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  // Fila 3: Barra fija de 3 columnas (Espesor · Km · Pistas)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                    decoration: BoxDecoration(
                      color: p.bg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: p.border),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: _metricCell(
                            context,
                            label: 'ESPESOR',
                            value: '${resort.snowDepthMax} cm',
                            highlight: activeSort == ResortSortKey.snowDepth,
                          ),
                        ),
                        _metricDivider(p),
                        Expanded(
                          child: _metricCell(
                            context,
                            label: 'KM',
                            value: _formatKmPair(),
                            highlight: activeSort == ResortSortKey.kmOpen ||
                                activeSort == ResortSortKey.kmTotal,
                          ),
                        ),
                        _metricDivider(p),
                        Expanded(
                          child: _metricCell(
                            context,
                            label: 'PISTAS',
                            value: '${resort.pistesOpen}/${resort.pistesTotal}',
                          ),
                        ),
                        _metricDivider(p),
                        Expanded(
                          child: _metricCell(
                            context,
                            label: 'FORFAIT',
                            value: forfait != null
                                ? ForfaitService.formatEuroCompact(forfait!.priceNoCard)
                                : '—',
                            sub: forfait != null
                                ? (forfait!.hasCardFee
                                    ? '${ForfaitService.formatEuroCompact(forfait!.priceWithCard)} tarj.'
                                    : 'Sin tarjeta')
                                : null,
                            highlight: activeSort == ResortSortKey.forfaitPrice,
                          ),
                        ),
                      ],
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

  Widget _statusBadge(BuildContext context, Color statusTone, bool isOpen) {
    final p = context.cota;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: statusTone.withValues(alpha: p.isDark ? 0.16 : 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: statusTone.withValues(alpha: 0.55)),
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
          Flexible(
            child: Text(
              resort.statusBadgeLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: monoStyle(
                context,
                size: 8.5,
                weight: FontWeight.w700,
                color: isOpen
                    ? (p.isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D))
                    : (p.isDark ? const Color(0xFFF87171) : const Color(0xFFB91C1C)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pillBadge(
    BuildContext context, {
    required String label,
    required Color bg,
    required Color fg,
    required Color border,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: monoStyle(
          context,
          size: 8.5,
          weight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }

  Widget _metricDivider(CotaPalette p) {
    return Container(
      width: 1,
      height: 28,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: p.border,
    );
  }

  Widget _metricCell(
    BuildContext context, {
    required String label,
    required String value,
    String? sub,
    bool highlight = false,
  }) {
    final p = context.cota;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: monoStyle(
            context,
            size: 8,
            weight: FontWeight.w600,
            color: p.textMuted,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            style: monoStyle(
              context,
              size: 11.5,
              weight: highlight ? FontWeight.w700 : FontWeight.w600,
              color: highlight ? p.textPrimary : p.textSecondary,
            ),
          ),
        ),
        if (sub != null) ...[
          const SizedBox(height: 1),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              sub,
              maxLines: 1,
              style: monoStyle(context, size: 8.5, color: p.textMuted),
            ),
          ),
        ],
      ],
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