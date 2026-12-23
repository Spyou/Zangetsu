import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/features/player/tv_av_native_player.dart';
import 'package:watch_app/l10n/l10n.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  Episode ep(String title, double? number) =>
      Episode(id: '$number', title: title, number: number, url: 'u');

  test('the Apple TV card gets finished text for every episode', () {
    final card = tvAvCardData(
      en,
      [ep('Recap', 12.5), ep('', null)],
      show: 'Naruto',
      isMovie: false,
    );
    expect(card['resuming'], 'Resuming from {time}');
    expect(card['rtl'], isFalse);
    expect(card['rows'], [
      {'number': '12.5', 'name': 'Recap', 'meta': 'Episode 12.5'},
      {'name': 'Naruto', 'meta': ''},
    ]);
  });

  test('a movie has no number, and Arabic is mirrored', () {
    final card = tvAvCardData(
      lookupAppLocalizations(const Locale('ar')),
      [ep('Movie', 1)],
      show: 'Avengers',
      isMovie: true,
    );
    expect(card['rtl'], isTrue);
    expect(card['rows'], [
      {'name': 'Avengers', 'meta': ''},
    ]);
  });
}
