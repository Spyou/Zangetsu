import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/models/home_section.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/features/search/browse_source_screen.dart';

class _FakeRepo implements SourceRepository {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  @override
  Future<List<HomeSection>> home({
    String category = 'sub',
    String? sourceId,
  }) async => [
    for (var i = 0; i < 12; i++) HomeSection(title: 'Row $i', items: const []),
  ];
  @override
  String baseUrlFor(String sourceId) => '';
  @override
  String displayName(String sourceId) => 'MangaDex';
  @override
  String? languageFor(String sourceId) => 'en';
}

void main() {
  setUp(() => sl.registerSingleton<SourceRepository>(_FakeRepo()));
  tearDown(sl.reset);

  double barOpacity(WidgetTester t) => t
      .widget<AnimatedOpacity>(
        find.ancestor(
          of: find.text('MangaDex'),
          matching: find.byType(AnimatedOpacity),
        ),
      )
      .opacity;

  testWidgets('the bar shows the name only once the header scrolled away', (
    t,
  ) async {
    await t.pumpWidget(
      const MaterialApp(
        home: BrowseSourceScreen(
          sourceId: 'mihon:1',
          title: 'Mihon · MangaDex',
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Mihon, English'), findsOneWidget);
    expect(find.text('Mihon · MangaDex'), findsNothing);
    expect(barOpacity(t), 0);

    await t.drag(find.text('Row 1'), const Offset(0, -400));
    await t.pumpAndSettle();
    expect(find.text('Mihon, English').hitTestable(), findsNothing);
    expect(barOpacity(t), 1);
  });
}
