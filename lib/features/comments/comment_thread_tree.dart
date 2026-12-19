import 'comments_models.dart';

/// One reply as it is shown in a nested thread.
class ThreadNode {
  ThreadNode({
    required this.comment,
    required this.depth,
    required this.ancestors,
    required this.pass,
    required this.last,
    required this.kids,
    this.folded = false,
    this.cut = 0,
    this.foldedCount = 0,
  });

  final Comment comment;

  /// 1 to [maxThreadDepth]: how far right it sits.
  final int depth;

  /// The replies above it, from the first-level one down to its parent (empty at depth 1).
  final List<int> ancestors;

  /// Columns whose line runs past this row, because an ancestor still has replies below.
  final List<int> pass;

  /// The last reply among its siblings (the line ends in its elbow).
  final bool last;

  /// Replies showing right below it.
  final int kids;

  /// Its replies are folded away.
  final bool folded;

  /// More replies exist deeper than we draw: they open on their own screen ("Continue thread").
  final int cut;

  /// How many replies the fold hides.
  final int foldedCount;
}

/// Levels drawn inline; anything deeper opens on its own screen so the text never gets squeezed.
const maxThreadDepth = 3;

/// Turns the flat list of a thread's replies into the nested rows to draw.
///
/// A reply points at the reply it answers ([Comment.replyTo]); one that answers the top comment, an old reply,
/// or one whose target is gone sits at the first level. [branch] draws only what is under that reply.
/// [folded] holds replies whose own replies are hidden.
List<ThreadNode> buildThreadNodes(
  List<Comment> replies, {
  int? branch,
  Set<int> folded = const {},
}) {
  final ids = {for (final r in replies) r.id};
  final children = <int, List<Comment>>{};
  for (final r in replies) {
    final to = r.replyTo?.id;
    final parent = to != null && to != r.id && ids.contains(to) ? to : 0;
    (children[parent] ??= []).add(r);
  }
  int count(int id) {
    var n = 0;
    for (final k in children[id] ?? const <Comment>[]) {
      n += 1 + count(k.id);
    }
    return n;
  }

  final out = <ThreadNode>[];
  void walk(int parent, int depth, List<int> ancestors, List<int> pass) {
    final list = children[parent] ?? const <Comment>[];
    for (var i = 0; i < list.length; i++) {
      final c = list[i];
      final last = i == list.length - 1;
      final below = children[c.id] ?? const <Comment>[];
      final isFolded = folded.contains(c.id) && below.isNotEmpty;
      final cut = depth == maxThreadDepth && below.isNotEmpty ? count(c.id) : 0;
      final shows = !isFolded && cut == 0 ? below.length : 0;
      out.add(
        ThreadNode(
          comment: c,
          depth: depth,
          ancestors: ancestors,
          pass: pass,
          last: last,
          kids: shows,
          folded: isFolded,
          cut: cut,
          foldedCount: isFolded ? count(c.id) : 0,
        ),
      );
      if (shows > 0) {
        // the elbow column of this reply keeps running past its kids unless it is the last sibling
        walk(
          c.id,
          depth + 1,
          [...ancestors, c.id],
          [...pass, if (!last) depth - 1],
        );
      }
    }
  }

  walk(branch ?? 0, 1, const [], const []);
  return out;
}
