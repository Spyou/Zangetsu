import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/safe_box.dart';
import 'package:watch_app/core/hive/hive_key.dart';

import '../privacy/incognito_mode.dart';
import '../profiles/profile_scope.dart';

/// A bookmarked spot. [at] is out of [of]: a page index out of the page count
/// for manga, 0–1000 out of 1000 for novels. [text] is the line it was made on.
typedef PageMark = ({
  String key,
  String chapterId,
  int at,
  int of,
  String text,
});

/// Hive-backed per-(sourceId, showId, chapterId) reading positions.
///
/// The reading analogue of ResumeStore: local-only, not synced (Continue
/// Reading syncs via ReadHistory, added separately).
///
/// Convention:
///  - manga: pos = page index, total = page count.
///  - novel: pos = scroll permille (0–1000), total = 1000.
class ReadStore {
  ReadStore({String? Function()? currentProfileId, this.onChapterFinished})
    : _currentProfileId = currentProfileId;

  /// Called once, the moment a chapter is first read to the end (never for
  /// hand-marked ones). Feeds the Stats activity log.
  final void Function()? onChapterFinished;

  final String? Function()? _currentProfileId;
  String get _profileId => _currentProfileId?.call() ?? kDefaultProfileId;

  static const String boxName = 'read_positions';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) {
      await openBoxSafely<Map>(boxName);
    }
  }

  Box<Map> get _box => Hive.box<Map>(boxName);

  // Key includes the SHOW because chapter ids can repeat across titles —
  // without it, one show's read position collides with another's.
  String _key(String sourceId, String showId, String chapterId) =>
      profileScopedKey(_profileId, hiveKey('$sourceId::$showId::$chapterId'));

  // Separate records keep bookmarks out of resume lookups and let library
  // backups merge them independently of reading positions.
  String _bookmarkKey(String sourceId, String showId, String chapterId) =>
      profileScopedKey(
        _profileId,
        'bookmark:${hiveKey('$sourceId::$showId::$chapterId', maxBytes: 0)}',
      );

  bool isBookmarked(String sourceId, String showId, String chapterId) =>
      Hive.isBoxOpen(boxName) &&
      _box.containsKey(_bookmarkKey(sourceId, showId, chapterId));

  Future<void> setBookmarked(
    String sourceId,
    String showId,
    String chapterId, {
    required bool bookmarked,
  }) {
    final key = _bookmarkKey(sourceId, showId, chapterId);
    return bookmarked
        ? _box.put(key, const <String, dynamic>{})
        : _box.delete(key);
  }

  // A bookmarked spot is its own row in this same box, so backups and profiles
  // already carry it. Its position is `at`/`of`, never `pos`/`total`: those
  // are what [finishedSummary] counts as chapters read.
  String _markPrefix(String sourceId, String showId) => profileScopedKey(
    _profileId,
    'pagemark:${hiveKey('$sourceId::$showId', maxBytes: 0)}:',
  );

  /// Every spot bookmarked in a title, in no particular order.
  List<PageMark> pageMarks(String sourceId, String showId) {
    if (!Hive.isBoxOpen(boxName)) return const [];
    final prefix = _markPrefix(sourceId, showId);
    return [
      for (final key in _box.keys)
        if (key is String && key.startsWith(prefix))
          if (_box.get(key) case final m?)
            (
              key: key,
              chapterId: '${m['chapterId']}',
              at: (m['at'] as num?)?.toInt() ?? 0,
              of: (m['of'] as num?)?.toInt() ?? 0,
              text: '${m['text'] ?? ''}',
            ),
    ];
  }

  /// Runs in incognito on purpose, like [setRead]: it was asked for.
  Future<void> addPageMark(
    String sourceId,
    String showId,
    String chapterId, {
    required int at,
    required int of,
    String text = '',
  }) => _box.put(
    '${_markPrefix(sourceId, showId)}'
    '${hiveKey(chapterId, maxBytes: 0)}:$at',
    {'chapterId': chapterId, 'at': at, 'of': of, 'text': text},
  );

  Future<void> removePageMark(PageMark mark) => _box.delete(mark.key);

  Future<void> save(
    String sourceId,
    String showId,
    String chapterId, {
    required int pos,
    required int total,
    int? sentenceIndex,
  }) async {
    if (IncognitoMode.on) return; // incognito: don't remember reading position
    final key = _key(sourceId, showId, chapterId);
    // Carry a hand-set read flag across. This REPLACES the record, so without
    // this, marking a chapter read and then scrolling a single pixel wiped the
    // flag on the next autosave and the chapter quietly un-marked itself.
    final prev = _box.get(key);
    final wasMarkedRead = prev?['read'] == true;
    final wasFinished = _countsAsRead(
      (prev?['pos'] as num?)?.toInt() ?? 0,
      (prev?['total'] as num?)?.toInt() ?? 0,
    );
    final sentence = sentenceIndex ?? prev?['sentenceIndex'];
    await _box.put(key, {
      'pos': pos,
      'total': total,
      if (wasMarkedRead) 'read': true,
      'sentenceIndex': ?sentence,
    });
    if (!sourceId.startsWith('local:') &&
        !wasMarkedRead &&
        !wasFinished &&
        _countsAsRead(pos, total)) {
      onChapterFinished?.call();
    }
  }

  ({int pos, int total})? get(
    String sourceId,
    String showId,
    String chapterId,
  ) {
    final raw = _box.get(_key(sourceId, showId, chapterId));
    if (raw == null) return null;
    final m = Map<String, dynamic>.from(raw);
    return (
      pos: (m['pos'] as num?)?.toInt() ?? 0,
      total: (m['total'] as num?)?.toInt() ?? 0,
    );
  }

  int? sentenceIndex(String sourceId, String showId, String chapterId) =>
      (_box.get(_key(sourceId, showId, chapterId))?['sentenceIndex'] as num?)
          ?.toInt();

  /// True when the chapter is effectively done: last page (manga) or ≥95%
  /// scrolled (novel, where total is always 1000).
  /// Mark a chapter read (or not) by hand, from the chapter list's long-press
  /// menu.
  ///
  /// Stores a flag rather than faking a read position. Writing `pos == total`
  /// would make it "finished" but would also tell the reader to reopen the
  /// chapter at its last page, which is not what someone who never opened it
  /// meant. Unmarking clears the position too, or a genuinely-read chapter
  /// would still pass the 95% rule below and read as finished anyway.
  ///
  /// Runs in incognito on purpose: this is an explicit request to record
  /// something, not the passive history incognito exists to suppress.
  Future<void> setRead(
    String sourceId,
    String showId,
    String chapterId, {
    required bool read,
  }) async {
    final key = _key(sourceId, showId, chapterId);
    final raw = _box.get(key);
    final m = raw == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(raw);
    if (read) {
      m['read'] = true;
    } else {
      m.remove('read');
      m.remove('sentenceIndex');
      m['pos'] = 0;
    }
    await _box.put(key, m);
  }

  bool finished(String sourceId, String showId, String chapterId) {
    // The hand-set flag wins: it is the only signal for a chapter that was
    // never opened.
    final raw = _box.get(_key(sourceId, showId, chapterId));
    if (raw is Map && raw['read'] == true) return true;
    final mark = get(sourceId, showId, chapterId);
    if (mark == null) return false;
    return readByPosition(mark.pos, mark.total);
  }

  /// One pass over this profile's positions: how many chapters were read to
  /// the end and the `sourceId::showId` of every title with at least one.
  /// Hand-marked ones don't count, so the stats can't be pumped by
  /// long-pressing a whole list.
  ({int count, Set<String> shows}) finishedSummary() {
    if (!Hive.isBoxOpen(boxName)) return (count: 0, shows: <String>{});
    final prefix = _profileId == kDefaultProfileId
        ? ''
        : profileScopePrefix(_profileId);
    var count = 0;
    final shows = <String>{};
    for (final key in _box.keys) {
      if (!profileOwnsKey(key, _profileId)) continue;
      final m = _box.get(key);
      if (m == null || m['read'] == true) continue;
      if (!_countsAsRead(
        (m['pos'] as num?)?.toInt() ?? 0,
        (m['total'] as num?)?.toInt() ?? 0,
      )) {
        continue;
      }
      final parts = (key as String).substring(prefix.length).split('::');
      if (parts.first.startsWith('local:')) continue; // the user's own files
      count++;
      if (parts.length >= 3) shows.add('${parts[0]}::${parts[1]}');
    }
    return (count: count, shows: shows);
  }

  /// A 1-page "chapter" is finished the moment it opens; don't count it.
  static bool _countsAsRead(int pos, int total) =>
      total >= 2 && readByPosition(pos, total);

  static bool readByPosition(int pos, int total) {
    if (total <= 0) return false;
    if (total == 1000) return pos >= 950; // novel: 95% of permille
    // Manga: 95% of the way through, not the literal last page. Vertical
    // (webtoon) position is estimated proportionally from scroll pixels, which
    // assumes uniform page heights — manhwa pages vary wildly and the reader
    // adds a next-chapter footer, so the estimate tops out short of the final
    // index. Measured on a 99-page chapter: scrolling to the visible end
    // ("To be continued") reported pos=95, so `pos >= total - 1` was
    // unreachable and the chapter could never be marked read — which also
    // meant it never scrobbled. 95% matches the novel rule above and the
    // player's 92%.
    final last = total - 1;
    return pos >= last || pos >= last * 0.95;
  }
}
