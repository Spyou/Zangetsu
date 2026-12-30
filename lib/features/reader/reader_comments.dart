import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/models/provider_info.dart';
import '../../core/profiles/viewer_profile.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../auth/auth_cubit.dart';
import '../comments/comment_mangabaka.dart';
import '../comments/comments_subject.dart';
import '../comments/comments_tab.dart';
import 'reader_chrome.dart';

/// The comments for the chapter being read, in a sheet over the reader.
///
/// Same thread as the Comments tab on the title's Detail page: MAL id when
/// there is one, else the exact MangaBaka match (only looked up when signed
/// in, like Detail does).
Future<void> showReaderComments(
  BuildContext context, {
  required String title,
  required int? malId,
  required bool novel,
  required double? chapterNumber,
}) async {
  final signedIn = sl<AuthCubit>().state.isLoggedIn;
  MangabakaMatch? mb;
  if (malId == null && signedIn) {
    mb = await mangabakaForTitle(title, novel: novel);
    if (!context.mounted) return;
  }
  final profile = sl<ViewerProfileStore>().activeProfile;
  final label = chapterNumber == null
      ? null
      : 'Chapter ${chapterNumber == chapterNumber.roundToDouble() ? chapterNumber.round() : chapterNumber}';
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (sheet) {
      final size = MediaQuery.sizeOf(sheet);
      final keyboard = MediaQuery.viewInsetsOf(sheet).bottom;
      final room =
          size.height - keyboard - MediaQuery.paddingOf(sheet).top - 24;
      return Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: ReaderSheetShell(
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: math.min(size.height * 0.75, math.max(room, 240)),
              child: Column(
                children: [
                  const SizedBox(height: 8),
                  Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.textTertiary.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        label == null ? 'Comments' : 'Comments · $label',
                        style: AppText.headline,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Material(
                      color: Colors.transparent,
                      child: CommentsTab(
                        target: CommentTarget(
                          type: novel ? ProviderType.novel : ProviderType.manga,
                          malId: malId ?? mb?.malId,
                          mangabakaId: malId == null ? mb?.id : null,
                        ),
                        episodes: [(number: chapterNumber, season: null)],
                        showChips: false,
                        profileId: profile.id,
                        isKids: profile.isKids,
                        signedIn: signedIn,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
