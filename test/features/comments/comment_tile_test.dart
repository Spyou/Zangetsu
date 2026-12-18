import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/comments/comment_tile.dart';
import 'package:watch_app/features/comments/comments_models.dart';
import 'package:watch_app/features/comments/phone_comments_bridge.dart';

void main() {
  test('||spoiler|| parts are split out, the rest stays visible', () {
    expect(spoilerRuns('he ||dies|| at the end'), [
      ('he ', false),
      ('dies', true),
      (' at the end', false),
    ]);
    expect(spoilerRuns('plain'), [('plain', false)]);
    expect(spoilerRuns('||a|| ||b||').where((r) => r.$2).length, 2);
    expect(spoilerRuns('a || b'), [('a || b', false)]);
  });

  test('time ago is short', () {
    final now = DateTime(2026, 12, 16, 12);
    expect(timeAgo(now.subtract(const Duration(seconds: 5)), now: now), 'now');
    expect(timeAgo(now.subtract(const Duration(minutes: 7)), now: now), '7m');
    expect(timeAgo(now.subtract(const Duration(hours: 3)), now: now), '3h');
    expect(timeAgo(now.subtract(const Duration(days: 40)), now: now), '1mo');
  });

  test(
    'a GIF link survives from the server into the comment and the sheet',
    () {
      final json = {
        'id': 1,
        'body': '',
        'gif_url': 'https://static.klipy.com/ii/a/b/c.gif',
        'created_at': '2026-12-17T08:00:00+00:00',
        'author': {'name': 'ren'},
      };
      final c = Comment.fromJson(json);
      expect(c.gifUrl, 'https://static.klipy.com/ii/a/b/c.gif');
      expect(commentToMap(c)['gif'], c.gifUrl);
      json.remove('gif_url');
      expect(Comment.fromJson(json).gifUrl, isNull);
    },
  );
}
