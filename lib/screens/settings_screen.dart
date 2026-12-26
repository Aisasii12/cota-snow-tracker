import 'dart:io';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/resort.dart';
import '../services/app_controller.dart';
import '../services/update_service.dart';
import '../theme/app_theme.dart';
import '../widgets/ios_update_sheet.dart';
import '../widgets/resort_logo.dart';
import '../widgets/birth_date_picker.dart';
import '../widgets/ski_map_3d.dart';

class SettingsScreen extends StatefulWidget {
  final AppController controller;

  const SettingsScreen({super.key, required this.controller});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String? _simResortId;
  String? _simLocationResortId;
  late final TextEditingController _tokenCtrl;

  @override
  void initState() {
    super.initState();
    _tokenCtrl = TextEditingController(text: widget.controller.githubToken);
  }

  @override
  void dispose() {
    _tokenCtrl.dispose();
    super.dispose();
  }

  String _formatSyncTime(DateTime? dt) {
    if (dt == null) return 'Pendiente';
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  String _formatBirthDate(DateTime d) {
    final dd = d.day.toString().padLeft(2, '0');
    final mm = d.month.toString().padLeft(2, '0');
    return '$dd/$mm/${d.year}';
  }

  Future<void> _pickBirthDate() async {
    final c = widget.controller;
    final picked = await showCotaBirthDatePicker(
      context,
      initialDate: c.userBirthDate,
    );
    if (picked != null) {
      await c.setUserBirthDate(picked);
    }
  }

  void _showSnack(String text) {
    if (!mounted) return;
    final p = context.cota;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: p.accent,
          content: Text(text, style: TextStyle(color: p.accentInk, fontWeight: FontWeight.w500)),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        final p = context.cota;
        final watched = c.resorts.where((r) => c.isSubscribed(r.id)).toList();

        final simId = _simResortId ??
            (watched.isNotEmpty
                ? watched.first.id
                : (c.resorts.isNotEmpty ? c.resorts.first.id : null));
        final simResort = simId != null ? c.resortById(simId) : null;
        final fg = c.friendGroupService;
        final simLocId = _simLocationResortId ??
            fg.simulatedResortId ??
            (c.resortById('port-aine') != null
                ? 'port-aine'
                : (c.resorts.isNotEmpty ? c.resorts.first.id : null));
        final simLocResort = simLocId != null ? c.resortById(simLocId) : null;

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: Text(
              'Ajustes',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: p.textPrimary),
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Center(
                  child: Text(
                    'COTA v${c.currentVersion}',
                    style: monoStyle(context, size: 11, color: p.textMuted),
                  ),
                ),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
            children: [
              _sectionTitle(context, 'APARIENCIA · TEMA'),
              _card(
                context,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Tema visual minimalista',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.textPrimary),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Usa Modo Claro (Nieve) en pistas con sol intenso para máxima legibilidad.',
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          _themeBtn(context, 'Oscuro', Icons.dark_mode_outlined, AppThemePreference.dark),
                          const SizedBox(width: 8),
                          _themeBtn(context, 'Claro', Icons.light_mode_outlined, AppThemePreference.light),
                          const SizedBox(width: 8),
                          _themeBtn(context, 'Sistema', Icons.contrast_rounded, AppThemePreference.system),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              _sectionTitle(context, 'NOTIFICACIONES Y VIBRACIÓN'),
              _card(
                context,
                child: Column(
                  children: [
                    _switchRow(
                      context,
                      title: 'Todas las notificaciones',
                      subtitle: 'Activa o desactiva globalmente todas las alertas de nevada.',
                      value: c.notificationsEnabled,
                      onChanged: c.setNotificationsEnabled,
                    ),
                    Divider(height: 1, color: p.border),
                    _switchRow(
                      context,
                      title: 'Vibración del móvil',
                      subtitle: 'Respuesta háptica real al recibir notificaciones e interactuar.',
                      value: c.vibrationEnabled,
                      onChanged: c.setVibrationEnabled,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _sectionTitle(context, 'FORFAIT Y TARIFAS'),
              _card(
                context,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Fecha de nacimiento',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                    color: p.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  c.userBirthDate != null
                                      ? '${_formatBirthDate(c.userBirthDate!)} · ${c.userAge} años (solo en este móvil)'
                                      : 'Sin definir · Mostrando tarifa Adulto',
                                  style: TextStyle(fontSize: 12, color: p.textMuted),
                                ),
                              ],
                            ),
                          ),
                          if (c.userBirthDate != null)
                            IconButton(
                              tooltip: 'Quitar fecha',
                              onPressed: () => c.setUserBirthDate(null),
                              icon: Icon(Icons.close_rounded, size: 18, color: p.textMuted),
                            ),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: p.textPrimary,
                              side: BorderSide(color: p.borderStrong),
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: _pickBirthDate,
                            child: Text(c.userBirthDate != null ? 'Cambiar' : 'Elegir'),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: p.border),
                    _switchRow(
                      context,
                      title: 'Incluir seguro de pistas',
                      subtitle:
                          'Suma el seguro de asistencia de 1 día al precio del forfait cuando no viene incluido.',
                      value: c.includeForfaitInsurance,
                      onChanged: c.setIncludeForfaitInsurance,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _sectionTitle(context, 'ACTUALIZACIÓN CONTINUA EN TIEMPO REAL'),
              _card(
                context,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      width: 7,
                                      height: 7,
                                      decoration: BoxDecoration(
                                        color: c.isLiveConnected ? p.accent : p.textMuted,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    Expanded(
                                      child: Text(
                                        c.isLiveConnected
                                            ? (c.isSnowReportsLive
                                                ? 'En directo · Open-Meteo + Infonieve'
                                                : 'En directo · Open-Meteo')
                                            : 'Respaldo local · Sin red externa',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: p.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Última comprobación: ${_formatSyncTime(c.lastSyncedAt)} · ${c.resorts.length} estaciones',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: monoStyle(context, size: 10, color: p.textMuted),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: p.textPrimary,
                              side: BorderSide(color: p.borderStrong),
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: c.isSyncing
                                ? null
                                : () async {
                                    final ok = await c.syncNow();
                                    _showSnack(
                                      ok
                                          ? 'Datos actualizados en directo.'
                                          : 'Sin conexión: manteniendo últimos datos guardados.',
                                    );
                                  },
                            child: Text(c.isSyncing ? '...' : 'Comprobar'),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: p.border),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Comprobación automática con la app abierta',
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: p.textPrimary),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              _pollBtn(context, 'Cada 30 s', 30),
                              const SizedBox(width: 6),
                              _pollBtn(context, 'Cada 1 min', 60),
                              const SizedBox(width: 6),
                              _pollBtn(context, 'Cada 5 min', 300),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: p.border),
                    _switchRow(
                      context,
                      title: 'Vigilancia en segundo plano (24/7)',
                      subtitle:
                          'Comprueba automáticamente tus estaciones cada 15 min aunque cierres la app y te avisa si nieva.',
                      value: c.backgroundSyncEnabled,
                      onChanged: c.setBackgroundSyncEnabled,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _sectionTitle(context, 'ESTACIONES CON ALERTAS (${watched.length})'),
              _card(
                context,
                child: watched.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(15),
                        child: Text(
                          'Ninguna estación suscrita. Pulsa la campana en cualquier estación para recibir avisos.',
                          style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                        ),
                      )
                    : Column(
                        children: [
                          for (int i = 0; i < watched.length; i++) ...[
                            if (i > 0) Divider(height: 1, color: p.border),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              child: Row(
                                children: [
                                  ResortLogo(resort: watched[i], size: 34, borderRadius: 9),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          watched[i].name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                            color: p.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          watched[i].location,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 11.5, color: p.textMuted),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Quitar alerta',
                                    onPressed: () => c.toggleSubscription(watched[i].id),
                                    icon: Icon(
                                      Icons.notifications_active_rounded,
                                      size: 20,
                                      color: c.notificationsEnabled ? p.textPrimary : p.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
              ),
              const SizedBox(height: 20),
              _sectionTitle(context, 'PROBAR NOTIFICACIONES EN ESTE MÓVIL'),
              _card(
                context,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Lanza una notificación nativa real de prueba para comprobar el formato, la vibración y el interruptor global.',
                        style: TextStyle(fontSize: 12, color: p.textSecondary),
                      ),
                      const SizedBox(height: 10),
                      if (simResort != null)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: p.bg,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: p.borderStrong),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              isExpanded: true,
                              dropdownColor: p.surface,
                              value: simResort.id,
                              items: c.resorts
                                  .map(
                                    (r) => DropdownMenuItem(
                                      value: r.id,
                                      child: Text(
                                        '${r.name}${c.isSubscribed(r.id) ? ' · Alertas ON' : ''}',
                                        style: TextStyle(fontSize: 13, color: p.textPrimary),
                                      ),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (v) => setState(() => _simResortId = v),
                            ),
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
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              onPressed: simResort == null
                                  ? null
                                  : () async {
                                      final ok = await c.simulateSnowStart(simResort);
                                      if (!ok) _showSnack('Activa "Todas las notificaciones" arriba.');
                                    },
                              child: const Text('Inicio nevada', style: TextStyle(fontSize: 12)),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: p.accent,
                                foregroundColor: p.accentInk,
                                elevation: 0,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              onPressed: simResort == null
                                  ? null
                                  : () async {
                                      final ok = await c.simulateSnowEnd(simResort);
                                      if (!ok) _showSnack('Activa "Todas las notificaciones" arriba.');
                                    },
                              child: const Text('Fin + resumen', style: TextStyle(fontSize: 12)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              _sectionTitle(context, 'PROBAR UBICACIÓN Y GRUPO EN PISTAS'),
              _card(
                context,
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Simula estar esquiando en cualquier estación con 3 amigos (2 en directo y 1 con última ubicación sin cobertura), activando el botón verde animado y los pines en el mapa 3D sin tocar tu Firebase real.',
                        style: TextStyle(fontSize: 12, color: p.textSecondary, height: 1.35),
                      ),
                      const SizedBox(height: 10),
                      if (simLocResort != null)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: p.bg,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: p.borderStrong),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              isExpanded: true,
                              dropdownColor: p.surface,
                              value: simLocResort.id,
                              items: c.resorts
                                  .map(
                                    (r) => DropdownMenuItem(
                                      value: r.id,
                                      child: Text(
                                        r.name,
                                        style: TextStyle(fontSize: 13, color: p.textPrimary),
                                      ),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (v) async {
                                setState(() => _simLocationResortId = v);
                                if (fg.isSimulating && v != null) {
                                  final r = c.resortById(v);
                                  if (r != null) {
                                    await fg.startSimulation(r);
                                    _showSnack('Simulación cambiada a ${r.name}.');
                                  }
                                }
                              },
                            ),
                          ),
                        ),
                      const SizedBox(height: 10),
                      if (!fg.isSimulating)
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: p.accent,
                              foregroundColor: p.accentInk,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: simLocResort == null
                                ? null
                                : () async {
                                    c.triggerTapFeedback();
                                    await fg.startSimulation(simLocResort);
                                    _showSnack(
                                      'Simulación activada en ${simLocResort.name}. Prueba el botón verde abajo en la portada o abre el mapa 3D.',
                                    );
                                  },
                            icon: const Icon(Icons.my_location_rounded, size: 16),
                            label: const Text(
                              'Activar simulación en pistas',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                            ),
                          ),
                        )
                      else ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                          decoration: BoxDecoration(
                            color: const Color(0xFF16A34A).withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(
                              color: const Color(0xFF22C55E).withValues(alpha: 0.55),
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.radar_rounded, size: 15, color: Color(0xFF22C55E)),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text(
                                  'Simulación activa en ${fg.currentResortName ?? simLocResort?.name ?? ''} · 3 amigos',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: monoStyle(
                                    context,
                                    size: 10.5,
                                    weight: FontWeight.w700,
                                    color: p.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 9),
                        Row(
                          children: [
                            Expanded(
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: p.accent,
                                  foregroundColor: p.accentInk,
                                  elevation: 0,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: simLocResort == null
                                    ? null
                                    : () {
                                        c.triggerTapFeedback();
                                        Navigator.of(context).push(
                                          MaterialPageRoute(
                                            builder: (_) => Scaffold(
                                              appBar: AppBar(
                                                titleSpacing: 0,
                                                title: Text(
                                                  'Simulación 3D · ${simLocResort.name}',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    fontSize: 15,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                              body: SafeArea(
                                                child: Padding(
                                                  padding: const EdgeInsets.all(10),
                                                  child: SkiMap3D(
                                                    resort: simLocResort,
                                                    controller: c,
                                                    fullscreen: true,
                                                    initialFocusFriends: true,
                                                    onTapHaptic: c.triggerTapFeedback,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                icon: const Icon(Icons.terrain_rounded, size: 16),
                                label: const Text('Ver mapa 3D', style: TextStyle(fontSize: 12)),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: p.textPrimary,
                                  side: BorderSide(color: p.borderStrong),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: () {
                                  c.triggerTapFeedback();
                                  fg.stepSimulationMovement();
                                  _showSnack('Posiciones movidas por las pistas.');
                                },
                                icon: const Icon(Icons.directions_run_rounded, size: 16),
                                label: const Text('Mover amigos', style: TextStyle(fontSize: 12)),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Simular sin conexión (última ubicación)',
                                style: TextStyle(fontSize: 12.5, color: p.textPrimary),
                              ),
                            ),
                            Switch.adaptive(
                              value: fg.isOfflineFallback,
                              activeTrackColor: p.accent,
                              activeThumbColor: p.accentInk,
                              onChanged: fg.setSimulationOffline,
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFFEF4444),
                              side: const BorderSide(color: Color(0xFFEF4444)),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () async {
                              c.triggerTapFeedback();
                              await fg.stopSimulation();
                              _showSnack('Simulación detenida y grupos reales restaurados.');
                            },
                            icon: const Icon(Icons.stop_circle_outlined, size: 16),
                            label: const Text(
                              'Detener simulación',
                              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              _sectionTitle(context, 'ACTUALIZACIONES DE LA APP (GITHUB RELEASES)'),
              _card(
                context,
                child: Column(
                  children: [
                    _switchRow(
                      context,
                      title: 'Comprobar actualizaciones al abrir',
                      subtitle: 'Revisa automáticamente si hay una nueva versión en tu repositorio.',
                      value: c.autoCheckUpdates,
                      onChanged: c.setAutoCheckUpdates,
                    ),
                    Divider(height: 1, color: p.border),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Versión instalada: v${c.currentVersion}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        color: p.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      c.githubRepo,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: monoStyle(context, size: 10.5, color: p.textMuted),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: p.textPrimary,
                                  side: BorderSide(color: p.borderStrong),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                ),
                                onPressed: c.isCheckingUpdate
                                    ? null
                                    : () async {
                                        final r = await c.checkForUpdates();
                                        _showSnack(r.message);
                                      },
                                child: Text(c.isCheckingUpdate ? '...' : 'Comprobar'),
                              ),
                            ],
                          ),
                          if (c.updateResult != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              c.updateResult!.message,
                              style: TextStyle(fontSize: 12, color: p.textSecondary),
                            ),
                          ],
                          if (c.isDownloadingUpdate) ...[
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    c.updateDownloadProgress > 0
                                        ? 'Descargando actualización…'
                                        : 'Iniciando descarga…',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: p.textPrimary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${(c.updateDownloadProgress * 100).round()}%',
                                  style: monoStyle(
                                    context,
                                    size: 12,
                                    weight: FontWeight.w700,
                                    color: p.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(99),
                              child: LinearProgressIndicator(
                                value: c.updateDownloadProgress > 0 ? c.updateDownloadProgress : null,
                                minHeight: 8,
                                backgroundColor: p.surface3,
                                valueColor: AlwaysStoppedAnimation(p.accent),
                              ),
                            ),
                          ] else if (c.updateDownloadCompleted) ...[
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Icon(
                                  Icons.check_circle_outline_rounded,
                                  size: 16,
                                  color: p.accent,
                                ),
                                const SizedBox(width: 7),
                                Expanded(
                                  child: Text(
                                    Platform.isIOS
                                        ? 'Descarga terminada · Selecciona SideStore, AltStore o Archivos para instalar.'
                                        : 'Descarga terminada · Completa la instalación desde el instalador de Android.',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: p.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ] else if (c.updateResult?.status == UpdateStatus.updateAvailable &&
                              c.updateResult?.release != null) ...[
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: p.accent,
                                  foregroundColor: p.accentInk,
                                  elevation: 0,
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                ),
                                onPressed: () async {
                                  if (Platform.isAndroid) {
                                    await c.installLatestAndroidApk();
                                  } else if (Platform.isIOS &&
                                      c.detectedIosInstaller != null &&
                                      (c.updateResult?.release?.hasIpa ?? false)) {
                                    final ok =
                                        await c.installLatestIosIn(c.detectedIosInstaller!);
                                    if (!ok && context.mounted) {
                                      await showIosUpdateSheet(context, c);
                                    }
                                  } else {
                                    await showIosUpdateSheet(context, c);
                                  }
                                },
                                icon: Icon(
                                  Platform.isIOS
                                      ? Icons.bolt_rounded
                                      : Icons.system_update_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  Platform.isAndroid
                                      ? 'Descargar e instalar v${c.updateResult!.release!.version}'
                                      : (c.detectedIosInstaller != null
                                          ? 'Actualizar v${c.updateResult!.release!.version} en ${c.detectedIosInstaller!.displayName}'
                                          : 'Actualizar v${c.updateResult!.release!.version} en iPhone'),
                                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ],
                          if (c.updateDownloadError != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              c.updateDownloadError!,
                              style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                            ),
                          ],
                          if (Platform.isIOS) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: p.bg,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: p.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(Icons.phone_iphone_rounded, size: 15, color: p.accent),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          'Actualizaciones fáciles en iPhone (sin PC)',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: p.textPrimary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Añade la fuente oficial de COTA a SideStore o AltStore una sola vez y las nuevas versiones te aparecerán listas en 1 toque.',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: p.textSecondary,
                                      height: 1.35,
                                    ),
                                  ),
                                  const SizedBox(height: 9),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: OutlinedButton(
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: p.textPrimary,
                                            side: BorderSide(color: p.borderStrong),
                                            padding: const EdgeInsets.symmetric(vertical: 8),
                                            shape: RoundedRectangleBorder(
                                              borderRadius: BorderRadius.circular(10),
                                            ),
                                          ),
                                          onPressed: () async {
                                            final ok = await c
                                                .openIosSourceIn(IosInstallerApp.sideStore);
                                            if (!ok) {
                                              await Clipboard.setData(
                                                ClipboardData(text: c.altStoreSourceUrl),
                                              );
                                              _showSnack(
                                                'SideStore no detectado · URL de la fuente copiada.',
                                              );
                                            }
                                          },
                                          child: const Text(
                                            '+ SideStore',
                                            style: TextStyle(fontSize: 12),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: OutlinedButton(
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: p.textPrimary,
                                            side: BorderSide(color: p.borderStrong),
                                            padding: const EdgeInsets.symmetric(vertical: 8),
                                            shape: RoundedRectangleBorder(
                                              borderRadius: BorderRadius.circular(10),
                                            ),
                                          ),
                                          onPressed: () async {
                                            final ok =
                                                await c.openIosSourceIn(IosInstallerApp.altStore);
                                            if (!ok) {
                                              await Clipboard.setData(
                                                ClipboardData(text: c.altStoreSourceUrl),
                                              );
                                              _showSnack(
                                                'AltStore no detectado · URL de la fuente copiada.',
                                              );
                                            }
                                          },
                                          child: const Text(
                                            '+ AltStore',
                                            style: TextStyle(fontSize: 12),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      OutlinedButton(
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: p.textSecondary,
                                          side: BorderSide(color: p.border),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 8,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(10),
                                          ),
                                        ),
                                        onPressed: () async {
                                          await Clipboard.setData(
                                            ClipboardData(text: c.altStoreSourceUrl),
                                          );
                                          _showSnack('Enlace de la fuente iPhone copiado.');
                                        },
                                        child: const Icon(Icons.copy_rounded, size: 15),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          Text(
                            'Token de lectura GitHub (solo necesario si tu repo es privado)',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: p.textSecondary),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'GitHub → Settings → Developer settings → Fine-grained tokens → Only select "cota-snow-tracker" → Repository permissions → Contents: Read-only.',
                            style: TextStyle(fontSize: 10.5, color: p.textMuted, height: 1.35),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _tokenCtrl,
                                  obscureText: true,
                                  style: monoStyle(context, size: 12),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    filled: true,
                                    fillColor: p.bg,
                                    hintText: 'github_pat_... (Contents: Read)',
                                    hintStyle: TextStyle(fontSize: 11.5, color: p.textMuted),
                                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide(color: p.border),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: p.textPrimary,
                                  side: BorderSide(color: p.borderStrong),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                ),
                                onPressed: () async {
                                  await c.setGithubConfig(repo: c.githubRepo, token: _tokenCtrl.text);
                                  _showSnack('Token guardado en el dispositivo.');
                                },
                                child: const Text('Guardar', style: TextStyle(fontSize: 12)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: p.textSecondary,
                                side: BorderSide(color: p.border),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              onPressed: () async {
                                final uri = Uri.parse('https://github.com/${c.githubRepo}/releases');
                                await launchUrl(uri, mode: LaunchMode.externalApplication);
                              },
                              icon: const Icon(Icons.open_in_new_rounded, size: 14),
                              label: const Text('Abrir GitHub Releases (.apk e .ipa)', style: TextStyle(fontSize: 12)),
                            ),
                          ),
                          if (!Platform.isIOS) ...[
                            const SizedBox(height: 6),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: p.textSecondary,
                                  side: BorderSide(color: p.border),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: () async {
                                  await Clipboard.setData(
                                    ClipboardData(text: c.altStoreSourceUrl),
                                  );
                                  _showSnack(
                                    'Fuente SideStore / AltStore para iPhone copiada al portapapeles.',
                                  );
                                },
                                icon: const Icon(Icons.phone_iphone_rounded, size: 14),
                                label: const Text(
                                  'Copiar fuente iPhone (SideStore / AltStore)',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _sectionTitle(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(text, style: Theme.of(context).textTheme.labelSmall),
    );
  }

  Widget _card(BuildContext context, {required Widget child}) {
    final p = context.cota;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  Widget _switchRow(
    BuildContext context, {
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final p = context.cota;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: p.textPrimary),
                ),
                const SizedBox(height: 2),
                Text(subtitle, style: TextStyle(fontSize: 12, color: p.textMuted)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Switch.adaptive(
            value: value,
            activeTrackColor: p.accent,
            activeThumbColor: p.accentInk,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _themeBtn(BuildContext context, String label, IconData icon, AppThemePreference pref) {
    final p = context.cota;
    final active = widget.controller.themePreference == pref;
    return Expanded(
      child: GestureDetector(
        onTap: () => widget.controller.setThemePreference(pref),
        child: Container(
          height: 44,
          decoration: BoxDecoration(
            color: active ? p.accent : p.bg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: active ? p.accent : p.border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 14, color: active ? p.accentInk : p.textSecondary),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? p.accentInk : p.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pollBtn(BuildContext context, String label, int seconds) {
    final p = context.cota;
    final active = widget.controller.livePollSeconds == seconds;
    return Expanded(
      child: GestureDetector(
        onTap: () => widget.controller.setLivePollSeconds(seconds),
        child: Container(
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? p.accent : p.bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: active ? p.accent : p.border),
          ),
          child: Text(
            label,
            style: monoStyle(
              context,
              size: 11,
              weight: FontWeight.w600,
              color: active ? p.accentInk : p.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
