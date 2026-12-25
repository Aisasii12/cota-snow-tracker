import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../services/traffic_service.dart';
import '../theme/app_theme.dart';

class RoadStatusCard extends StatelessWidget {
  final List<RoadAccess> roads;
  final DateTime? lastSyncedAt;

  const RoadStatusCard({
    super.key,
    required this.roads,
    this.lastSyncedAt,
  });

  String _statusLabel(String status) {
    switch (status) {
      case 'closed':
        return 'CERRADO';
      case 'chains':
        return 'CADENAS';
      case 'caution':
        return 'PRECAUCIÓN';
      default:
        return 'ABIERTA';
    }
  }

  IconData _statusIcon(String status) {
    switch (status) {
      case 'closed':
        return Icons.block_rounded;
      case 'chains':
        return Icons.ac_unit_rounded;
      case 'caution':
        return Icons.warning_amber_rounded;
      default:
        return Icons.check_circle_outline_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        children: [
          for (int i = 0; i < roads.length; i++) ...[
            if (i > 0) Divider(height: 1, color: p.border),
            Padding(
              padding: const EdgeInsets.all(13),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: p.surface2,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: p.borderStrong),
                    ),
                    child: Text(
                      roads[i].code,
                      style: monoStyle(context, size: 11, weight: FontWeight.w700),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                roads[i].name,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: p.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            _StatusPill(
                              label: _statusLabel(roads[i].status),
                              icon: _statusIcon(roads[i].status),
                              emphasized:
                                  roads[i].status == 'chains' || roads[i].status == 'closed',
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          roads[i].note,
                          style: TextStyle(fontSize: 12, color: p.textSecondary),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Cota puerto: ${roads[i].elevation} m · Nivel: ${roads[i].dgtLevel.toUpperCase()} · ${roads[i].isLiveOfficial ? TrafficService.sourceDisplayLabel(roads[i].source) : 'Estimado meteo'}',
                          style: monoStyle(context, size: 10, color: p.textMuted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool emphasized;

  const _StatusPill({
    required this.label,
    required this.icon,
    required this.emphasized,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: emphasized ? p.accent : p.surface2,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: emphasized ? p.accent : p.borderStrong),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: emphasized ? p.accentInk : p.textPrimary),
          const SizedBox(width: 4),
          Text(
            label,
            style: monoStyle(
              context,
              size: 9.5,
              weight: FontWeight.w700,
              color: emphasized ? p.accentInk : p.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}
