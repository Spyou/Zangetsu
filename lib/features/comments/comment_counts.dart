import 'package:flutter/foundation.dart';

import 'comments_api.dart';

/// How many comments each episode of one show has, for the little bubble on
/// episode rows. Failing quietly is right: a missing bubble is not an error.
class CommentCounts extends ValueNotifier<Map<String, int>> {
  CommentCounts() : super(const {});

  String? _loaded;

  Future<void> load(CommentsApi api, String showKey) async {
    if (_loaded == showKey) return;
    _loaded = showKey;
    try {
      value = await api.counts(showKey);
    } catch (_) {
      _loaded = null; // try again next time the page builds
    }
  }
}
