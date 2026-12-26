import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/app_controller.dart';
import '../services/update_service.dart';
import '../theme/app_theme.dart';

/// Hoja de actualización rápida para iPhone (SideStore / AltStore / TrollStore / .ipa directo).
Future<void> showIosUpdateSheet(
  BuildContext context,
  AppController controller,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _IosUpdateSheet(controller: controller),
  );
}

class _IosUpdateSheet extends StatelessWidget {
  final AppController controller;

  const _IosUpdateSheet({required this.controller});

  void _snack(BuildContext context, String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), behavior: SnackBarBehavior.floating),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final rel = controller.updateResult?.release;
        final detected = controller.detectedIosInstaller;
        final hasIpa = rel?.hasIpa ?? false;
        final versionText = rel != null ? 'v${rel.version}' : 'última versión';
        final sizeText = (rel?.ipaSizeMb != null)
            ? ' · ${rel!.ipaSizeMb!.toStringAsFixed(1)} MB'
            : '';

        return SafeArea(
          top: false,
          child: Container(
            margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: p.borderStrong),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: p.borderStrong,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: p.accent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.phone_iphone_rounded,
                          size: 20,
                          color: p.accentInk,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Actualizar COTA en iPhone',
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                                color: p.textPrimary,
                              ),
                            ),
                            Text(
                              '$versionText$sizeText · conserva tus favoritos y grupo',
                              style: monoStyle(context, size: 10.5, color: p.textMuted),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: Icon(Icons.close_rounded, size: 20, color: p.textMuted),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  if (hasIpa) ...[
                    _actionTile(
                      context,
                      icon: Icons.bolt_rounded,
                      title: 'Actualizar en SideStore',
                      subtitle: '1 toque sin PC · recomendado en iPhone',
                      badge: detected == IosInstallerApp.sideStore ? 'Detectado' : '1 toque',
                      highlighted: detected == IosInstallerApp.sideStore || detected == null,
                      onTap: () async {
                        final ok = await controller.installLatestIosIn(IosInstallerApp.sideStore);
                        if (!context.mounted) return;
                        if (ok) {
                          Navigator.of(context).pop();
                        } else {
                          _snack(
                            context,
                            'SideStore no se pudo abrir. Usa "Descargar .ipa y compartir" o instala SideStore.',
                          );
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                    _actionTile(
                      context,
                      icon: Icons.system_update_rounded,
                      title: 'Actualizar en AltStore',
                      subtitle: 'Abre el .ipa directamente en AltStore',
                      badge: detected == IosInstallerApp.altStore ? 'Detectado' : null,
                      highlighted: detected == IosInstallerApp.altStore,
                      onTap: () async {
                        final ok = await controller.installLatestIosIn(IosInstallerApp.altStore);
                        if (!context.mounted) return;
                        if (ok) {
                          Navigator.of(context).pop();
                        } else {
                          _snack(
                            context,
                            'AltStore no está instalado. Prueba SideStore o "Descargar .ipa y compartir".',
                          );
                        }
                      },
                    ),
                    if (detected == IosInstallerApp.trollStore) ...[
                      const SizedBox(height: 8),
                      _actionTile(
                        context,
                        icon: Icons.install_mobile_rounded,
                        title: 'Actualizar en TrollStore',
                        subtitle: 'Instalación directa en 1 toque',
                        badge: 'Detectado',
                        highlighted: true,
                        onTap: () async {
                          final ok =
                              await controller.installLatestIosIn(IosInstallerApp.trollStore);
                          if (!context.mounted) return;
                          if (ok) {
                            Navigator.of(context).pop();
                          } else {
                            _snack(context, 'No se pudo abrir TrollStore.');
                          }
                        },
                      ),
                    ],
                    const SizedBox(height: 8),
                    _actionTile(
                      context,
                      icon: Icons.ios_share_rounded,
                      title: 'Descargar .ipa y compartir',
                      subtitle:
                          'Descarga el archivo aquí y abre Compartir (SideStore, AltStore, Feather, Archivos)',
                      onTap: () async {
                        Navigator.of(context).pop();
                        await controller.downloadAndShareLatestIosIpa();
                      },
                    ),
                    const SizedBox(height: 14),
                  ],
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: p.bg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: p.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.auto_awesome_rounded, size: 15, color: p.accent),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Actualizaciones automáticas (solo 1 vez)',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: p.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(
                          'Añade la fuente oficial de COTA en SideStore o AltStore una sola vez y las próximas versiones saldrán listas en su pestaña de Actualizaciones sin descargar nada manualmente.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: p.textSecondary,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: p.textPrimary,
                                  side: BorderSide(color: p.borderStrong),
                                  padding: const EdgeInsets.symmetric(vertical: 9),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: () async {
                                  final ok =
                                      await controller.openIosSourceIn(IosInstallerApp.sideStore);
                                  if (!context.mounted) return;
                                  if (!ok) {
                                    await Clipboard.setData(
                                      ClipboardData(text: controller.altStoreSourceUrl),
                                    );
                                    if (!context.mounted) return;
                                    _snack(
                                      context,
                                      'SideStore no se abrió · enlace de fuente copiado al portapapeles.',
                                    );
                                  }
                                },
                                child: const Text('+ SideStore', style: TextStyle(fontSize: 12)),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: p.textPrimary,
                                  side: BorderSide(color: p.borderStrong),
                                  padding: const EdgeInsets.symmetric(vertical: 9),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: () async {
                                  final ok =
                                      await controller.openIosSourceIn(IosInstallerApp.altStore);
                                  if (!context.mounted) return;
                                  if (!ok) {
                                    await Clipboard.setData(
                                      ClipboardData(text: controller.altStoreSourceUrl),
                                    );
                                    if (!context.mounted) return;
                                    _snack(
                                      context,
                                      'AltStore no se abrió · enlace de fuente copiado al portapapeles.',
                                    );
                                  }
                                },
                                child: const Text('+ AltStore', style: TextStyle(fontSize: 12)),
                              ),
                            ),
                            const SizedBox(width: 6),
                            OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: p.textSecondary,
                                side: BorderSide(color: p.border),
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              onPressed: () async {
                                await Clipboard.setData(
                                  ClipboardData(text: controller.altStoreSourceUrl),
                                );
                                if (!context.mounted) return;
                                _snack(context, 'URL de la fuente copiada al portapapeles.');
                              },
                              child: const Icon(Icons.copy_rounded, size: 16),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (rel != null && rel.htmlUrl.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Center(
                      child: TextButton.icon(
                        onPressed: () async {
                          await launchUrl(
                            Uri.parse(rel.htmlUrl),
                            mode: LaunchMode.externalApplication,
                          );
                        },
                        icon: Icon(Icons.open_in_new_rounded, size: 14, color: p.textMuted),
                        label: Text(
                          'Ver release completa en GitHub',
                          style: TextStyle(fontSize: 11.5, color: p.textMuted),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _actionTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    String? badge,
    bool highlighted = false,
    required VoidCallback onTap,
  }) {
    final p = context.cota;
    return Material(
      color: highlighted ? p.accent : p.bg,
      borderRadius: BorderRadius.circular(13),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(13),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: highlighted ? p.accent : p.border),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 19,
                color: highlighted ? p.accentInk : p.textPrimary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: highlighted ? p.accentInk : p.textPrimary,
                            ),
                          ),
                        ),
                        if (badge != null) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: highlighted
                                  ? p.accentInk.withValues(alpha: 0.16)
                                  : p.surface2,
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Text(
                              badge,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: highlighted ? p.accentInk : p.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: highlighted
                            ? p.accentInk.withValues(alpha: 0.82)
                            : p.textSecondary,
                        height: 1.25,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: highlighted ? p.accentInk : p.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
