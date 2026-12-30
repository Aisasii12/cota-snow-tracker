import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import '../models/friend_group.dart';
import '../models/resort.dart';
import '../services/app_controller.dart';
import '../services/native_bridge.dart';
import '../services/update_service.dart';
import '../theme/app_theme.dart';
import '../widgets/birth_date_picker.dart';
import '../widgets/ios_update_sheet.dart';
import '../widgets/resort_card.dart';
import '../widgets/resort_logo.dart';
import '../widgets/ski_map_3d.dart';
import 'alerts_sheet.dart';
import 'friend_groups_screen.dart';
import 'resort_detail_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  final AppController controller;

  const HomeScreen({super.key, required this.controller});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tabIndex = 0;
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  bool _birthDateNoticeDismissed = false;
  bool _openingQuickGroupMap = false;

  Future<void> _pickBirthDateFromNotice() async {
    widget.controller.triggerTapFeedback();
    final picked = await showCotaBirthDatePicker(
      context,
      initialDate: widget.controller.userBirthDate,
    );
    if (picked != null) {
      await widget.controller.setUserBirthDate(picked);
    }
  }


  StreamSubscription<AlertRecord>? _inAppAlertSub;
  StreamSubscription<String>? _openResortSub;
  StreamSubscription<void>? _openUpdateSub;
  StreamSubscription<void>? _nativeOpenUpdateSub;
  AlertRecord? _activeBanner;
  Timer? _bannerTimer;

  static const _allSortOptions = [
    (ResortSortKey.country, 'País · A–Z'),
    (ResortSortKey.snowDepth, 'Espesor (cm)'),
    (ResortSortKey.kmOpen, 'Km abiertos'),
    (ResortSortKey.kmTotal, 'Km totales'),
    (ResortSortKey.forfaitPrice, 'Forfait (€)'),
    (ResortSortKey.name, 'Nombre'),
  ];

  static const _favSortOptions = [
    (ResortSortKey.snowDepth, 'Espesor (cm)'),
    (ResortSortKey.kmOpen, 'Km abiertos'),
    (ResortSortKey.kmTotal, 'Km totales'),
    (ResortSortKey.forfaitPrice, 'Forfait (€)'),
    (ResortSortKey.name, 'Nombre'),
  ];

  @override
  void initState() {
    super.initState();
    _inAppAlertSub = widget.controller.notificationService.inAppAlerts.listen((rec) {
      if (!mounted) return;
      _bannerTimer?.cancel();
      setState(() => _activeBanner = rec);
      _bannerTimer = Timer(const Duration(seconds: 6), () {
        if (mounted) setState(() => _activeBanner = null);
      });
    });
    _openResortSub = widget.controller.notificationService.openResortRequests.listen((resortId) {
      if (!mounted) return;
      _openResortById(resortId);
    });
    _openUpdateSub = widget.controller.notificationService.openUpdateRequests.listen((_) {
      if (!mounted) return;
      _handleOpenUpdateNotification();
    });
    _nativeOpenUpdateSub = NativeBridge.openUpdateStream.listen((_) {
      if (!mounted) return;
      _handleOpenUpdateNotification();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.controller.notificationService.pendingOpenUpdate) {
        _handleOpenUpdateNotification();
      }
    });
  }

  @override
  void dispose() {
    _inAppAlertSub?.cancel();
    _openResortSub?.cancel();
    _openUpdateSub?.cancel();
    _bannerTimer?.cancel();
    _nativeOpenUpdateSub?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleOpenUpdateNotification() async {
    widget.controller.notificationService.pendingOpenUpdate = false;
    Navigator.of(context).popUntil((route) => route.isFirst);
    final fresh = await widget.controller.checkForUpdates();
    if (!mounted) return;
    if (fresh.status != UpdateStatus.updateAvailable || fresh.release == null) {
      _openSettings();
    }
  }

  void _openResortById(String id) {
    final r = widget.controller.resortById(id);
    if (r == null) return;
    widget.controller.triggerTapFeedback();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ResortDetailScreen(
          controller: widget.controller,
          resortId: r.id,
          onRequestFavoriteToggle: _handleFavoriteTap,
        ),
      ),
    );
  }

  Future<void> _handleFavoriteTap(Resort resort) async {
    if (!widget.controller.isFavorite(resort.id)) {
      await widget.controller.addFavorite(resort.id);
      return;
    }

    final p = context.cota;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: p.borderStrong),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ResortLogo(resort: resort, size: 54, borderRadius: 14),
              const SizedBox(height: 12),
              Text(
                'Quitar de favoritos',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: p.textPrimary),
              ),
              const SizedBox(height: 6),
              Text(
                '¿Seguro que quieres quitar ${resort.name} de tus favoritos? Podrás volver a añadirla cuando quieras desde Todas.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: p.textSecondary, height: 1.45),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: p.textPrimary,
                        side: BorderSide(color: p.borderStrong),
                        minimumSize: const Size.fromHeight(42),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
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
                        minimumSize: const Size.fromHeight(42),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () => Navigator.of(ctx).pop(true),
                      child: const Text('Quitar'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    if (confirmed == true) {
      await widget.controller.removeFavorite(resort.id);
    }
  }

  Future<void> _handleNotifTap(Resort resort) async {
    final nowSub = await widget.controller.toggleSubscription(resort.id);
    if (nowSub && !widget.controller.notificationsEnabled && mounted) {
      final p = context.cota;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: p.surface2,
            content: Text(
              'Guardado para ${resort.name}. Activa las notificaciones globales en Ajustes.',
              style: TextStyle(color: p.textPrimary, fontSize: 12.5),
            ),
          ),
        );
    }
  }

  void _openAlertsSheet() {
    widget.controller.triggerTapFeedback();
    widget.controller.markAllAlertsRead();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AlertsSheet(
        controller: widget.controller,
        onOpenResort: _openResortById,
      ),
    );
  }

  void _openFriendsGroups() {
    widget.controller.triggerTapFeedback();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FriendGroupsScreen(
          controller: widget.controller,
          onOpenResort: _openResortById,
        ),
      ),
    );
  }

  Future<void> _openQuickGroup3DMap() async {
    if (_openingQuickGroupMap) return;
    final c = widget.controller;
    final fg = c.friendGroupService;
    if (fg.activeGroup == null) return;

    c.triggerTapFeedback();
    setState(() => _openingQuickGroupMap = true);
    Resort? target;
    try {
      target = await fg.resolveNearestResortForQuickMap(
        allResorts: c.resorts,
        favoriteIds: c.favorites,
        requestPermissionIfNeeded: true,
      );
    } finally {
      if (mounted) setState(() => _openingQuickGroupMap = false);
    }
    if (!mounted || target == null) return;

    final resortId = target.id;
    unawaited(c.refreshResortDetail(resortId));

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ListenableBuilder(
          listenable: c,
          builder: (ctx, _) {
            final liveResort = c.resortById(resortId) ?? target!;
            final activeGrp = c.friendGroupService.activeGroup;
            final friendsHere =
                c.friendGroupService.membersForResort(liveResort, includeSelf: false);
            return Scaffold(
              appBar: AppBar(
                titleSpacing: 0,
                title: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Mapa 3D · ${liveResort.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                    Text(
                      activeGrp != null
                          ? '${activeGrp.name} · ${friendsHere.isEmpty ? 'Ubicaciones del grupo' : '${friendsHere.length} amigo${friendsHere.length == 1 ? '' : 's'} en esta estación'}'
                          : '${liveResort.pistesOpen}/${liveResort.pistesTotal} pistas abiertas · Satélite 3D',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle(ctx, size: 10, color: ctx.cota.textMuted),
                    ),
                  ],
                ),
                actions: [
                  IconButton(
                    tooltip: 'Detalles de la estación',
                    onPressed: () {
                      Navigator.of(ctx).pushReplacement(
                        MaterialPageRoute(
                          builder: (_) => ResortDetailScreen(
                            controller: c,
                            resortId: liveResort.id,
                            onRequestFavoriteToggle: _handleFavoriteTap,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.info_outline_rounded, size: 20),
                  ),
                ],
              ),
              body: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: SkiMap3D(
                    resort: liveResort,
                    controller: c,
                    fullscreen: true,
                    initialFocusFriends: true,
                    onTapHaptic: c.triggerTapFeedback,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildActiveGroupQuickMapFab(BuildContext context, AppController c) {
    final fg = c.friendGroupService;
    final group = fg.activeGroup!;
    final targetResort = fg.preferredQuickMapResort(c.resorts, c.favorites);
    final inResort = fg.isInsideResortMode;
    final friendsInTarget = targetResort != null
        ? fg.membersForResort(targetResort, includeSelf: false)
        : const <FriendMemberLocation>[];

    final String subtitle;
    if (inResort && fg.currentResortName != null) {
      subtitle = 'EN PISTAS · ${fg.currentResortName}';
    } else if (fg.nearestResortName != null && fg.nearestResortDistKm != null) {
      subtitle = '${fg.nearestResortName} · ${fg.nearestResortDistKm!.round()} km';
    } else if (targetResort != null) {
      subtitle = targetResort.name;
    } else {
      subtitle = group.name;
    }

    return _GroupMapFab(
      inResort: inResort,
      isLoading: _openingQuickGroupMap,
      isOffline: fg.isOfflineFallback,
      friendsHereCount: friendsInTarget.length,
      subtitle: subtitle,
      onTap: _openQuickGroup3DMap,
    );
  }

  void _openSettings() {
    widget.controller.triggerTapFeedback();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(controller: widget.controller),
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
        final isFavTab = _tabIndex == 0;

        if (!c.isLoaded) {
          return Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'COTA',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 6,
                      color: p.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2, color: p.accent),
                  ),
                ],
              ),
            ),
          );
        }

        final sortKey = isFavTab ? c.favSortKey : c.allSortKey;
        final sortAsc = isFavTab ? c.favSortAsc : c.allSortAsc;
        final sortOptions = isFavTab ? _favSortOptions : _allSortOptions;

        List<Resort> baseList = isFavTab
            ? c.resorts.where((r) => c.isFavorite(r.id)).toList()
            : List<Resort>.from(c.resorts);

        final q = _query.trim().toLowerCase();
        if (q.isNotEmpty) {
          baseList = baseList
              .where(
                (r) =>
                    r.name.toLowerCase().contains(q) ||
                    r.location.toLowerCase().contains(q) ||
                    r.country.toLowerCase().contains(q) ||
                    r.range.toLowerCase().contains(q),
              )
              .toList();
        }

        final unread = c.unreadAlertsCount;

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 14,
            title: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: p.borderStrong),
                  ),
                  child: Icon(Icons.terrain_rounded, size: 18, color: p.textPrimary),
                ),
                const SizedBox(width: 9),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'COTA',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 3.0,
                          color: p.textPrimary,
                        ),
                      ),
                      Text(
                        'ESPAÑA · ANDORRA',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: monoStyle(context, size: 8.5, color: p.textMuted, letterSpacing: 0.8),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  _circleHeaderBtn(
                    context,
                    icon: c.friendGroupService.activeGroup != null
                        ? Icons.groups_rounded
                        : Icons.groups_outlined,
                    tooltip: 'Grupos de amigos',
                    onTap: _openFriendsGroups,
                  ),
                  if (c.friendGroupService.activeGroup != null)
                    Positioned(
                      right: 1,
                      top: 1,
                      child: Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: c.friendGroupService.trackingMode.name == 'activeInResort'
                              ? const Color(0xFF22C55E)
                              : p.accent,
                          shape: BoxShape.circle,
                          border: Border.all(color: p.bg, width: 1.6),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 6),
              Stack(
                clipBehavior: Clip.none,
                children: [
                  _circleHeaderBtn(
                    context,
                    icon: Icons.notifications_none_rounded,
                    tooltip: 'Alertas de nevada',
                    onTap: _openAlertsSheet,
                  ),
                  if (unread > 0)
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 17, minHeight: 17),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: p.accent,
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(color: p.bg, width: 2),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '$unread',
                          style: monoStyle(
                            context,
                            size: 9.5,
                            weight: FontWeight.w700,
                            color: p.accentInk,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 6),
              _circleHeaderBtn(
                context,
                icon: Icons.tune_rounded,
                tooltip: 'Ajustes',
                onTap: _openSettings,
              ),
              const SizedBox(width: 12),
            ],
          ),
          body: Stack(
            children: [
              RefreshIndicator(
                color: p.accent,
                backgroundColor: p.surface,
                onRefresh: () => c.syncNow(),
                child: ListView(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    8,
                    16,
                    c.friendGroupService.activeGroup != null ? 92 : 24,
                  ),
                  children: [
                    if (c.updateResult?.status == UpdateStatus.updateAvailable &&
                        c.updateResult?.release != null &&
                        !c.updateBannerDismissed) ...[
                      Builder(
                        builder: (context) {
                          final release = c.updateResult!.release!;
                          final sizeLabel = Platform.isAndroid && release.apkSizeMb != null
                              ? ' · ${release.apkSizeMb!.toStringAsFixed(1)} MB'
                              : (Platform.isIOS && release.ipaSizeMb != null
                                  ? ' · ${release.ipaSizeMb!.toStringAsFixed(1)} MB'
                                  : '');
                          return Container(
                            padding: const EdgeInsets.all(14),
                            margin: const EdgeInsets.only(bottom: 12),
                            decoration: BoxDecoration(
                              color: p.surface,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: p.borderStrong),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(
                                        color: p.accent,
                                        borderRadius: BorderRadius.circular(9),
                                      ),
                                      child: Icon(
                                        Icons.system_update_rounded,
                                        size: 18,
                                        color: p.accentInk,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Nueva versión v${release.version}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w700,
                                              color: p.textPrimary,
                                            ),
                                          ),
                                          Text(
                                            'Instalada v${c.currentVersion}$sizeLabel',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: monoStyle(
                                              context,
                                              size: 10.5,
                                              color: p.textMuted,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (!c.isDownloadingUpdate) ...[
                                      const SizedBox(width: 8),
                                      GestureDetector(
                                        onTap: c.dismissUpdateBanner,
                                        child: Icon(
                                          Icons.close_rounded,
                                          size: 18,
                                          color: p.textMuted,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 10),
                                if (c.isDownloadingUpdate) ...[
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
                                  const SizedBox(height: 7),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(99),
                                    child: LinearProgressIndicator(
                                      value: c.updateDownloadProgress > 0
                                          ? c.updateDownloadProgress
                                          : null,
                                      minHeight: 8,
                                      backgroundColor: p.surface3,
                                      valueColor: AlwaysStoppedAnimation(p.accent),
                                    ),
                                  ),
                                ] else if (c.updateDownloadCompleted) ...[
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
                                              ? 'Descarga terminada · Elige SideStore, AltStore o Archivos para instalar.'
                                              : 'Descarga terminada · Abre el instalador para completar la actualización.',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: p.textPrimary,
                                            height: 1.35,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ] else ...[
                                  Text(
                                    c.updateDownloadError ??
                                        (Platform.isIOS
                                            ? (c.detectedIosInstaller != null
                                                ? 'Actualiza en 1 toque con ${c.detectedIosInstaller!.displayName} sin perder tus datos.'
                                                : 'Actualiza fácilmente desde el iPhone (SideStore, AltStore o .ipa directo).')
                                            : 'Actualiza directamente sin perder tus favoritos ni alertas.'),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: p.textSecondary,
                                      height: 1.35,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  SizedBox(
                                    width: double.infinity,
                                    height: 38,
                                    child: ElevatedButton.icon(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: p.accent,
                                        foregroundColor: p.accentInk,
                                        elevation: 0,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                      ),
                                      onPressed: () async {
                                        if (Platform.isAndroid) {
                                          await c.installLatestAndroidApk();
                                        } else if (Platform.isIOS &&
                                            c.detectedIosInstaller != null &&
                                            release.hasIpa) {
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
                                            : Icons.download_rounded,
                                        size: 16,
                                      ),
                                      label: Text(
                                        Platform.isAndroid
                                            ? 'Actualizar ahora'
                                            : (c.detectedIosInstaller != null
                                                ? 'Actualizar con ${c.detectedIosInstaller!.displayName}'
                                                : 'Actualizar en iPhone'),
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (Platform.isIOS) ...[
                                    const SizedBox(height: 4),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: TextButton(
                                        style: TextButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 2,
                                          ),
                                          minimumSize: Size.zero,
                                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        onPressed: () => showIosUpdateSheet(context, c),
                                        child: Text(
                                          'Más opciones / fuente automática',
                                          style: TextStyle(fontSize: 11, color: p.textMuted),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ],
                            ),
                          );
                        },
                      ),
                    ],
                    if (!c.notificationsEnabled) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: p.borderStrong),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Notificaciones globales silenciadas',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: p.textSecondary),
                              ),
                            ),
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: () => c.setNotificationsEnabled(true),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(99),
                                  border: Border.all(color: p.borderStrong),
                                ),
                                child: Text(
                                  'Activar',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: p.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (c.userBirthDate == null && !_birthDateNoticeDismissed) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: p.borderStrong),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.cake_outlined, size: 18, color: p.textPrimary),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Configura tu fecha de nacimiento',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: p.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  'Para calcular el precio real de tu forfait',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 11, color: p.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: _pickBirthDateFromNotice,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: p.accent,
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                'Elegir',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: p.accentInk,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () => setState(() => _birthDateNoticeDismissed = true),
                            child: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
                          ),
                        ],
                      ),
                    ),
                  ],
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Expanded(
                          child: Text(
                            isFavTab ? 'Favoritos' : 'Todas las estaciones',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.headlineMedium,
                          ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: c.isSyncing
                              ? null
                              : () {
                                  c.triggerTapFeedback();
                                  c.syncNow(silent: false);
                                },
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: !c.isSyncing && !c.isLiveConnected
                                  ? p.surface
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(99),
                              border: !c.isSyncing && !c.isLiveConnected
                                  ? Border.all(color: p.borderStrong)
                                  : null,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (c.isSyncing) ...[
                                  SizedBox(
                                    width: 9,
                                    height: 9,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.5,
                                      color: p.accent,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                ] else ...[
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: c.isLiveConnected ? p.accent : p.textMuted,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Text(
                                  c.isSyncing
                                      ? 'SYNC...'
                                      : (c.isLiveConnected
                                          ? 'LIVE · ${c.livePollSeconds}s'
                                          : 'LOCAL · REINTENTAR'),
                                  style: monoStyle(
                                    context,
                                    size: 10,
                                    color: !c.isSyncing && !c.isLiveConnected
                                        ? p.textPrimary
                                        : p.textMuted,
                                  ),
                                ),
                                if (!c.isSyncing && !c.isLiveConnected) ...[
                                  const SizedBox(width: 4),
                                  Icon(Icons.refresh_rounded, size: 12, color: p.textPrimary),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _query = v),
                      style: TextStyle(fontSize: 13.5, color: p.textPrimary),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: p.surface,
                        hintText:
                            isFavTab ? 'Buscar en favoritos…' : 'Buscar estación, valle o país…',
                        hintStyle: TextStyle(fontSize: 13, color: p.textMuted),
                        prefixIcon: Icon(Icons.search_rounded, size: 18, color: p.textMuted),
                        suffixIcon: _query.isNotEmpty
                            ? IconButton(
                                icon: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _query = '');
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(vertical: 11),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: p.borderStrong),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 32,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: sortOptions.length,
                              separatorBuilder: (_, _) => const SizedBox(width: 6),
                              itemBuilder: (context, idx) {
                                final (key, label) = sortOptions[idx];
                                final active = sortKey == key;
                                return GestureDetector(
                                  onTap: () => c.setSort(forFavorites: isFavTab, key: key),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 11),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: active ? p.accent : p.surface,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(color: active ? p.accent : p.border),
                                    ),
                                    child: Text(
                                      label,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                                        color: active ? p.accentInk : p.textSecondary,
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: () => c.setSort(
                            forFavorites: isFavTab,
                            key: sortKey,
                            asc: !sortAsc,
                          ),
                          child: Container(
                            height: 32,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: p.surface2,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: p.borderStrong),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  sortAsc
                                      ? Icons.arrow_upward_rounded
                                      : Icons.arrow_downward_rounded,
                                  size: 13,
                                  color: p.textPrimary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  sortAsc ? 'ASC' : 'DESC',
                                  style: monoStyle(context, size: 10.5, weight: FontWeight.w600),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (isFavTab && c.favorites.isEmpty)
                      _buildEmptyFavorites(context)
                    else if (baseList.isEmpty)
                      _buildEmptySearch(context)
                    else if (!isFavTab && sortKey == ResortSortKey.country)
                      ..._buildCountryGroupedList(baseList, sortAsc, sortKey)
                    else
                      ...c
                          .sortedResorts(baseList, sortKey, sortAsc)
                          .map((r) => Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: ResortCard(
                                  resort: r,
                                  forfait: c.forfaitForResort(r),
                                  isFavorite: c.isFavorite(r.id),
                                  isSubscribed: c.isSubscribed(r.id),
                                  globalNotificationsEnabled: c.notificationsEnabled,
                                  activeSort: sortKey,
                                  onTap: () => _openResortById(r.id),
                                  onFavoriteTap: () => _handleFavoriteTap(r),
                                  onNotificationTap: () => _handleNotifTap(r),
                                ),
                              )),
                  ],
                ),
              ),
              if (_activeBanner != null)
                Positioned(
                  top: 8,
                  left: 12,
                  right: 12,
                  child: _buildFloatingBanner(_activeBanner!),
                ),
            ],
          ),
          floatingActionButton: c.friendGroupService.activeGroup != null
              ? _buildActiveGroupQuickMapFab(context, c)
              : null,
          floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
          bottomNavigationBar: Container(
            decoration: BoxDecoration(
              color: p.bg,
              border: Border(top: BorderSide(color: p.border)),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: _bottomNavButton(
                        context,
                        label: 'Favoritos',
                        count: c.favorites.length,
                        icon: _tabIndex == 0 ? Icons.star_rounded : Icons.star_outline_rounded,
                        active: _tabIndex == 0,
                        onTap: () {
                          c.triggerTapFeedback();
                          setState(() {
                            _tabIndex = 0;
                            _query = '';
                            _searchCtrl.clear();
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _bottomNavButton(
                        context,
                        label: 'Todas',
                        count: c.resorts.length,
                        icon: Icons.terrain_rounded,
                        active: _tabIndex == 1,
                        onTap: () {
                          c.triggerTapFeedback();
                          setState(() {
                            _tabIndex = 1;
                            _query = '';
                            _searchCtrl.clear();
                          });
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _buildCountryGroupedList(List<Resort> baseList, bool asc, ResortSortKey sortKey) {
    final c = widget.controller;
    final p = context.cota;
    final countries = asc ? ['Andorra', 'España'] : ['España', 'Andorra'];
    final widgets = <Widget>[];

    for (final country in countries) {
      final group = baseList.where((r) => r.country == country).toList();
      if (group.isEmpty) continue;
      final ordered = c.sortedResorts(group, ResortSortKey.name, asc);

      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                country.toUpperCase(),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.5,
                  color: p.textSecondary,
                ),
              ),
              Text(
                '${ordered.length} ${ordered.length == 1 ? 'estación' : 'estaciones'}',
                style: monoStyle(context, size: 10.5, color: p.textMuted),
              ),
            ],
          ),
        ),
      );
      widgets.add(Divider(height: 1, color: p.border));
      widgets.add(const SizedBox(height: 8));

      for (final r in ordered) {
        widgets.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: ResortCard(
              resort: r,
              forfait: c.forfaitForResort(r),
              isFavorite: c.isFavorite(r.id),
              isSubscribed: c.isSubscribed(r.id),
              globalNotificationsEnabled: c.notificationsEnabled,
              activeSort: sortKey,
              onTap: () => _openResortById(r.id),
              onFavoriteTap: () => _handleFavoriteTap(r),
              onNotificationTap: () => _handleNotifTap(r),
            ),
          ),
        );
      }
      widgets.add(const SizedBox(height: 10));
    }

    return widgets;
  }

  Widget _buildEmptyFavorites(BuildContext context) {
    final p = context.cota;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 34),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.border),
      ),
      child: Column(
        children: [
          Icon(Icons.star_outline_rounded, size: 32, color: p.textMuted),
          const SizedBox(height: 10),
          Text(
            'Sin estaciones en favoritos',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: p.textPrimary),
          ),
          const SizedBox(height: 6),
          Text(
            'Explora todas las estaciones de España y Andorra y guarda tus favoritas para ver sus webcams, pistas y nevadas al instante.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: p.textSecondary, height: 1.45),
          ),
          const SizedBox(height: 16),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: p.accent,
              foregroundColor: p.accentInk,
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => setState(() => _tabIndex = 1),
            child: const Text('Ver todas las estaciones'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptySearch(BuildContext context) {
    final p = context.cota;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 30),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Column(
        children: [
          Text(
            'Sin resultados para "$_query"',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            'Prueba con otro nombre, cordillera o país.',
            style: TextStyle(fontSize: 12.5, color: p.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _circleHeaderBtn(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final p = context.cota;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: p.surface,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: p.border),
            ),
            child: Icon(icon, size: 18, color: p.textPrimary),
          ),
        ),
      ),
    );
  }

  Widget _bottomNavButton(
    BuildContext context, {
    required String label,
    required int count,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    final p = context.cota;
    return Material(
      color: active ? p.accent : p.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: active ? p.accent : p.border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 17, color: active ? p.accentInk : p.textSecondary),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: active ? p.accentInk : p.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                decoration: BoxDecoration(
                  color: active
                      ? p.accentInk.withValues(alpha: 0.14)
                      : p.surface2,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(
                  '$count',
                  style: monoStyle(
                    context,
                    size: 10.5,
                    weight: FontWeight.w700,
                    color: active ? p.accentInk : p.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingBanner(AlertRecord rec) {
    final p = context.cota;
    return Material(
      color: p.surface,
      borderRadius: BorderRadius.circular(16),
      elevation: 10,
      child: InkWell(
        onTap: () {
          setState(() => _activeBanner = null);
          _openResortById(rec.resortId);
        },
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: p.borderStrong),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      rec.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: p.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: () => setState(() => _activeBanner = null),
                    child: Icon(Icons.close_rounded, size: 16, color: p.textMuted),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                rec.body,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: p.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GroupMapFab extends StatefulWidget {
  final bool inResort;
  final bool isLoading;
  final bool isOffline;
  final int friendsHereCount;
  final String subtitle;
  final VoidCallback onTap;

  const _GroupMapFab({
    required this.inResort,
    required this.isLoading,
    required this.isOffline,
    required this.friendsHereCount,
    required this.subtitle,
    required this.onTap,
  });

  @override
  State<_GroupMapFab> createState() => _GroupMapFabState();
}

class _GroupMapFabState extends State<_GroupMapFab> with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );
    if (widget.inResort) {
      _pulseCtrl.repeat(reverse: true);
    }
  }

  @override
  void didUpdateWidget(covariant _GroupMapFab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.inResort && !_pulseCtrl.isAnimating) {
      _pulseCtrl.repeat(reverse: true);
    } else if (!widget.inResort && _pulseCtrl.isAnimating) {
      _pulseCtrl.stop();
      _pulseCtrl.value = 0.0;
    }
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.cota;
    const liveGreen = Color(0xFF16A34A);
    const liveGlow = Color(0xFF22C55E);
    final bg = widget.inResort ? liveGreen : p.accent;
    final fg = widget.inResort ? Colors.white : p.accentInk;

    return AnimatedBuilder(
      animation: _pulseCtrl,
      builder: (context, child) {
        final t = widget.inResort ? _pulseCtrl.value : 0.0;
        return Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            boxShadow: [
              if (widget.inResort)
                BoxShadow(
                  color: liveGlow.withValues(alpha: 0.28 + 0.34 * t),
                  blurRadius: 12 + 12 * t,
                  spreadRadius: 1 + 3.5 * t,
                )
              else
                BoxShadow(
                  color: Colors.black.withValues(alpha: p.isDark ? 0.45 : 0.22),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
            ],
          ),
          child: child,
        );
      },
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: widget.isLoading ? null : widget.onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 235),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(13, 9, 15, 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.isLoading)
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: fg),
                    )
                  else
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Icon(Icons.terrain_rounded, size: 20, color: fg),
                        Positioned(
                          right: -3,
                          top: -3,
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: widget.isOffline
                                  ? const Color(0xFFF59E0B)
                                  : (widget.inResort ? const Color(0xFFBBF7D0) : liveGlow),
                              shape: BoxShape.circle,
                              border: Border.all(color: bg, width: 1.4),
                            ),
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Mapa 3D',
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: fg,
                                height: 1.1,
                              ),
                            ),
                            if (widget.friendsHereCount > 0) ...[
                              const SizedBox(width: 5),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: fg.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: Text(
                                  '${widget.friendsHereCount}',
                                  style: monoStyle(
                                    context,
                                    size: 9.5,
                                    weight: FontWeight.w700,
                                    color: fg,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 1),
                        Text(
                          widget.isLoading ? 'Localizando…' : widget.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: monoStyle(
                            context,
                            size: 9.5,
                            weight: FontWeight.w600,
                            color: fg.withValues(alpha: 0.88),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
