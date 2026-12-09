import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/tv/tv_load_error_dialog.dart';

void main() {
  for (final id in [nuvioScraperSourceId('fixture'), 'ordinary']) {
    testWidgets('failure guidance is scoped to the pinned source $id', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showTvPlaybackErrorDialog(
                  context,
                  errorCode: 'fixture',
                  showTitle: 'Title',
                  pinnedSourceId: id,
                ),
                child: const Text('Show failure'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Show failure'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('try another scraper'),
        isNuvioId(id) ? findsOneWidget : findsNothing,
      );
    });
  }
}
