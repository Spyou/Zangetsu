import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solar_icons/solar_icons.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:watch_app/core/profiles/viewer_profile.dart';
import 'package:watch_app/core/profiles/viewer_profile_avatar.dart';
import 'package:watch_app/core/ui/image_fade.dart';
import 'package:watch_app/core/profiles/profile_shell_scope.dart';
import 'package:watch_app/core/models/home_section.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/repository/catalogue_repository.dart';
import 'package:watch_app/features/auth/auth_cubit.dart';
import 'package:watch_app/core/theme/app_colors.dart';
import 'package:watch_app/core/tv/tv_list_focusable.dart';
import 'package:watch_app/features/home/cubit/home_cubit.dart';
import 'package:watch_app/core/profiles/profile_lock_store.dart';
import 'package:watch_app/core/profiles/profile_lock_remote.dart';
import 'package:watch_app/features/profiles/profile_launch_gate.dart';
import 'package:watch_app/features/profiles/viewer_profiles_screen.dart';

void main() {
  late Directory directory;
  late ViewerProfileStore profiles;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('profile_launch_gate');
    Hive.init(directory.path);
    await ViewerProfileStore.init();
    profiles = ViewerProfileStore();
    await profiles.loadForUser();
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<ViewerProfileStore>(profiles);
  });

  tearDown(() async {
    await GetIt.instance.reset();
    await Hive.deleteFromDisk();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  Widget app() =>
      const MaterialApp(home: ProfileLaunchGate(child: Text('Main screen')));

  testWidgets('a single profile goes straight in without asking', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text("Who's watching?"), findsNothing);
    expect(find.text('Main screen'), findsOneWidget);
  });

  testWidgets('asks for a profile before showing the app', (tester) async {
    await tester.runAsync(() => profiles.create('Second'));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text("Who's watching?"), findsOneWidget);
    expect(find.text('Main screen'), findsNothing);

    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('Main screen'), findsOneWidget);
  });

  testWidgets('offers recovery in settings without prompting on launch', (
    tester,
  ) async {
    final remote = _RecoveryProfileRemote();
    final box = Hive.box(ViewerProfileStore.boxName);
    await tester.runAsync(() async {
      await box.put('profiles:test-user', [
        const ViewerProfile(id: kDefaultProfileId, name: 'Home').toJson(),
        const ViewerProfile(id: 'old-guest', name: 'Old Guest').toJson(),
      ]);
    });
    remote.rows[kDefaultProfileId] = const ViewerProfile(
      id: kDefaultProfileId,
      name: 'Home',
    );
    profiles = ViewerProfileStore(
      remote: remote,
      currentUserId: () => 'test-user',
    );
    await tester.runAsync(profiles.loadForUser);
    GetIt.instance.unregister<ViewerProfileStore>();
    GetIt.instance.registerSingleton<ViewerProfileStore>(profiles);

    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );
    await tester.pump();

    expect(find.text('Old Guest is on this phone only'), findsNothing);
    await tester.pumpWidget(
      MaterialApp(home: ViewerProfilesScreen(onSwitchProfile: () {})),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recover Old Guest'));
    await tester.pumpAndSettle();
    expect(find.text('Old Guest is on this phone only'), findsOneWidget);
    expect(find.text('Don’t ask again'), findsOneWidget);
    expect(remote.rows.containsKey('old-guest'), isFalse);
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(remote.rows.containsKey('old-guest'), isFalse);
    expect(profiles.recoverableProfiles.single.id, 'old-guest');
  });

  testWidgets('profile tap finishes the picker transition within 900ms', (
    tester,
  ) async {
    // With one profile the gate skips the picker, so add a second.
    await tester.runAsync(() => profiles.create('Second'));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Home'));
    await tester.pump();
    for (var elapsed = 0; elapsed < 900; elapsed += 8) {
      await tester.pump(const Duration(milliseconds: 8));
    }

    expect(find.text("Who's watching?"), findsNothing);
    expect(find.text('Main screen'), findsOneWidget);
  });

  testWidgets('defers shell content until a profile is selected', (
    tester,
  ) async {
    // With one profile the gate skips the picker, so add a second.
    await tester.runAsync(() => profiles.create('Second'));
    final deferredStates = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileLaunchGate(
          child: _ProfileGateShellProbe(onBuild: deferredStates.add),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(deferredStates.last, isTrue);
    expect(find.text('Main screen'), findsNothing);
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(deferredStates.last, isFalse);
    expect(find.text('Main screen'), findsOneWidget);
  });

  testWidgets('launch picker uses round profile photos and actions', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );

    expect(find.text("Who's watching?"), findsOneWidget);
    expect(find.text('Ready for the next watch, Home?'), findsOneWidget);
    expect(
      find.textContaining('Kids profiles hide adult-rated titles'),
      findsNothing,
    );
    expect(find.text('Manage profiles'), findsOneWidget);
    expect(find.byType(CircleAvatar), findsNothing);
    expect(
      find.byKey(ValueKey('profile-avatar-fill-${profiles.profiles.first.id}')),
      findsOneWidget,
    );
    final avatar = tester.widget<Material>(
      find.byKey(ValueKey('profile-avatar-fill-${profiles.profiles.first.id}')),
    );
    final outline = (avatar.shape! as CircleBorder).side;
    expect(outline.width, 2.8);
    expect(outline.color, const Color(0xFF2B3137));
    expect(find.text('Add'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
  });

  testWidgets('profile manager does not add a page entrance animation', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: ViewerProfilesScreen()));

    expect(
      find.byKey(const ValueKey('profile-manager-content-entrance')),
      findsNothing,
    );
  });

  testWidgets('phone picker keeps its heading with the lower profile choices', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      await profiles.create('Second');
      await profiles.create('Third');
    });

    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );

    expect(
      tester.getSize(
        find.byKey(
          ValueKey('profile-avatar-fill-${profiles.profiles.first.id}'),
        ),
      ),
      const Size.square(100),
    );
    final headingTop = tester.getTopLeft(find.text("Who's watching?")).dy;
    final gridTop = tester
        .getTopLeft(find.byKey(const ValueKey('profile-picker-grid')))
        .dy;
    expect(headingTop, greaterThan(350));
    expect(headingTop, lessThan(gridTop));
    expect(
      tester.getBottomLeft(find.text('Manage profiles')).dy,
      greaterThan(760),
    );
  });

  testWidgets('launch picker is full-bleed with a two-column phone grid', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      for (var i = 1; i < ViewerProfileStore.maxProfiles; i++) {
        await profiles.create('Profile $i');
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );

    final background = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('profile-picker-background')),
    );
    final decoration = background.decoration as BoxDecoration;
    expect(decoration.gradient, isA<RadialGradient>());
    final backgroundGlow = decoration.gradient! as RadialGradient;
    expect(backgroundGlow.colors.last, AppColors.bg);
    expect(backgroundGlow.center, const Alignment(0, -0.7));
    expect(backgroundGlow.colors.first.a, greaterThan(0.2));
    expect(
      backgroundGlow.colors.first,
      AppColors.accent.withValues(alpha: 0.28),
    );
    expect(
      find.byKey(const ValueKey('profile-picker-backdrop-image')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('profile-picker-panel')), findsNothing);

    expect(find.byIcon(Icons.check_rounded), findsNothing);
    final profileAvatars = profiles.profiles
        .map(
          (profile) =>
              find.byKey(ValueKey('profile-avatar-fill-${profile.id}')),
        )
        .toList();
    expect(profileAvatars, hasLength(ViewerProfileStore.maxProfiles));
    for (final avatar in profileAvatars) {
      expect(tester.getSize(avatar), const Size.square(100));
    }

    final gridFinder = find.byKey(const ValueKey('profile-picker-grid'));
    final grid = tester.widget<GridView>(gridFinder);
    expect(
      (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
          .crossAxisCount,
      2,
    );
    expect(
      (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
          .mainAxisExtent,
      inInclusiveRange(140, 160),
    );
    expect(tester.getSize(gridFinder).width, inInclusiveRange(350, 360));
    expect(tester.getTopLeft(gridFinder).dy, greaterThan(844 / 2));
    expect(grid.childrenDelegate, isA<SliverChildListDelegate>());
    expect(
      (grid.childrenDelegate as SliverChildListDelegate).children.length,
      ViewerProfileStore.maxProfiles,
    );
  });

  testWidgets('picker uses loaded non-adult home artwork without fetching', (
    tester,
  ) async {
    const adultUrl = 'https://example.test/adult-banner.jpg';
    const safeUrl = 'https://image.tmdb.org/t/p/w780/safe-banner.jpg';
    GetIt.instance.registerSingleton<HomeCubit>(
      _SeededHomeCubit(
        HomeState(
          sections: [
            HomeSection(
              title: 'Trending',
              items: const [
                MediaItem(
                  id: 'adult',
                  title: 'Adult title',
                  banner: adultUrl,
                  url: '/adult',
                  type: ProviderType.anime,
                  sourceId: 'test',
                  isAdult: true,
                ),
                MediaItem(
                  id: 'safe',
                  title: 'Safe title',
                  banner: safeUrl,
                  url: '/safe',
                  type: ProviderType.anime,
                  sourceId: 'test',
                ),
              ],
            ),
          ],
        ),
      ),
    );

    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );

    final artwork = tester.widget<Image>(
      find.byKey(const ValueKey('profile-picker-backdrop-image')),
    );
    expect(
      find.byKey(const ValueKey('profile-picker-backdrop-switcher')),
      findsOneWidget,
    );
    final resized = artwork.image as ResizeImage;
    expect(resized.imageProvider, isA<CachedNetworkImageProvider>());
    expect(
      (resized.imageProvider as CachedNetworkImageProvider).url,
      'https://image.tmdb.org/t/p/w1280/safe-banner.jpg',
    );
    expect(artwork.frameBuilder, same(imageFadeIn));
  });

  testWidgets('portrait picker uses poster artwork instead of a wide banner', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    GetIt.instance.registerSingleton<HomeCubit>(
      _SeededHomeCubit(
        HomeState(
          sections: [
            HomeSection(
              title: 'Trending',
              items: const [
                MediaItem(
                  id: 'safe',
                  title: 'Safe title',
                  cover: 'https://image.tmdb.org/t/p/w500/safe-poster.jpg',
                  banner: 'https://image.tmdb.org/t/p/w780/safe-banner.jpg',
                  url: '/safe',
                  type: ProviderType.anime,
                  sourceId: 'test',
                ),
              ],
            ),
          ],
        ),
      ),
    );

    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );

    final artwork = tester.widget<Image>(
      find.byKey(const ValueKey('profile-picker-backdrop-image')),
    );
    final resized = artwork.image as ResizeImage;
    expect(
      (resized.imageProvider as CachedNetworkImageProvider).url,
      'https://image.tmdb.org/t/p/w1280/safe-poster.jpg',
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('profile-picker-backdrop-image')))
          .height,
      closeTo(844 * 0.6, 1),
    );
  });

  testWidgets('avatar tap feedback uses circular picker shape', (tester) async {
    var selected = false;
    await tester.pumpWidget(
      MaterialApp(
        home: ViewerProfilesScreen(
          selectionOnly: true,
          onSelected: () => selected = true,
        ),
      ),
    );

    final screenFade = find.byKey(
      const ValueKey('profile-picker-entry-screen-fade'),
    );
    final screenSlide = find.byKey(
      const ValueKey('profile-picker-entry-screen-slide'),
    );
    expect(tester.widget<FadeTransition>(screenFade).opacity.value, 0);
    expect(
      tester.widget<SlideTransition>(screenSlide).position.value.dy,
      closeTo(0.08, 0.01),
    );
    expect(tester.widget<SlideTransition>(screenSlide).child, isA<Scaffold>());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(
      tester.widget<FadeTransition>(screenFade).opacity.value,
      greaterThan(0),
    );
    expect(
      tester.widget<SlideTransition>(screenSlide).position.value.dy,
      lessThan(0.08),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.widget<FadeTransition>(screenFade).opacity.value, 1);
    expect(
      tester.widget<SlideTransition>(screenSlide).position.value,
      Offset.zero,
    );

    final profile = profiles.profiles.first;
    final avatar = find.byKey(ValueKey('profile-avatar-${profile.id}'));
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Hero && widget.tag == 'viewer-profile-${profile.id}',
      ),
      findsOneWidget,
    );
    final ripple = tester.widget<InkResponse>(
      find.byKey(ValueKey('profile-avatar-ink-${profile.id}')),
    );
    expect(ripple.containedInkWell, isTrue);
    expect(ripple.customBorder, isA<CircleBorder>());
    expect(ripple.highlightShape, BoxShape.circle);
    expect(ripple.splashColor, AppColors.textPrimary.withValues(alpha: 0.28));
    final fillFinder = find.byKey(
      ValueKey('profile-avatar-fill-${profile.id}'),
    );
    final fill = tester.widget<Material>(fillFinder);
    expect(fill.color, viewerProfileAvatarFill);
    expect(fill.shape, isA<CircleBorder>());
    expect((fill.shape as CircleBorder).side.width, 2.8);
    expect(tester.getSize(avatar), tester.getSize(fillFinder));
    expect(
      find.descendant(
        of: find.byKey(ValueKey('profile-avatar-fill-${profile.id}')),
        matching: find.byKey(ValueKey('profile-avatar-ink-${profile.id}')),
      ),
      findsOneWidget,
    );
    final scale = tester.widget<ScaleTransition>(avatar).scale;
    expect(
      find.ancestor(of: avatar, matching: find.byType(ScaleTransition)),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: avatar,
        matching: find.byKey(ValueKey('profile-entrance-${profile.id}')),
      ),
      findsOneWidget,
    );
    final gesture = await tester.startGesture(tester.getCenter(avatar));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(scale.value, closeTo(0.94, 0.01));

    await gesture.up();
    await tester.pump();
    expect(selected, isFalse);
    await tester.pumpAndSettle();
    expect(selected, isTrue);
  });

  testWidgets('avatar returns to full size when a press is released outside', (
    tester,
  ) async {
    var selected = false;
    await tester.pumpWidget(
      MaterialApp(
        home: ViewerProfilesScreen(
          selectionOnly: true,
          onSelected: () => selected = true,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));

    final profile = profiles.profiles.first;
    final avatar = find.byKey(ValueKey('profile-avatar-${profile.id}'));
    final scale = tester.widget<ScaleTransition>(avatar).scale;
    final gesture = await tester.startGesture(tester.getCenter(avatar));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(scale.value, closeTo(0.94, 0.01));

    await gesture.moveTo(Offset.zero);
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(scale.value, 1);
    expect(selected, isFalse);
  });

  testWidgets('profile manager stays reachable when all profiles are used', (
    tester,
  ) async {
    await tester.runAsync(() async {
      for (var i = 1; i < ViewerProfileStore.maxProfiles; i++) {
        await profiles.create('Profile $i');
      }
    });

    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );

    expect(find.text('Manage profiles'), findsOneWidget);
    expect(find.text('Add'), findsNothing);
    await tester.tap(find.text('Manage profiles'));
    await tester.pumpAndSettle();

    expect(find.text('Profiles'), findsOneWidget);
    expect(find.byTooltip('Delete Profile 1'), findsOneWidget);
    expect(find.byTooltip('Delete Profile 2'), findsOneWidget);
    expect(find.byTooltip('Delete Profile 3'), findsOneWidget);
  });

  testWidgets('picker manage button opens the profile manager', (tester) async {
    final observer = _CountingNavigatorObserver();
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [observer],
        home: const ViewerProfilesScreen(selectionOnly: true),
      ),
    );
    final pushesBeforeManage = observer.pushes;

    await tester.tap(find.text('Manage profiles'));
    await tester.pumpAndSettle();

    expect(find.text('Profiles'), findsOneWidget);
    expect(find.text('Ask who is watching on launch'), findsOneWidget);
    expect(observer.pushes, pushesBeforeManage);

    await tester.tap(find.byIcon(SolarIconsBold.altArrowLeft));
    await tester.pumpAndSettle();
    expect(find.text("Who's watching?"), findsOneWidget);
  });

  testWidgets('picker add tile opens the profile editor', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(find.text('Add profile'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
  });

  testWidgets('TV picker uses full-bleed art behind a focused profile list', (
    tester,
  ) async {
    GetIt.instance.registerSingleton<AppMode>(const AppMode(isTv: true));

    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );

    expect(find.byType(TvListFocusable), findsNWidgets(3));
    expect(
      find.byKey(const ValueKey('tv-profile-picker-art-panel')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('tv-profile-choice-${profiles.profiles.first.id}')),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.manage_accounts_rounded), findsOneWidget);
    expect(find.text('Manage profiles'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is TvListFocusable &&
            widget.semanticLabel == 'Manage profiles',
      ),
      findsOneWidget,
    );
  });

  testWidgets('opens directly to the app when launch asking is disabled', (
    tester,
  ) async {
    await tester.runAsync(() => profiles.setAskOnLaunch(false));

    await tester.pumpWidget(app());

    expect(find.text('Main screen'), findsOneWidget);
    expect(find.text("Who's watching?"), findsNothing);
  });

  testWidgets('locked profile with asking off still opens straight in', (
    tester,
  ) async {
    await tester.runAsync(() => profiles.setAskOnLaunch(false));
    GetIt.instance.registerSingleton<ProfileLockStore>(_AlwaysLockedStore());

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('Main screen'), findsOneWidget);
    expect(find.text("Who's watching?"), findsNothing);
  });

  testWidgets('profile picker badges only protected avatars', (tester) async {
    final unlocked = await tester.runAsync(() => profiles.create('Unlocked'));
    final locked = profiles.profiles.first;
    GetIt.instance.registerSingleton<ProfileLockStore>(
      _BadgeLockStore(locked.id),
    );

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(
      find.byKey(ValueKey('profile-lock-badge-${locked.id}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('profile-lock-badge-${unlocked!.id}')),
      findsNothing,
    );
  });

  testWidgets('locked profile with asking on still forces the picker', (
    tester,
  ) async {
    GetIt.instance.registerSingleton<ProfileLockStore>(_AlwaysLockedStore());

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text("Who's watching?"), findsOneWidget);
    expect(find.text('Main screen'), findsNothing);
  });

  testWidgets('unreadable lock with asking off still opens straight in', (
    tester,
  ) async {
    await tester.runAsync(() => profiles.setAskOnLaunch(false));
    GetIt.instance.registerSingleton<ProfileLockStore>(_ThrowingLockStore());

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text('Main screen'), findsOneWidget);
    expect(find.text("Who's watching?"), findsNothing);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('unreadable lock with asking on still shows the picker first', (
    tester,
  ) async {
    // With one profile the gate skips the picker, so add a second.
    await tester.runAsync(() => profiles.create('Second'));
    GetIt.instance.registerSingleton<ProfileLockStore>(_ThrowingLockStore());

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();

    expect(find.text("Who's watching?"), findsOneWidget);
    expect(find.text('Main screen'), findsNothing);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('picker entrance staggers title, avatars, footer', (
    tester,
  ) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 3; i++) {
        await profiles.create('Profile $i');
      }
    });
    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final titleFade = find.byKey(const ValueKey('profile-picker-title-fade'));
    expect(titleFade, findsOneWidget);
    expect(
      tester.widget<FadeTransition>(titleFade).opacity.value,
      greaterThan(0),
    );
    final lastId = profiles.profiles.last.id;
    final lastAvatar = find.byKey(ValueKey('profile-entrance-$lastId'));
    expect(lastAvatar, findsOneWidget);
    expect(tester.widget<ScaleTransition>(lastAvatar).scale.value, 0.8);
    final footerFade = find.byKey(const ValueKey('profile-picker-footer-fade'));
    expect(footerFade, findsOneWidget);
    expect(tester.widget<FadeTransition>(footerFade).opacity.value, 0);
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.widget<ScaleTransition>(lastAvatar).scale.value, 1.0);
    expect(tester.widget<FadeTransition>(footerFade).opacity.value, 1);
  });

  testWidgets('gate prepares the shell while the avatar is still gliding', (
    tester,
  ) async {
    // With one profile the gate skips the picker, so add a second.
    await tester.runAsync(() => profiles.create('Second'));
    final deferredStates = <bool>[];
    final tabStates = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileLaunchGate(
          child: _ProfileGateShellProbe(
            onBuild: deferredStates.add,
            onTabs: tabStates.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(deferredStates.last, isTrue);
    final id = profiles.profiles.first.id;
    await tester.tap(find.byKey(ValueKey('profile-avatar-ink-$id')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(deferredStates.last, isFalse);
    expect(find.text("Who's watching?"), findsOneWidget);
    expect(find.byKey(const ValueKey('profile-center-glide')), findsOneWidget);
    expect(tabStates.last, isTrue);
    await tester.pumpAndSettle();
    expect(tabStates.last, isFalse);
  });

  testWidgets('launch selection flies a full-size avatar to the dock', (
    tester,
  ) async {
    // With one profile the gate skips the picker, so add a second.
    await tester.runAsync(() => profiles.create('Second'));
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileLaunchGate(
          child: _ProfileGateHeroProbe(profiles: profiles),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(ValueKey('profile-avatar-ink-${profiles.profiles.first.id}')),
    );
    await tester.pump();
    final glide = find.byKey(const ValueKey('profile-center-glide'));
    expect(glide, findsOneWidget);
    expect(tester.getCenter(glide), isNot(const Offset(400, 300)));
    expect(
      find.ancestor(
        of: find.byKey(
          ValueKey('profile-avatar-ink-${profiles.profiles.first.id}'),
        ),
        matching: find.byWidgetPredicate(
          (widget) => widget is Opacity && widget.opacity == 0,
        ),
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 210));
    expect(
      tester.getCenter(glide),
      within(distance: 0.01, from: const Offset(400, 300)),
    );
    await tester.pump(const Duration(milliseconds: 45));
    final slash = find.byKey(const ValueKey('profile-katana-slash'));
    expect(tester.widget<CustomPaint>(slash).painter, isNotNull);
    expect(
      tester.getCenter(glide),
      within(distance: 0.01, from: const Offset(400, 300)),
    );
    final flight = find.byKey(const ValueKey('profile-flight-avatar'));
    for (var frame = 0; frame < 40 && flight.evaluate().isEmpty; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(flight, findsOneWidget);
    expect(
      find.descendant(
        of: flight,
        matching: find.byKey(
          ValueKey('profile-avatar-fill-${profiles.profiles.first.id}'),
        ),
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(flight, findsNothing);
  });

  testWidgets(
    'katana slash keeps repeating while a profile switch is pending',
    (tester) async {
      // With one profile the gate skips the picker, so add a second.
      await tester.runAsync(() => profiles.create('Second'));
      final delayed = _DelayedProfileStore();
      await tester.runAsync(delayed.loadForUser);
      await GetIt.instance.unregister<ViewerProfileStore>();
      GetIt.instance.registerSingleton<ViewerProfileStore>(delayed);
      profiles = delayed;

      await tester.pumpWidget(
        MaterialApp(
          home: ProfileLaunchGate(
            child: _ProfileGateHeroProbe(profiles: profiles),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final profile = profiles.profiles.first;
      await tester.tap(
        find.byKey(ValueKey('profile-avatar-ink-${profile.id}')),
      );
      await tester.pump();
      final zoomLines = find.byKey(const ValueKey('profile-katana-slash'));
      expect(tester.widget<CustomPaint>(zoomLines).painter, isNull);

      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<CustomPaint>(zoomLines).painter, isNotNull);
      expect(
        tester.getCenter(find.byKey(const ValueKey('profile-center-glide'))),
        within(distance: 0.01, from: const Offset(400, 300)),
      );
      await tester.pump(const Duration(milliseconds: 900));
      final frame = tester.widget<CustomPaint>(zoomLines).painter!;
      await tester.pump(const Duration(milliseconds: 50));
      final nextFrame = tester.widget<CustomPaint>(zoomLines).painter!;
      expect(nextFrame.shouldRepaint(frame), isTrue);
      expect(find.byKey(const ValueKey('profile-flight-avatar')), findsNothing);

      delayed.ready.complete();
      await tester.pumpAndSettle();
      expect(find.text("Who's watching?"), findsNothing);
      expect(zoomLines, findsNothing);
    },
  );

  testWidgets('known six-digit PIN dismisses before the avatar glides', (
    tester,
  ) async {
    final locks = _SixDigitLockStore();
    GetIt.instance.registerSingleton<ProfileLockStore>(locks);
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileLaunchGate(
          child: _ProfileGateHeroProbe(profiles: profiles),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final id = profiles.profiles.first.id;
    await tester.tap(find.byKey(ValueKey('profile-avatar-ink-$id')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final fade = find.byKey(const ValueKey('profile-pin-dialog-fade'));
    final opacity = tester.widget<FadeTransition>(fade).opacity.value;
    expect(opacity, allOf(greaterThan(0), lessThan(1)));
    await tester.pumpAndSettle();

    Future<void> enter(String digits) async {
      for (final digit in digits.split('')) {
        await tester.tap(find.byKey(ValueKey('profile-pin-key-$digit')));
        await tester.pump();
      }
    }

    final glide = find.byKey(const ValueKey('profile-center-glide'));
    await enter('000000');
    await tester.pumpAndSettle();
    final error = tester.widget<Text>(find.text('Wrong PIN, try again'));
    expect(error.textAlign, TextAlign.center);
    expect(locks.attempts, 1);
    expect(glide, findsNothing);

    await enter('0123');
    expect(locks.attempts, 1);
    await enter('45');
    expect(locks.attempts, 1);
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock profile'));
    await tester.pump();
    expect(locks.attempts, 2);
    expect(glide, findsNothing);
    await tester.pump(const Duration(milliseconds: 80));
    expect(fade, findsOneWidget);
    expect(glide, findsNothing);
    for (var frame = 0; frame < 30 && glide.evaluate().isEmpty; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byKey(const ValueKey('profile-pin-key-1')), findsNothing);
    expect(glide, findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text("Who's watching?"), findsNothing);
  });

  testWidgets('double selection fires once', (tester) async {
    var selections = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ViewerProfilesScreen(
          selectionOnly: true,
          onSelected: () => selections++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final name = find.text(profiles.profiles.first.name).first;
    await tester.tap(name);
    await tester.pump();
    await tester.tap(name, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(selections, 1);
  });

  testWidgets('reduced motion shows everything instantly', (tester) async {
    await tester.runAsync(() async {
      await profiles.create('Second');
    });
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: const ViewerProfilesScreen(selectionOnly: true),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    final lastId = profiles.profiles.last.id;
    expect(find.byKey(ValueKey('profile-entrance-$lastId')), findsOneWidget);
    expect(
      tester
          .widget<ScaleTransition>(
            find.byKey(ValueKey('profile-entrance-$lastId')),
          )
          .scale
          .value,
      1.0,
    );
  });

  testWidgets('manager-screen tap pops without hero flight', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => const ViewerProfilesScreen(),
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(profiles.profiles.first.name).first);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Open'), findsOneWidget);
  });

  testWidgets('manager tile paints the profile avatar color', (tester) async {
    await tester.runAsync(() async {
      await profiles.create('Colored');
      await profiles.update(profiles.profiles.last.id, avatar: 3);
    });
    await tester.pumpWidget(const MaterialApp(home: ViewerProfilesScreen()));
    await tester.pumpAndSettle();
    final id = profiles.profiles.last.id;
    final avatar = find.byKey(ValueKey('profile-tile-avatar-$id'));
    expect(avatar, findsOneWidget);
    final box = tester.widget<Container>(avatar);
    expect(
      (box.decoration as BoxDecoration).color,
      viewerProfileAvatarColor(3),
    );
    expect(
      tester
          .widget<Icon>(
            find.descendant(of: avatar, matching: find.byType(Icon)),
          )
          .icon,
      viewerProfileAvatarIcon(3),
    );
  });

  test('new profiles default to distinct avatars', () {
    expect(defaultAvatarForNewProfile(0), 0);
    expect(defaultAvatarForNewProfile(1), 1);
    expect(defaultAvatarForNewProfile(viewerProfileAvatarIcons.length), 0);
  });

  test('profile photo takes priority over the default account photo', () {
    final profile = ViewerProfile(
      id: kDefaultProfileId,
      name: 'Home',
      photoUrl: 'https://example.com/profile.png',
    );
    expect(
      profilePhotoForFace(
        profile: profile,
        accountPhotoUrl: 'https://example.com/pic.png',
      ),
      'https://example.com/profile.png',
    );
    expect(
      profilePhotoForFace(
        profile: ViewerProfile(id: kDefaultProfileId, name: 'Home'),
        accountPhotoUrl: 'https://example.com/pic.png',
      ),
      'https://example.com/pic.png',
    );
    expect(
      profilePhotoForFace(
        profile: ViewerProfile(id: 'custom', name: 'Custom'),
        accountPhotoUrl: null,
      ),
      isNull,
    );
  });

  testWidgets('default profile avatar shows the account photo', (tester) async {
    await tester.runAsync(() async {
      await profiles.create('Other');
      await profiles.update(profiles.profiles.last.id, avatar: 1);
    });
    GetIt.instance.registerSingleton<AuthCubit>(_PhotoAuthCubit());
    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );
    await tester.pumpAndSettle();
    final defaultId = profiles.profiles.first.id;
    expect(
      find.descendant(
        of: find.byKey(ValueKey('profile-avatar-fill-$defaultId')),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
    final otherId = profiles.profiles.last.id;
    expect(
      find.descendant(
        of: find.byKey(ValueKey('profile-avatar-fill-$otherId')),
        matching: find.byIcon(viewerProfileAvatarIcon(1)),
      ),
      findsOneWidget,
    );
  });

  testWidgets('picker crops the saved profile photo into a circle', (
    tester,
  ) async {
    const photoUrl = 'https://cdn.example/profile.jpg';
    ViewerProfile? customProfile;
    await tester.runAsync(() async {
      customProfile = await profiles.create('Custom', photoUrl: photoUrl);
    });
    GetIt.instance.registerSingleton<AuthCubit>(_PhotoAuthCubit());

    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );
    await tester.pumpAndSettle();

    final avatar = find.byKey(
      ValueKey('profile-avatar-fill-${customProfile!.id}'),
    );
    final material = tester.widget<Material>(avatar);
    expect(
      (material.shape! as CircleBorder).side,
      const BorderSide(color: Color(0xFF2B3137), width: 2.8),
    );
    final imageFinder = find.descendant(
      of: avatar,
      matching: find.byType(Image),
    );
    expect(imageFinder, findsOneWidget);
    final image = tester.widget<Image>(imageFinder);
    expect(image.image, isA<ResizeImage>());
    final resized = image.image as ResizeImage;
    expect(resized.imageProvider, isA<CachedNetworkImageProvider>());
    expect((resized.imageProvider as CachedNetworkImageProvider).url, photoUrl);
    expect(image.fit, BoxFit.cover);
    expect(image.frameBuilder, same(imageFadeIn));
    expect(image.filterQuality, FilterQuality.high);
    expect(
      find.descendant(of: avatar, matching: find.byType(ClipOval)),
      findsOneWidget,
    );
  });

  testWidgets('manager tile shows the account photo for the default profile', (
    tester,
  ) async {
    GetIt.instance.registerSingleton<AuthCubit>(_PhotoAuthCubit());
    await tester.pumpWidget(const MaterialApp(home: ViewerProfilesScreen()));
    await tester.pumpAndSettle();
    final defaultId = profiles.profiles.first.id;
    expect(
      find.descendant(
        of: find.byKey(ValueKey('profile-tile-avatar-$defaultId')),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
  });

  testWidgets('manager tile shows the photo saved on its profile', (
    tester,
  ) async {
    const photoUrl = 'https://cdn.example/custom-profile.jpg';
    ViewerProfile? customProfile;
    await tester.runAsync(() async {
      customProfile = await profiles.create('Custom', photoUrl: photoUrl);
    });

    await tester.pumpWidget(const MaterialApp(home: ViewerProfilesScreen()));
    await tester.pumpAndSettle();

    final avatar = find.byKey(
      ValueKey('profile-tile-avatar-${customProfile!.id}'),
    );
    final image = tester.widget<Image>(
      find.descendant(of: avatar, matching: find.byType(Image)),
    );
    expect(image.image, isA<ResizeImage>());
    expect(
      (image.image as ResizeImage).imageProvider,
      isA<CachedNetworkImageProvider>(),
    );
    expect(image.fit, BoxFit.cover);
    expect(image.frameBuilder, same(imageFadeIn));
    expect(
      find.descendant(of: avatar, matching: find.byType(ClipOval)),
      findsOneWidget,
    );
  });

  testWidgets('editing a profile opens a full page and can be cancelled', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: ViewerProfilesScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Edit Home'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Edit profile'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(profiles.profiles.first.name, 'Home');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('picker greets the active profile', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ready for the next watch, Home?'), findsOneWidget);
  });

  testWidgets('confirming the warning turns asking off', (tester) async {
    // Real timers throughout: the confirm path writes to Hive, and the
    // fake clock wedges teardown after a dialog-driven write.
    await tester.runAsync(() async {
      await tester.pumpWidget(
        const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manage profiles'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Ask who is watching on launch'));
      await tester.pumpAndSettle();
      expect(find.text("Turn off Who's watching?"), findsOneWidget);
      await tester.tap(find.text('Turn off'));
      await tester.pumpAndSettle();
      expect(profiles.askOnLaunch, isFalse);
      expect(find.text("Turn off Who's watching?"), findsNothing);
    });
  });

  testWidgets('turning asking off warns that launch PIN goes away', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manage profiles'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ask who is watching on launch'));
    await tester.pumpAndSettle();
    expect(find.text("Turn off Who's watching?"), findsOneWidget);
    expect(profiles.askOnLaunch, isTrue);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(profiles.askOnLaunch, isTrue);
    expect(find.text("Turn off Who's watching?"), findsNothing);
  });

  testWidgets('picker greeting follows a rename', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: ViewerProfilesScreen(selectionOnly: true)),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => profiles.rename(profiles.profiles.first.id, 'Evening'),
    );
    await tester.pump();
    expect(find.text('Ready for the next watch, Evening?'), findsOneWidget);
  });
}

class _BadgeLockStore extends ProfileLockStore {
  _BadgeLockStore(this.lockedId);

  final String lockedId;

  @override
  Future<bool> isLocked(String profileId) async => profileId == lockedId;
}

class _AlwaysLockedStore extends ProfileLockStore {
  @override
  Future<bool> isLocked(String profileId) async => true;
}

class _SixDigitLockStore extends _AlwaysLockedStore {
  int attempts = 0;

  @override
  Future<int?> pinLength(String profileId) async => 6;

  @override
  Future<bool> verify(String profileId, String pin, {String? localPin}) async {
    attempts++;
    return pin == '012345';
  }
}

class _ThrowingLockStore extends ProfileLockStore {
  @override
  Future<bool> isLocked(String profileId) async =>
      throw const ProfileLockException('online_required');
}

class _CountingNavigatorObserver extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
  }
}

class _PhotoAuthCubit extends Cubit<AuthState> implements AuthCubit {
  _PhotoAuthCubit()
    : super(
        const AuthState(
          status: AuthStatus.authenticated,
          avatarUrl: 'https://example.com/pic.png',
        ),
      );

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _SeededHomeCubit extends HomeCubit {
  _SeededHomeCubit(this._seed) : super(_UnusedCatalogueRepository());

  final HomeState _seed;

  @override
  HomeState get state => _seed;
}

class _UnusedCatalogueRepository implements CatalogueRepository {
  @override
  noSuchMethod(Invocation invocation) =>
      throw StateError('The profile picker must not fetch Home data');
}

class _ProfileGateShellProbe extends StatelessWidget {
  const _ProfileGateShellProbe({required this.onBuild, this.onTabs});

  final ValueChanged<bool> onBuild;
  final ValueChanged<bool>? onTabs;

  @override
  Widget build(BuildContext context) {
    final deferContent = ProfileShellScope.shouldDeferContent(context);
    onBuild(deferContent);
    onTabs?.call(ProfileShellScope.shouldDeferTabs(context));
    return deferContent ? const SizedBox.expand() : const Text('Main screen');
  }
}

class _DelayedProfileStore extends ViewerProfileStore {
  final ready = Completer<void>();

  @override
  Future<void> switchTo(String profileId) async {
    await ready.future;
    await super.switchTo(profileId);
  }
}

class _ProfileGateHeroProbe extends StatelessWidget {
  const _ProfileGateHeroProbe({required this.profiles});

  final ViewerProfileStore profiles;

  @override
  Widget build(BuildContext context) {
    if (ProfileShellScope.shouldDeferContent(context)) {
      return const SizedBox.expand();
    }
    return ValueListenableBuilder<ViewerProfile?>(
      valueListenable: profiles.active,
      builder: (context, profile, _) => Align(
        alignment: Alignment.bottomCenter,
        child: profile == null
            ? const SizedBox.shrink()
            : Hero(
                tag: viewerProfileHeroTag(profile.id),
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: viewerProfileAvatarColor(profile.avatar),
                  ),
                  child: ProfileAvatarFace(
                    profile: profile,
                    iconSize: 14,
                    photoDiameter: 24,
                  ),
                ),
              ),
      ),
    );
  }
}

class _RecoveryProfileRemote implements ViewerProfileRemote {
  final rows = <String, ViewerProfile>{};

  @override
  Future<List<Map<String, dynamic>>> listFor(String userId) async => [
    for (final profile in rows.values)
      {'profile_id': profile.id, ...profile.toJson()},
  ];

  @override
  Future<void> upsert(String userId, ViewerProfile profile) async {
    rows[profile.id] = profile;
  }

  @override
  Future<void> delete(String userId, String profileId) async {
    rows.remove(profileId);
  }
}
