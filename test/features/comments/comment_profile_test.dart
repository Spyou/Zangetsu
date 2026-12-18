import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/comments/comments_models.dart';

void main() {
  test('profile reads the card fields, missing ones fall back', () {
    final p = CommentProfile.fromJson({
      'name': 'ren',
      'badge': 'admin',
      'joined': '2026-11-03T10:00:00Z',
      'comments': 48,
      'votes': 312,
      'blocked': true,
    });
    expect(p.author.name, 'ren');
    expect(p.badge, CommentBadge.admin);
    expect(p.joined!.year, 2026);
    expect((p.comments, p.votes, p.mine, p.blocked), (48, 312, false, true));
    expect(CommentProfile.fromJson({}).author.name, '[deleted user]');
  });
}
