import 'dart:io' show Platform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../models/friend_group.dart';
import '../services/app_controller.dart';
import '../services/friend_group_service.dart';
import '../theme/app_theme.dart';

class FriendGroupsScreen extends StatefulWidget {
  final AppController controller;
  final void Function(String resortId)? onOpenResort;

  const FriendGroupsScreen({
    super.key,
    required this.controller,
    this.onOpenResort,
  });

  static Color parseHexColor(String hex) {
    final cleaned = hex.replaceAll('#', '').trim();
    if (cleaned.length == 6) {
      final v = int.tryParse('FF$cleaned', radix: 16);
      if (v != null) return Color(v);
    }
    return const Color(0xFF06B6D4);
  }

  @override
  State<FriendGroupsScreen> createState() => _FriendGroupsScreenState();
}

class _FriendGroupsScreenState extends State<FriendGroupsScreen> {
  late final TextEditingController _dbUrlCtrl;
  bool _showAdvancedDb = false;

  FriendGroupService get _fg => widget.controller.friendGroupService;

  @override
  void initState() {
    super.initState();
    _dbUrlCtrl = TextEditingController(text: _fg.customDbUrl);
    if (_fg.groups.isNotEmpty && _fg.isBackendConfigured) {
      _fg.refreshActiveGroupOnce();
    }
  }

  @override
  void dispose() {
    _dbUrlCtrl.dispose();
    super.dispose();
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    final p = context.cota;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: p.surface2,
          content: Text(msg, style: TextStyle(color: p.textPrimary, fontSize: 12.5)),
        ),
      );
  }

  Future<void> _copyInviteCode(FriendGroup group) async {
    widget.controller.triggerTapFeedback();
    await Clipboard.setData(
      ClipboardData(
        text: 'Únete a mi grupo "${group.name}" en COTA con el código: ${group.code}',
      ),
    );
    _showSnack('Código ${group.code} copiado para compartir con tus amigos.');
  }

  Future<void> _openCreateDialog() async {
    widget.controller.triggerTapFeedback();
    final groupCtrl = TextEditingController();
    final nameCtrl = TextEditingController(text: _fg.displayName);
    var selectedColor = _fg.avatarColorHex;
    final p = context.cota;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => Dialog(
          backgroundColor: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: p.borderStrong),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 20, 18, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Crear grupo de amigos',
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Se generará un código de 6 caracteres para compartir con tus amigos.',
                  style: TextStyle(fontSize: 12, color: p.textSecondary),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: groupCtrl,
                  textCapitalization: TextCapitalization.sentences,
                  style: TextStyle(fontSize: 13.5, color: p.textPrimary),
                  decoration: _inputDecoration(p, 'Nombre del grupo (ej. Port Ainé finde)'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  textCapitalization: TextCapitalization.words,
                  style: TextStyle(fontSize: 13.5, color: p.textPrimary),
                  decoration: _inputDecoration(p, 'Tu nombre en el mapa (ej. Álex)'),
                ),
                const SizedBox(height: 12),
                Text(
                  'Color de tu marcador',
                  style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                ),
                const SizedBox(height: 8),
                _colorPickerRow(
                  selectedColor,
                  (hex) => setDialogState(() => selectedColor = hex),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: p.textPrimary,
                          side: BorderSide(color: p.borderStrong),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        onPressed: () => Navigator.of(ctx).pop(false),
                        child: const Text('Cancelar'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: p.accentInk,
                          elevation: 0,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        onPressed: () => Navigator.of(ctx).pop(true),
                        child: const Text('Crear'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (confirmed == true) {
      final res = await _fg.createGroup(
        groupName: groupCtrl.text,
        memberName: nameCtrl.text,
        colorHex: selectedColor,
      );
      _showSnack(res.message);
    }
    groupCtrl.dispose();
    nameCtrl.dispose();
  }

  Future<void> _openJoinDialog() async {
    widget.controller.triggerTapFeedback();
    final codeCtrl = TextEditingController();
    final nameCtrl = TextEditingController(text: _fg.displayName);
    var selectedColor = _fg.avatarColorHex;
    final p = context.cota;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => Dialog(
          backgroundColor: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: p.borderStrong),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 20, 18, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Unirse a un grupo',
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Introduce el código de 6 caracteres que te ha pasado tu amigo.',
                  style: TextStyle(fontSize: 12, color: p.textSecondary),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: codeCtrl,
                  textCapitalization: TextCapitalization.characters,
                  maxLength: 6,
                  style: monoStyle(context, size: 16, weight: FontWeight.w700, letterSpacing: 3),
                  decoration: _inputDecoration(p, 'Código (ej. K7M4P9)').copyWith(counterText: ''),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  textCapitalization: TextCapitalization.words,
                  style: TextStyle(fontSize: 13.5, color: p.textPrimary),
                  decoration: _inputDecoration(p, 'Tu nombre en el mapa'),
                ),
                const SizedBox(height: 12),
                Text(
                  'Color de tu marcador',
                  style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                ),
                const SizedBox(height: 8),
                _colorPickerRow(
                  selectedColor,
                  (hex) => setDialogState(() => selectedColor = hex),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: p.textPrimary,
                          side: BorderSide(color: p.borderStrong),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        onPressed: () => Navigator.of(ctx).pop(false),
                        child: const Text('Cancelar'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: p.accentInk,
                          elevation: 0,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        onPressed: () => Navigator.of(ctx).pop(true),
                        child: const Text('Unirse'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (confirmed == true) {
      final res = await _fg.joinGroup(
        rawCode: codeCtrl.text,
        memberName: nameCtrl.text,
        colorHex: selectedColor,
      );
      _showSnack(res.message);
    }
    codeCtrl.dispose();
    nameCtrl.dispose();
  }

  Future<void> _openProfileDialog() async {
    widget.controller.triggerTapFeedback();
    final nameCtrl = TextEditingController(text: _fg.displayName);
    var selectedColor = _fg.avatarColorHex;
    final p = context.cota;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => Dialog(
          backgroundColor: p.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: p.borderStrong),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 20, 18, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Tu perfil en pistas',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: p.textPrimary,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  textCapitalization: TextCapitalization.words,
                  style: TextStyle(fontSize: 13.5, color: p.textPrimary),
                  decoration: _inputDecoration(p, 'Tu nombre o apodo'),
                ),
                const SizedBox(height: 12),
                _colorPickerRow(
                  selectedColor,
                  (hex) => setDialogState(() => selectedColor = hex),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: p.textPrimary,
                          side: BorderSide(color: p.borderStrong),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        onPressed: () => Navigator.of(ctx).pop(false),
                        child: const Text('Cancelar'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: p.accentInk,
                          elevation: 0,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        onPressed: () => Navigator.of(ctx).pop(true),
                        child: const Text('Guardar'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (confirmed == true && nameCtrl.text.trim().isNotEmpty) {
      await _fg.updateProfile(name: nameCtrl.text, colorHex: selectedColor);
      _showSnack('Perfil actualizado.');
    }
    nameCtrl.dispose();
  }

  Future<void> _confirmDeleteOrLeave(FriendGroup group) async {
    widget.controller.triggerTapFeedback();
    final isCreator = group.isCreator(_fg.deviceId);
    final p = context.cota;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: p.borderStrong),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 20, 18, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                isCreator ? 'Eliminar grupo para todos' : 'Salir del grupo',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: p.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                isCreator
                    ? 'Se borrará "${group.name}" (${group.code}) y todas las ubicaciones compartidas para todos los miembros.'
                    : 'Dejarás de compartir tu ubicación y ya no verás a los miembros de "${group.name}".',
                style: TextStyle(fontSize: 12.5, color: p.textSecondary, height: 1.4),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: p.textPrimary,
                        side: BorderSide(color: p.borderStrong),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                      ),
                      onPressed: () => Navigator.of(ctx).pop(false),
                      child: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isCreator ? const Color(0xFFEF4444) : p.accent,
                        foregroundColor: isCreator ? Colors.white : p.accentInk,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                      ),
                      onPressed: () => Navigator.of(ctx).pop(true),
                      child: Text(isCreator ? 'Eliminar' : 'Salir'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    if (ok == true) {
      final res = isCreator
          ? await _fg.deleteGroup(group.code)
          : await _fg.leaveGroup(group.code);
      _showSnack(res.message);
    }
  }

  InputDecoration _inputDecoration(CotaPalette p, String hint) {
    return InputDecoration(
      isDense: true,
      filled: true,
      fillColor: p.bg,
      hintText: hint,
      hintStyle: TextStyle(fontSize: 12.5, color: p.textMuted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.borderStrong),
      ),
    );
  }

  Widget _colorPickerRow(String selectedHex, ValueChanged<String> onSelect) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: FriendGroupService.paletteHex.map((hex) {
        final selected = selectedHex.toUpperCase() == hex.toUpperCase();
        final col = FriendGroupsScreen.parseHexColor(hex);
        return GestureDetector(
          onTap: () => onSelect(hex),
          child: Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: col,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? Colors.white : Colors.transparent,
                width: 2.5,
              ),
              boxShadow: selected
                  ? [BoxShadow(color: col.withValues(alpha: 0.6), blurRadius: 8)]
                  : null,
            ),
            child: selected ? const Icon(Icons.check_rounded, size: 16, color: Colors.white) : null,
          ),
        );
      }).toList(),
    );
  }

  (Color dotColor, String title, String subtitle) _trackingStatusCopy() {
    final nextCheck = _fg.nextCheckSummary();
    switch (_fg.trackingMode) {
      case FriendTrackingMode.activeInResort:
        final place = _fg.currentPisteOrLift != null
            ? '${_fg.currentResortName} · ${_fg.currentPisteOrLift}'
            : (_fg.currentResortName ?? 'Estación de esquí');
        return (
          const Color(0xFF22C55E),
          'GPS en directo activo · $place',
          'Compartiendo cada 3 s al esquiar, incluso con el móvil bloqueado.',
        );
      case FriendTrackingMode.restingInResort:
        final place = _fg.currentResortName ?? 'Estación de esquí';
        return (
          const Color(0xFF10B981),
          'En descanso / cafetería · $place',
          'Ahorro de batería activo (cada 90 s mientras estáis parados o juntos). Vuelve a 3 s al moverte.',
        );
      case FriendTrackingMode.sleepingAfterSki:
        final nextStr = nextCheck != null ? ' Próxima comprobación $nextCheck.' : '';
        return (
          const Color(0xFF6366F1),
          'Modo descanso · Fin de jornada',
          'GPS apagado para ahorrar batería en el apartamento/noche sin borrar tu grupo.$nextStr',
        );
      case FriendTrackingMode.sleepingOutsideResorts:
        final dist = _fg.nearestResortDistKm != null
            ? ' a ${_fg.nearestResortDistKm! < 1 ? '${(_fg.nearestResortDistKm! * 1000).round()} m' : '${_fg.nearestResortDistKm!.round()} km'}'
            : '';
        final nextStr = nextCheck != null ? ' Próxima comprobación $nextCheck.' : '';
        return (
          const Color(0xFF94A3B8),
          'GPS en reposo · Fuera de pistas',
          'Estación más cercana$dist.$nextStr Se activará automáticamente al entrar en el mapa 3D.',
        );
      case FriendTrackingMode.checkingResort:
        return (
          const Color(0xFF3B82F6),
          'Comprobando si estás en una estación…',
          'Lectura puntual de bajo consumo.',
        );
      case FriendTrackingMode.permissionNeeded:
        return (
          const Color(0xFFF59E0B),
          'Permiso de ubicación pendiente',
          'Pulsa "Comprobar estación" para activar la detección automática en pistas.',
        );
      case FriendTrackingMode.pausedByUser:
        return (
          const Color(0xFF94A3B8),
          'Compartición en pausa',
          'Tu GPS está apagado. Sigues pudiendo ver a tus amigos en el mapa 3D.',
        );
      case FriendTrackingMode.noBackendConfigured:
        return (
          const Color(0xFFF59E0B),
          'Falta conectar Firebase Realtime Database',
          'Introduce abajo la URL de tu Realtime Database para activar los grupos en directo.',
        );
      case FriendTrackingMode.idleNoGroups:
        return (
          const Color(0xFF94A3B8),
          'GPS inactivo · Sin grupos',
          'Crea o únete a un grupo para localizar amigos en el mapa 3D.',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _fg,
      builder: (context, _) {
        final p = context.cota;
        final (dotColor, statusTitle, statusSub) = _trackingStatusCopy();
        final activeCode = _fg.activeGroup?.code;

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: Text(
              'Grupos de amigos',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: p.textPrimary),
            ),
            actions: [
              if (_fg.isBusy)
                Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: Center(
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: p.accent),
                    ),
                  ),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
            children: [
              if (_fg.lastNotice != null) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFF59E0B)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.info_outline_rounded, size: 18, color: Color(0xFFF59E0B)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _fg.lastNotice!,
                          style: TextStyle(fontSize: 12.5, color: p.textPrimary),
                        ),
                      ),
                      IconButton(
                        onPressed: _fg.clearNotice,
                        icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
                      ),
                    ],
                  ),
                ),
              ],

              // 1. Estado GPS inteligente (solo en pistas) + sin conexión
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: p.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            statusTitle,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: p.textPrimary,
                            ),
                          ),
                        ),
                        if (_fg.groups.isNotEmpty)
                          Switch.adaptive(
                            value: _fg.sharingEnabled,
                            activeTrackColor: p.accent,
                            activeThumbColor: p.accentInk,
                            onChanged: (v) => _fg.setSharingEnabled(v),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      statusSub,
                      style: TextStyle(fontSize: 12, color: p.textSecondary, height: 1.35),
                    ),
                    if (_fg.isOfflineFallback) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF59E0B).withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.5)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.cloud_off_rounded, size: 13, color: Color(0xFFF59E0B)),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Sin conexión · Mostrando últimas ubicaciones guardadas',
                                style: monoStyle(context, size: 10, color: p.textPrimary),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (_fg.groups.isNotEmpty && _fg.sharingEnabled && _fg.isBackendConfigured) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: p.textPrimary,
                              side: BorderSide(color: p.borderStrong),
                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: () => _fg.evaluateResortPresence(
                              requestPermissionIfNeeded: true,
                              forceCheck: true,
                            ),
                            icon: const Icon(Icons.my_location_rounded, size: 14),
                            label: const Text('Comprobar estación', style: TextStyle(fontSize: 12)),
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: p.textPrimary,
                              side: BorderSide(color: p.borderStrong),
                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: _openProfileDialog,
                            icon: Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                color: FriendGroupsScreen.parseHexColor(_fg.avatarColorHex),
                                shape: BoxShape.circle,
                              ),
                            ),
                            label: Text(
                              _fg.displayName.isEmpty ? 'Tu nombre' : _fg.displayName,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          if (!_fg.hasBackgroundPermission && !_fg.isSimulating)
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFF22C55E),
                                side: BorderSide(
                                  color: const Color(0xFF22C55E).withValues(alpha: 0.65),
                                ),
                                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                              onPressed: () async {
                                final granted = await _fg.requestBackgroundLocationAccess();
                                _showSnack(
                                  granted
                                      ? 'Ubicación en segundo plano activada: tus amigos te verán en pistas aunque cierres o bloquees el móvil.'
                                      : (Platform.isIOS
                                          ? 'En Ajustes → COTA → Ubicación elige "Siempre" para compartir incluso con la app cerrada (0% GPS fuera de pistas).'
                                          : 'Selecciona "Permitir todo el tiempo" en Ajustes si quieres compartir sin abrir la app.'),
                                );
                              },
                              icon: const Icon(Icons.shield_outlined, size: 14),
                              label: Text(
                                Platform.isIOS
                                    ? 'Activar Ubicación "Siempre"'
                                    : 'Permitir con pantalla apagada',
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                            ),
                        ],
                      ),
                      if (!_fg.hasBackgroundPermission && !_fg.isSimulating) ...[
                        const SizedBox(height: 8),
                        Text(
                          Platform.isIOS
                              ? 'Consejo iPhone: activa Ubicación "Siempre" para seguir saliendo en directo incluso si bloqueas o cierras la app en pistas (fuera de estaciones el GPS se apaga por completo).'
                              : 'Consejo: activa "Permitir todo el tiempo" para detectar automáticamente cuando entras en pistas sin abrir la app.',
                          style: TextStyle(fontSize: 11, color: p.textMuted, height: 1.35),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // 2. Configuración Firebase Realtime Database (solo visible si falta o se despliega)
              if (!_fg.isBackendConfigured || _showAdvancedDb) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: !_fg.isBackendConfigured ? const Color(0xFFF59E0B) : p.border,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'CONEXIÓN FIREBASE REALTIME DATABASE',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Activa Realtime Database en tu proyecto de Firebase y pega aquí la URL (o guárdala en el secret FIREBASE_RTDB_URL de GitHub para que venga preconfigurada en todas las builds).',
                        style: TextStyle(fontSize: 11.5, color: p.textSecondary, height: 1.35),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _dbUrlCtrl,
                              style: monoStyle(context, size: 11.5),
                              decoration: _inputDecoration(
                                p,
                                'https://tu-proyecto-default-rtdb.europe-west1.firebasedatabase.app',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: p.accent,
                              foregroundColor: p.accentInk,
                              elevation: 0,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: () async {
                              await _fg.setCustomDbUrl(_dbUrlCtrl.text);
                              _showSnack(
                                _fg.isBackendConfigured
                                    ? 'URL de Firebase guardada.'
                                    : 'URL vacía o no válida.',
                              );
                            },
                            child: const Text('Guardar', style: TextStyle(fontSize: 12)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],

              // 3. Botones Crear / Unirse
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: p.accent,
                        foregroundColor: p.accentInk,
                        elevation: 0,
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: _fg.isBusy ? null : _openCreateDialog,
                      icon: const Icon(Icons.group_add_rounded, size: 18),
                      label: const Text(
                        'Crear grupo',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: p.textPrimary,
                        side: BorderSide(color: p.borderStrong),
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: _fg.isBusy ? null : _openJoinDialog,
                      icon: const Icon(Icons.login_rounded, size: 18),
                      label: const Text(
                        'Unirse con código',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // 4. Lista de grupos guardados
              Text(
                'TUS GRUPOS (${_fg.groups.length})',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              const SizedBox(height: 8),

              if (_fg.groups.isEmpty)
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: p.border),
                  ),
                  child: Column(
                    children: [
                      Icon(Icons.groups_outlined, size: 34, color: p.textMuted),
                      const SizedBox(height: 8),
                      Text(
                        'Todavía no tienes ningún grupo',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Crea un grupo y comparte el código de 6 letras con tus amigos para veros en el mapa 3D de pistas aunque os separéis.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, color: p.textSecondary, height: 1.4),
                      ),
                    ],
                  ),
                )
              else
                for (final group in _fg.groups) ...[
                  _buildGroupCard(context, group, isActive: group.code == activeCode),
                  const SizedBox(height: 12),
                ],

              if (_fg.isBackendConfigured) ...[
                const SizedBox(height: 6),
                Center(
                  child: TextButton.icon(
                    onPressed: () => setState(() => _showAdvancedDb = !_showAdvancedDb),
                    icon: Icon(
                      _showAdvancedDb ? Icons.expand_less_rounded : Icons.settings_ethernet_rounded,
                      size: 15,
                      color: p.textMuted,
                    ),
                    label: Text(
                      _showAdvancedDb ? 'Ocultar servidor Firebase' : 'Servidor Firebase',
                      style: TextStyle(fontSize: 11.5, color: p.textMuted),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildGroupCard(
    BuildContext context,
    FriendGroup group, {
    required bool isActive,
  }) {
    final p = context.cota;
    final isCreator = group.isCreator(_fg.deviceId);
    final members = group.sortedMembers(_fg.deviceId);

    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: isActive ? p.accent : p.border, width: isActive ? 1.4 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            group.name,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: p.textPrimary,
                            ),
                          ),
                          if (isActive)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: p.accent,
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                'ACTIVO',
                                style: monoStyle(
                                  context,
                                  size: 8.5,
                                  weight: FontWeight.w700,
                                  color: p.accentInk,
                                ),
                              ),
                            ),
                          if (isCreator)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: p.surface2,
                                borderRadius: BorderRadius.circular(99),
                                border: Border.all(color: p.border),
                              ),
                              child: Text(
                                'CREADOR',
                                style: monoStyle(context, size: 8.5, color: p.textSecondary),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      GestureDetector(
                        onTap: () => _copyInviteCode(group),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: p.bg,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: p.borderStrong),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'CÓDIGO: ${group.code}',
                                style: monoStyle(
                                  context,
                                  size: 11.5,
                                  weight: FontWeight.w700,
                                  letterSpacing: 1.2,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Icon(Icons.copy_rounded, size: 13, color: p.textSecondary),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!isActive)
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: p.textPrimary,
                      side: BorderSide(color: p.borderStrong),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                    ),
                    onPressed: () => _fg.selectActiveGroup(group.code),
                    child: const Text('Activar', style: TextStyle(fontSize: 11.5)),
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: p.border),
          for (int i = 0; i < members.length; i++) ...[
            if (i > 0) Divider(height: 1, color: p.border),
            _buildMemberRow(context, members[i]),
          ],
          Divider(height: 1, color: p.border),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                TextButton.icon(
                  onPressed: () async {
                    if (!isActive) await _fg.selectActiveGroup(group.code);
                    final ok = await _fg.refreshActiveGroupOnce();
                    _showSnack(
                      ok
                          ? 'Ubicaciones sincronizadas.'
                          : 'Sin conexión: manteniendo últimas ubicaciones guardadas.',
                    );
                  },
                  icon: Icon(Icons.sync_rounded, size: 15, color: p.textSecondary),
                  label: Text(
                    'Actualizar',
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () => _confirmDeleteOrLeave(group),
                  icon: Icon(
                    isCreator ? Icons.delete_outline_rounded : Icons.logout_rounded,
                    size: 15,
                    color: isCreator ? const Color(0xFFEF4444) : p.textSecondary,
                  ),
                  label: Text(
                    isCreator ? 'Eliminar grupo' : 'Salir',
                    style: TextStyle(
                      fontSize: 12,
                      color: isCreator ? const Color(0xFFEF4444) : p.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMemberRow(BuildContext context, FriendMemberLocation m) {
    final p = context.cota;
    final isSelf = m.memberId == _fg.deviceId;
    final isLive = m.isLiveAt() && !_fg.isOfflineFallback;
    final col = FriendGroupsScreen.parseHexColor(m.colorHex);

    final locParts = <String>[
      if (m.resortName != null && m.resortName!.isNotEmpty) m.resortName!,
      if (m.pisteOrLift != null && m.pisteOrLift!.isNotEmpty) m.pisteOrLift!,
      if (m.altitudeM != null) '${m.altitudeM!.round()} m',
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: col,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white.withValues(alpha: 0.85), width: 1.8),
            ),
            alignment: Alignment.center,
            child: Text(
              m.initials,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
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
                        isSelf ? '${m.name} (Tú)' : m.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: p.textPrimary,
                        ),
                      ),
                    ),
                    if (m.hasCoordinates) ...[
                      const SizedBox(width: 6),
                      Container(
                        width: 6.5,
                        height: 6.5,
                        decoration: BoxDecoration(
                          color: isLive ? const Color(0xFF22C55E) : const Color(0xFFF59E0B),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  m.freshnessLabel(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: monoStyle(
                    context,
                    size: 10,
                    color: isLive
                        ? (p.isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D))
                        : p.textMuted,
                  ),
                ),
                if (locParts.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    locParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: p.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          if (m.resortId != null && widget.onOpenResort != null) ...[
            const SizedBox(width: 6),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: p.textPrimary,
                side: BorderSide(color: p.borderStrong),
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () {
                Navigator.of(context).pop();
                widget.onOpenResort!(m.resortId!);
              },
              child: const Text('Ver 3D', style: TextStyle(fontSize: 11)),
            ),
          ],
        ],
      ),
    );
  }
}
