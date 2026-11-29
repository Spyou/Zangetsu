import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/poster_source/custom_poster_prefs.dart';
import 'package:watch_app/core/ui/poster_card.dart';

MediaItem _item() => MediaItem(
      id: 'tt0137523',
      title: 'Test Title',
      cover: 'https://example.com/original.jpg',
      url: 'test:item',
      type: ProviderType.movie,
      sourceId: 'test',
      imdbId: 'tt0137523',
    );

Widget _card({required bool showQuality}) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 180,
          height: 270,
          child: PosterCard(
            title: 'Test Title',
            imageUrl: _item().cover,
            logoItem: _item(),
            surface: CustomPosterSurface.home,
            cellWidth: 180,
            qualityBadge: showQuality ? 'HD' : null,
            tags: showQuality ? const ['SUB'] : const [],
          ),
        ),
      ),
    );

void main() {
  setUp(() {
    CustomPosterPrefs.resetMemoryForTest();
  });

  testWidgets('custom poster hides overlay labels by default', (
    tester,
  ) async {
    CustomPosterPrefs.setPattern('https://example.com/{imdb_id}.jpg');
    await tester.pumpWidget(_card(showQuality: true));
    await tester.pump();

    expect(find.text('HD'), findsNothing);
    expect(find.text('SUB'), findsNothing);
  });

  testWidgets('labels return when the option is turned off', (
    tester,
  ) async {
    CustomPosterPrefs.setPattern('https://example.com/{imdb_id}.jpg');
    CustomPosterPrefs.setHideLabelsOnCustom(false);
    await tester.pumpWidget(_card(showQuality: true));
    await tester.pump();

    expect(find.text('HD'), findsOneWidget);
    expect(find.text('SUB'), findsOneWidget);
  });

  testWidgets('labels stay visible without a custom poster', (
    tester,
  ) async {
    await tester.pumpWidget(_card(showQuality: true));
    await tester.pump();

    expect(find.text('HD'), findsOneWidget);
    expect(find.text('SUB'), findsOneWidget);
  });
}
