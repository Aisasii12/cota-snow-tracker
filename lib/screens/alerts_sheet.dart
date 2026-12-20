import 'package:material_ui/material_ui.dart';
import '../models/resort.dart';
import '../services/app_controller.dart';
import '../theme/app_theme.dart';

class AlertsSheet extends StatelessWidget {
  final AppController controller;
  final void Function(String resortId) onOpenResort;

  const AlertsSheet({
    super.key,
    required this.controller,
    required this.onOpenResort,
  });

  String _relativeTime(int tsMs) {
    final diffMin = ((DateTime.now().millisecondsSinceEpoch - tsMs) / 60000).round().clamp(0, 999999);
    if (diffMin < 1) return 'Ahora';
    if (diffMin < 60) return 'Hace $diffMin min';
    final diffH = (diffMin / 60).round();
    if (diffH < 24) return 'Hace $diffH h';
    return 'Hace ${(diffH / 24).round()} d';
  }

  String _kindLabel(String kind) {
    switch (kind) {
      case 'snow_end':
        return 'FIN DE NEVADA';
      case 'forecast':
        return 'PREVISIÓN';
      default:
        return 'INICIO NEVADA';
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final p = context.cota;
        final items = controller.alerts;
        return Container(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.82),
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
                  margin: const EdgeInsets.only(top: 10, bottom: 8),
                  decoration: BoxDecoration(
                    color: p.surface3,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 12, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Alertas de nevada', style: Theme.of(context).textTheme.titleLarge),
                            const SizedBox(height: 2),
                            Text(
                              controller.notificationsEnabled
                                  ? '${controller.subscribedResorts.length} estaciones activas · Vibración ${controller.vibrationEnabled ? 'ON' : 'OFF'}'
                                  : 'Notificaciones globales desactivadas',
                              style: TextStyle(fontSize: 12, color: p.textMuted),
                            ),
                          ],
                        ),
                      ),
                      if (items.isNotEmpty)
                        IconButton(
                          tooltip: 'Limpiar historial',
                          onPressed: controller.clearAlerts,
                          icon: Icon(Icons.delete_outline_rounded, size: 20, color: p.textSecondary),
                        ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: Icon(Icons.close_rounded, size: 20, color: p.textSecondary),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: p.border),
                Flexible(
                  child: items.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(36),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.notifications_none_rounded, size: 36, color: p.textMuted),
                              const SizedBox(height: 10),
                              Text(
                                'Sin alertas recientes',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: p.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Te avisaremos cuando empiece a nevar, cuando termine la nevada con el resumen de pistas y km, o cuando se acerque un frente.',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                              ),
                            ],
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          padding: const EdgeInsets.all(16),
                          itemCount: items.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final AlertRecord n = items[index];
                            final isEnd = n.kind == 'snow_end';
                            return Material(
                              color: p.surface,
                              borderRadius: BorderRadius.circular(16),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(16),
                                onTap: () {
                                  Navigator.of(context).pop();
                                  onOpenResort(n.resortId);
                                },
                                child: Container(
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: n.read ? p.border : p.borderStrong,
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: isEnd ? p.accent : p.surface2,
                                              borderRadius: BorderRadius.circular(999),
                                              border: Border.all(
                                                color: isEnd ? p.accent : p.borderStrong,
                                              ),
                                            ),
                                            child: Text(
                                              _kindLabel(n.kind),
                                              style: monoStyle(
                                                context,
                                                size: 9.5,
                                                weight: FontWeight.w700,
                                                color: isEnd ? p.accentInk : p.textPrimary,
                                              ),
                                            ),
                                          ),
                                          Text(
                                            _relativeTime(n.timestampMs),
                                            style: monoStyle(context, size: 10.5, color: p.textMuted),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        n.title,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: p.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        n.body,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: p.textSecondary,
                                          height: 1.4,
                                        ),
                                      ),
                                      if (n.metrics.isNotEmpty) ...[
                                        const SizedBox(height: 10),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 6,
                                          children: n.metrics
                                              .map(
                                                (m) => Container(
                                                  padding: const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 4,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: p.bg,
                                                    borderRadius: BorderRadius.circular(8),
                                                    border: Border.all(color: p.border),
                                                  ),
                                                  child: Text(
                                                    m,
                                                    style: monoStyle(context, size: 10.5),
                                                  ),
                                                ),
                                              )
                                              .toList(),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
