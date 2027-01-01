/// Search index for settings that live *inside* a sub-page.
///
/// The entry list in `settings_screen.dart` only knows about the ~26 category
/// rows, so "Search settings" could only ever return a folder: typing
/// "autoplay" surfaced **Playback**, not the *Autoplay next episode* toggle,
/// and anything nobody had hand-typed into a `keywords` string (e.g. "anime4k")
/// returned "No settings match" despite being a real setting.
///
/// Each leaf names one row a sub-page renders. A search result built from it
/// shows the setting's own title with its category underneath, and opens the
/// page that owns it — [parentId] points at the category row supplying the icon
/// and the tap.
///
/// **Titles are read through [AppLocalizations], not stored as text**, so the
/// results are in the reader's language and a search in that language matches.
/// Referencing the getter also means a renamed ARB key fails to compile rather
/// than silently dropping a setting out of search.
///
/// `settings_search_index_test.dart` reads the sub-page sources and fails when
/// a rendered setting isn't indexed, so this can't quietly rot.
library;

import '../../core/playback/playback_prefs.dart';
import '../../core/update/update_service.dart';
import '../../l10n/app_localizations.dart';
import 'settings_hierarchy.dart';
import 'settings_provider_search.dart';

/// Category rows that own a sub-page with searchable settings inside.
abstract final class LeafParent {
  static const playback = 'playback';
  static const torboxInstant = 'torboxInstant';
  static const reader = 'reader';
  static const appearance = 'appearance';
  static const privacy = 'privacy';
  static const storage = 'storage';
  static const downloads = 'downloads';
}

class SettingsLeaf {
  const SettingsLeaf(this.parentId, this.title, {this.keywords = ''});

  /// Which category row opens the page holding this setting.
  final String parentId;

  /// The row's label, read from the active translations.
  final String Function(AppLocalizations) title;

  /// Extra terms that never render — synonyms and abbreviations people type
  /// instead of the label ("pip", "op", "subs"). English only: they widen an
  /// English search, while the localized [title] carries every other language.
  final String keywords;

  static final _spacing = RegExp(r'[\s-]+');

  bool matches(String q, AppLocalizations l10n) => '${title(l10n)} $keywords'
      .toLowerCase()
      .replaceAll(_spacing, ' ')
      .contains(q.replaceAll(_spacing, ' '));
}

/// Every setting reachable one level below the category rows.
final settingsLeaves = <SettingsLeaf>[
  SettingsLeaf(LeafParent.torboxInstant, (l) => l.torboxSignIn),
  SettingsLeaf(LeafParent.torboxInstant, (l) => l.torboxEnterKey),
  SettingsLeaf(LeafParent.torboxInstant, (l) => l.torboxTestConnection),
  SettingsLeaf(LeafParent.torboxInstant, (l) => l.torboxEnable),
  SettingsLeaf(LeafParent.torboxInstant, (l) => l.torboxExcludeP2p),
  SettingsLeaf(LeafParent.torboxInstant, (l) => l.torboxPrepareLinks),

  // Playback → PlaybackSettingsScreen
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.defaultQuality,
    keywords: 'resolution 1080p 720p',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.defaultAudio,
    keywords: 'sub dub language',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.defaultAudioAnimeSubDub,
    keywords: 'sub dub',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.defaultSpeed,
    keywords: 'playback rate faster',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.videoDecoder,
    keywords: 'hardware software codec',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.videoRenderer,
    keywords: 'output gpu vulkan',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.smoothMotion,
    keywords: 'frame interpolation 60fps judder mpv',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.anime4kEnhancement,
    keywords: 'upscale shader glsl anime4k',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.anime4kGPUTier,
    keywords: 'upscale shader quality anime4k',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.defaultPlayer,
    keywords: 'external mpv android native vlc',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.playerControls,
    keywords: 'buttons reorder hide bar',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.resumePlayback,
    keywords: 'continue where left off',
  ),
  // TV native player's on-screen seek buttons (and how far each press jumps).
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.seekButton,
    keywords: 'tv remote skip jump interval',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.seekButtonDuration,
    keywords: 'tv remote skip jump seconds',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.askBeforeJumping,
    keywords: 'confirm resume',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoAddToMyList,
    keywords: 'library watchlist',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoTrack,
    keywords: 'scrobble anilist mal simkl',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.closeConfirmation,
    keywords: 'exit confirm',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoplayNextEpisode,
    keywords: 'auto play continue',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.showNextEpisodePopup,
    keywords: 'up next card popup countdown',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.nextEpisodeCountdown,
    keywords: 'up next timer seconds delay countdown',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoSkipFillerEpisodes,
    keywords: 'filler tenrai',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoplayTrailer,
    keywords: 'auto play preview detail',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.playTrailersInHD,
    keywords: 'trailer 1080p quality',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.skipIntroButton,
    keywords: 'opening op ending ed',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoSkipOpening,
    keywords: 'op intro',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoSkipRecap,
    keywords: 'previously on',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoSkipEnding,
    keywords: 'ed outro credits',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.megaskipButton,
    keywords: 'jump forward megaskip',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.megaSkipDuration,
    keywords: 'jump forward seconds megaskip',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.keepScreenOn,
    keywords: 'wakelock awake display',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.nativeTVPlayer,
    keywords: 'exoplayer tv android',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.softwareAudioDolbyDTS,
    keywords: 'passthrough ac3 dolby dts',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.inAppMiniPlayer,
    keywords: 'minimize dock pinch resize',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoPictureInPicture,
    keywords: 'pip floating window',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.playerInfoOverlay,
    keywords: 'stats debug hud',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.showQualityLabel,
    keywords: 'resolution badge 1080p',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.orientationLock,
    keywords: 'rotate portrait landscape default player',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.sectionPlayerAppearance,
    keywords: 'player look visual controls',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.playerSheetSide,
    keywords: 'menu sheet left right bottom position side player',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.playerUiStyle,
    keywords: 'classic nuvio larp glass dock player UI',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.playerGlassBlur,
    keywords: 'glass blur lite auto live',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.seekbarStyle,
    keywords: 'wavy normal seek bar progress',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.doubleTapSkip,
    keywords: 'seek seconds gesture',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.gestureControls,
    keywords: 'swipe brightness volume',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.swipeToSeek,
    keywords: 'drag scrub gesture',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.holdFor2Speed,
    keywords: 'long press fast 2x',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.bufferAndCache,
    keywords:
        'buffer cache memory disk mb seconds minutes length size stall android player custom',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.cacheNextEpisodeEarly,
    keywords: 'cache next episode early 4-10s buffer',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.clearImageVideoCache,
    keywords: 'storage free space',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.styledSubtitlesLibass,
    keywords: 'ass ssa styling subs libass',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.subtitleStyle,
    keywords: 'subs font colour outline size',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.subtitleLanguage,
    keywords: 'subs preferred language',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.opensubtitlesAPIKey,
    keywords: 'subs download account opensubtitles',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoDownloadSubtitles,
    keywords: 'subs opensubtitles',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.autoTranslateSubtitles,
    keywords: 'subs translate google',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.translateSubtitlesTo,
    keywords: 'subs language translate',
  ),

  SettingsLeaf(LeafParent.playback, (l) => l.tvDecoderMode),
  SettingsLeaf(LeafParent.playback, (l) => l.autoPlayerFallback),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.portraitVideoEdgeToEdge,
    keywords: 'portrait video full width mini player',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.playerRespectNotch,
    keywords: 'notch cutout camera safe area margins landscape',
  ),
  SettingsLeaf(
    LeafParent.playback,
    (l) => l.ambientPlayer,
    keywords: 'glow portrait',
  ),

  // Reading → ReaderSettingsScreen
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.readingMode,
    keywords: 'manga direction webtoon',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.fit,
    keywords: 'width height page scale',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.cropBorders,
    keywords: 'trim margins whitespace',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.doublePageLandscape,
    keywords: 'spread facing pages',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.preloadPages,
    keywords: 'ahead buffer manga',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.tapZones,
    keywords: 'tapping regions navigation',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.orientationLock,
    keywords: 'rotate portrait landscape',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.keepScreenOn,
    keywords: 'wakelock awake display',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.readerFullscreen,
    keywords: 'immersive hide status navigation bars',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.background,
    keywords: 'colour theme page',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.colourFilter,
    keywords: 'tint warmth night',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.theme,
    keywords: 'novel colour sepia dark',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.font,
    keywords: 'novel typeface family',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.fontSize,
    keywords: 'novel text bigger smaller',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.lineHeight,
    keywords: 'novel leading spacing',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.paragraphSpacing,
    keywords: 'novel gap',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.margin,
    keywords: 'novel padding edge',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.justifyText,
    keywords: 'novel align',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.textDirection,
    keywords: 'novel rtl ltr',
  ),
  SettingsLeaf(
    LeafParent.reader,
    (l) => l.paginated,
    keywords: 'novel pages scroll book',
  ),

  SettingsLeaf(LeafParent.reader, (l) => l.showPageNumber),
  SettingsLeaf(LeafParent.reader, (l) => l.paperPageTurn),
  SettingsLeaf(LeafParent.reader, (l) => l.mangaTranslationSettings),
  SettingsLeaf(LeafParent.reader, (l) => l.mangaTranslationAppearance),

  // Interface → AppearanceScreen
  SettingsLeaf(LeafParent.appearance, (l) => l.customColour),
  SettingsLeaf(
    LeafParent.appearance,
    (l) => l.materialYou,
    keywords: 'wallpaper colours dynamic theme',
  ),
  SettingsLeaf(
    LeafParent.appearance,
    (l) => l.pureBlackBackground,
    keywords: 'oled amoled dark',
  ),
  SettingsLeaf(
    LeafParent.appearance,
    (_) => 'Adaptive colour',
    keywords: 'poster background tint color theme',
  ),
  SettingsLeaf(
    LeafParent.appearance,
    (l) => l.animateLists,
    keywords: 'fade scroll animation',
  ),
  SettingsLeaf(
    LeafParent.appearance,
    (l) => l.animationStyle,
    keywords: 'transition motion',
  ),

  SettingsLeaf(
    LeafParent.appearance,
    (l) => l.listRemovalAnimation,
    keywords: 'fade delete disintegrate thanos',
  ),

  // Advanced → PrivacySettingsScreen
  SettingsLeaf(
    LeafParent.privacy,
    (l) => l.incognitoMode,
    keywords: 'private pause history tracking',
  ),
  SettingsLeaf(
    LeafParent.privacy,
    (l) => l.showNSFWSources,
    keywords: 'adult 18+ nsfw',
  ),
  SettingsLeaf(
    LeafParent.privacy,
    (l) => l.enableNSFWSources2,
    keywords: 'adult 18+ nsfw aniyomi',
  ),
  SettingsLeaf(
    LeafParent.privacy,
    (l) => l.adultCatalogue,
    keywords: 'adult 18+ nsfw anilist mal tmdb catalogue hentai',
  ),
  SettingsLeaf(
    LeafParent.privacy,
    (l) => l.enableAdultCatalogue,
    keywords: 'adult 18+ nsfw catalogue confirm show titles',
  ),
  SettingsLeaf(
    LeafParent.privacy,
    (l) => l.enableNSFWSources,
    keywords: 'adult 18+ nsfw sources confirm enable',
  ),
  SettingsLeaf(
    LeafParent.privacy,
    (l) => l.showNSFWAniyomiSources,
    keywords: 'adult 18+ nsfw aniyomi confirm show',
  ),

  // Downloads → StorageSettingsScreen
  SettingsLeaf(
    LeafParent.storage,
    (l) => l.clearImageCache,
    keywords: 'free space covers',
  ),
  SettingsLeaf(
    LeafParent.storage,
    (l) => l.clearProviderCache,
    keywords: 'free space js sources',
  ),

  // Downloads → DownloadLocationScreen
  SettingsLeaf(
    LeafParent.downloads,
    (l) => l.chooseFolder,
    keywords: 'location saf path storage',
  ),
  SettingsLeaf(
    LeafParent.downloads,
    (l) => l.resetToDefault,
    keywords: 'location folder path',
  ),
  SettingsLeaf(
    LeafParent.downloads,
    (l) => l.keepDownloadsPrivate,
    keywords: 'private hidden app storage downloads folder',
  ),
];

/// A nested mobile Settings page that can be opened independently.
enum SettingsChildPage {
  buffer,
  playerControls,
  downloadLocation,
  torrents,
  storage,
  privacy,
  backup,
  sourcePriority,
  homeRows,
  navigation,
  appFace,
  tapZones,
  discord,
  remote,
  contributors,
  donate,
  downloadPreferences,
  subtitleStyle,
  mangaTranslation,
  mangaTranslationStyle,
}

class MobileSettingsResult {
  const MobileSettingsResult({
    required this.page,
    required this.title,
    required this.breadcrumb,
    this.group,
    this.anchor,
    this.child,
    this.provider,
    this.keywords = '',
  });

  final SettingsPageId page;
  final SettingsGroup? group;
  final String title;
  final String breadcrumb;
  final String? anchor;
  final SettingsChildPage? child;
  final SettingsProviderTarget? provider;
  final String keywords;
  static final _separator = RegExp(r'[\s_‐‑–—-]+');

  static String _normalise(String value) =>
      value.toLowerCase().trim().replaceAll(_separator, ' ');

  bool matches(String query) {
    final tokens = _normalise(query).split(' ');
    final content = _normalise('$title $keywords $breadcrumb');
    return tokens.every(content.contains);
  }

  int _rank(String query) {
    final value = _normalise(title);
    final term = _normalise(query);
    if (value == term) return 0;
    if (value.startsWith(term)) return 1;
    if (value.contains(term)) return 2;
    if (_normalise(keywords).contains(term)) return 3;
    return 4;
  }

  int compare(String query, MobileSettingsResult other) {
    final rank = _rank(query).compareTo(other._rank(query));
    if (rank != 0) return rank;
    return title.compareTo(other.title);
  }
}

Iterable<MobileSettingsResult> mobileSettingsLeaves(
  AppLocalizations l,
  PlaybackPrefs prefs, {
  required bool android,
  required bool handheld,
  required bool wallpaper,
  required bool shadersReady,
  required bool novelPaginated,
  required bool listAnimations,
  required bool signedIn,
  required bool discord,
  required bool remote,
  bool discordConnected = false,
  bool glassNavigation = false,
  bool privateDownloads = false,
  bool customDownloadLocation = false,
}) sync* {
  bool available(String id) => switch (id) {
    'defaultPlayer' ||
    'autoPlayerFallback' ||
    'serverFailToast' ||
    'autoPictureInPicture' ||
    'androidNativeCache' ||
    'androidDiskCache' ||
    'bufferCacheSize' ||
    'androidCacheClear' => android,
    'inAppMiniPlayer' => handheld,
    'nextEpisodeCountdown' => prefs.showNextEpisodePopup,
    'megaSkipDuration' => prefs.megaSkip,
    'seekButtonDuration' => prefs.seekButtons,
    'translateSubtitlesTo' => prefs.autoTranslateSubtitles,
    'animeUpscale' || 'animeSharpen' => android,
    'animeSharpenMode' => android && prefs.animeSharpen,
    'anime4kEnhancement' => !android,
    'anime4kGPUTier' =>
      !android && shadersReady && prefs.videoShaderStyle != 'off',
    'novelPaperPageTurn' => novelPaginated,
    'animationStyle' => listAnimations,
    'materialYou' => wallpaper,
    'signIn' => !signedIn,
    'syncLibraryToCloud' || 'pairATV' || 'logOut' => signedIn,
    'remote' => remote,
    'connectDiscord' => !discordConnected,
    'richPresence' ||
    'discordOnlineStatus' ||
    'presenceShowWhenPaused' ||
    'presenceBrowsingTitle' ||
    'disconnect' => discordConnected,
    'settingsGlassQuality' ||
    'settingsGlassBlur' ||
    'settingsNavVisibility' ||
    'settingsGlassTint' => glassNavigation,
    'chooseFolder' => !privateDownloads,
    'resetToDefault' => true,
    'bufferResetDefaults' => prefs.customBufferEnabled,

    _ => true,
  };

  for (final (page, section, child, items, sectionAnchor) in _mobileLeafGroups(
    l,
  )) {
    if (child == SettingsChildPage.discord && !discord) continue;
    final visible = items.where((item) {
      if (child == SettingsChildPage.downloadLocation &&
          item.$1 == 'resetToDefault') {
        return !privateDownloads && customDownloadLocation;
      }
      return available(item.$1);
    }).toList();
    if (visible.isEmpty) continue;
    final group = SettingsGroup.forPage(page).label(l);
    final destination = page.label(l);
    final start = group == destination ? destination : '$group › $destination';
    final path = section == destination ? start : '$start › $section';
    if (sectionAnchor != null && section != destination) {
      yield MobileSettingsResult(
        page: page,
        title: section,
        breadcrumb: start,
        anchor: sectionAnchor,
      );
    }
    for (final (id, title, keywords) in visible) {
      yield MobileSettingsResult(
        page: page,
        title: title,
        breadcrumb: path,
        anchor: id,
        child: child,
        keywords: keywords,
      );
    }
  }
}

typedef _MobileLeafGroup = (
  SettingsPageId,
  String,
  SettingsChildPage?,
  List<(String, String, String)>,
  String?,
);

List<_MobileLeafGroup> _mobileLeafGroups(AppLocalizations l) => [
  (
    SettingsPageId.playback,
    l.qualityAndAudio,
    null,
    [
      ('defaultQuality', l.defaultQuality, 'resolution 1080p 720p'),
      ('defaultAudioAnimeSubDub', l.defaultAudioAnimeSubDub, 'sub dub'),
      ('defaultSpeed', l.defaultSpeed, 'playback rate faster'),
    ],
    'qualityAndAudio',
  ),
  (
    SettingsPageId.playback,
    l.playback,
    null,
    [
      ('resumePlayback', l.resumePlayback, 'continue where left off'),
      ('askBeforeJumping', l.askBeforeJumping, 'confirm resume'),
      ('autoAddToMyList', l.autoAddToMyList, 'library watchlist'),
      ('autoTrack', l.autoTrack, 'scrobble anilist mal simkl'),
      ('closeConfirmation', l.closeConfirmation, 'exit confirm'),
      ('keepScreenOn', l.keepScreenOn, 'wakelock awake display'),
      ('settingsContentWarnings', l.settingsContentWarnings, ''),
    ],
    'playback',
  ),
  (
    SettingsPageId.playback,
    l.settingsEpisodeTransitions,
    null,
    [
      ('autoplayNextEpisode', l.autoplayNextEpisode, 'auto play continue'),
      (
        'showNextEpisodePopup',
        l.showNextEpisodePopup,
        'up next card popup countdown',
      ),
      (
        'nextEpisodeCountdown',
        l.nextEpisodeCountdown,
        'up next timer seconds delay countdown',
      ),
    ],
    'settingsEpisodeTransitions',
  ),
  (
    SettingsPageId.playback,
    l.settingsAutoSkip,
    null,
    [
      ('autoSkipFillerEpisodes', l.autoSkipFillerEpisodes, 'filler tenrai'),
      ('skipIntroButton', l.skipIntroButton, 'opening op ending ed'),
      ('autoSkipOpening', l.autoSkipOpening, 'op intro'),
      ('autoSkipRecap', l.autoSkipRecap, 'previously on'),
      ('autoSkipEnding', l.autoSkipEnding, 'ed outro credits'),
    ],
    'settingsAutoSkip',
  ),
  (
    SettingsPageId.playback,
    l.display,
    null,
    [
      ('autoplayTrailer', l.autoplayTrailer, 'auto play preview detail'),
      ('playTrailersInHD', l.playTrailersInHD, 'trailer 1080p quality'),
      ('inAppMiniPlayer', l.inAppMiniPlayer, 'minimize dock pinch resize'),
      ('autoPictureInPicture', l.autoPictureInPicture, 'pip floating window'),
    ],
    'display',
  ),
  (
    SettingsPageId.playerAppearance,
    l.display,
    null,
    [
      ('playerUiStyle', l.playerUiStyle, 'classic nuvio larp glass dock'),
      ('playerGlassBlur', l.playerGlassBlur, 'frosted auto live off'),
      ('seekbarStyle', l.seekbarStyle, 'wavy normal seek bar progress'),
      ('playerControls', l.playerControls, 'buttons reorder hide bar'),
      (
        'portraitVideoEdgeToEdge',
        l.portraitVideoEdgeToEdge,
        'portrait video full width mini player',
      ),
      (
        'playerRespectNotch',
        l.playerRespectNotch,
        'notch cutout camera safe area margins landscape',
      ),
      (
        'playerSheetSide',
        l.playerSheetSide,
        'menu sheet left right bottom position side',
      ),
      ('ambientPlayer', l.ambientPlayer, 'glow portrait'),
      ('ambientLandscape', 'Ambient in landscape', 'glow fullscreen'),
      (
        'defaultAspect',
        'Default aspect ratio',
        'fit zoom stretch fill video size',
      ),
      ('orientationLock', l.orientationLock, 'rotate portrait landscape'),
    ],
    'display',
  ),
  (
    SettingsPageId.playerAppearance,
    l.playerInfoOverlay,
    null,
    [
      ('playerInfoOverlay', l.playerInfoOverlay, 'stats debug hud'),
      ('showQualityLabel', l.showQualityLabel, 'resolution badge 1080p'),
    ],
    'playerInfoOverlay',
  ),
  (
    SettingsPageId.playerGestures,
    l.sectionGestures,
    null,
    [
      ('doubleTapSkip', l.doubleTapSkip, 'seek seconds gesture'),
      ('gestureControls', l.gestureControls, 'swipe brightness volume'),
      ('swipeToSeek', l.swipeToSeek, 'drag scrub gesture'),
      ('holdFor2Speed', l.holdFor2Speed, 'long press fast 2x'),
    ],
    'sectionGestures',
  ),
  (
    SettingsPageId.playerGestures,
    l.sectionPlayer,
    null,
    [
      ('megaskipButton', l.megaskipButton, 'jump forward megaskip'),
      ('megaSkipDuration', l.megaSkipDuration, 'jump forward seconds megaskip'),
      (
        'seekButtonDuration',
        l.seekButtonDuration,
        'tv remote skip jump seconds',
      ),
    ],
    'sectionPlayer',
  ),
  (
    SettingsPageId.subtitles,
    l.subtitleStyle,
    null,
    [
      ('subtitleStyle', l.subtitleStyle, 'subs font colour outline size'),
      (
        'styledSubtitlesLibass',
        l.styledSubtitlesLibass,
        'ass ssa styling subs libass',
      ),
    ],
    'subtitleStyle',
  ),
  (
    SettingsPageId.subtitles,
    l.languages,
    null,
    [
      ('subtitleLanguage', l.subtitleLanguage, 'subs preferred language'),
      (
        'autoTranslateSubtitles',
        l.autoTranslateSubtitles,
        'subs translate google',
      ),
      (
        'translateSubtitlesTo',
        l.translateSubtitlesTo,
        'subs language translate',
      ),
    ],
    'languages',
  ),
  (
    SettingsPageId.subtitles,
    l.downloads,
    null,
    [
      (
        'opensubtitlesAPIKey',
        l.opensubtitlesAPIKey,
        'subs download account opensubtitles',
      ),
      ('subdlAPIKey', 'SubDL API key', 'subs search subdl key'),
      ('autoDownloadSubtitles', l.autoDownloadSubtitles, 'subs opensubtitles'),
    ],
    'downloads',
  ),
  (
    SettingsPageId.playerEngine,
    l.sectionPlayer,
    null,
    [
      ('defaultPlayer', l.defaultPlayer, 'external mpv android native vlc'),
      ('autoPlayerFallback', l.autoPlayerFallback, ''),
      ('serverFailToast', l.serverFailToast, 'switch source error message'),
      ('videoDecoder', l.videoDecoder, 'hardware software codec'),
      ('videoRenderer', l.videoRenderer, 'output gpu vulkan'),
      ('smoothMotion', l.smoothMotion, 'frame interpolation 60fps judder mpv'),
    ],
    'sectionPlayer',
  ),
  (
    SettingsPageId.playerEngine,
    l.anime4kEnhancement,
    null,
    [
      (
        'anime4kEnhancement',
        l.anime4kEnhancement,
        'upscale shader glsl anime4k',
      ),
      ('anime4kGPUTier', l.anime4kGPUTier, 'upscale shader quality anime4k'),
      ('animeUpscale', l.animeUpscale, 'anime4k upscale shader 1440p'),
      ('animeSharpen', l.animeSharpen, 'anime4k sharpen shader lines'),
      ('animeSharpenMode', l.animeSharpenMode, 'anime4k quality performance'),
    ],
    'anime4kEnhancement',
  ),
  (
    SettingsPageId.playerEngine,
    l.sectionCache,
    null,
    [
      (
        'bufferAndCache',
        l.bufferAndCache,
        'buffer cache memory disk mb seconds minutes length size stall android player custom',
      ),
      ('clearImageVideoCache', l.clearImageVideoCache, 'storage free space'),
    ],
    'sectionCache',
  ),
  (
    SettingsPageId.manga,
    l.modeManga,
    null,
    [
      ('readingMode', l.readingMode, 'manga direction webtoon'),
      ('fit', l.fit, 'width height page scale'),
      ('paperPageTurn', l.paperPageTurn, ''),
      ('showPageNumber', l.showPageNumber, ''),
    ],
    'modeManga',
  ),
  (
    SettingsPageId.manga,
    l.display,
    null,
    [
      ('background', l.background, 'colour theme page'),
      ('colourFilter', l.colourFilter, 'tint warmth night'),
      ('orientationLock', l.orientationLock, 'rotate portrait landscape'),
      ('doublePageLandscape', l.doublePageLandscape, 'spread facing pages'),
      ('cropBorders', l.cropBorders, 'trim margins whitespace'),
      ('preloadPages', l.preloadPages, 'ahead buffer manga'),
      ('keepScreenOn', l.keepScreenOn, 'wakelock awake display'),
      (
        'readerFullscreen',
        l.readerFullscreen,
        'immersive hide status navigation bars',
      ),
    ],
    'display',
  ),
  (
    SettingsPageId.manga,
    l.gestures,
    null,
    [('tapZones', l.tapZones, 'tapping regions navigation')],
    'gestures',
  ),
  (
    SettingsPageId.manga,
    l.mangaTranslationSettings,
    null,
    [
      ('mangaTranslationSettings', l.mangaTranslationSettings, ''),
      ('mangaTranslationAppearance', l.mangaTranslationAppearance, ''),
    ],
    'mangaTranslationSettings',
  ),
  (
    SettingsPageId.novel,
    l.display,
    null,
    [
      ('font', l.font, 'novel typeface family'),
      ('theme', l.theme, 'novel colour sepia dark'),
      ('fontSize', l.fontSize, 'novel text bigger smaller'),
      ('lineHeight', l.lineHeight, 'novel leading spacing'),
      ('margin', l.margin, 'novel padding edge'),
      ('justifyText', l.justifyText, 'novel align'),
      ('textDirection', l.textDirection, 'novel rtl ltr'),
      ('paragraphSpacing', l.paragraphSpacing, 'novel gap'),
    ],
    'display',
  ),
  (
    SettingsPageId.novel,
    l.modeNovel,
    null,
    [
      ('paginated', l.paginated, 'novel pages scroll book'),
      ('novelPaperPageTurn', l.paperPageTurn, ''),
      ('keepScreenOn', l.keepScreenOn, 'wakelock awake display'),
      (
        'readerFullscreen',
        l.readerFullscreen,
        'immersive hide status navigation bars',
      ),
    ],
    'modeNovel',
  ),
  (
    SettingsPageId.appearance,
    l.theme,
    null,
    [
      ('accentColour', l.accentColour, ''),
      ('customColour', l.customColour, ''),
      ('materialYou', l.materialYou, 'wallpaper colours dynamic theme'),
      ('pureBlackBackground', l.pureBlackBackground, 'oled amoled dark'),
      ('settingsBackgroundColour', l.settingsBackgroundColour, ''),
      ('settingsAdaptiveColour', l.settingsAdaptiveColour, ''),
    ],
    null,
  ),
  (
    SettingsPageId.interface,
    l.display,
    null,
    [
      ('appFont', l.settingsAppFont, ''),
      ('titleArtwork', l.settingsTitleArtwork, ''),
      ('reverseEpisodes', l.settingsReverseEpisodes, ''),
      (
        'openOnEpisodesTab',
        l.openOnEpisodesTab,
        'overview chapters default start detail',
      ),
      ('listAnimations', l.animateLists, 'fade scroll animation'),
      ('animationStyle', l.animationStyle, 'transition motion'),
      (
        'listRemovalAnimation',
        l.listRemovalAnimation,
        'fade delete disintegrate thanos',
      ),
    ],
    null,
  ),
  (
    SettingsPageId.playerEngine,
    l.bufferAndCache,
    SettingsChildPage.buffer,
    [
      ('androidNativeCache', l.androidNativeCache, ''),
      ('customBuffer', l.customBuffer, ''),
      ('customBufMin', l.customBufMin, ''),
      ('customBufMax', l.customBufMax, ''),
      ('customBufStart', l.customBufStart, ''),
      ('customBufRebuffer', l.customBufRebuffer, ''),
      ('customBufBack', l.customBufBack, ''),
      ('customBufMemory', l.customBufMemory, ''),
      ('bufferResetDefaults', l.bufferResetDefaults, ''),
      ('androidDiskCache', l.androidDiskCache, ''),
      ('bufferCacheSize', l.bufferCacheSize, ''),
      (
        'cacheNextEpisodeEarly',
        l.cacheNextEpisodeEarly,
        'cache next episode early 4-10s buffer',
      ),
      ('androidCacheClear', l.androidCacheClear, ''),
    ],
    null,
  ),
  (
    SettingsPageId.privacy,
    l.privacy,
    SettingsChildPage.privacy,
    [
      ('incognitoMode', l.incognitoMode, 'private pause history tracking'),
      ('enableNSFWSources2', l.enableNSFWSources2, 'adult 18+ nsfw aniyomi'),
      (
        'adultCatalogue',
        l.adultCatalogue,
        'adult 18+ nsfw anilist mal tmdb catalogue hentai',
      ),
      ('showNSFWSources', l.showNSFWSources, 'adult 18+ nsfw'),
    ],
    null,
  ),
  (
    SettingsPageId.privacy,
    l.storage,
    SettingsChildPage.storage,
    [
      ('clearImageCache', l.clearImageCache, 'free space covers'),
      ('clearProviderCache', l.clearProviderCache, 'free space js sources'),
    ],
    null,
  ),
  (
    SettingsPageId.privacy,
    l.backupAndRestore,
    SettingsChildPage.backup,
    [
      ('sourcesAndRepos', l.sourcesAndRepos, ''),
      ('libraryBundle', l.libraryBundle, ''),
      ('appSettingsBundle', l.appSettingsBundle, ''),
      ('notificationsBundle', l.notificationsBundle, ''),
      ('saveToAFile', l.saveToAFile, ''),
      ('backUpToCloud', l.backUpToCloud, ''),
      ('restoreFromAFile', l.restoreFromAFile, ''),
      ('restoreFromCloud', l.restoreFromCloud, ''),
    ],
    null,
  ),
  (
    SettingsPageId.downloads,
    l.downloadLocation,
    SettingsChildPage.downloadLocation,
    [
      ('currentLocation', l.currentLocation, ''),
      ('chooseFolder', l.chooseFolder, 'location saf path storage'),
      ('resetToDefault', l.resetToDefault, 'location folder path'),
      (
        'keepDownloadsPrivate',
        l.keepDownloadsPrivate,
        'private hidden app storage downloads folder',
      ),
    ],
    null,
  ),
  (
    SettingsPageId.downloads,
    l.torrents,
    SettingsChildPage.torrents,
    [('useMobileDataForTorrents', l.useMobileDataForTorrents, '')],
    null,
  ),
  (
    SettingsPageId.downloads,
    l.downloadSettings,
    SettingsChildPage.downloadPreferences,
    [
      ('parallelDownloads', l.parallelDownloads, ''),
      ('connectionsPerDownload', l.connectionsPerDownload, ''),
    ],
    null,
  ),
  (
    SettingsPageId.services,
    l.settingsConnectedServices,
    null,
    [('remote', l.settingsTvRemote, '')],
    null,
  ),
  (
    SettingsPageId.services,
    l.discord,
    SettingsChildPage.discord,
    [
      ('connectDiscord', l.connectDiscord, ''),
      ('richPresence', l.richPresence, ''),
      ('discordOnlineStatus', l.discordOnlineStatus, ''),
      ('presenceShowWhenPaused', l.presenceShowWhenPaused, ''),
      ('presenceBrowsingTitle', l.presenceBrowsingTitle, ''),
      ('disconnect', l.disconnect, ''),
    ],
    null,
  ),
  (
    SettingsPageId.account,
    l.settingsAccountName,
    null,
    [
      ('signIn', l.signIn, ''),
      ('syncLibraryToCloud', l.syncLibraryToCloud, ''),
      ('pairATV', l.pairATV, ''),
      ('logOut', l.logOut, ''),
    ],
    null,
  ),
  (
    SettingsPageId.about,
    l.appSection,
    null,
    [
      ('howItWorks', l.howItWorks, ''),
      if (UpdateService.isSupported) ...[
        ('checkForUpdates', l.checkForUpdates, ''),
        ('betaUpdates', l.betaUpdates, ''),
      ],
      ('supportTheApp', l.supportTheApp, ''),
      ('contributors', l.contributors, ''),
      ('website', l.website, ''),
      ('telegram', l.telegram, ''),
      ('discord', l.discord, ''),
      ('github', l.github, ''),
    ],
    null,
  ),
  (
    SettingsPageId.interface,
    l.homeRows,
    SettingsChildPage.homeRows,
    [('homeRowsLayout', l.homeRowsLayout, '')],
    null,
  ),
  (
    SettingsPageId.interface,
    l.navigationBar,
    SettingsChildPage.navigation,
    [
      ('navTabsOpensOn', l.navTabsOpensOn, ''),
      ('keepDockExpanded', l.keepDockExpanded, ''),
      (
        'settingsNavigationStyle',
        l.settingsNavigationStyle,
        'dock liquid glass material3 pill vibrate haptic',
      ),
      ('settingsGlassQuality', l.settingsGlassQuality, 'premium standard'),
      ('settingsGlassBlur', l.settingsGlassBlur, 'blur background'),
      ('settingsGlassTint', l.settingsGlassTint, 'glass colour color'),
      (
        'settingsNavVisibility',
        l.settingsNavVisibility,
        'contrast glass visibility',
      ),
    ],
    null,
  ),
  (
    SettingsPageId.interface,
    l.settingsAppFace,
    SettingsChildPage.appFace,
    [
      ('appIcon', l.appIcon, ''),
      ('splashStyle', l.splashStyle, ''),
      ('settingsHomeBanner', l.settingsHomeBanner, 'hero banner home'),
    ],
    null,
  ),
  (
    SettingsPageId.manga,
    l.tapZones,
    SettingsChildPage.tapZones,
    [('modeLabel', l.modeLabel, ''), ('tapATap', l.tapAZoneToChangeIt, '')],
    null,
  ),
  (
    SettingsPageId.posters,
    l.customPosterSection,
    null,
    [
      ('customPosterUse', l.customPosterUse, ''),
      ('customPosterHideLabels', l.customPosterHideLabels, ''),
      ('customPosterUrlLabel', l.customPosterUrlLabel, ''),
      ('customPosterSurfaceHome', l.customPosterSurfaceHome, ''),
      ('customPosterSurfaceContinue', l.customPosterSurfaceContinue, ''),
      ('customPosterSurfaceCollections', l.customPosterSurfaceCollections, ''),
      ('customPosterSurfaceLibrary', l.customPosterSurfaceLibrary, ''),
      ('customPosterSurfaceSearch', l.customPosterSurfaceSearch, ''),
      ('customPosterSurfaceDetails', l.customPosterSurfaceDetails, ''),
    ],
    null,
  ),
  (
    SettingsPageId.subtitles,
    l.subtitleStyle,
    SettingsChildPage.subtitleStyle,
    [
      ('font', l.font, 'novel typeface family'),
      ('textColour', l.textColour, ''),
      ('textOpacity', l.textOpacity, ''),
      ('outlineStyle', l.outlineStyle, ''),
      ('outlineColour', l.outlineColour, ''),
      ('outlineWidth', l.outlineWidth, ''),
      ('background', l.background, 'colour theme page'),
      ('positionLabel', l.positionLabel, ''),
      ('subtitleSize', l.subtitleSize, ''),
      ('resetToDefault', l.resetToDefault, 'location folder path'),
    ],
    null,
  ),
  (
    SettingsPageId.sources,
    l.settingsSourcePriority,
    SettingsChildPage.sourcePriority,
    [('settingsSourceLimit', l.settingsSourceLimit, 'auto resolve cap order')],
    null,
  ),
  (
    SettingsPageId.posters,
    l.settingsPosterAppearance,
    null,
    [
      (
        'settingsPosterShape',
        l.settingsPosterShape,
        'poster portrait landscape',
      ),
      ('settingsPortraitSize', l.settingsPortraitSize, ''),
      ('settingsLandscapeSize', l.settingsLandscapeSize, ''),
      ('settingsTitlePlacement', l.settingsTitlePlacement, 'overlay title'),
      ('settingsTitleArtwork', l.settingsTitleArtwork, 'poster logo'),
      (
        'settingsPosterBadgeStyle',
        l.settingsPosterBadgeStyle,
        '${l.settingsPosterBadgeTinted} ${l.settingsPosterBadgeClassic}',
      ),
      ('quality', l.quality, 'badge'),
      ('settingsPosterAudioLabel', l.settingsPosterAudioLabel, 'badge sub dub'),
      ('score', l.score, 'rating'),
      ('genres', l.genres, ''),
      ('settingsPosterAdultLabel', l.settingsPosterAdultLabel, ''),
      ('settingsPosterProgress', l.settingsPosterProgress, ''),
    ],
    null,
  ),
  (
    SettingsPageId.manga,
    l.mangaTranslationSettings,
    SettingsChildPage.mangaTranslation,
    [
      (
        'mangaTranslationSourceLanguage',
        l.mangaTranslationSourceLanguage,
        'ocr',
      ),
      ('mangaTranslationTargetLanguage', l.mangaTranslationTargetLanguage, ''),
      ('mangaTranslationEngine', l.mangaTranslationEngine, 'online offline'),
      (
        'mangaTranslationProvider',
        l.mangaTranslationProvider,
        'google gemini groq',
      ),
      ('mangaTranslationApiKey', l.mangaTranslationApiKey, ''),
    ],
    null,
  ),
  (
    SettingsPageId.manga,
    l.mangaTranslationAppearance,
    SettingsChildPage.mangaTranslationStyle,
    [
      ('textColour', l.textColour, ''),
      ('fontSize', l.fontSize, ''),
      (
        'mangaTranslationBackgroundColour',
        l.mangaTranslationBackgroundColour,
        '',
      ),
      (
        'mangaTranslationBackgroundOpacity',
        l.mangaTranslationBackgroundOpacity,
        '',
      ),
    ],
    null,
  ),
  (
    SettingsPageId.profiles,
    l.settingsProfiles,
    null,
    [
      ('profileAdd', l.settingsAddProfile, 'create profile'),
      (
        'profileEdit',
        l.settingsEditProfile,
        'avatar name bio cover kids pin lock',
      ),
      (
        'profileAskOnLaunch',
        l.settingsProfileAskOnLaunch,
        'profile picker startup',
      ),
    ],
    null,
  ),
];
