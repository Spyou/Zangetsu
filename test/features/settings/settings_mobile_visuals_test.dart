import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:watch_app/core/theme/app_colors.dart';
import 'package:watch_app/core/ui/floating_glass_header.dart';
import 'package:watch_app/core/ui/glass_prefs.dart';
import 'package:watch_app/core/ui/settings_widgets.dart';

void main() {
  testWidgets(
    'floating glass settings only change tint at the scroll threshold',
    (tester) async {
      late BuildContext headerContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              headerContext = context;
              return const SizedBox();
            },
          ),
        ),
      );

      final top = resolveFloatingGlassStyle(headerContext);
      final before = resolveFloatingGlassStyle(
        headerContext,
        scrollProgress: 0.49,
      );
      final after = resolveFloatingGlassStyle(
        headerContext,
        scrollProgress: 0.5,
      );
      final fullyScrolled = resolveFloatingGlassStyle(
        headerContext,
        scrollProgress: 1,
      );

      expect(before.settings.glassColor, top.settings.glassColor);
      expect(after.settings.glassColor, isNot(top.settings.glassColor));
      expect(fullyScrolled.settings.glassColor, after.settings.glassColor);
      expect(fullyScrolled.settings.blur, top.settings.blur);
      expect(
        fullyScrolled.settings.refractiveIndex,
        top.settings.refractiveIndex,
      );
      expect(fullyScrolled.settings.thickness, top.settings.thickness);
      expect(fullyScrolled.quality, top.quality);
    },
  );

  testWidgets('mobile page toolbar keeps search, tabs, actions, and back', (
    tester,
  ) async {
    var query = '';
    var refreshes = 0;
    const firstItem = ValueKey('first-page-item');
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(padding: const EdgeInsets.only(top: 24)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (context) => DefaultTabController(
                    length: 1,
                    child: Scaffold(
                      appBar: floatingGlassPageAppBar(
                        AppBar(
                          title: TextField(onChanged: (value) => query = value),
                          actions: [
                            IconButton(
                              tooltip: 'Refresh',
                              icon: const Icon(Icons.refresh_rounded),
                              onPressed: () => refreshes++,
                            ),
                          ],
                          bottom: const TabBar(tabs: [Tab(text: 'Installed')]),
                        ),
                      ),
                      body: const Align(
                        alignment: Alignment.topLeft,
                        child: Text('First item', key: firstItem),
                      ),
                    ),
                  ),
                ),
              ),
              child: const Text('Open page'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open page'));
    await tester.pumpAndSettle();

    final search = find.descendant(
      of: find.byType(FloatingGlassPill),
      matching: find.byType(TextField),
    );
    final refresh = find.descendant(
      of: find.byType(FloatingGlassActionGroup),
      matching: find.byTooltip('Refresh'),
    );
    final back = find.byType(FloatingGlassCircleButton);
    expect(back, findsOneWidget);
    expect(tester.getTopLeft(back).dy, greaterThanOrEqualTo(24));
    expect(
      tester.getTopLeft(find.byKey(firstItem)).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byType(TabBar)).dy),
    );

    await tester.enterText(search, 'example');
    expect(query, 'example');
    await tester.tap(refresh);
    expect(refreshes, 1);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('Open page'), findsOneWidget);
  });

  testWidgets(
    'SettingsSectionLabel renders 3.5x16 dynamic accent pill and w600 title',
    (tester) async {
      final oldAccent = AppColors.accent;
      const customAccent = Color(0xFF38BDF8);
      AppColors.accent = customAccent;
      addTearDown(() => AppColors.accent = oldAccent);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark().copyWith(
            scaffoldBackgroundColor: Colors.black,
          ),
          home: const Scaffold(
            body: SettingsPresentation(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SettingsSectionLabel('Account & connectivity', first: true),
                  SettingsSectionLabel('Content & media'),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('Account & connectivity'), findsOneWidget);
      expect(find.text('ACCOUNT & CONNECTIVITY'), findsNothing);

      final all = tester.widgetList<Container>(find.byType(Container));
      final pills = <Container>[];
      for (final container in all) {
        final deco = container.decoration;
        if (deco is BoxDecoration &&
            deco.borderRadius == BorderRadius.circular(999)) {
          pills.add(container);
        }
      }
      expect(pills, hasLength(2));
      for (final pill in pills) {
        final box = pill.decoration! as BoxDecoration;
        expect(box.color, customAccent);
        expect(tester.getSize(find.byWidget(pill)), const Size(3.5, 16));
      }

      final title = tester.widget<Text>(find.text('Account & connectivity'));
      expect(title.style?.fontWeight, FontWeight.w600);
      expect(title.style?.fontSize, 14.5);
    },
  );

  testWidgets(
    'SettingsCard separates AMOLED, Light themes, and indents 7% dividers',
    (tester) async {
      final oldAccent = AppColors.accent;
      AppColors.accent = const Color(0xFF38BDF8);
      addTearDown(() => AppColors.accent = oldAccent);

      Future<void> pumpCard(ThemeData theme) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: SettingsPresentation(
                child: SettingsCard(
                  children: [
                    SettingsTile(
                      icon: Icons.person_rounded,
                      title: 'Profiles',
                      subtitle: 'Home',
                      onTap: () {},
                    ),
                    SettingsTile(
                      icon: Icons.tune_rounded,
                      iconAccent: true,
                      title: 'Sources',
                      subtitle: '0 enabled',
                      onTap: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      final amoledTheme = ThemeData.dark().copyWith(
        scaffoldBackgroundColor: Colors.black,
      );
      await pumpCard(amoledTheme);

      final cardMaterials = find.descendant(
        of: find.byType(SettingsCard),
        matching: find.byType(Material),
      );
      final amoledMaterial = tester.widget<Material>(cardMaterials.first);
      expect(amoledMaterial.color, const Color(0xFF131319));
      final shape = amoledMaterial.shape! as RoundedRectangleBorder;
      expect(shape.borderRadius, BorderRadius.circular(22));
      expect(
        shape.side.color,
        amoledTheme.colorScheme.onSurface.withValues(alpha: 0.07),
      );

      final dividerFinder = find.descendant(
        of: find.byType(SettingsCard),
        matching: find.byType(Divider),
      );
      expect(dividerFinder, findsOneWidget);
      final divider = tester.widget<Divider>(dividerFinder);
      expect(divider.height, 1);
      expect(divider.thickness, 1);
      expect(
        divider.color,
        amoledTheme.colorScheme.onSurface.withValues(alpha: 0.07),
      );
      final dividerPadding = tester.widget<Padding>(
        find.ancestor(of: dividerFinder, matching: find.byType(Padding)).first,
      );
      expect(
        dividerPadding.padding,
        const EdgeInsetsDirectional.only(start: 70, end: 16),
      );

      await pumpCard(ThemeData.light());
      final lightMaterial = tester.widget<Material>(cardMaterials.first);
      expect(lightMaterial.color, isNot(const Color(0xFF131319)));
    },
  );

  testWidgets('SettingsTile uses uniform 40x40 squircle icon badges', (
    tester,
  ) async {
    final oldAccent = AppColors.accent;
    const customAccent = Color(0xFF22C55E);
    AppColors.accent = customAccent;
    addTearDown(() => AppColors.accent = oldAccent);

    final baseTheme = ThemeData.dark().copyWith(
      scaffoldBackgroundColor: Colors.black,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: baseTheme,
        home: Scaffold(
          body: SettingsPresentation(
            child: SettingsCard(
              children: [
                SettingsTile(
                  icon: Icons.history_rounded,
                  title: 'History',
                  onTap: () {},
                ),
                SettingsTile(
                  icon: Icons.dns_rounded,
                  iconAccent: true,
                  title: 'Sources',
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final all = tester.widgetList<Container>(find.byType(Container));
    final badges = <Container>[];
    for (final container in all) {
      final deco = container.decoration;
      if (deco is BoxDecoration &&
          deco.borderRadius == BorderRadius.circular(12)) {
        badges.add(container);
      }
    }
    expect(badges, hasLength(2));
    for (final badge in badges) {
      expect(tester.getSize(find.byWidget(badge)), const Size(40, 40));
    }
    final neutralBox = badges[0].decoration! as BoxDecoration;
    final accentedBox = badges[1].decoration! as BoxDecoration;
    expect(
      neutralBox.color,
      baseTheme.colorScheme.onSurface.withValues(alpha: 0.08),
    );
    expect(accentedBox.color, customAccent.withValues(alpha: 0.15));
  });

  testWidgets(
    'FloatingGlassHeaderBar renders 44x44 Liquid Glass buttons and scrim',
    (tester) async {
      final oldAccent = AppColors.accent;
      const customAccent = Color(0xFF38BDF8);
      AppColors.accent = customAccent;
      addTearDown(() => AppColors.accent = oldAccent);
      // Liquid glass is off by default; this test is about the glass look.
      GlassPrefs.glass = true;
      addTearDown(() => GlassPrefs.glass = false);

      final scrollProgress = ValueNotifier<double>(0.0);
      addTearDown(scrollProgress.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark().copyWith(
            scaffoldBackgroundColor: Colors.black,
          ),
          home: Scaffold(
            body: ValueListenableBuilder<double>(
              valueListenable: scrollProgress,
              builder: (context, progress, _) => Stack(
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: FloatingGlassTopScrim(scrollProgress: progress),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: FloatingGlassHeaderBar(
                      title: 'Settings',
                      showBack: true,
                      scrollProgress: progress,
                      onBack: () {},
                      actions: [
                        FloatingGlassClusterAction(
                          buttonKey: const ValueKey('test-glass-search'),
                          icon: Icons.search_rounded,
                          iconColor: customAccent,
                          tooltip: 'Search',
                          onPressed: () {},
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.byType(GlassButton), findsNWidgets(2));
      expect(find.byIcon(Icons.arrow_back_ios_new_rounded), findsOneWidget);
      final searchIcon = tester.widget<Icon>(find.byIcon(Icons.search_rounded));
      expect(searchIcon.color, customAccent);
      expect(
        tester.getSize(
          find.ancestor(
            of: find.byIcon(Icons.arrow_back_ios_new_rounded),
            matching: find.byType(GlassButton),
          ),
        ),
        const Size(44, 44),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('test-glass-search'))),
        const Size(40, 42),
      );

      final scrimFinder = find.byType(FloatingGlassTopScrim);
      expect(
        find.descendant(of: scrimFinder, matching: find.byType(DecoratedBox)),
        findsNothing,
      );

      scrollProgress.value = 1.0;
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: scrimFinder, matching: find.byType(DecoratedBox)),
        findsOneWidget,
      );
    },
  );
}
