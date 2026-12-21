import 'package:flutter/material.dart' show MaterialPageRoute;

import '../../core/ui/global_messenger.dart';
import '../detail/detail_screen.dart';
import '../notify/subscriptions_screen.dart';
import 'comments_subject.dart';

/// Open the Comments of the title and episode a thread key points at. Titles
/// with no metadata page (and anything unknown) land on the Notifications
/// screen instead, where the reply is listed. On a cold launch it waits for the
/// app shell: pushing while the splash is up gets the page replaced by Home.
Future<void> openCommentThread(String? subjectKey) async {
  await appShellReady;
  final nav = rootNavigatorKey.currentState;
  if (nav == null) return;
  final link = commentLink(subjectKey);
  nav.push(
    link == null
        ? MaterialPageRoute<void>(builder: (_) => const SubscriptionsScreen())
        : DetailScreen.route(
            link.item,
            initialTab: 2,
            commentNumber: link.number,
          ),
  );
}
