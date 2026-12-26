import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../core/di/injector.dart';
import '../../core/download/download_prefs.dart';
import '../../core/download/local_videos.dart';
import '../../core/logging/app_logger.dart';
import '../../core/playback/resume_store.dart';
import '../../core/share/local_video_link.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_toast.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/states.dart';
import '../../l10n/l10n.dart';
import '../sources/sources_ui.dart';
import 'chapter_downloads_screen.dart' show fmtDownloadSize;
import 'local_list_ui.dart';

/// The phone's own videos, grouped by folder.
class LocalVideosTab extends StatefulWidget {
  const LocalVideosTab({super.key, this.query = ''});

  final String query;

  @override
  State<LocalVideosTab> createState() => _LocalVideosTabState();
}

class _LocalVideosTabState extends State<LocalVideosTab>
    with WidgetsBindingObserver {
  LocalVideoAccess? _access;
  List<LocalVideoFolder>? _folders;
  bool _showHidden = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Files may have changed, or access been given in system settings.
    if (state == AppLifecycleState.resumed) unawaited(_load());
  }

  Future<void> _load({bool ask = false}) async {
    final library = sl<LocalVideoLibrary>();
    try {
      final access = await library.access(ask: ask);
      final folders = access == LocalVideoAccess.none && library.folder == null
          ? null
          : await library.folders();
      if (!mounted) return;
      setState(() {
        _access = access;
        _folders = folders;
      });
    } catch (e) {
      AppLogger.instance.log('[local.videos] $e', level: 'E');
      if (mounted) {
        setState(() {
          _access ??= LocalVideoAccess.none;
          _folders ??= const [];
        });
      }
    }
  }

  Future<void> _choose() async {
    if (await sl<LocalVideoLibrary>().chooseFolder()) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final library = sl<LocalVideoLibrary>();
    final folder = library.folder;
    final access = _access;
    if (access == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (access == LocalVideoAccess.none && folder == null) {
      final body = library.picksFolder
          ? l10n.localVideosBodyFiles
          : l10n.localVideosBody;
      final ask = EmptyState(
        icon: Icons.video_library_outlined,
        message: '${l10n.localVideosTitle}\n\n$body',
        actionLabel: l10n.allowAccess,
        onAction: () => _load(ask: true),
      );
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: !library.picksFolder
            ? ask
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ask,
                  TextButton(
                    onPressed: _choose,
                    child: Text(
                      l10n.chooseFolder,
                      style: AppText.body.copyWith(color: AppColors.accent),
                    ),
                  ),
                ],
              ),
      );
    }

    final prefs = sl<DownloadPrefs>();
    final hidden = prefs.hiddenVideoFolders;
    final all = _folders ?? const <LocalVideoFolder>[];
    final hiddenCount = all.where((f) => hidden.contains(f.path)).length;
    final folders = sortLocal(
      _showHidden ? all : all.where((f) => !hidden.contains(f.path)),
      name: (f) => f.name,
      modified: (f) => f.modified,
      size: (f) => f.size,
    );
    final q = widget.query.trim().toLowerCase();
    final found = q.isEmpty
        ? null
        : _sorted([
            for (final f in folders)
              for (final v in f.videos)
                if (v.name.toLowerCase().contains(q)) v,
          ]);

    final header = <Widget>[
      if (library.picksFolder)
        _note(
          folder == null ? l10n.videosInFiles : localFolderName(folder),
          action: folder == null ? l10n.chooseFolder : l10n.changeFolder,
          onTap: _choose,
        ),
      if (access == LocalVideoAccess.none)
        _note(
          l10n.photosNotAllowed,
          action: l10n.allowAccess,
          onTap: () => _load(ask: true),
        ),
      if (access == LocalVideoAccess.some)
        _note(
          l10n.onlyChosenVideos,
          action: l10n.allowAll,
          onTap: () => _load(ask: true),
        ),
    ];
    final footer = <Widget>[
      if (hiddenCount > 0 && found == null)
        Center(
          child: TextButton(
            onPressed: () => setState(() => _showHidden = !_showHidden),
            child: Text(
              _showHidden ? l10n.done : l10n.showHiddenFolders(hiddenCount),
              style: AppText.body.copyWith(color: AppColors.accent),
            ),
          ),
        ),
    ];
    final count = found?.length ?? folders.length;
    if (count == 0 &&
        footer.isEmpty &&
        (header.isEmpty || library.picksFolder)) {
      final empty = EmptyState(
        icon: found == null
            ? Icons.video_library_outlined
            : Icons.search_off_rounded,
        message: found == null
            ? l10n.noVideosOnPhone
            : l10n.noDownloadsMatchYourSearch,
      );
      if (header.isEmpty) return empty;
      return Column(
        children: [
          ...header,
          Expanded(child: empty),
        ],
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        key: const PageStorageKey('local-videos'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(
          top: 8,
          bottom: MediaQuery.paddingOf(context).bottom + 16,
        ),
        itemCount: header.length + count + footer.length,
        itemBuilder: (context, i) {
          if (i < header.length) return header[i];
          final at = i - header.length;
          if (at >= count) return footer[at - count];
          if (found != null) {
            return LocalVideoTile(videos: found, index: at, onChanged: _load);
          }
          final folder = folders[at];
          return _folderTile(
            folder,
            index: at,
            count: count,
            isHidden: hidden.contains(folder.path),
          );
        },
      ),
    );
  }

  Widget _note(
    String text, {
    required String action,
    required VoidCallback onTap,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
    child: Row(
      children: [
        Expanded(child: Text(text, style: AppText.caption)),
        TextButton(
          onPressed: onTap,
          child: Text(
            action,
            style: AppText.body.copyWith(color: AppColors.accent),
          ),
        ),
      ],
    ),
  );

  Future<void> _menu(LocalVideoFolder folder, {required bool isHidden}) {
    final l10n = context.l10n;
    return showSourceMenu(
      context,
      name: folder.name,
      detail: _detail(folder),
      about: folder.path,
      items: [
        SourceMenuItem(
          icon: isHidden
              ? Icons.visibility_outlined
              : Icons.visibility_off_outlined,
          label: isHidden ? l10n.showFolder : l10n.hideFolder,
          onTap: () async {
            await sl<DownloadPrefs>().setVideoFolderHidden(
              folder.path,
              !isHidden,
            );
            if (mounted) setState(() {});
          },
        ),
        SourceMenuItem(
          icon: Icons.delete_outline_rounded,
          label: l10n.deleteAll,
          destructive: true,
          onTap: () async {
            await deleteLocalVideos(context, folder.name, folder.videos);
            await _load();
          },
        ),
      ],
    );
  }

  String _detail(LocalVideoFolder folder) =>
      '${context.l10n.videoCount(folder.videos.length)} · '
      '${fmtDownloadSize(folder.size)}';

  Widget _folderTile(
    LocalVideoFolder folder, {
    required int index,
    required int count,
    required bool isHidden,
  }) => Opacity(
    key: ValueKey(folder.path),
    opacity: isHidden ? .5 : 1,
    child: LocalPiece(
      index: index,
      count: count,
      onTap: () async {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => LocalVideoFolderScreen(folder: folder),
          ),
        );
        await _load();
      },
      onMenu: () => _menu(folder, isHidden: isHidden),
      title: folder.name,
      titleLines: 1,
      subtitle: _detail(folder),
      leading: Container(
        width: 40,
        height: 40,
        decoration: SettingsPresentation.badge(context),
        child: Icon(
          Icons.folder_rounded,
          size: 21,
          color: SettingsPresentation.accent(
            context,
            SettingsPresentation.cardColor(context),
          ),
        ),
      ),
    ),
  );
}

/// Deletes [videos] from the phone. One question is enough: the phone asks for
/// itself where it can, but not in a way that says a whole folder goes.
Future<void> deleteLocalVideos(
  BuildContext context,
  String name,
  List<LocalVideo> videos,
) async {
  var confirmed = false;
  Future<bool> confirm() async =>
      confirmed = await confirmLocalDelete(context, name, videos.length);

  if (videos.length > 1 && !await confirm()) return;
  final library = sl<LocalVideoLibrary>();
  try {
    final asked = await library.delete(videos, confirmed: confirmed);
    if (asked != null || !context.mounted || !await confirm()) return;
    await library.delete(videos, confirmed: true);
  } catch (e) {
    AppLogger.instance.log('[local.videos] delete: ${e.runtimeType}');
    if (context.mounted) showAppToast(context, context.l10n.couldNotDelete);
  }
}

Future<void> _videoMenu(
  BuildContext context,
  LocalVideo video, {
  required VoidCallback onPlay,
  required VoidCallback onChanged,
}) => showSourceMenu(
  context,
  name: video.name,
  detail: [
    fmtDownloadSize(video.size),
    MaterialLocalizations.of(context).formatShortDate(
      DateTime.fromMillisecondsSinceEpoch(video.modified * 1000),
    ),
  ].join(' · '),
  about: video.folder,
  items: [
    SourceMenuItem(
      icon: Icons.play_arrow_rounded,
      label: context.l10n.play,
      onTap: onPlay,
    ),
    SourceMenuItem(
      icon: Icons.delete_outline_rounded,
      label: context.l10n.delete,
      destructive: true,
      onTap: () async {
        await deleteLocalVideos(context, video.name, [video]);
        onChanged();
      },
    ),
  ],
);

List<LocalVideo> _sorted(Iterable<LocalVideo> videos) => sortLocal(
  videos,
  name: (v) => v.name,
  modified: (v) => v.modified,
  size: (v) => v.size,
);

/// Plays [videos] in order from [index], in the app's own player.
Future<void> playLocalVideos(
  BuildContext context,
  List<LocalVideo> videos,
  int index,
) => Navigator.of(context).push(
  LocalVideoLink.queue(
    title: LocalVideoFolder(videos[index].folder, const []).name,
    videos: [for (final v in videos) (uri: v.uri, name: v.name)],
    startIndex: index,
  ),
);

/// The videos of one folder.
class LocalVideoFolderScreen extends StatefulWidget {
  const LocalVideoFolderScreen({super.key, required this.folder});

  final LocalVideoFolder folder;

  @override
  State<LocalVideoFolderScreen> createState() => _LocalVideoFolderScreenState();
}

class _LocalVideoFolderScreenState extends State<LocalVideoFolderScreen> {
  late List<LocalVideo> _videos = widget.folder.videos;

  Future<void> _reload() async {
    final List<LocalVideoFolder> folders;
    try {
      folders = await sl<LocalVideoLibrary>().folders();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final left = folders.where((f) => f.path == widget.folder.path).firstOrNull;
    if (left == null) {
      Navigator.of(context).pop();
    } else {
      setState(() => _videos = left.videos);
    }
  }

  @override
  Widget build(BuildContext context) {
    final videos = _sorted(_videos);
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: settingsAppBar(
        widget.folder.name,
        actions: [LocalSortButton(onChanged: () => setState(() {}))],
      ),
      body: ListView.builder(
        padding: EdgeInsets.only(
          top: 8,
          bottom: MediaQuery.paddingOf(context).bottom + 16,
        ),
        itemCount: videos.length,
        itemBuilder: (context, i) =>
            LocalVideoTile(videos: videos, index: i, onChanged: _reload),
      ),
    );
  }
}

class LocalVideoTile extends StatelessWidget {
  const LocalVideoTile({
    super.key,
    required this.videos,
    required this.index,
    required this.onChanged,
  });

  /// The list this is a row of. It plays on through the rest.
  final List<LocalVideo> videos;
  final int index;

  /// After a delete.
  final VoidCallback onChanged;

  LocalVideo get video => videos[index];

  static String _clock(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final rest = '${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
    return d.inHours > 0 ? '${d.inHours}:$rest' : rest;
  }

  /// Kept up to date from the box: the list is also on screen while the video
  /// plays on in the mini player.
  Widget _progress() => ValueListenableBuilder(
    valueListenable: Hive.box<Map>(ResumeStore.boxName).listenable(),
    builder: (context, _, _) {
      final mark = sl<ResumeStore>().get(
        LocalVideoLink.sourceId,
        LocalVideoLink.sourceId,
        video.uri,
      );
      final total = mark?.duration.inMilliseconds ?? 0;
      if (total == 0) return const SizedBox.shrink();
      return Align(
        alignment: Alignment.bottomCenter,
        child: LinearProgressIndicator(
          value: (mark!.position.inMilliseconds / total).clamp(0.0, 1.0),
          minHeight: 3,
          color: AppColors.accent,
          backgroundColor: Colors.black45,
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    void play() => playLocalVideos(context, videos, index);
    void menu() =>
        _videoMenu(context, video, onPlay: play, onChanged: onChanged);
    return LocalPiece(
      index: index,
      count: videos.length,
      onTap: play,
      onMenu: menu,
      title: video.name,
      subtitle: fmtDownloadSize(video.size),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: 120,
          height: 68,
          child: Stack(
            fit: StackFit.expand,
            children: [
              LocalPicture(
                key: ValueKey(video.uri),
                load: () => sl<LocalVideoLibrary>().thumbnail(video),
                icon: Icons.movie_outlined,
              ),
              if (video.duration > Duration.zero)
                PositionedDirectional(
                  end: 5,
                  bottom: 6,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: .7),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Text(
                        _clock(video.duration),
                        style: AppText.caption.copyWith(
                          fontSize: 11,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              _progress(),
            ],
          ),
        ),
      ),
    );
  }
}
