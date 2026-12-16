import '../settings/settings_scaffold.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/settings_search_target.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:hive/hive.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/models/media_item.dart';
import '../../core/profiles/viewer_profile.dart';
import '../../core/profiles/viewer_profile_avatar.dart';
import '../../core/profiles/profile_lock_store.dart';
import 'profile_lock_gate.dart';
import '../../core/profiles/profile_picker_artwork.dart';
import '../../core/app_config.dart';
import '../auth/auth_cubit.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/image_fade.dart';
import '../../core/ui/native_cover_provider.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/tv/tv_alert_dialog.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/tv/tv_list_focusable.dart';
import '../../l10n/l10n.dart';
import '../home/cubit/home_cubit.dart';
import '../stats/stats_screen.dart';
import 'viewer_profile_editor_screen.dart';

const Object kViewerProfileHeroTag = 'viewer-profile-selector';

String _pickerBackdropUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host != 'image.tmdb.org') return url;
  final segments = uri.pathSegments;
  if (segments.length < 4 ||
      segments[0] != 't' ||
      segments[1] != 'p' ||
      !const {'w500', 'w780'}.contains(segments[2])) {
    return url;
  }
  return uri
      .replace(
        pathSegments: [...segments.take(2), 'w1280', ...segments.skip(3)],
      )
      .toString();
}

enum _RecoveryAction { dismiss, restore }

class ProfilePickerRoute extends MaterialPageRoute<void> {
  ProfilePickerRoute({required super.builder, required this.reduceMotion});

  final bool reduceMotion;

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : const Duration(milliseconds: 160);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(opacity: animation, child: child);
}

class ViewerProfilesScreen extends StatefulWidget {
  const ViewerProfilesScreen({
    super.key,
    this.selectionOnly = false,
    this.onSelected,
    this.onProfilePrepared,
    this.onSwitchProfile,
  });

  final bool selectionOnly;
  final VoidCallback? onSelected;
  final VoidCallback? onProfilePrepared;
  final VoidCallback? onSwitchProfile;

  @override
  State<ViewerProfilesScreen> createState() => _ViewerProfilesScreenState();
}

class _ViewerProfilesScreenState extends State<ViewerProfilesScreen>
    with TickerProviderStateMixin {
  late final AnimationController _pickerEntrance;
  late final Animation<double> _screenOpacity;
  late final Animation<Offset> _screenSlide;
  late final Animation<double> _titleOpacity;
  late final Animation<double> _footerOpacity;
  final _enableSelectionHero = ValueNotifier(false);
  static const _avatarArrivalMs = 210;
  late final _avatarGlide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 310),
  );
  // Clock for the katana slash: runs from the tap until the picker closes, so
  // the slash keeps repeating for as long as the profile takes to load.
  static const _slashSpanMs = 300000.0;
  late final _slash = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300000),
  );
  ({ViewerProfile profile, Rect origin, double diameter})? _flyingAvatar;
  final _pickerBounds = GlobalKey();
  bool _selecting = false;
  Set<String> _lockedProfileIds = {};
  int _lockBadgeLoad = 0;
  bool _managingProfiles = false;
  String? _pickerArtworkUrl;
  ProfilePickerArtwork? _pickerArtwork;
  Timer? _artworkRotation;

  ViewerProfileStore get _profiles => sl<ViewerProfileStore>();

  /// The signed-in account's photo, for the default profile's face. Absent
  /// in widget tests and when signed out — callers fall back to icons.
  String? _accountPhoto() =>
      sl.isRegistered<AuthCubit>() ? sl<AuthCubit>().state.avatarUrl : null;

  MediaItem? _pickerBackdropItem() {
    if (!sl.isRegistered<HomeCubit>()) return null;
    for (final item in sl<HomeCubit>().state.heroItems) {
      if (item.isAdult) continue;
      final art = item.banner ?? item.cover;
      if (art != null && art.isNotEmpty) return item;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _pickerEntrance = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _screenOpacity = CurvedAnimation(
      parent: _pickerEntrance,
      curve: Curves.easeOutCubic,
    );
    _screenSlide = Tween<Offset>(
      begin: const Offset(0, 0.08),
      end: Offset.zero,
    ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(_pickerEntrance);
    _titleOpacity = CurvedAnimation(
      parent: _pickerEntrance,
      curve: const Interval(0, 0.3, curve: Curves.easeOutCubic),
    );
    _footerOpacity = CurvedAnimation(
      parent: _pickerEntrance,
      curve: const Interval(0.7, 1, curve: Curves.easeOutCubic),
    );
    if (widget.selectionOnly) {
      unawaited(_refreshLockBadges());
      if (Hive.isBoxOpen(ViewerProfileStore.boxName)) {
        final artwork = _pickerArtwork = ProfilePickerArtwork(
          box: Hive.box(ViewerProfileStore.boxName),
          fetchManifest: () async => (await sl<Dio>().get<Object>(
            kProfilePickerArtworkManifestUrl,
            options: Options(receiveTimeout: const Duration(seconds: 4)),
          )).data,
        );
        _pickerArtworkUrl = artwork.cachedUrl;
        if (sl.isRegistered<Dio>()) unawaited(_loadNextArtwork());
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (MediaQuery.disableAnimationsOf(context)) {
          _pickerEntrance.value = 1.0;
        } else {
          _pickerEntrance.forward();
        }
      });
    }
  }

  Future<void> _refreshLockBadges() async {
    if (!sl.isRegistered<ProfileLockStore>()) return;
    final request = ++_lockBadgeLoad;
    final owner = _profiles.ownerKey;
    try {
      final locked = await sl<ProfileLockStore>().lockedProfileIds(
        _profiles.profiles.map((profile) => profile.id),
      );
      if (mounted && request == _lockBadgeLoad && owner == _profiles.ownerKey) {
        setState(() => _lockedProfileIds = locked);
      }
    } catch (_) {
      // The picker can show profiles while status is unavailable.
    }
  }

  Future<void> _loadNextArtwork() async {
    final artwork = _pickerArtwork;
    if (artwork == null) return;
    final url = await artwork.next();
    if (!mounted || url == null) return;
    if (url != _pickerArtworkUrl) setState(() => _pickerArtworkUrl = url);
    if (artwork.canRotate) {
      _artworkRotation ??= Timer.periodic(const Duration(seconds: 3), (_) {
        unawaited(_loadNextArtwork());
      });
    }
  }

  double _avatarStart(int i, int count, double gapScale) =>
      0.25 + (0.45 * gapScale * i / count);
  double _avatarEnd(int i, int count, double gapScale) =>
      (_avatarStart(i, count, gapScale) + 0.45 * gapScale / count + 0.15).clamp(
        0.0,
        1.0,
      );

  Animation<double> _avatarScale(int i, int count, double gapScale) =>
      Tween<double>(begin: 0.8, end: 1.0)
          .chain(CurveTween(curve: Curves.easeOutBack))
          .animate(
            CurvedAnimation(
              parent: _pickerEntrance,
              curve: Interval(
                _avatarStart(i, count, gapScale),
                _avatarEnd(i, count, gapScale),
              ),
            ),
          );

  @override
  void dispose() {
    _artworkRotation?.cancel();
    _enableSelectionHero.dispose();
    _pickerEntrance.dispose();
    _avatarGlide.dispose();
    _slash.dispose();
    super.dispose();
  }

  Future<void> _switchTo(
    ViewerProfile profile, {
    BuildContext? avatarContext,
  }) async {
    // Both the avatar and the name label land here. Sticky: every real flow
    // closes the picker after a selection, so a second tap is always a
    // double-tap, never a new choice.
    if (_selecting) return;
    _selecting = true;
    final start = _captureAvatar(avatarContext);
    final glide = start != null;
    final owner = _profiles.ownerKey;
    if (!await ensureProfileUnlocked(context, profile)) {
      _selecting = false;
      return;
    }
    if (!mounted ||
        _profiles.ownerKey != owner ||
        !_profiles.profiles.any((p) => p.id == profile.id)) {
      _selecting = false;
      return;
    }
    final locks = sl.isRegistered<ProfileLockStore>()
        ? sl<ProfileLockStore>()
        : null;
    if (_profiles.activeId != profile.id) locks?.approveSwitch(profile.id);
    try {
      if (glide) {
        _avatarGlide.duration = const Duration(
          milliseconds: _avatarArrivalMs + 440,
        );
        setState(() {
          _flyingAvatar = (
            profile: profile,
            origin: start.origin,
            diameter: start.diameter,
          );
        });
      }
      if (glide) _slash.forward(from: 0);
      await Future.wait<void>([
        if (glide) _avatarGlide.forward(from: 0).orCancel,
        _prepareProfile(owner, profile),
      ]);
      if (!mounted) return;
      if (_profiles.ownerKey != owner || _profiles.activeId != profile.id) {
        _resetAvatarGlide();
        return;
      }
      if (glide) _slash.stop();
      final onSelected = widget.onSelected;
      if (mounted && onSelected != null) {
        _enableSelectionHero.value = true;
        onSelected();
      }
      if (mounted && onSelected == null) Navigator.of(context).pop();
    } on TickerCanceled {
      _resetAvatarGlide();
    } catch (_) {
      _resetAvatarGlide();
      rethrow;
    } finally {
      locks?.consumeSwitchApproval(profile.id);
    }
  }

  ({Rect origin, double diameter})? _captureAvatar(BuildContext? context) {
    if (widget.onSelected == null ||
        MediaQuery.disableAnimationsOf(this.context) ||
        context?.mounted != true) {
      return null;
    }
    final picker = _pickerBounds.currentContext?.findRenderObject();
    final avatar = context!.findRenderObject();
    if (picker is! RenderBox ||
        avatar is! RenderBox ||
        !picker.hasSize ||
        !avatar.hasSize) {
      return null;
    }
    return (
      origin: MatrixUtils.transformRect(
        avatar.getTransformTo(picker),
        Offset.zero & avatar.size,
      ),
      diameter: avatar.size.width,
    );
  }

  Future<void> _prepareProfile(String owner, ViewerProfile profile) async {
    await _profiles.switchTo(profile.id);
    if (mounted &&
        _profiles.ownerKey == owner &&
        _profiles.activeId == profile.id) {
      widget.onProfilePrepared?.call();
    }
  }

  void _resetAvatarGlide() {
    _slash.stop();
    _selecting = false;
    if (mounted) setState(() => _flyingAvatar = null);
  }

  Widget _withLockBadge(ViewerProfile profile, Widget avatar) {
    if (!_lockedProfileIds.contains(profile.id)) return avatar;
    return Stack(
      children: [
        avatar,
        PositionedDirectional(
          end: 0,
          bottom: 0,
          child: IgnorePointer(
            child: Container(
              key: ValueKey('profile-lock-badge-${profile.id}'),
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.surface2,
                border: Border.all(color: AppColors.bg, width: 2),
              ),
              child: const Icon(
                Icons.lock_rounded,
                size: 14,
                semanticLabel: 'Locked profile',
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAvatarGlide(Size size) {
    final flight = _flyingAvatar!;
    final profile = flight.profile;
    final diameter = flight.diameter;
    final photo = profilePhotoForFace(
      profile: profile,
      accountPhotoUrl: _accountPhoto(),
    );
    final center = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: diameter,
      height: diameter,
    );
    return AnimatedBuilder(
      key: const ValueKey('profile-center-glide'),
      animation: Listenable.merge([_avatarGlide, _slash]),
      builder: (context, child) {
        final time = _avatarGlide.value;
        final arrival =
            _avatarArrivalMs / _avatarGlide.duration!.inMilliseconds;
        final waited = _slash.value * _slashSpanMs - _avatarArrivalMs;
        final pulse = waited <= 0
            ? 1.0
            : 1 + 0.04 * (0.5 - 0.5 * math.cos(math.pi * waited / 1000));
        return Positioned.fromRect(
          rect: Rect.lerp(
            flight.origin,
            center,
            Interval(0, arrival, curve: Curves.easeInOutCubic).transform(time),
          )!,
          // Slow 2s pulse while it waits on the profile, like a loading emblem.
          child: Transform.scale(scale: pulse, child: child!),
        );
      },
      child: Hero(
        tag: viewerProfileHeroTag(profile.id),
        flightShuttleBuilder: (_, animation, _, from, to) {
          final landingOpacity = ReverseAnimation(
            animation,
          ).drive(CurveTween(curve: const Interval(0.6, 1)));
          return Stack(
            key: const ValueKey('profile-flight-avatar'),
            fit: StackFit.expand,
            children: [
              FadeTransition(
                opacity: ReverseAnimation(landingOpacity),
                child: FittedBox(child: (from.widget as Hero).child),
              ),
              FadeTransition(
                opacity: landingOpacity,
                child: (to.widget as Hero).child,
              ),
            ],
          );
        },
        child: Material(
          key: ValueKey('profile-avatar-fill-${profile.id}'),
          color: viewerProfileAvatarColor(profile.avatar),
          shape: _profileAvatarOutline,
          clipBehavior: Clip.antiAlias,
          child: Center(
            child: ProfileAvatarFace(
              profile: profile,
              photoUrl: photo,
              iconSize: diameter * 0.42,
              photoDiameter: diameter,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSlash() {
    final radius = _flyingAvatar!.diameter / 2;
    return Positioned.fill(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _slash,
            builder: (context, _) {
              final elapsed = _slash.value * _slashSpanMs - _avatarArrivalMs;
              return CustomPaint(
                key: const ValueKey('profile-katana-slash'),
                painter: elapsed > 0
                    ? _AvatarKatanaSlash(
                        elapsedMs: elapsed,
                        color: AppColors.accent,
                        avatarRadius: radius,
                      )
                    : null,
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _edit([ViewerProfile? profile, int initialAvatar = 0]) async {
    if (profile != null && !await ensureProfileUnlocked(context, profile)) {
      return;
    }
    if (!mounted) return;
    await openViewerProfileEditor(
      context,
      _profiles,
      profile: profile,
      initialAvatar: initialAvatar,
      onDelete:
          widget.onSwitchProfile != null &&
              profile != null &&
              !profile.isDefault
          ? (editorContext) => _delete(profile, dialogContext: editorContext)
          : null,
    );
    if (mounted && widget.selectionOnly) unawaited(_refreshLockBadges());
  }

  /// Turning the launch picker off opens straight into the active profile —
  /// even a locked one. The locks stay set for switching inside the app, so
  /// confirm the trade-off explicitly instead of silently dropping launch
  /// protection the user may have set up for kids.
  Future<void> _toggleAskOnLaunch() async {
    if (!_profiles.askOnLaunch) {
      await _profiles.setAskOnLaunch(true);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Turn off Who's watching?"),
        content: const Text(
          'The app will open straight into the active profile — no PIN at launch. '
          'Profile PINs stay on for switching profiles inside the app.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Turn off'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _profiles.setAskOnLaunch(false);
  }

  Future<bool> _delete(
    ViewerProfile profile, {
    BuildContext? dialogContext,
  }) async {
    final target = dialogContext ?? context;
    // A lock that doesn't cover deletion is decoration: removing the profile
    // wipes the PIN with it.
    if (!await ensureProfileUnlocked(target, profile)) return false;
    if (!target.mounted) return false;
    final confirmed = await showDialog<bool>(
      context: target,
      builder: (context) => AlertDialog(
        title: const Text('Delete profile?'),
        content: Text(
          'Delete ${profile.name} and its saved lists and progress from this account?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return false;
    final deleted = await _profiles.delete(profile.id);
    if (!deleted && target.mounted) {
      ScaffoldMessenger.of(
        target,
      ).showSnackBar(SnackBar(content: Text(target.l10n.offlineBody)));
    }
    return deleted;
  }

  Future<void> _promptForRecovery(ViewerProfile profile) async {
    final owner = _profiles.ownerKey;
    final title = '${profile.name} is on this phone only';
    const body =
        'This profile is missing from cloud sync. It may have been created offline or deleted on another device. Restore it only if you want it on all your devices. Its local data is safe either way.';
    final isTv = sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
    // TV: plain AlertDialog + TextButton has no visible D-pad focus; use the
    // TV alert with Later focused, like the other TV confirms.
    final action = isTv
        ? await showTvAlertDialog<_RecoveryAction>(
            context,
            title: title,
            body: const Text(body),
            actions: [
              TvAlertAction(
                label: 'Later',
                autofocus: true,
                onTap: () => Navigator.of(context, rootNavigator: true).pop(),
              ),
              TvAlertAction(
                label: 'Don’t ask again',
                onTap: () => Navigator.of(
                  context,
                  rootNavigator: true,
                ).pop(_RecoveryAction.dismiss),
              ),
              TvAlertAction(
                label: 'Restore to cloud',
                primary: true,
                onTap: () => Navigator.of(
                  context,
                  rootNavigator: true,
                ).pop(_RecoveryAction.restore),
              ),
            ],
          )
        : await showDialog<_RecoveryAction>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(title),
              content: const Text(body),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Later'),
                ),
                TextButton(
                  onPressed: () =>
                      Navigator.pop(context, _RecoveryAction.dismiss),
                  child: const Text('Don’t ask again'),
                ),
                TextButton(
                  onPressed: () =>
                      Navigator.pop(context, _RecoveryAction.restore),
                  child: const Text('Restore to cloud'),
                ),
              ],
            ),
          );
    if (!mounted || _profiles.ownerKey != owner || action == null) return;
    if (action == _RecoveryAction.dismiss) {
      await _profiles.dismissRecovery(profile.id, owner: owner);
      return;
    }
    if (!await _profiles.restoreRecoverable(profile.id) && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not restore profile. Try again later.'),
        ),
      );
    }
  }

  void _openProfileManager() {
    setState(() => _managingProfiles = true);
  }

  void _closeProfileManager() {
    setState(() => _managingProfiles = false);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onSwitchProfile case final onSwitch?) {
      return _buildSettingsManager(onSwitch);
    }
    if (widget.selectionOnly && !_managingProfiles) {
      return ValueListenableBuilder<bool>(
        valueListenable: _enableSelectionHero,
        builder: (context, enabled, child) =>
            HeroMode(enabled: enabled, child: child!),
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            key: _pickerBounds,
            fit: StackFit.expand,
            children: [
              ColoredBox(color: AppColors.bg),
              IgnorePointer(
                ignoring: _flyingAvatar != null,
                child: HeroMode(
                  enabled: _flyingAvatar == null,
                  child: AnimatedOpacity(
                    opacity: _flyingAvatar == null ? 1 : 0,
                    duration: const Duration(milliseconds: 140),
                    child: FadeTransition(
                      key: const ValueKey('profile-picker-entry-screen-fade'),
                      opacity: _screenOpacity,
                      child: SlideTransition(
                        key: const ValueKey(
                          'profile-picker-entry-screen-slide',
                        ),
                        position: _screenSlide,
                        child: _buildProfilePicker(),
                      ),
                    ),
                  ),
                ),
              ),
              if (_flyingAvatar != null) _buildSlash(),
              if (_flyingAvatar != null) _buildAvatarGlide(constraints.biggest),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: floatingGlassPageAppBar(
        settingsAppBar(
          'Profiles',
          onBack: widget.selectionOnly ? _closeProfileManager : null,
        ),
        keepBottom: false,
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: _profiles.revision,
        builder: (context, _, _) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
              child: Row(
                children: [
                  Hero(tag: kViewerProfileHeroTag, child: _profileHeaderIcon()),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Choose who is watching. Each profile keeps its own list and progress.',
                      style: AppText.caption,
                    ),
                  ),
                ],
              ),
            ),
            SettingsCard(
              children: [
                for (var i = 0; i < _profiles.profiles.length; i++) ...[
                  _profileTile(_profiles.profiles[i]),
                  if (i < _profiles.profiles.length - 1)
                    const Divider(height: 1, indent: 60),
                ],
              ],
            ),
            const SizedBox(height: 14),
            SettingsCard(
              children: [
                SettingsTile(
                  icon: Icons.login_rounded,
                  title: 'Ask who is watching on launch',
                  subtitle:
                      'Off opens straight into the active profile, even if it has a PIN.',
                  trailing: Switch.adaptive(
                    value: _profiles.askOnLaunch,
                    onChanged: (_) => _toggleAskOnLaunch(),
                  ),
                  onTap: _toggleAskOnLaunch,
                ),
              ],
            ),
            const SizedBox(height: 14),
            SettingsCard(
              children: [
                SettingsTile(
                  icon: Icons.person_add_alt_1_rounded,
                  title: 'Add profile',
                  subtitle:
                      _profiles.profiles.length >=
                          ViewerProfileStore.maxProfiles
                      ? 'Maximum ${ViewerProfileStore.maxProfiles} profiles reached'
                      : 'Create another profile on this account',
                  onTap:
                      _profiles.profiles.length >=
                          ViewerProfileStore.maxProfiles
                      ? null
                      : () => _edit(
                          null,
                          defaultAvatarForNewProfile(_profiles.profiles.length),
                        ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'Kids profiles hide adult-rated catalogue titles. Third-party source catalogs may not have age ratings, so this is not a parental lock.',
              style: AppText.caption.copyWith(color: AppColors.textTertiary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSettingsManager(VoidCallback onSwitch) => SettingsScaffold(
    backgroundColor: AppColors.bg,
    title: useMobileSettings ? context.l10n.settingsProfiles : 'Profiles',
    body: ValueListenableBuilder<int>(
      valueListenable: _profiles.revision,
      builder: (context, _, _) {
        final active = _profiles.activeProfile;
        final otherProfiles = _profiles.profiles.where(
          (profile) => profile.id != active.id,
        );
        final count = _profiles.profiles.length;
        final canAdd = count < ViewerProfileStore.maxProfiles;
        return SettingsSearchList(
          padding: const EdgeInsets.only(top: 12, bottom: 36),
          children: [
            _settingsProfileHeader(active, onSwitch),
            const SizedBox(height: 12),
            SettingsCard(
              radius: useMobileSettings ? 22 : 26,
              children: [
                SettingsTile(
                  icon: Icons.bolt_rounded,
                  title: 'Stats',
                  subtitle: 'What you watched and read',
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => const StatsScreen(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            for (final profile in _profiles.recoverableProfiles)
              SettingsTile(
                icon: Icons.restore,
                title: 'Recover ${profile.name}',
                subtitle: 'Available on this device only',
                onTap: () => _promptForRecovery(profile),
              ),
            SettingsSectionLabel(
              otherProfiles.isEmpty ? 'Manage profiles' : 'Other profiles',
            ),
            SettingsCard(
              radius: useMobileSettings ? 22 : 26,
              children: [
                for (final profile in otherProfiles)
                  SettingsTile(
                    icon: viewerProfileAvatarIcon(profile.avatar),
                    leading: useMobileSettings
                        ? _settingsSquircleAvatar(profile)
                        : _settingsAvatar(profile, 34),
                    title: profile.name,
                    subtitle: profile.isKids ? 'Kids profile' : null,
                    onTap: () => _edit(profile),
                    trailing: Tooltip(
                      message: 'Edit ${profile.name}',
                      child: Builder(
                        builder: (ctx) => Icon(
                          Icons.edit_outlined,
                          size: 20,
                          color: SettingsPresentation.useMobile(ctx)
                              ? SettingsPresentation.chevronColor(ctx)
                              : AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                SettingsTile(
                  icon: Icons.person_add_alt_1_outlined,
                  searchId: 'profileAdd',
                  title: useMobileSettings
                      ? context.l10n.settingsAddProfile
                      : 'Add profile',
                  subtitle: canAdd ? null : 'Maximum profiles reached',
                  onTap: canAdd
                      ? () => _edit(null, defaultAvatarForNewProfile(count))
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 12),
            SettingsCard(
              radius: useMobileSettings ? 22 : 26,
              children: [
                SettingsTile(
                  icon: Icons.power_settings_new_rounded,
                  searchId: 'profileAskOnLaunch',
                  title: useMobileSettings
                      ? context.l10n.settingsProfileAskOnLaunch
                      : 'Ask on launch',
                  subtitle: 'Show the profile picker when the app opens.',
                  subtitleMaxLines: 2,
                  trailing: Switch.adaptive(
                    value: _profiles.askOnLaunch,
                    onChanged: (_) => _toggleAskOnLaunch(),
                  ),
                  onTap: _toggleAskOnLaunch,
                ),
              ],
            ),
          ],
        );
      },
    ),
  );

  Widget _settingsProfileHeader(ViewerProfile profile, VoidCallback onSwitch) {
    return Builder(
      builder: (ctx) {
        final mobile = SettingsPresentation.useMobile(ctx);
        final cardBg = mobile
            ? SettingsPresentation.cardColor(ctx)
            : AppColors.surface2;
        final onSurface = mobile
            ? Theme.of(ctx).colorScheme.onSurface
            : AppColors.textPrimary;
        final isTv = sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
        final secondary = mobile
            ? SettingsPresentation.subtitleColor(ctx)
            : AppColors.textSecondary;
        return Card.filled(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          color: cardBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(mobile ? 22 : 28),
            side: mobile
                ? BorderSide(color: SettingsPresentation.borderColor(ctx))
                : BorderSide.none,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _settingsAvatar(profile, 56),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            profile.name,
                            style: AppText.title.copyWith(color: onSurface),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            profile.isKids
                                ? 'Current profile · Kids profile'
                                : 'Current profile',
                            style: AppText.caption.copyWith(color: secondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 2,
                  children: [
                    FilledButton.tonalIcon(
                      autofocus: isTv,
                      onPressed: onSwitch,
                      icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                      label: const Text('Switch profile'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _edit(profile),
                      icon: const Icon(Icons.edit_outlined, size: 17),
                      label: SettingsSearchTarget.reveal(
                        context,
                        '',
                        (_) => Text(
                          useMobileSettings
                              ? context.l10n.settingsEditProfile
                              : 'Edit profile',
                        ),
                        id: 'profileEdit',
                        onlyById: true,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _settingsSquircleAvatar(ViewerProfile profile) {
    final radius = BorderRadius.circular(12);
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: viewerProfileAvatarColor(profile.avatar),
        borderRadius: radius,
      ),
      child: ProfileAvatarFace(
        profile: profile,
        photoUrl: profilePhotoForFace(
          profile: profile,
          accountPhotoUrl: _accountPhoto(),
        ),
        iconSize: 22,
        photoDiameter: 40,
        photoBorderRadius: radius,
      ),
    );
  }

  Widget _settingsAvatar(ViewerProfile profile, double size) => CircleAvatar(
    radius: size / 2,
    backgroundColor: viewerProfileAvatarColor(profile.avatar),
    child: ProfileAvatarFace(
      profile: profile,
      photoUrl: profilePhotoForFace(
        profile: profile,
        accountPhotoUrl: _accountPhoto(),
      ),
      iconSize: size * 0.55,
      photoDiameter: size,
    ),
  );

  Widget _buildProfilePicker() {
    final isTv = sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
    final backdrop = _pickerBackdropItem();
    final screenSize = MediaQuery.sizeOf(context);
    final useWideArt = isTv || screenSize.width >= screenSize.height;
    final sourceBackdropUrl = useWideArt
        ? backdrop?.banner ?? backdrop?.cover
        : backdrop?.cover ?? backdrop?.banner;
    final backdropUrl =
        _pickerArtworkUrl ??
        (sourceBackdropUrl == null
            ? null
            : _pickerBackdropUrl(sourceBackdropUrl));
    final backdropProvider = backdropUrl == null || backdropUrl.isEmpty
        ? null
        : nativeCoverProvider(
            backdropUrl,
            _pickerArtworkUrl == null ? backdrop?.coverHeaders : null,
          );
    final backdropWidth = math
        .min(
          (MediaQuery.sizeOf(context).width *
                  MediaQuery.devicePixelRatioOf(context))
              .round(),
          2560,
        )
        .toInt();
    if (isTv && screenSize.width > screenSize.height) {
      return _buildTvProfilePicker(
        backdropProvider: backdropProvider,
        backdropUrl: backdropUrl,
        backdropWidth: backdropWidth,
      );
    }
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            key: const ValueKey('profile-picker-background'),
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0, -0.7),
                radius: 1.35,
                colors: [
                  AppColors.accent.withValues(alpha: 0.28),
                  AppColors.bg,
                ],
              ),
            ),
          ),
          if (backdropProvider != null)
            Positioned.fill(
              bottom: useWideArt ? 0 : screenSize.height * 0.4,
              child: ExcludeSemantics(
                child: IgnorePointer(
                  child: AnimatedSwitcher(
                    key: const ValueKey('profile-picker-backdrop-switcher'),
                    duration: const Duration(milliseconds: 900),
                    reverseDuration: const Duration(milliseconds: 700),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, animation) {
                      final curved = CurvedAnimation(
                        parent: animation,
                        curve: Curves.easeOutCubic,
                        reverseCurve: Curves.easeInCubic,
                      );
                      return FadeTransition(
                        opacity: curved,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0.025, 0),
                            end: Offset.zero,
                          ).animate(curved),
                          child: ScaleTransition(
                            scale: Tween<double>(
                              begin: 1.04,
                              end: 1,
                            ).animate(curved),
                            child: child,
                          ),
                        ),
                      );
                    },
                    child: SizedBox.expand(
                      key: ValueKey(backdropUrl),
                      child: Image(
                        key: const ValueKey('profile-picker-backdrop-image'),
                        image: ResizeImage(
                          backdropProvider,
                          width: backdropWidth,
                        ),
                        fit: BoxFit.cover,
                        alignment: Alignment.topCenter,
                        frameBuilder: imageFadeIn,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: isTv
                        ? const [0, 0.18, 0.42, 0.72, 1]
                        : const [0, 0.2, 0.36, 0.56, 1],
                    colors: isTv
                        ? [
                            AppColors.bg.withValues(alpha: 0.52),
                            AppColors.bg.withValues(alpha: 0.12),
                            AppColors.bg.withValues(alpha: 0.34),
                            AppColors.bg.withValues(alpha: 0.96),
                            AppColors.bg,
                          ]
                        : [
                            AppColors.bg.withValues(alpha: 0.24),
                            AppColors.bg.withValues(alpha: 0.04),
                            AppColors.bg.withValues(alpha: 0.78),
                            AppColors.bg,
                            AppColors.bg,
                          ],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            bottom: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 900;
                final diameter = isTv
                    ? (wide ? 160.0 : 120.0)
                    : (constraints.maxWidth >= 600 ? 112.0 : 100.0);
                final columns = isTv || wide ? 4 : 2;
                final gridWidth = math.min(
                  isTv || wide
                      ? (diameter + 32) * columns + 16 * (columns - 1)
                      : constraints.maxWidth - 32,
                  math.max(0.0, constraints.maxWidth - (wide ? 96 : 32)),
                );
                const topPadding = 24.0;
                final bottomPadding = math.max(
                  24.0,
                  MediaQuery.paddingOf(context).bottom + 16,
                );
                return SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: math.max(
                        0.0,
                        constraints.maxHeight -
                            topPadding -
                            (isTv ? bottomPadding : 0),
                      ),
                    ),
                    child: Container(
                      key: const ValueKey('profile-picker-bottom-content'),
                      width: math.min(
                        constraints.maxWidth,
                        isTv ? 1400.0 : 820.0,
                      ),
                      padding: EdgeInsets.fromLTRB(
                        16,
                        topPadding,
                        16,
                        bottomPadding,
                      ),
                      child: ValueListenableBuilder<int>(
                        valueListenable: _profiles.revision,
                        builder: (context, _, _) {
                          final lastName = _profiles.active.value?.name;
                          final title = FadeTransition(
                            key: const ValueKey('profile-picker-title-fade'),
                            opacity: _titleOpacity,
                            child: Column(
                              children: [
                                Text(
                                  "Who's watching?",
                                  textAlign: TextAlign.center,
                                  style: AppText.title.copyWith(
                                    fontSize: wide ? 34 : 28,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 7),
                                Text(
                                  lastName == null
                                      ? 'Pick up where you left off.'
                                      : 'Ready for the next watch, $lastName?',
                                  textAlign: TextAlign.center,
                                  style: AppText.caption.copyWith(
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          );
                          final grid = _pickerGrid(
                            diameter: diameter,
                            gridWidth: gridWidth,
                            columns: columns,
                            isTv: isTv,
                            gapScale: isTv ? 0.5 : 1.0,
                          );
                          final manage = FadeTransition(
                            key: const ValueKey('profile-picker-footer-fade'),
                            opacity: _footerOpacity,
                            child: _manageProfilesButton(isTv),
                          );
                          if (isTv) {
                            return Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                title,
                                SizedBox(height: wide ? 28 : 16),
                                grid,
                                SizedBox(height: wide ? 16 : 8),
                                manage,
                              ],
                            );
                          }
                          return Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              title,
                              const SizedBox(height: 20),
                              grid,
                              const SizedBox(height: 16),
                              manage,
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTvProfilePicker({
    required ImageProvider<Object>? backdropProvider,
    required String? backdropUrl,
    required int backdropWidth,
  }) => Scaffold(
    backgroundColor: AppColors.bg,
    body: Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-0.7, -0.8),
              radius: 1.4,
              colors: [AppColors.surface2, AppColors.bg],
            ),
          ),
        ),
        Positioned.fill(
          key: const ValueKey('tv-profile-picker-art-panel'),
          child: backdropProvider == null
              ? const SizedBox.shrink()
              : ExcludeSemantics(
                  child: IgnorePointer(
                    child: AnimatedSwitcher(
                      key: const ValueKey('profile-picker-backdrop-switcher'),
                      duration: const Duration(milliseconds: 900),
                      reverseDuration: const Duration(milliseconds: 700),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, animation) => FadeTransition(
                        opacity: CurvedAnimation(
                          parent: animation,
                          curve: Curves.easeOutCubic,
                          reverseCurve: Curves.easeInCubic,
                        ),
                        child: child,
                      ),
                      child: SizedBox.expand(
                        key: ValueKey(backdropUrl),
                        child: Image(
                          key: const ValueKey('profile-picker-backdrop-image'),
                          image: ResizeImage(
                            backdropProvider,
                            width: backdropWidth,
                          ),
                          fit: BoxFit.cover,
                          alignment: Alignment.centerRight,
                          frameBuilder: imageFadeIn,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  stops: const [0, 0.3, 0.52, 0.76, 1],
                  colors: [
                    AppColors.bg.withValues(alpha: 0.98),
                    AppColors.bg.withValues(alpha: 0.92),
                    AppColors.bg.withValues(alpha: 0.62),
                    AppColors.bg.withValues(alpha: 0.16),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0, 0.24, 0.72, 1],
                  colors: [
                    AppColors.bg.withValues(alpha: 0.12),
                    Colors.transparent,
                    Colors.transparent,
                    AppColors.bg.withValues(alpha: 0.2),
                  ],
                ),
              ),
            ),
          ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(44, 28, 28, 28),
            child: Row(
              children: [
                Expanded(
                  flex: 4,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: ValueListenableBuilder<int>(
                        valueListenable: _profiles.revision,
                        builder: (context, _, _) {
                          final lastName = _profiles.active.value?.name;
                          final profiles = _profiles.profiles;
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "Who's watching?",
                                style: AppText.title.copyWith(
                                  fontSize: 34,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                lastName == null
                                    ? 'Pick up where you left off.'
                                    : 'Ready for the next watch, $lastName?',
                                style: AppText.body.copyWith(
                                  color: AppColors.textSecondary,
                                  fontSize: 17,
                                ),
                              ),
                              const SizedBox(height: 22),
                              Expanded(
                                child: SingleChildScrollView(
                                  child: Column(
                                    children: [
                                      for (var i = 0; i < profiles.length; i++)
                                        _tvProfileChoice(
                                          profiles[i],
                                          autofocus: i == 0,
                                        ),
                                      if (profiles.length <
                                          ViewerProfileStore.maxProfiles)
                                        _tvAddProfileChoice(),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 12),
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: _manageProfilesButton(true),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
                const Expanded(flex: 6, child: SizedBox.expand()),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _tvProfileChoice(ViewerProfile profile, {required bool autofocus}) {
    final selected = _profiles.activeId == profile.id;
    final photo = profilePhotoForFace(
      profile: profile,
      accountPhotoUrl: _accountPhoto(),
    );
    final avatarKey = GlobalKey<_ProfileAvatarTapTargetState>();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TvListFocusable(
        autofocus: autofocus,
        semanticLabel: 'Select profile ${profile.name}',
        variant: TvFocusVariant.none,
        onTap: () {
          final avatar = avatarKey.currentState;
          if (avatar == null) {
            _switchTo(profile);
          } else {
            avatar.runSelection();
          }
        },
        builder: (focused) => Align(
          alignment: AlignmentDirectional.centerStart,
          child: AnimatedContainer(
            key: ValueKey('tv-profile-choice-${profile.id}'),
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOutCubic,
            width: 360,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: focused
                  ? Colors.white
                  : selected
                  ? AppColors.surface.withValues(alpha: 0.82)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(36),
            ),
            child: Row(
              children: [
                _withLockBadge(
                  profile,
                  _ProfileAvatarTapTarget(
                    key: avatarKey,
                    profileId: profile.id,
                    diameter: 64,
                    fill: viewerProfileAvatarColor(profile.avatar),
                    shape: _profileAvatarOutline,
                    onTap: () => _switchTo(profile),
                    child: ProfileAvatarFace(
                      profile: profile,
                      photoUrl: photo,
                      iconSize: 28,
                      photoDiameter: 64,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        profile.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.headline.copyWith(
                          color: focused
                              ? AppColors.bg
                              : selected
                              ? AppColors.textPrimary
                              : AppColors.textSecondary,
                          fontSize: 19,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w600,
                        ),
                      ),
                      if (profile.isKids)
                        Text(
                          'KIDS',
                          style: AppText.overline.copyWith(
                            color: focused ? AppColors.bg : AppColors.accent,
                          ),
                        ),
                    ],
                  ),
                ),
                if (selected)
                  Icon(
                    Icons.check_circle_rounded,
                    color: AppColors.accent,
                    size: 22,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tvAddProfileChoice() => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: TvListFocusable(
      semanticLabel: 'Add profile',
      variant: TvFocusVariant.none,
      onTap: () =>
          _edit(null, defaultAvatarForNewProfile(_profiles.profiles.length)),
      builder: (focused) => Align(
        alignment: AlignmentDirectional.centerStart,
        child: AnimatedContainer(
          key: const ValueKey('tv-profile-choice-add'),
          duration: const Duration(milliseconds: 150),
          width: 360,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: focused ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(36),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 64,
                height: 64,
                child: Icon(
                  Icons.add_rounded,
                  size: 38,
                  color: focused ? AppColors.bg : AppColors.textSecondary,
                ),
              ),
              const SizedBox(width: 12),
              Text(
                'Add profile',
                style: AppText.headline.copyWith(
                  color: focused ? AppColors.bg : AppColors.textSecondary,
                  fontSize: 19,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _manageProfilesButton(bool isTv) {
    if (isTv) {
      return TvListFocusable(
        waitForKeyUp: true,
        semanticLabel: 'Manage profiles',
        onTap: _openProfileManager,
        builder: (focused) => AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: focused
                ? Colors.white
                : Colors.white.withValues(alpha: 0.12),
          ),
          child: Icon(
            Icons.manage_accounts_rounded,
            size: 24,
            color: focused ? AppColors.bg : AppColors.textPrimary,
          ),
        ),
      );
    }

    return TextButton.icon(
      onPressed: _openProfileManager,
      icon: const Icon(Icons.edit_rounded, size: 18),
      label: const Text('Manage profiles'),
      style: TextButton.styleFrom(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: AppColors.hairline),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      ),
    );
  }

  Widget _pickerGrid({
    required double diameter,
    required double gridWidth,
    required int columns,
    required bool isTv,
    required double gapScale,
  }) {
    final profiles = _profiles.profiles;
    final hasAddTile = profiles.length < ViewerProfileStore.maxProfiles;
    final count = profiles.length + (hasAddTile ? 1 : 0);
    return SizedBox(
      width: gridWidth.toDouble(),
      child: GridView.count(
        key: const ValueKey('profile-picker-grid'),
        crossAxisCount: columns,
        crossAxisSpacing: 4,
        mainAxisSpacing: 16,
        mainAxisExtent: diameter + 48,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        children: [
          for (var i = 0; i < profiles.length; i++)
            ScaleTransition(
              key: ValueKey('profile-entrance-${profiles[i].id}'),
              scale: _avatarScale(i, count, gapScale),
              child: _profilePickerChoice(
                profile: profiles[i],
                diameter: diameter,
                isTv: isTv,
                autofocus: i == 0,
              ),
            ),
          if (hasAddTile)
            ScaleTransition(
              key: const ValueKey('profile-entrance-add'),
              scale: _avatarScale(profiles.length, count, gapScale),
              child: _profilePickerAction(
                title: 'Add',
                semanticLabel: 'Add profile',
                icon: Icons.add_rounded,
                diameter: diameter,
                isTv: isTv,
                autofocus: profiles.isEmpty,
                onTap: () => _edit(
                  null,
                  defaultAvatarForNewProfile(_profiles.profiles.length),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _profilePickerChoice({
    required ViewerProfile profile,
    required double diameter,
    required bool isTv,
    required bool autofocus,
  }) {
    final selected = _profiles.activeId == profile.id;
    final fill = viewerProfileAvatarColor(profile.avatar);
    final avatarKey = GlobalKey<_ProfileAvatarTapTargetState>();
    final photo = profilePhotoForFace(
      profile: profile,
      accountPhotoUrl: _accountPhoto(),
    );

    Widget content(bool focused) => SizedBox(
      width: diameter + 8,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Opacity(
            opacity: _flyingAvatar?.profile.id == profile.id ? 0 : 1,
            child: _withLockBadge(
              profile,
              _ProfileAvatarTapTarget(
                key: avatarKey,
                profileId: profile.id,
                diameter: diameter,
                fill: fill,
                shape: _profileAvatarOutline,
                onTap: () => _switchTo(
                  profile,
                  avatarContext: isTv
                      ? null
                      : avatarKey.currentState?._faceKey.currentContext,
                ),
                child: ProfileAvatarFace(
                  profile: profile,
                  photoUrl: photo,
                  iconSize: diameter * 0.42,
                  photoDiameter: diameter,
                ),
              ),
            ),
          ),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _switchTo(
              profile,
              avatarContext: isTv
                  ? null
                  : avatarKey.currentState?._faceKey.currentContext,
            ),
            child: Column(
              children: [
                const SizedBox(height: 6),
                Text(
                  profile.name,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.headline.copyWith(
                    color: focused || selected
                        ? AppColors.textPrimary
                        : AppColors.textSecondary,
                    fontSize: isTv ? 18 : 15,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
                if (profile.isKids) ...[
                  const SizedBox(height: 3),
                  Text(
                    'KIDS',
                    style: AppText.overline.copyWith(
                      color: AppColors.accent,
                      fontSize: 10,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );

    if (isTv) {
      return TvListFocusable(
        autofocus: autofocus,
        semanticLabel: 'Select profile ${profile.name}',
        onTap: () {
          final avatar = avatarKey.currentState;
          if (avatar == null) {
            _switchTo(profile);
          } else {
            avatar.runSelection();
          }
        },
        builder: content,
      );
    }
    return content(false);
  }

  Widget _profilePickerAction({
    required String title,
    required String semanticLabel,
    required IconData icon,
    required double diameter,
    required bool isTv,
    required bool autofocus,
    required VoidCallback onTap,
  }) {
    Widget content(bool focused) => SizedBox(
      width: diameter + 8,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            key: ValueKey('profile-picker-action-$title'),
            duration: const Duration(milliseconds: 180),
            width: diameter,
            height: diameter,
            decoration: BoxDecoration(
              color: AppColors.surface2,
              shape: BoxShape.circle,
              border: focused
                  ? Border.all(color: AppColors.accent, width: 2)
                  : Border.all(color: AppColors.hairline),
            ),
            child: Icon(
              icon,
              size: diameter * 0.38,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            title,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.headline.copyWith(
              color: AppColors.textSecondary,
              fontSize: isTv ? 18 : 15,
            ),
          ),
        ],
      ),
    );

    if (isTv) {
      return TvListFocusable(
        autofocus: autofocus,
        semanticLabel: semanticLabel,
        onTap: onTap,
        builder: content,
      );
    }
    return InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: content(false),
    );
  }

  Widget _profileHeaderIcon() => Container(
    width: 34,
    height: 34,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: AppColors.accent.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Icon(
      Icons.switch_account_rounded,
      color: AppColors.accent,
      size: 19,
    ),
  );

  Widget _profileTile(ViewerProfile profile) {
    final selected = _profiles.activeId == profile.id;
    return SettingsTile(
      icon: viewerProfileAvatarIcon(profile.avatar),
      leading: Container(
        key: ValueKey('profile-tile-avatar-${profile.id}'),
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: viewerProfileAvatarColor(profile.avatar),
        ),
        child: ProfileAvatarFace(
          profile: profile,
          photoUrl: profilePhotoForFace(
            profile: profile,
            accountPhotoUrl: _accountPhoto(),
          ),
          iconSize: 19,
          photoDiameter: 34,
        ),
      ),
      title: profile.name,
      subtitle: profile.isKids
          ? 'Kids profile'
          : (profile.isDefault ? 'Default profile' : 'Profile'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (selected)
            Icon(Icons.check_circle_rounded, color: AppColors.accent),
          IconButton(
            tooltip: 'Edit ${profile.name}',
            onPressed: () => _edit(profile),
            icon: const Icon(Icons.edit_outlined, size: 19),
          ),
          if (!profile.isDefault)
            IconButton(
              tooltip: 'Delete ${profile.name}',
              onPressed: () => _delete(profile),
              icon: const Icon(Icons.delete_outline_rounded, size: 19),
            ),
        ],
      ),
      onTap: () => _switchTo(profile),
    );
  }
}

/// Katana slash behind the chosen avatar. Blade-shaped cuts sweep through, a
/// flash lands where they cross, and a ring spreads out. A fresh slash (mirrored
/// every other time, slightly different angle) repeats every [cycleMs] for as
/// long as the profile takes to load. Drawn in code, so it is sharp on any
/// screen and needs no download.
class _AvatarKatanaSlash extends CustomPainter {
  const _AvatarKatanaSlash({
    required this.elapsedMs,
    required this.color,
    required this.avatarRadius,
  });

  final double elapsedMs;
  final Color color;
  final double avatarRadius;

  static const cycleMs = 760.0;

  // (angle, length, width, delay, sideways offset) in 360pt design units.
  static const _cuts = <(double, double, double, double, double)>[
    (-0.62, 440, 9, 0.00, 0),
    (math.pi - 0.12, 440, 9, 0.10, 0),
    (0.06, 400, 6, 0.20, 0),
    (-0.95, 300, 3.2, 0.05, 34),
    (-0.30, 320, 3.2, 0.15, -40),
    (math.pi - 0.80, 300, 3, 0.22, 30),
    (0.35, 260, 2.4, 0.28, -26),
  ];

  static double _ease(double x) => 1 - math.pow(1 - x, 3).toDouble();

  @override
  void paint(Canvas canvas, Size size) {
    final q = elapsedMs / cycleMs;
    final cycle = q.floor();
    final t = q - cycle;
    final u = size.shortestSide / 360;
    final center = size.center(Offset.zero);
    final random = math.Random(cycle * 13 + 1);
    final flip = cycle.isOdd;
    final jitter = (random.nextDouble() - 0.5) * 0.35;
    final fadeAll = 1 - ((t - 0.62) / 0.38).clamp(0.0, 1.0);

    for (final c in _cuts) {
      final angle = (flip ? math.pi - c.$1 : c.$1) + jitter;
      final head = _ease(((t - c.$4) / 0.26).clamp(0.0, 1.0));
      final tail = _ease(((t - c.$4 - 0.10) / 0.5).clamp(0.0, 1.0));
      if (head <= 0) continue;
      final length = c.$2 * u;
      final width = c.$3 * u;
      final dir = Offset(math.cos(angle), math.sin(angle));
      final side = Offset(-dir.dy, dir.dx);
      final origin = center + side * (c.$5 * u);
      final from = -length / 2 + tail * length * 0.85;
      final to = -length / 2 + head * length;
      if (to <= from) continue;

      // Thin at both ends, full in the middle, a little fatter at the head.
      const steps = 28;
      final top = <Offset>[];
      final bottom = <Offset>[];
      for (var i = 0; i <= steps; i++) {
        final k = i / steps;
        final p = origin + dir * (from + (to - from) * k);
        final half =
            width /
            2 *
            math.pow(math.sin(math.pi * k), 0.7) *
            (0.55 + 0.45 * k);
        top.add(p + side * half);
        bottom.add(p - side * half);
      }
      final path = Path()..moveTo(top.first.dx, top.first.dy);
      for (final p in top) {
        path.lineTo(p.dx, p.dy);
      }
      for (final p in bottom.reversed) {
        path.lineTo(p.dx, p.dy);
      }
      path.close();
      // Soft glow underneath, bright white blade on top.
      canvas.drawPath(
        path,
        Paint()
          ..color = color.withValues(alpha: 0.9 * fadeAll)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 8 * u),
      );
      canvas.drawPath(
        path,
        Paint()..color = Colors.white.withValues(alpha: fadeAll),
      );
    }

    // Flash where the cuts cross.
    final flash = (1 - (t - 0.18).abs() / 0.16).clamp(0.0, 1.0);
    if (flash > 0) {
      final radius = 170 * u;
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = ui.Gradient.radial(
            center,
            radius,
            [
              Colors.white.withValues(alpha: 0.85 * flash),
              color.withValues(alpha: 0.35 * flash),
              color.withValues(alpha: 0),
            ],
            [0, 0.35, 1],
          ),
      );
    }

    // Shockwave ring.
    final ringT = ((t - 0.12) / 0.6).clamp(0.0, 1.0);
    if (ringT > 0) {
      canvas.drawCircle(
        center,
        avatarRadius + 6 + _ease(ringT) * 170 * u,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = (1 - ringT) * 3.5 + 0.5
          ..color = color.withValues(alpha: 0.8 * (1 - ringT)),
      );
    }
  }

  @override
  bool shouldRepaint(_AvatarKatanaSlash oldDelegate) =>
      elapsedMs != oldDelegate.elapsedMs || color != oldDelegate.color;
}

const _profileAvatarOutline = CircleBorder(
  side: BorderSide(color: Color(0xFF2B3137), width: 2.8),
);

class _ProfileAvatarTapTarget extends StatefulWidget {
  const _ProfileAvatarTapTarget({
    super.key,
    required this.profileId,
    required this.diameter,
    required this.fill,
    required this.shape,
    required this.onTap,
    required this.child,
  });

  final String profileId;
  final double diameter;
  final Color fill;
  final ShapeBorder shape;
  final Future<void> Function() onTap;
  final Widget child;

  @override
  State<_ProfileAvatarTapTarget> createState() =>
      _ProfileAvatarTapTargetState();
}

class _ProfileAvatarTapTargetState extends State<_ProfileAvatarTapTarget>
    with SingleTickerProviderStateMixin {
  final _faceKey = GlobalKey();
  late final AnimationController _controller;
  late final Animation<double> _scale;
  TickerFuture? _releaseAnimation;
  bool _activating = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 160),
    );
    _scale = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.94), weight: 25),
      TweenSequenceItem(
        tween: Tween(
          begin: 0.94,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 75,
      ),
    ]).animate(_controller);
  }

  Future<void> runSelection() async {
    if (_activating) return;
    _activating = true;
    _releaseAnimation ??= _controller.forward();
    try {
      await widget.onTap();
    } finally {
      _releaseAnimation = null;
      _activating = false;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: widget.diameter,
    child: Listener(
      onPointerDown: (_) {
        if (!_activating) {
          _releaseAnimation = null;
          _controller.animateTo(
            0.25,
            duration: const Duration(milliseconds: 65),
            curve: Curves.easeOutCubic,
          );
        }
      },
      onPointerUp: (_) {
        if (!_activating) _releaseAnimation ??= _controller.forward();
      },
      onPointerCancel: (_) {
        _releaseAnimation = null;
        if (!_activating) {
          _controller.animateBack(
            0,
            duration: const Duration(milliseconds: 100),
            curve: Curves.easeOutCubic,
          );
        }
      },
      child: ScaleTransition(
        key: ValueKey('profile-avatar-${widget.profileId}'),
        scale: _scale,
        child: Hero(
          key: _faceKey,
          tag: viewerProfileHeroTag(widget.profileId),
          curve: Curves.linear,
          flightShuttleBuilder: (_, _, _, fromHeroContext, _) => FittedBox(
            key: const ValueKey('profile-flight-avatar'),
            fit: BoxFit.contain,
            child: (fromHeroContext.widget as Hero).child,
          ),
          child: Material(
            key: ValueKey('profile-avatar-fill-${widget.profileId}'),
            color: widget.fill,
            shape: widget.shape,
            clipBehavior: Clip.antiAlias,
            child: InkResponse(
              key: ValueKey('profile-avatar-ink-${widget.profileId}'),
              containedInkWell: true,
              highlightShape: BoxShape.circle,
              customBorder: widget.shape,
              radius: widget.diameter / 2,
              splashColor: AppColors.textPrimary.withValues(alpha: 0.28),
              highlightColor: AppColors.textPrimary.withValues(alpha: 0.10),
              onTap: runSelection,
              child: SizedBox.square(
                dimension: widget.diameter,
                child: Center(child: widget.child),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
