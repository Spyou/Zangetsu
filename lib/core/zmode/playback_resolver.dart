import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../nuvio/nuvio_provider.dart';
import '../provider/link_patience.dart';
import '../models/episode.dart';
import '../models/video_source.dart';
import '../playback/source_health_store.dart';
import '../di/injector.dart';
import '../provider/cf_solve_needed.dart';
import '../provider/cloudstream_provider.dart';
import '../provider/js_engine.dart';
import '../provider/provider_manager.dart';
import '../repository/source_repository.dart';
import 'match_store.dart';
import 'source_matcher.dart';
import 'source_order_prefs.dart';
import 'source_score_store.dart';
import 'zmode_ids.dart';
import 'zmode_source_prefs.dart';

/// Why one source did not end the sweep. Recorded for every candidate so a
/// failure can say what actually happened instead of "no source has this".
///
/// The distinction that matters to a viewer is whether a source ANSWERED.
/// [timedOut], [cloudflare], [unhealthy] and [cooldown] mean it never really
/// did — and telling someone an episode does not exist because four sources
/// were slow is simply untrue. [streamsDead] is a source that answered with
/// links that turned out not to play. The rest are real answers.
enum SweepReason {
  timedOut,
  cloudflare,
  unhealthy,
  cooldown,
  failed,
  streamsDead,
  noTitleMatch,
  episodeMissing,
  noStreams,
}

/// One candidate's verdict in a sweep.
typedef SweepOutcome = ({String sourceId, String name, SweepReason reason});

/// A short, true sentence about why a sweep found nothing, or null when the
/// outcomes say nothing the caller doesn't already know.
///
/// Only speaks up for the reasons that leave the question open — a source that
/// was never really asked, or one whose links turned out to be dead. If every
/// source genuinely answered and genuinely lacked the episode, the caller's
/// own message is already the right one.
String? sweepFailureDetail(List<SweepOutcome> outcomes) {
  String names(SweepReason r) {
    final n = outcomes.where((o) => o.reason == r).map((o) => o.name).toList();
    if (n.isEmpty) return '';
    if (n.length == 1) return n.first;
    if (n.length == 2) return '${n[0]} and ${n[1]}';
    return '${n.first} and ${n.length - 1} others';
  }

  final slow = names(SweepReason.timedOut);
  final deadLinks = names(SweepReason.streamsDead);
  final cf = names(SweepReason.cloudflare);
  final cooling = names(SweepReason.cooldown);
  final unwell = names(SweepReason.unhealthy);

  if (slow.isNotEmpty) return '$slow took too long to answer';
  if (deadLinks.isNotEmpty) return '$deadLinks gave links that would not open';
  if (cf.isNotEmpty) return '$cf needs a Cloudflare check';
  if (cooling.isNotEmpty) return '$cooling was skipped after a recent timeout';
  if (unwell.isNotEmpty) return '$unwell is not responding';
  return null;
}

/// Thrown when no installed source can play this metadata episode — either
/// because no source has the title, the episode is missing everywhere, or
/// every source that has it returned no streams.
class EpisodeNotAvailable implements Exception {
  const EpisodeNotAvailable(
    this.canonical,
    this.episode, {
    this.hadTitleMatch = false,
    this.outcomes = const [],
    this.selectedSourceName,
  });
  final ZCanonical canonical;
  final int episode;

  /// True when at least one source matched the show but none could serve this
  /// episode (missing or empty streams).
  final bool hadTitleMatch;

  /// What each candidate actually did. See [sweepFailureDetail].
  final List<SweepOutcome> outcomes;

  /// Set when a user-selected source alone was checked.
  final String? selectedSourceName;

  @override
  String toString() => hadTitleMatch
      ? 'Episode $episode is not available on any source for $canonical'
      : 'No installed source has $canonical';
}

/// Thrown when a sweep is abandoned because the viewer left playback.
///
/// Its own type on purpose. It is NOT a verdict about the episode: most of the
/// candidates were never asked, so it must not be recorded as a miss and must
/// not be shown to anyone — by the time it is thrown the screen that asked for
/// it is already gone.
class PlaybackAborted implements Exception {
  const PlaybackAborted();

  @override
  String toString() => 'Playback sweep abandoned — the viewer left';
}

/// Result of a successful play-time resolve for `zm://…/ep/n`.
class ResolvedPlayback {
  const ResolvedPlayback({
    required this.match,
    required this.episodeUrl,
    required this.streams,
    required this.show,
    required this.episode,
  });

  final SourceMatch match;
  final String episodeUrl;
  final List<VideoSource> streams;
  final ZCanonical show;
  final int episode;
}

/// One emission of [PlaybackResolver.resolveProgressive]: the winner so far
/// plus the streams known to date, in final-list order. `done == true` ends
/// the stream; no further events follow a done event.
class ProgressiveResolve {
  const ProgressiveResolve({
    required this.match,
    required this.episodeUrl,
    required this.streams,
    required this.done,
  });

  final SourceMatch match;
  final String episodeUrl;
  final List<VideoSource> streams;
  final bool done;
}

/// Sweeps installed video sources at play time until one can serve streams for
/// a metadata episode. Winner is cached for [polledSources] and next-episode
/// prefetch on the same session.
class PlaybackResolver {
  PlaybackResolver({
    required SourceMatcher matcher,
    required SourceRepository sources,
    required MatchStore store,
    required ZSourcePrefs prefs,
    required SourceHealthStore health,
    required List<({String id, String name})> Function(ZKind) candidates,

    /// Overridable so tests don't have to wait [defaultPerSourceBudget] out.
    Duration? perSourceBudget,

    /// Likewise for [chosenSourceBudget].
    Duration? chosenBudget,

    /// Likewise for [relaxedPerSourceBudget].
    Duration? relaxedBudget,

    /// Counts a play against the source that served it. Optional — see
    /// [_scores].
    SourceScoreStore? scores,
    NuvioProvider? nuvioProvider,
  }) : _budget = perSourceBudget ?? defaultPerSourceBudget,
       _chosenBudget = chosenBudget ?? chosenSourceBudget,
       _relaxedBudget =
           relaxedBudget ?? perSourceBudget ?? relaxedPerSourceBudget,
       _matcher = matcher,
       _sources = sources,
       _store = store,
       _prefs = prefs,
       _health = health,
       _candidates = candidates,
       _scores = scores,
       _nuvio = nuvioProvider;

  final SourceMatcher _matcher;
  final SourceRepository _sources;
  final MatchStore _store;
  final ZSourcePrefs _prefs;
  final SourceHealthStore _health;
  final List<({String id, String name})> Function(ZKind) _candidates;

  /// Counts a play against the source that served it, so Auto Resolve can rank
  /// on what has actually worked. Optional: every existing test builds this
  /// resolver without one, and a missing store simply means nothing is counted.
  final SourceScoreStore? _scores;
  final NuvioProvider? _nuvio;
  late Future<({String title, String? alt, int? malId})> Function(ZCanonical c)
  _titleLookup;
  Future<NuvioTmdbQuery?> Function(ZCanonical c, int episode)? _tmdbLookup;

  /// Wired by [MetadataRepository] after construction to break the cycle.
  void bindTitleLookup(
    Future<({String title, String? alt, int? malId})> Function(ZCanonical c) fn,
  ) {
    _titleLookup = fn;
  }

  /// Resolves canonical Z-Mode episodes to `(tmdbId, mediaType, season, episode)`
  /// for Nuvio JS scrapers.
  void bindTmdbLookup(
    Future<NuvioTmdbQuery?> Function(ZCanonical c, int episode) fn,
  ) {
    _tmdbLookup = fn;
  }

  NuvioProvider? get _effectiveNuvio =>
      _nuvio ?? (sl.isRegistered<NuvioProvider>() ? sl<NuvioProvider>() : null);

  static bool _isNuvioId(String id) =>
      id == nuvioSourceId ||
      id.startsWith(nuvioScraperPrefix) ||
      id.startsWith(nuvioRepoPrefix);

  static String? _nuvioScraperUid(String id) =>
      id.startsWith(nuvioScraperPrefix)
      ? id.substring(nuvioScraperPrefix.length)
      : null;

  static String? _nuvioRepoId(String id) =>
      id.startsWith(nuvioRepoPrefix)
      ? id.substring(nuvioRepoPrefix.length)
      : null;

  static bool _isNuvioTargetEnabled(NuvioProvider nuvio, String sourceId) {
    if (!nuvio.manager.globalEnabled || !nuvio.hasEnabledScrapers) {
      return false;
    }
    final uid = _nuvioScraperUid(sourceId);
    if (uid != null) {
      final scraper = nuvio.manager.scraperByUid(uid);
      return scraper != null && scraper.enabled;
    }
    final repoId = _nuvioRepoId(sourceId);
    if (repoId != null) {
      return nuvio.manager.enabledScrapersForRepo(repoId).isNotEmpty;
    }
    return true;
  }

  bool _canTryNuvio(ZCanonical show) {
    final nuvio = _effectiveNuvio;
    return nuvio != null &&
        nuvio.hasEnabledScrapers &&
        (show.kind == ZKind.movie ||
            show.kind == ZKind.tv ||
            show.kind == ZKind.anime);
  }

  bool _willTryNuvioFor(ZCanonical show) {
    if (!_canTryNuvio(show)) return false;
    final selected = _matcher.sourceForTitle(show);
    if (selected != null) return _isNuvioId(selected);
    return true;
  }

  Future<NuvioTmdbQuery?> _resolveNuvioQuery(ZCanonical show, int episode) async {
    final lookup = _tmdbLookup;
    if (lookup != null) return lookup(show, episode);
    if (show.id.startsWith('tmdb:') &&
        (show.kind == ZKind.movie || show.kind == ZKind.tv)) {
      final tmdbId = show.id.substring(5).trim();
      if (tmdbId.isNotEmpty) {
        return NuvioTmdbQuery(
          tmdbId: tmdbId,
          mediaType: show.kind == ZKind.tv ? 'tv' : 'movie',
          season: show.kind == ZKind.tv ? 1 : null,
          episode: show.kind == ZKind.tv ? episode : null,
        );
      }
    }
    return null;
  }

  final Set<CancelToken> _activeNuvioTokens = {};
  final Map<String, ({List<VideoSource> streams, bool done})> _nuvioLive = {};

  /// Cached winning source episode url per `zm://…/ep/n` for poll/prefetch.
  ///
  /// Keyed by url AND category: sub and dub are different episode lists for
  /// the same metadata url, so a single key would hand a dub request whatever
  /// sub resolved earlier — the same stale-cache shape that made a switched
  /// source keep playing the old one.
  ///
  /// The winning match is kept too, so [resolveProgressive] can replay it
  /// without re-sweeping.
  final Map<String, ({String episodeUrl, String sourceId, SourceMatch match})>
  _winners = {};

  static String _winKey(String zmEpisodeUrl, String category) =>
      '$zmEpisodeUrl|$category';

  /// In-flight resolves keyed by metadata episode url.
  final Map<String, Future<ResolvedPlayback>> _inFlight = {};

  /// How long one candidate may hold the sweep before we move on. Measured on
  /// a real device: a JS provider with its own 15s internal timeout took 15.8s
  /// and then 38s, an Aniyomi source sat 12.5s on a Cloudflare page, another
  /// 7.3s before an IOException — four sources turned a single Play tap into
  /// 100 seconds of frozen UI, because JS providers ran on the UI isolate and
  /// a second spent in one was a second of frames not drawn.
  ///
  /// That last part is no longer true where [JsEngine.runsOffUiIsolate] — the
  /// wait is now just a wait — so this 8s is now only the fallback for where
  /// it IS still true (Apple, which runs JavaScriptCore in-process). There,
  /// 8s of patience would still be 8s of frozen frames.
  ///
  /// Everywhere else, see [relaxedPerSourceBudget].
  static const Duration defaultPerSourceBudget = Duration(seconds: 8);
  final Duration _budget;

  /// What an un-chosen source gets where the wait costs no frames.
  ///
  /// 8s was never the source's fault. It bounded UI freeze, and once provider
  /// JS moved off the UI isolate it stopped bounding anything except total
  /// sweep length — while still being short enough to throw away a source that
  /// simply answers slowly. That produced the reported bug directly: a source
  /// needing ~12s was cut off by Auto Resolve and reported as having nothing,
  /// then played perfectly the moment the viewer picked it by hand, because a
  /// hand-picked source gets [chosenSourceBudget] instead.
  ///
  /// Same patience for both now, so "Auto Resolve says no, picking it says
  /// yes" cannot happen. Total sweep length is bounded by the source cap and
  /// the waves instead — by asking fewer sources and asking them together,
  /// rather than by giving up on each one early.
  /// How many candidates a sweep asks at once.
  ///
  /// Three, not ten: the sweep stops at the first source that answers, so a
  /// bigger wave spends requests on titles that were about to work anyway.
  /// Three roughly thirds the wait when nothing has the episode while asking
  /// at most two sources more than strictly needed when something does.
  ///
  /// Caveat worth knowing: the bundled JS providers share one QuickJS engine
  /// (`_serialized` in provider_manager.dart), so several of THOSE in one wave
  /// still run one after another. CloudStream, Aniyomi and Mihon sources are
  /// native and genuinely overlap, and they are the bulk of a real library.
  static const int sweepWaveSize = 3;

  static const Duration relaxedPerSourceBudget = Duration(seconds: 20);
  final Duration _relaxedBudget;

  /// What a source the viewer PICKED gets instead — pinned for this title, or
  /// set as the default for the kind. Both are an explicit "use this one", and
  /// cutting that off at 8s is what produced "nothing plays" on a source the
  /// viewer knew was fine, just slow.
  ///
  /// Only applied where provider JS runs off the UI isolate
  /// ([JsEngine.runsOffUiIsolate]). The 8s above was never about the source's
  /// patience — it bounded how long the UI could be frozen. Where that is
  /// still true, a 60s wait would still be 60 frozen seconds, so the tight
  /// budget stands.
  static const Duration chosenSourceBudget = Duration(seconds: 60);
  final Duration _chosenBudget;

  /// The budget for [sourceId] given the sources this viewer chose.
  ///
  /// Where the wait is free (JS off the UI isolate), a chosen source still gets
  /// the most patience, and everything else gets [relaxedPerSourceBudget]
  /// rather than the old 8s. Where it is not free, the tight budget applies to
  /// everything, chosen or not — exactly as before.
  Duration _budgetFor(String sourceId, Set<String> chosen) {
    if (!JsEngine.runsOffUiIsolate) return _budget;
    return chosen.contains(sourceId) ? _chosenBudget : _relaxedBudget;
  }

  /// The sources the viewer explicitly picked for [c] — the per-title pin and
  /// the kind-wide default. NOT `lastPlayed`: that is the app's own memory of
  /// a successful Auto Resolve, not a choice anybody made.
  Set<String> _chosenSources(ZCanonical c) => {
    ?_matcher.pinnedSource(c),
    ?_prefs.get(c.kind),
  };

  /// Tighter than [_budget], because the two are asking different questions.
  /// Playback is worth waiting 8s for — it is the thing you asked for. A
  /// browse list is not: a source that cannot say whether it lists an episode
  /// within 5 seconds is not the one you are about to pick.
  static const Duration probeBudget = Duration(seconds: 5);

  /// Sources that blew [perSourceBudget], and when. Without this the very next
  /// automatic sweep (next episode, probe, Home re-ask) pays the same 38
  /// seconds again — which is exactly what the device log showed, twice in a
  /// row for the same source.
  ///
  /// Cleared by [invalidateWinner] / [invalidateShow] when the viewer
  /// explicitly asks to play (episode tap, Retry). The cooldown is only for
  /// background / follow-on work — a tap means "try again".
  ///
  /// Deliberately NOT [SourceHealthStore]: a timeout there is recorded as
  /// "alive but slow" on purpose, so a slow source keeps appearing in search
  /// results (see its `record`). This is a playback-only, session-only memory
  /// with its own short cooldown, so nothing about search changes.
  final Map<String, DateTime> _overBudget = {};
  static const Duration overBudgetCooldown = Duration(minutes: 10);

  /// Sources whose links were handed over and then would not play, per
  /// `zm://…|category`. A source can answer a sweep perfectly and still be
  /// useless: a dead CDN link resolves in two seconds and fails in the player.
  /// Without this the very next resolve hands back the same dead link, so the
  /// player had nowhere to go and said "every source failed" having asked
  /// exactly one.
  ///
  /// Episode-scoped and session-only. Cleared by [invalidateWinner], so an
  /// episode tap or Retry gives every source another chance.
  final Map<String, Set<String>> _unplayable = {};

  /// Records that [sourceId]'s links did not play for this episode, and drops
  /// it as the cached winner so the next resolve sweeps past it.
  ///
  /// Deliberately NOT [invalidateWinner]: that clears the very memory this is
  /// trying to write, and the next sweep would pick the same dead source.
  void markSourceUnplayable(
    String zmEpisodeUrl,
    String sourceId, {
    String category = 'sub',
  }) {
    final key = _winKey(zmEpisodeUrl, category);
    (_unplayable[key] ??= <String>{}).add(sourceId);
    _winners.remove(key);
    _noSource.remove(key);
    debugPrint(
      '[playback] markSourceUnplayable · $sourceId for $zmEpisodeUrl '
      '($category) — ${_unplayable[key]!.length} now excluded',
    );
  }

  /// How many sources have been tried and found unplayable for this episode.
  /// The player says so when it finally gives up.
  int unplayableCount(String zmEpisodeUrl, {String category = 'sub'}) =>
      _unplayable[_winKey(zmEpisodeUrl, category)]?.length ?? 0;

  /// Bumped by [abortSweeps]. A sweep captures this before its loop and stops
  /// as soon as it no longer matches.
  int _sweepGen = 0;

  /// Stop the playback sweeps that are running right now, at their next
  /// candidate. Called when the viewer leaves the player.
  ///
  /// A sweep walks every installed source at up to [defaultPerSourceBudget]
  /// each, and nothing used to end it early. `.timeout` only stops WAITING:
  /// the JS call underneath keeps the single provider queue — and with it the
  /// UI isolate — busy until its own 15s limit. So backing out while the sweep
  /// was still going left every remaining candidate queueing up behind a
  /// screen nobody could touch, which is what "the app froze" was.
  ///
  /// The candidate already in flight cannot be called back; it finishes either
  /// way. This stops the ones after it, which is where the time went.
  ///
  /// Playback sweeps only. A filtered sweep (downloading) is nobody's
  /// foreground wait — closing the player must not cancel a download.
  void abortSweeps() {
    _sweepGen++;
    for (final token in _activeNuvioTokens.toList()) {
      if (!token.isCancelled) token.cancel('aborted');
    }
    _activeNuvioTokens.clear();
    for (final k in _nuvioLive.keys.toList()) {
      final cur = _nuvioLive[k];
      if (cur != null && !cur.done) {
        _nuvioLive[k] = (streams: cur.streams, done: true);
      }
    }
    // Moving the generation only stops the NEXT candidate — the loop reads it
    // between candidates. The one already in flight was still waited out, up
    // to its whole budget, and at the 25s a chosen source gets that reads as a
    // frozen app. Waking the sweep is what makes leaving immediate.
    if (!_abortSignal.isCompleted) _abortSignal.complete();
    // Fresh signal, so a sweep started after this one isn't born aborted.
    _abortSignal = Completer<void>();
    // The native hunt behind the in-flight candidate is uncancellable from
    // here by waiting — tell it to stop so dead servers stop holding a pool
    // thread to their cap after the screen is gone.
    unawaited(CloudStreamProvider.cancelInFlightLinks());
  }

  /// Completed by [abortSweeps] to wake a sweep blocked on a candidate.
  /// Rotated there, so each abort only wakes the sweeps that were running.
  Completer<void> _abortSignal = Completer<void>();

  /// Sweeps that ended with nothing able to serve the episode, and when.
  ///
  /// The catalogue routinely lists more episodes than any source has — an
  /// airing show's announced count, a season pack a source hasn't finished —
  /// so the LAST episode of a title is often one nobody can play. Rediscovering
  /// that cost a real episode-list fetch against EVERY candidate, ~25s of
  /// frozen UI, and it ran again the moment Home re-asked after you backed out
  /// of the player. The answer doesn't change minute to minute; remember it.
  ///
  /// Short-lived and cleared by [invalidateWinner], so installing a source,
  /// solving a Cloudflare challenge or hitting Retry all get a fresh sweep.
  final Map<String, ({DateTime at, bool hadTitleMatch})> _noSource = {};
  static const Duration noSourceCooldown = Duration(minutes: 5);

  bool _recentlyOverBudget(String id) {
    final at = _overBudget[id];
    if (at == null) return false;
    if (DateTime.now().difference(at) < overBudgetCooldown) return true;
    _overBudget.remove(id);
    return false;
  }

  /// Resolves [zmEpisodeUrl] to playable streams, trying sources in priority
  /// order until one succeeds.
  Future<ResolvedPlayback> resolveForPlayback(
    String zmEpisodeUrl, {
    bool fast = false,
    String category = 'sub',
    bool Function(List<VideoSource> streams)? accept,
  }) {
    // A filtered sweep asks a narrower question; it must neither be answered
    // by, nor become, the shared in-flight future.
    // In-flight dedupe is per category too — a dub request must not be
    // answered by a sub resolve already running for the same url.
    final flightKey = _winKey(zmEpisodeUrl, category);
    final parsedShow = ZmodeIds.parseEpisode(zmEpisodeUrl);
    final bypassNoSourceCache =
        parsedShow != null && _willTryNuvioFor(parsedShow.show);
    if (accept == null) {
      final running = _inFlight[flightKey];
      if (running != null) return running;
    }
    final miss = bypassNoSourceCache ? null : _noSource[flightKey];
    if (miss != null) {
      if (DateTime.now().difference(miss.at) < noSourceCooldown) {
        debugPrint(
          '[playback] resolveForPlayback · $zmEpisodeUrl → no source '
          '(remembered, skipping the sweep)',
        );
        final p = ZmodeIds.parseEpisode(zmEpisodeUrl);
        return Future.error(
          p == null || !miss.hadTitleMatch
              ? NoSourceMatch(p?.show ?? const ZCanonical(ZKind.anime, ''))
              : EpisodeNotAvailable(p.show, p.episode, hadTitleMatch: true),
        );
      }
      _noSource.remove(flightKey);
    }
    if (accept != null) {
      return _resolve(
        zmEpisodeUrl,
        fast: fast,
        category: category,
        accept: accept,
      );
    }
    final f = _resolve(zmEpisodeUrl, fast: fast, category: category)
        .whenComplete(() {
          _inFlight.remove(flightKey);
        });
    _inFlight[flightKey] = f;
    return f;
  }

  /// Progressive twin of [resolveForPlayback]: yields the first genuine hit
  /// without awaiting the rest of the sweep, then keeps yielding late
  /// arrivals until every wave settles or the viewer leaves.
  ///
  /// With Auto Resolve active, uses the same budgets, skip memory
  /// ([_overBudget]) and abort machinery as [_resolve]. An explicitly selected
  /// source is resolved alone; its later mirrors are collected by polling.
  /// The last successful source is also tried alone; failure starts the sweep.
  /// Download callers must keep using [resolveForPlayback]: a file needs every
  /// mirror upfront.
  ///
  /// Ordering is candidate order, exactly as [_resolve] reads its waves back:
  /// a wave's candidates are asked at once, but a hit is yielded only once
  /// every higher-priority candidate in its wave has answered. The pinned
  /// source is asked before its wave-mates are even started, so a fast
  /// non-pinned hit can never slip out ahead of a slow pinned miss — and a
  /// pinned miss means they are never asked at all.
  ///
  /// When a winner is already cached, the first event carries its streams
  /// immediately (same short-circuit as [sources]) and the stream ends — the
  /// poll path still collects the rest, exactly as on a replay today.
  Stream<ProgressiveResolve> resolveProgressive(
    String zmEpisodeUrl, {
    String category = 'sub',
    bool stopAfterFirstWave = false,
  }) async* {
    // Read FIRST, before any await — same reason as [_resolve]: a generation
    // taken after one reads whatever an abort already set, so the sweep it
    // was meant to stop never sees a change.
    final gen = _sweepGen;
    // Derived ONCE per sweep, not per candidate — same reason as [_resolve].
    final abortFuture = _abortSignal.future.then<_Attempt?>((_) => null);
    final p = ZmodeIds.parseEpisode(zmEpisodeUrl);
    if (p == null) {
      throw ArgumentError('not a metadata episode url: $zmEpisodeUrl');
    }
    final nuvioCanRun = _willTryNuvioFor(p.show);
    // A sweep that found nothing is remembered by the full path; a replay
    // through here answers from that memory instead of paying the sweep again.
    // Empty/failed Nuvio responses are never negatively cached.
    final flightKey = _winKey(zmEpisodeUrl, category);
    final miss = nuvioCanRun ? null : _noSource[flightKey];
    if (miss != null) {
      if (DateTime.now().difference(miss.at) < noSourceCooldown) {
        if (!miss.hadTitleMatch) throw NoSourceMatch(p.show);
        throw EpisodeNotAvailable(p.show, p.episode, hadTitleMatch: true);
      }
      _noSource.remove(flightKey);
    }
    // Winner-cache short-circuit, same as [sources]: a replay opens on the
    // cached winner's streams immediately instead of re-sweeping. `fast: true`
    // is what Play passes on that path today (prefetch/TTL/first-link).
    var hit = _winners[flightKey];
    if (hit != null && _isNuvioId(hit.sourceId) && !_sources.hasSource(hit.sourceId)) {
      _winners.remove(flightKey);
      hit = null;
    }
    if (hit != null) {
      // A cached winner is resolved on the foreground Play path. Race the
      // provider call with the sweep abort so leaving the player does not
      // wait for a slow native/network lookup to return.
      final streams = await Future.any<List<VideoSource>>([
        _sources.sources(hit.episodeUrl, sourceId: hit.sourceId, fast: true),
        abortFuture.then<List<VideoSource>>(
          (_) => throw const PlaybackAborted(),
        ),
      ]);
      if (gen != _sweepGen) throw const PlaybackAborted();
      if (streams.isNotEmpty) {
        yield ProgressiveResolve(
          match: hit.match,
          episodeUrl: hit.episodeUrl,
          streams: streams,
          done: true,
        );
        return;
      }
      // Stale winner: serves nothing anymore. Drop it and sweep fresh rather
      // than handing playback an empty list.
      _winners.remove(flightKey);
    }
    final t = await _titleLookup(p.show);
    // Explicit per-title and kind-wide choices both mean use this source, not
    // merely put it first in an Auto Resolve sweep.
    final selectedSource = _matcher.sourceForTitle(p.show);
    final ordered = _orderedCandidates(p.show);
    final dead =
        _unplayable[_winKey(zmEpisodeUrl, category)] ?? const <String>{};
    final explicitNuvio =
        selectedSource != null && _isNuvioId(selectedSource);
    final hasNuvioInPool =
        ordered.any(_isNuvioId) ||
        _candidates(p.show.kind).any((s) => _isNuvioId(s.id));
    final legacyNuvioAuto =
        selectedSource == null &&
        !hasNuvioInPool &&
        _canTryNuvio(p.show) &&
        !dead.contains(nuvioSourceId);
    final nuvioEligible =
        (explicitNuvio &&
            _canTryNuvio(p.show) &&
            !dead.contains(selectedSource)) ||
        (selectedSource == null &&
            _canTryNuvio(p.show) &&
            (ordered.any((id) => _isNuvioId(id) && !dead.contains(id)) ||
                legacyNuvioAuto));
    if ((selectedSource == null && ordered.isEmpty && !legacyNuvioAuto) ||
        (explicitNuvio && !nuvioEligible)) {
      throw NoSourceMatch(
        p.show,
        selectedSourceName: selectedSource == null
            ? null
            : _sources.displayName(selectedSource),
      );
    }

    final chosen = _chosenSources(p.show);
    final outcomes = <SweepOutcome>[];
    void note(String sourceId, SweepReason reason) => outcomes.add((
      sourceId: sourceId,
      name: _sources.displayName(sourceId),
      reason: reason,
    ));

    var hadTitleMatch = false;
    Future<NuvioTmdbQuery?>? sharedNuvioQuery;
    Future<NuvioTmdbQuery?> memoizedNuvioQuery() =>
        sharedNuvioQuery ??= _resolveNuvioQuery(p.show, p.episode);
    final sweepNuvioToken = CancelToken();
    _activeNuvioTokens.add(sweepNuvioToken);

    // One candidate, start to finish — same body as [_resolve]'s `ask`, minus
    // the download branch: progressive is always the foreground wait.
    Future<_Attempt?> ask(String sourceId) async {
      _Attempt? attempt;
      final budget = _budgetFor(sourceId, chosen);
      try {
        final call = runZoned(
          () => _tryCandidate(
            p,
            sourceId,
            t,
            // Playback needs the first usable link, not every mirror. CloudStream
            // can return early while its native link session keeps resolving;
            // the player picks up those later links through pollSources.
            fast: true,
            category: category,
            onTitleMatch: () => hadTitleMatch = true,
            onMiss: (reason) => note(sourceId, reason),
            resolveNuvioQuery: memoizedNuvioQuery,
            nuvioCancelToken: sweepNuvioToken,
          ),
          zoneValues: {patientLinksKey: chosen.contains(sourceId)},
        ).timeout(budget);
        // Stop WAITING when the viewer leaves; the answer underneath is
        // dropped, exactly as for an over-budget candidate.
        attempt = await Future.any<_Attempt?>([call, abortFuture]);
        // The loser still completes. Swallow it, or the TimeoutException
        // nobody is waiting for surfaces as an unhandled async error.
        if (attempt == null) {
          unawaited(call.then<void>((_) {}, onError: (_) {}));
        }
      } on TimeoutException {
        _overBudget[sourceId] = DateTime.now();
        note(sourceId, SweepReason.timedOut);
      } catch (_) {
        note(sourceId, SweepReason.failed);
      }
      return attempt;
    }

    // Streams known to date, in candidate order, URL-deduped. Every event
    // carries a copy of this — never the last hit alone.
    final acc = <VideoSource>[];
    final seenUrls = <String>{};
    _Attempt? firstHit;
    var winnerWritten = false;

    // Records one genuine hit and builds its event. Winner cache, last-played
    // and score go to the FIRST genuine hit in candidate order only — the
    // single-winner bookkeeping [_resolve] does. Late arrivals only extend
    // the accumulated list.
    Future<ProgressiveResolve> recordHit(_Attempt attempt) async {
      if (!winnerWritten) {
        winnerWritten = true;
        firstHit = attempt;
        _winners[_winKey(zmEpisodeUrl, category)] = (
          episodeUrl: attempt.episodeUrl,
          sourceId: attempt.match.sourceId,
          match: attempt.match,
        );
        if (!attempt.match.pinned) {
          await _store.rememberLastPlayed(p.show, attempt.match.sourceId);
          await _scores?.bump(attempt.match.sourceId);
        }
      }
      for (final s in attempt.streams) {
        if (seenUrls.add(s.url)) acc.add(s);
      }
      return ProgressiveResolve(
        match: attempt.match,
        episodeUrl: attempt.episodeUrl,
        streams: [...acc],
        done: false,
      );
    }

    final runDirectNuvioLeg =
        (explicitNuvio && nuvioEligible) ||
        (legacyNuvioAuto && ordered.isEmpty);
    final nuvioQueue = <_Attempt>[];
    var nuvioDone = !runDirectNuvioLeg;
    Completer<void>? nuvioSignal;
    CancelToken? nuvioToken;

    void notifyNuvio() {
      final s = nuvioSignal;
      if (s != null && !s.isCompleted) s.complete();
    }

    Future<void> runNuvioLeg(String targetSourceId) async {
      final token = CancelToken();
      nuvioToken = token;
      _activeNuvioTokens.add(token);
      final nuvioAcc = <VideoSource>[];
      try {
        final nuvio = _effectiveNuvio;
        final query = await memoizedNuvioQuery();
        if (nuvio == null ||
            query == null ||
            token.isCancelled ||
            !_isNuvioTargetEnabled(nuvio, targetSourceId)) {
          return;
        }
        final uid = _nuvioScraperUid(targetSourceId);
        final repoId = _nuvioRepoId(targetSourceId);
        final ref = NuvioProvider.buildNuvioEpisodeRef(
          tmdbId: query.tmdbId,
          mediaType: query.mediaType,
          season: query.season,
          episode: query.episode,
        );
        final nuvioMatch = SourceMatch(
          sourceId: targetSourceId,
          showUrl: ref,
          showId: query.tmdbId,
          showTitle: t.title,
          pinned: selectedSource == targetSourceId,
        );
        await nuvio.fetchStreamsForTmdb(
          query,
          cancelToken: token,
          specificScraperUid: uid,
          specificRepoId: repoId,
          onPartialStreams: (batch) {
            if (batch.isEmpty || token.isCancelled) return;
            nuvioAcc.addAll(batch);
            _nuvioLive[flightKey] = (
              streams: List<VideoSource>.of(nuvioAcc),
              done: false,
            );
            nuvioQueue.add(
              _Attempt(match: nuvioMatch, episodeUrl: ref, streams: batch),
            );
            notifyNuvio();
          },
        );
      } catch (_) {
        // Strict containment: failing Nuvio scrapers must not break waves.
      } finally {
        _activeNuvioTokens.remove(token);
        if (nuvioAcc.isEmpty) {
          _nuvioLive.remove(flightKey);
        } else {
          _nuvioLive[flightKey] = (
            streams: List<VideoSource>.of(nuvioAcc),
            done: true,
          );
        }
        nuvioDone = true;
        notifyNuvio();
      }
    }

    if (runDirectNuvioLeg) {
      unawaited(runNuvioLeg(explicitNuvio ? selectedSource : nuvioSourceId));
    }

    try {
      // A manually selected non-Nuvio source is the whole playback resolution.
      if (selectedSource != null && !explicitNuvio) {
        final attempt = await ask(selectedSource);
        if (gen != _sweepGen) throw const PlaybackAborted();
        if (attempt != null) {
          final event = await recordHit(attempt);
          yield ProgressiveResolve(
            match: event.match,
            episodeUrl: event.episodeUrl,
            streams: event.streams,
            done: true,
          );
          return;
        }
      }

      final remembered = selectedSource == null
          ? _rememberedPlaybackSource(p.show, ordered)
          : null;
      final waveSource = selectedSource == null ? ordered : const <String>[];
      for (final candidates in _candidateWaves(
        waveSource,
        firstAlone: remembered != null,
      )) {
        while (nuvioQueue.isNotEmpty) {
          yield await recordHit(nuvioQueue.removeAt(0));
        }
        // Same bargain as [_resolve]: a wave already in flight cannot be
        // recalled, so leaving stops the NEXT wave, not this one.
        if (gen != _sweepGen) {
          throw const PlaybackAborted();
        }

        // The cheap, synchronous rules first — same pre-filter as [_resolve],
        // so a skipped source never occupies a slot in the wave.
        final wave = <String>[];
        for (final sourceId in candidates) {
          if (dead.contains(sourceId)) {
            note(sourceId, SweepReason.streamsDead);
            continue;
          }
          if (CfSolveNeeded.sourceFlagged(sourceId)) {
            note(sourceId, SweepReason.cloudflare);
            continue;
          }
          if (_health.isSkippable(sourceId)) {
            note(sourceId, SweepReason.unhealthy);
            continue;
          }
          // A source pinned to this title by hand is never skipped for an earlier
          // timeout: they asked for it, so it gets tried (and may fail) each time.
          if (sourceId != _matcher.pinnedSource(p.show) &&
              _recentlyOverBudget(sourceId)) {
            note(sourceId, SweepReason.cooldown);
            continue;
          }
          wave.add(sourceId);
        }
        if (wave.isEmpty) continue;

        // Asked at once, yielded in candidate order: every landing is parked by
        // candidate id and the wave drains from the front, so a hit is yielded
        // only once all higher-priority candidates in the wave have answered.
        final pending = <String, Future<_Attempt?>>{
          for (final id in wave) id: ask(id),
        };
        final verdicts = <String, _Attempt?>{};
        var cursor = 0;
        while (verdicts.length < pending.length) {
          while (nuvioQueue.isNotEmpty) {
            yield await recordHit(nuvioQueue.removeAt(0));
          }
          if (!nuvioDone) {
            nuvioSignal ??= Completer<void>();
          }
          final signal = nuvioSignal;
          final landed = await Future.any([
            for (final entry in pending.entries)
              if (!verdicts.containsKey(entry.key))
                entry.value.then<({String id, _Attempt? attempt})?>(
                  (a) => (id: entry.key, attempt: a),
                ),
            if (signal != null)
              signal.future.then<({String id, _Attempt? attempt})?>(
                (_) => null,
              ),
          ]);
          if (landed != null) {
            verdicts[landed.id] = landed.attempt;
          } else {
            nuvioSignal = null;
          }
          // Same post-wait check as [_resolve]: the wave races the abort
          // signal, so a null here may mean the viewer left, not a miss.
          if (gen != _sweepGen) {
            throw const PlaybackAborted();
          }
          while (cursor < wave.length && verdicts.containsKey(wave[cursor])) {
            final id = wave[cursor++];
            final attempt = verdicts[id];
            if (attempt == null) continue;
            yield await recordHit(attempt);
          }
        }
        while (nuvioQueue.isNotEmpty) {
          yield await recordHit(nuvioQueue.removeAt(0));
        }
        // A remembered show needs only its own source's mirrors; polling still
        // collects late links. A failed remembered source falls through normally.
        if (firstHit != null &&
            (stopAfterFirstWave ||
                (remembered != null && candidates.singleOrNull == remembered))) {
          break;
        }
      }

      // Legacy Auto Resolve fallback when test harness provides non-empty
      // non-Nuvio candidates without Nuvio in the pool and none matched.
      if (firstHit == null && legacyNuvioAuto && ordered.isNotEmpty) {
        nuvioDone = false;
        unawaited(runNuvioLeg(nuvioSourceId));
      }

      // Drain remaining Nuvio scrapers when waves complete before Nuvio settles.
      while (!nuvioDone || nuvioQueue.isNotEmpty) {
        while (nuvioQueue.isNotEmpty) {
          yield await recordHit(nuvioQueue.removeAt(0));
          if (stopAfterFirstWave && firstHit != null) break;
        }
        if (stopAfterFirstWave && firstHit != null) break;
        if (nuvioDone) break;
        final waitSignal = nuvioSignal ??= Completer<void>();
        await Future.any([waitSignal.future, abortFuture]);
        nuvioSignal = null;
        if (gen != _sweepGen) throw const PlaybackAborted();
      }

      final done = firstHit;
      if (done == null) {
        // Nothing answered — the same verdicts the full sweep reports, and
        // the same short-lived memory so the next tap answers instantly.
        final blocked = _matcher.cfBlockedUrl(p.show.kind);
        if (blocked != null && !hadTitleMatch) {
          debugPrint(
            '[playback] resolveProgressive · CF blocked for kind=${p.show.kind} '
            'url=$blocked',
          );
        }
        if (!nuvioEligible) {
          _noSource[flightKey] = (
            at: DateTime.now(),
            hadTitleMatch: hadTitleMatch,
          );
        }
        if (hadTitleMatch) {
          throw EpisodeNotAvailable(
            p.show,
            p.episode,
            hadTitleMatch: true,
            outcomes: outcomes,
            selectedSourceName: selectedSource == null
                ? null
                : _sources.displayName(selectedSource),
          );
        }
        throw NoSourceMatch(
          p.show,
          outcomes: outcomes,
          selectedSourceName: selectedSource == null
              ? null
              : _sources.displayName(selectedSource),
        );
      }
      // The full accumulation in candidate order — not the last hit alone.
      // `match` is the recorded winner: the first genuine hit, i.e. what the
      // full sweep would have returned.
      yield ProgressiveResolve(
        match: done.match,
        episodeUrl: done.episodeUrl,
        streams: [...acc],
        done: true,
      );
    } finally {
      _activeNuvioTokens.remove(sweepNuvioToken);
      if (!sweepNuvioToken.isCancelled) {
        sweepNuvioToken.cancel('progressive_closed');
      }
      final activeNuvioToken = nuvioToken;
      if (activeNuvioToken != null) {
        _activeNuvioTokens.remove(activeNuvioToken);
        if (!nuvioDone && !activeNuvioToken.isCancelled) {
          activeNuvioToken.cancel('progressive_closed');
        }
      }
    }
  }

  Future<ResolvedPlayback> _resolve(
    String zmEpisodeUrl, {
    required bool fast,
    String category = 'sub',
    bool Function(List<VideoSource> streams)? accept,
  }) async {
    // Read FIRST, before any await. Taken after one and it reads whatever the
    // abort already set, so the sweep it was meant to stop never sees a change
    // and runs to the end — which is the bug, silently reintroduced.
    final gen = _sweepGen;
    // Derived ONCE per sweep, not per candidate: every `then` registers a
    // listener on the completer, and one per candidate would pile up 37 of
    // them each sweep on a signal that usually never fires.
    final abortFuture = _abortSignal.future.then<_Attempt?>((_) => null);
    final p = ZmodeIds.parseEpisode(zmEpisodeUrl);
    if (p == null) {
      debugPrint('[playback] _resolve → ArgumentError: not a zm episode url');
      throw ArgumentError('not a metadata episode url: $zmEpisodeUrl');
    }
    debugPrint(
      '[playback] _resolve · url=$zmEpisodeUrl episode=${p.episode} '
      'show=${p.show.kind}/${p.show.id} fast=$fast',
    );
    final t = await _titleLookup(p.show);
    debugPrint(
      '[playback] _resolve · titleLookup → "${t.title}" '
      '(alt="${t.alt}" malId=${t.malId})',
    );
    // The source the viewer pinned to THIS title by hand — stronger than the
    // mode-wide preference in [_chosenSources], and the only one that stops
    // the sweep below.
    final pinned = _matcher.pinnedSource(p.show);
    final selected = _matcher.sourceForTitle(p.show);
    final ordered = _orderedCandidates(p.show);
    final dead =
        _unplayable[_winKey(zmEpisodeUrl, category)] ?? const <String>{};
    final explicitNuvio = selected != null && _isNuvioId(selected);
    final hasNuvioInPool =
        ordered.any(_isNuvioId) ||
        _candidates(p.show.kind).any((s) => _isNuvioId(s.id));
    final legacyNuvioAuto =
        selected == null &&
        !hasNuvioInPool &&
        _canTryNuvio(p.show) &&
        !dead.contains(nuvioSourceId);
    final nuvioEligible =
        (explicitNuvio &&
            _canTryNuvio(p.show) &&
            !dead.contains(selected)) ||
        (selected == null &&
            _canTryNuvio(p.show) &&
            (ordered.any((id) => _isNuvioId(id) && !dead.contains(id)) ||
                legacyNuvioAuto));
    debugPrint(
      '[playback] _resolve · ${ordered.length} ordered candidates '
      '(${ordered.join(", ")}), nuvio=$nuvioEligible',
    );
    if ((selected == null && ordered.isEmpty && !legacyNuvioAuto) ||
        (explicitNuvio && !nuvioEligible)) {
      debugPrint('[playback] _resolve → NoSourceMatch (no candidates)');
      throw NoSourceMatch(
        p.show,
        selectedSourceName: selected == null
            ? null
            : _sources.displayName(selected),
      );
    }

    final chosen = _chosenSources(p.show);
    final outcomes = <SweepOutcome>[];
    void note(String sourceId, SweepReason reason) => outcomes.add((
      sourceId: sourceId,
      name: _sources.displayName(sourceId),
      reason: reason,
    ));

    var hadTitleMatch = false;
    Future<NuvioTmdbQuery?>? sharedNuvioQuery;
    Future<NuvioTmdbQuery?> memoizedNuvioQuery() =>
        sharedNuvioQuery ??= _resolveNuvioQuery(p.show, p.episode);
    final sweepNuvioToken = CancelToken();
    if (accept == null) _activeNuvioTokens.add(sweepNuvioToken);

    // One candidate, start to finish. Lifted out of the loop VERBATIM so the
    // sweep can run several at once without the per-source rules changing: the
    // try/catch is still per candidate, so one source throwing ("no sources in
    // response") or hanging cannot kill the others.
    Future<_Attempt?> ask(String sourceId) async {
      debugPrint('[playback] _resolve · trying $sourceId');
      _Attempt? attempt;
      final budget = _budgetFor(sourceId, chosen);
      try {
        final call = runZoned(
          () => _tryCandidate(
            p,
            sourceId,
            t,
            fast: fast,
            category: category,
            onTitleMatch: () => hadTitleMatch = true,
            onMiss: (reason) => note(sourceId, reason),
            resolveNuvioQuery: memoizedNuvioQuery,
            nuvioCancelToken: sweepNuvioToken,
          ),
          zoneValues: {patientLinksKey: chosen.contains(sourceId)},
        ).timeout(budget);
        if (accept == null) {
          // Stop WAITING when the viewer leaves. The request underneath is not
          // cancellable, so it finishes in the background and its answer is
          // dropped — exactly what already happens to an over-budget one.
          attempt = await Future.any<_Attempt?>([call, abortFuture]);
          // The loser still completes. Swallow it, or the TimeoutException
          // nobody is waiting for surfaces as an unhandled async error.
          if (attempt == null) {
            unawaited(call.then<void>((_) {}, onError: (_) {}));
          }
        } else {
          // A filtered sweep (downloading) is nobody's foreground wait, and
          // abortSweeps deliberately leaves it alone — see its doc. Closing
          // the player must not cancel a download.
          attempt = await call;
        }
      } on TimeoutException {
        _overBudget[sourceId] = DateTime.now();
        note(sourceId, SweepReason.timedOut);
        debugPrint(
          '[playback] _resolve · $sourceId → over ${budget.inSeconds}s '
          'budget, skipping it for ${overBudgetCooldown.inMinutes}m',
        );
      } catch (e) {
        note(sourceId, SweepReason.failed);
        debugPrint(
          '[playback] _resolve · $sourceId → error during resolution: $e',
        );
      }
      return attempt;
    }

    CancelToken? nuvioToken;
    Future<_Attempt?> runDirectNuvio(String targetSourceId) async {
      final token = CancelToken();
      nuvioToken = token;
      if (accept == null) _activeNuvioTokens.add(token);
      try {
        final nuvio = _effectiveNuvio;
        final query = await memoizedNuvioQuery();
        if (nuvio == null ||
            query == null ||
            token.isCancelled ||
            !_isNuvioTargetEnabled(nuvio, targetSourceId)) {
          return null;
        }
        final uid = _nuvioScraperUid(targetSourceId);
        final repoId = _nuvioRepoId(targetSourceId);
        final ref = NuvioProvider.buildNuvioEpisodeRef(
          tmdbId: query.tmdbId,
          mediaType: query.mediaType,
          season: query.season,
          episode: query.episode,
        );
        final streams = await nuvio.fetchStreamsForTmdb(
          query,
          cancelToken: token,
          specificScraperUid: uid,
          specificRepoId: repoId,
        );
        if (streams.isEmpty || token.isCancelled) return null;
        return _Attempt(
          match: SourceMatch(
            sourceId: targetSourceId,
            showUrl: ref,
            showId: query.tmdbId,
            showTitle: t.title,
            pinned: pinned == targetSourceId,
          ),
          episodeUrl: ref,
          streams: streams,
        );
      } catch (_) {
        return null;
      }
    }

    try {
      Future<ResolvedPlayback?> acceptNuvio(_Attempt? nuvioAttempt) async {
        if (nuvioAttempt == null) return null;
        if (accept != null && !accept(nuvioAttempt.streams)) return null;
        if (accept != null) {
          return ResolvedPlayback(
            match: nuvioAttempt.match,
            episodeUrl: nuvioAttempt.episodeUrl,
            streams: nuvioAttempt.streams,
            show: p.show,
            episode: p.episode,
          );
        }
        _winners[_winKey(zmEpisodeUrl, category)] = (
          episodeUrl: nuvioAttempt.episodeUrl,
          sourceId: nuvioAttempt.match.sourceId,
          match: nuvioAttempt.match,
        );
        return ResolvedPlayback(
          match: nuvioAttempt.match,
          episodeUrl: nuvioAttempt.episodeUrl,
          streams: nuvioAttempt.streams,
          show: p.show,
          episode: p.episode,
        );
      }

      if (explicitNuvio || (legacyNuvioAuto && ordered.isEmpty)) {
        final targetId = explicitNuvio ? selected : nuvioSourceId;
        final future = runDirectNuvio(targetId);
        final attempt = accept == null
            ? await Future.any<_Attempt?>([future, abortFuture])
            : await future;
        if (accept == null && gen != _sweepGen) throw const PlaybackAborted();
        final resolvedNuvio = await acceptNuvio(attempt);
        if (resolvedNuvio != null) return resolvedNuvio;
        throw NoSourceMatch(
          p.show,
          outcomes: outcomes,
          selectedSourceName: selected == null
              ? null
              : _sources.displayName(selected),
        );
      }

      final remembered = (accept == null && selected == null)
          ? _rememberedPlaybackSource(p.show, ordered)
          : null;
      final waveSource = explicitNuvio
          ? const <String>[]
          : (selected != null
                ? ordered.where((id) => !_isNuvioId(id)).toList()
                : ordered);
      outer:
      for (final candidates in _candidateWaves(
        waveSource,
        firstAlone: remembered != null,
      )) {
        if (accept == null && gen != _sweepGen) {
          debugPrint(
            '[playback] _resolve · abandoned before source wave — '
            'the viewer left',
          );
          throw const PlaybackAborted();
        }

        final wave = <String>[];
        for (final sourceId in candidates) {
          if (dead.contains(sourceId)) {
            debugPrint(
              '[playback] _resolve · skip $sourceId (its links did not play)',
            );
            note(sourceId, SweepReason.streamsDead);
            continue;
          }
          if (CfSolveNeeded.sourceFlagged(sourceId)) {
            debugPrint('[playback] _resolve · skip $sourceId (CF blocked)');
            note(sourceId, SweepReason.cloudflare);
            continue;
          }
          if (_health.isSkippable(sourceId)) {
            debugPrint('[playback] _resolve · skip $sourceId (unhealthy)');
            note(sourceId, SweepReason.unhealthy);
            continue;
          }
          if (sourceId != _matcher.pinnedSource(p.show) &&
              _recentlyOverBudget(sourceId)) {
            debugPrint(
              '[playback] _resolve · skip $sourceId (over budget recently)',
            );
            note(sourceId, SweepReason.cooldown);
            continue;
          }
          wave.add(sourceId);
        }
        if (wave.isEmpty) continue;

        final answers = await Future.wait([for (final id in wave) ask(id)]);

        if (accept == null && gen != _sweepGen) {
          debugPrint(
            '[playback] _resolve · abandoned mid source wave — '
            'the viewer left',
          );
          throw const PlaybackAborted();
        }

        for (var i = 0; i < wave.length; i++) {
          final sourceId = wave[i];
          final attempt = answers[i];
          if (attempt == null) {
            if (accept == null && sourceId == pinned && gen == _sweepGen) {
              debugPrint(
                '[playback] _resolve · $sourceId was pinned by hand and did not '
                'answer — not substituting another source',
              );
              break outer;
            }
            continue;
          }

          if (accept != null && !accept(attempt.streams)) {
            debugPrint(
              '[playback] _resolve · ${attempt.match.sourceId} answered but the '
              'caller rejected its streams — next candidate',
            );
            continue;
          }

          if (accept != null) {
            return ResolvedPlayback(
              match: attempt.match,
              episodeUrl: attempt.episodeUrl,
              streams: attempt.streams,
              show: p.show,
              episode: p.episode,
            );
          }

          _winners[_winKey(zmEpisodeUrl, category)] = (
            episodeUrl: attempt.episodeUrl,
            sourceId: attempt.match.sourceId,
            match: attempt.match,
          );
          if (!attempt.match.pinned) {
            await _store.rememberLastPlayed(p.show, attempt.match.sourceId);
            await _scores?.bump(attempt.match.sourceId);
          }
          debugPrint(
            '[playback] $zmEpisodeUrl -> ${attempt.match.sourceId} '
            '(${attempt.streams.length} streams)',
          );
          return ResolvedPlayback(
            match: attempt.match,
            episodeUrl: attempt.episodeUrl,
            streams: attempt.streams,
            show: p.show,
            episode: p.episode,
          );
        }
      }

      if (legacyNuvioAuto && ordered.isNotEmpty) {
        final future = runDirectNuvio(nuvioSourceId);
        final nuvioAttempt = accept == null
            ? await Future.any<_Attempt?>([future, abortFuture])
            : await future;
        if (accept == null && gen != _sweepGen) throw const PlaybackAborted();
        final resolvedNuvio = await acceptNuvio(nuvioAttempt);
        if (resolvedNuvio != null) return resolvedNuvio;
      }

      final blocked = _matcher.cfBlockedUrl(p.show.kind);
      if (blocked != null && !hadTitleMatch) {
        debugPrint(
          '[playback] _resolve · CF blocked for kind=${p.show.kind} '
          'url=$blocked',
        );
      }

      if (!nuvioEligible) {
        _noSource[_winKey(zmEpisodeUrl, category)] = (
          at: DateTime.now(),
          hadTitleMatch: hadTitleMatch,
        );
      }
      if (hadTitleMatch) {
        debugPrint(
          '[playback] _resolve → EpisodeNotAvailable '
          '(hadTitleMatch=true, episode=${p.episode})',
        );
        throw EpisodeNotAvailable(
          p.show,
          p.episode,
          hadTitleMatch: true,
          outcomes: outcomes,
        );
      }
      debugPrint(
        '[playback] _resolve → NoSourceMatch · '
        '${sweepFailureDetail(outcomes) ?? "every source answered"}',
      );
      throw NoSourceMatch(p.show, outcomes: outcomes);
    } finally {
      _activeNuvioTokens.remove(sweepNuvioToken);
      if (!sweepNuvioToken.isCancelled) {
        sweepNuvioToken.cancel('resolved');
      }
      final activeNuvioToken = nuvioToken;
      if (activeNuvioToken != null) {
        _activeNuvioTokens.remove(activeNuvioToken);
        if (!activeNuvioToken.isCancelled) activeNuvioToken.cancel('resolved');
      }
    }
  }

  /// Returns streams for [zmEpisodeUrl], sweeping sources when needed.
  ///
  /// When a winner is already cached, it is reused regardless of [fast] —
  /// this avoids re-running the full source sweep (title match → episode list
  /// → stream resolve) for the same episode just because the native player's
  /// Server picker calls back for its mirror list. [fast] is still forwarded
  /// to [SourceRepository.sources] so stream URLs are resolved with the fast
  /// path (first usable link) and served from the TTL cache when fresh.
  Future<List<VideoSource>> sources(
    String zmEpisodeUrl, {
    bool fast = false,
    String category = 'sub',
  }) async {
    final winKey = _winKey(zmEpisodeUrl, category);
    var hit = _winners[winKey];
    if (hit != null && _isNuvioId(hit.sourceId) && !_sources.hasSource(hit.sourceId)) {
      _winners.remove(winKey);
      hit = null;
    }
    if (hit != null) {
      return _sources.sources(
        hit.episodeUrl,
        sourceId: hit.sourceId,
        fast: fast,
      );
    }
    return (await resolveForPlayback(
      zmEpisodeUrl,
      fast: fast,
      category: category,
    )).streams;
  }

  Future<({List<VideoSource> sources, bool done})> polledSources(
    String zmEpisodeUrl, {
    String category = 'sub',
  }) async {
    final key = _winKey(zmEpisodeUrl, category);
    final live = _nuvioLive[key];
    var winner = _winners[key];
    if (winner == null) {
      if (live != null) {
        return (sources: List<VideoSource>.of(live.streams), done: live.done);
      }
      await resolveForPlayback(zmEpisodeUrl, category: category);
      winner = _winners[key];
    }
    if (winner == null) {
      return (sources: const <VideoSource>[], done: true);
    }
    if (winner.sourceId == nuvioSourceId && live != null) {
      return (sources: List<VideoSource>.of(live.streams), done: live.done);
    }
    return _sources.polledSources(winner.episodeUrl, sourceId: winner.sourceId);
  }

  /// The source that last resolved [zmEpisodeUrl], if any this session.
  String? resolvedSourceId(String zmEpisodeUrl, {String category = 'sub'}) =>
      _winners[_winKey(zmEpisodeUrl, category)]?.sourceId;

  /// Drop the cached winner for [zmEpisodeUrl] so the next
  /// [resolveForPlayback] re-sweeps sources instead of reusing the failed one.
  ///
  /// Also clears over-budget cooldowns: an episode tap / Retry is the viewer
  /// asking to try again, so a source that timed out on the previous attempt
  /// must be eligible. Background sweeps keep the cooldown until this runs.
  void invalidateWinner(String zmEpisodeUrl) {
    // Also drops a remembered "nothing has this episode": Retry and the
    // player's own source-switch both come through here, and they must get a
    // real sweep rather than the cached no.
    //
    // EVERY category: the keys carry one now, and a caller retrying an episode
    // means "forget what you know about it", not "forget the sub cut".
    bool mine(String k) => k == zmEpisodeUrl || k.startsWith('$zmEpisodeUrl|');
    // BOTH maps, independently. A sweep that found nothing leaves a _noSource
    // entry and no winner at all, so walking _winners alone would clear
    // nothing and Retry would keep answering from the remembered no.
    final winners = _winners.keys.where(mine).toList();
    final misses = _noSource.keys.where(mine).toList();
    for (final k in winners) {
      _winners.remove(k);
    }
    for (final k in misses) {
      _noSource.remove(k);
    }
    for (final k in _unplayable.keys.where(mine).toList()) {
      _unplayable.remove(k);
    }
    for (final k in _nuvioLive.keys.where(mine).toList()) {
      _nuvioLive.remove(k);
    }
    final clearedBudget = _overBudget.isNotEmpty;
    if (clearedBudget) _overBudget.clear();
    if (winners.isNotEmpty || misses.isNotEmpty || clearedBudget) {
      debugPrint(
        '[playback] invalidateWinner · $zmEpisodeUrl '
        '(${winners.length} winner(s), ${misses.length} miss(es)'
        '${clearedBudget ? ', over-budget cleared' : ''})',
      );
    }
  }

  /// Drop every cached winner for [c] — the whole show, not one episode.
  ///
  /// Changing a title's source has to come through here. [_winners] is keyed
  /// per EPISODE and [sources] short-circuits on it without consulting the
  /// pin, so switching source left every episode still resolving through the
  /// source that played last: press play and you got the old source's stream.
  /// It cleared itself on restart, which is the only reason it looked
  /// intermittent rather than broken.
  void invalidateShow(ZCanonical c) {
    final prefix = '${ZmodeIds.showUrl(c)}/ep/';
    // Each map walked on its own. A show whose sweep found nothing has a
    // _noSource entry and no winner, so keying the loop off _winners would
    // leave the remembered "no source" in place and the new source would
    // never get asked.
    final winners = _winners.keys.where((k) => k.startsWith(prefix)).toList();
    final misses = _noSource.keys.where((k) => k.startsWith(prefix)).toList();
    // An in-flight resolve was started for the OLD source; letting it settle
    // would write that source straight back into _winners.
    final flights = _inFlight.keys.where((k) => k.startsWith(prefix)).toList();
    for (final k in winners) {
      _winners.remove(k);
    }
    for (final k in misses) {
      _noSource.remove(k);
    }
    for (final k in flights) {
      _inFlight.remove(k);
    }
    for (final k in _nuvioLive.keys.where((k) => k.startsWith(prefix)).toList()) {
      _nuvioLive.remove(k);
    }
    // Source switch / CF solve — same "try again" intent as an episode tap.
    final clearedBudget = _overBudget.isNotEmpty;
    if (clearedBudget) _overBudget.clear();
    if (winners.isNotEmpty ||
        misses.isNotEmpty ||
        flights.isNotEmpty ||
        clearedBudget) {
      debugPrint(
        '[playback] invalidateShow · $prefix '
        '(${winners.length} winner(s), ${misses.length} miss(es)'
        '${clearedBudget ? ', over-budget cleared' : ''})',
      );
    }
  }

  /// n-th entry in [eps] (1-based), same positional rule as detail playback.
  static Episode? _episodeAtIndex(List<Episode> eps, int n) {
    final i = n - 1;
    if (i < 0 || i >= eps.length) return null;
    return eps[i];
  }

  /// Answered over a method channel by native code, rather than by the JS
  /// runtime on this isolate — which decides whether a probe can run alongside
  /// its neighbours or has to wait its turn.
  static bool _isNativeSource(String id) =>
      id.startsWith('cs:') ||
      id.startsWith('ani:') ||
      id.startsWith('mihon:') ||
      id.startsWith('lnr:');

  /// Every source [probeEach] is going to ask, in the order it will ask them.
  ///
  /// Exposed so a list can show the whole queue up front — a row appearing out
  /// of nowhere reads as a stall, whereas a pending row turning into an answer
  /// reads as progress, and the count tells you how much is left.
  List<({String id, String name})> candidatesForEpisode(String zmEpisodeUrl) {
    final p = ZmodeIds.parseEpisode(zmEpisodeUrl);
    if (p == null) return const [];
    return [
      for (final id in _orderedCandidates(p.show))
        (id: id, name: _sources.displayName(id)),
    ];
  }

  /// One candidate's verdict, as [probeEach] reports it.
  ///
  /// [streams] non-empty means this source can play the episode right now.
  /// [checking] is true for the row emitted BEFORE the work starts, so a list
  /// can show which source is being asked rather than a bare spinner.
  /// Bounded by TIME, not by a count of sources.
  ///
  /// Counting was the wrong dial. Measured on device, most candidates answer
  /// in 0-1ms — they have a remembered miss for this title and cost nothing to
  /// ask. Capping at twelve *sources* therefore spent the whole allowance on
  /// free questions and stopped before the interesting ones, so the viewer had
  /// to keep pressing "Keep checking" to get through a list that would have
  /// finished on its own in seconds.
  ///
  /// [wallClock] bounds the pass instead, which is what actually protects
  /// someone with a hundred sources: cheap ones stay free, and only genuinely
  /// slow ones eat the budget. [skip] lets a caller resume past a stop.
  ///
  /// Each candidate is a real scrape, and JS providers run on this isolate —
  /// so the yield between them is not politeness, it is the only chance the UI
  /// gets to draw the answer that just landed.
  Stream<SourceProbe> probeEach(
    String zmEpisodeUrl, {
    Duration wallClock = const Duration(seconds: 20),
    Set<String> skip = const {},
  }) {
    final out = StreamController<SourceProbe>();
    final clock = Stopwatch()..start();
    var stopped = false;
    bool full() => stopped || out.isClosed || clock.elapsed > wallClock;

    Future<void> run() async {
      final p = ZmodeIds.parseEpisode(zmEpisodeUrl);
      if (p == null) return;
      final t = await _titleLookup(p.show);
      final all = _orderedCandidates(
        p.show,
      ).where((id) => !skip.contains(id)).toList();
      debugPrint(
        '[probe] ── pass start · ${all.length} to ask · '
        'up to ${wallClock.inSeconds}s',
      );

      /// True when this one blew its budget — the JS lane uses that to stop.
      Future<bool> probeOne(String sourceId) async {
        if (full()) return false;
        final name = _sources.displayName(sourceId);
        if (CfSolveNeeded.sourceFlagged(sourceId) ||
            _health.isSkippable(sourceId) ||
            _recentlyOverBudget(sourceId)) {
          if (!out.isClosed) {
            out.add(SourceProbe(sourceId: sourceId, name: name, skipped: true));
          }
          return false;
        }
        // Re-checked here, not just on entry: several probes are in flight at
        // once, and a hit landing while this one was queued means it is no
        // longer wanted.
        if (full()) return false;
        if (!out.isClosed) {
          out.add(SourceProbe(sourceId: sourceId, name: name, checking: true));
        }
        Episode? srcEp;
        SourceMatch? match;
        // Timed and logged per source: without this the probe was invisible in
        // a device log — a ten-second stall showed up as a gap between two
        // unrelated lines, with nothing saying who was being waited on.
        final sw = Stopwatch()..start();
        var how = 'no';
        try {
          // Passive: a survey must never pop the blocking Cloudflare WebView.
          // One challenged source did exactly that and stalled the app for
          // twelve seconds — after its own probe had already been abandoned.
          // Challenged sources are recorded via CfSolveNeeded instead, so the
          // solve can still be offered when the viewer actually picks one.
          (match, srcEp) = await _passively(
            () => _hasEpisode(p, sourceId, t),
          ).timeout(probeBudget);
          how = srcEp != null ? 'HAS' : 'no';
        } on TimeoutException {
          _overBudget[sourceId] = DateTime.now();
          how = 'timeout';
        } catch (e) {
          how = 'error: $e';
        }
        debugPrint('[probe] $sourceId → $how (${sw.elapsedMilliseconds}ms)');
        final timedOut = how == 'timeout';
        if (!out.isClosed) {
          out.add(
            SourceProbe(
              sourceId: sourceId,
              name: name,
              episodeUrl: srcEp?.url,
              match: match,
            ),
          );
        }
        return timedOut;
      }

      // TWO LANES, because the sources are not alike.
      //
      // CloudStream, Aniyomi and Mihon answer over a method channel — the work
      // happens on a native thread pool, so several at once cost this isolate
      // nothing but the replies. Those go in parallel, a few at a time.
      //
      // JS providers run in flutter_js ON this isolate, and calls to it are
      // deliberately serialized (running them concurrently is what used to
      // SIGABRT the runtime). Those stay one at a time — "parallel" there
      // would not be faster, it would be a crash.
      //
      // The two lanes run together, so a slow JS provider no longer holds up
      // twenty native ones behind it.
      final native = <String>[];
      final js = <String>[];
      for (final id in all) {
        (_isNativeSource(id) ? native : js).add(id);
      }

      // Workers pulling from a shared queue, NOT batches of five: a batch is
      // only as fast as its slowest member, so one source sitting on its whole
      // budget stalled four others that had already answered. A worker that
      // finishes takes the next id immediately.
      var next = 0;
      Future<void> nativeWorker() async {
        while (!full()) {
          if (next >= native.length) return;
          final id = native[next++];
          await probeOne(id);
          await Future<void>.delayed(Duration.zero);
        }
      }

      Future<void> nativeLane() =>
          Future.wait([for (var i = 0; i < 5; i++) nativeWorker()]);

      Future<void> jsLane() async {
        for (final id in js) {
          if (full()) return;
          final timedOut = await probeOne(id);
          // ONE timeout ends this lane for the pass.
          //
          // `.timeout()` abandons the WAIT, not the work: a JS call that blew
          // its budget is still running on the shared runtime, so the next JS
          // probe queues behind it and burns its own budget waiting for a
          // runtime that is still busy. Measured on device: animekai timed out
          // at 5.001s and hianime timed out at 5.001s immediately after —
          // ten seconds to learn nothing, from a source that had answered in
          // 620ms earlier in the same session.
          //
          // The remaining JS sources are left UNASKED rather than reported as
          // misses, and "Keep checking" retries them once the runtime is free.
          if (timedOut) {
            debugPrint(
              '[probe] JS lane stopped — runtime busy after $id timed out',
            );
            return;
          }
          await Future<void>.delayed(Duration.zero);
        }
      }

      await Future.wait([nativeLane(), jsLane()]);
    }

    out.onCancel = () => stopped = true;
    unawaited(
      run().whenComplete(() {
        if (!out.isClosed) out.close();
      }),
    );
    return out.stream;
  }

  /// Streams for [zmEpisodeUrl] from EXACTLY [sourceId] — no sweep, no
  /// remembered winner.
  ///
  /// For callers that already know which source they mean. Downloading is the
  /// one that matters: the record stores the source the user was looking at,
  /// asked for it by name, and got whichever source last PLAYED the episode
  /// instead, because the name was dropped on the way through. Returns an
  /// empty list when that source doesn't have it, rather than quietly
  /// substituting another — a download from a source you didn't choose is the
  /// bug, not the fallback.
  Future<List<VideoSource>> sourcesFrom(
    String zmEpisodeUrl,
    String sourceId, {
    bool fast = false,
    String category = 'sub',
  }) async {
    final p = ZmodeIds.parseEpisode(zmEpisodeUrl);
    if (p == null) return const [];
    if (_isNuvioId(sourceId)) {
      final nuvio = _effectiveNuvio;
      if (nuvio == null || !_isNuvioTargetEnabled(nuvio, sourceId)) {
        return const [];
      }
      final query = await _resolveNuvioQuery(p.show, p.episode);
      if (query == null) return const [];
      return nuvio.fetchStreamsForTmdb(
        query,
        specificScraperUid: _nuvioScraperUid(sourceId),
        specificRepoId: _nuvioRepoId(sourceId),
      );
    }
    final t = await _titleLookup(p.show);
    final (match, ep) = await _hasEpisode(p, sourceId, t, category: category);
    if (match == null || ep == null) {
      debugPrint('[playback] sourcesFrom · $sourceId has no ep ${p.episode}');
      return const [];
    }
    return _sources.sources(ep.url, sourceId: match.sourceId, fast: fast);
  }

  /// Warms Continue Watching from the source already remembered for this
  /// title, without starting an Auto Resolve sweep.
  ///
  /// A background prewarm is speculative work: if the remembered source no
  /// longer has the episode, leave playback to handle that after a real tap.
  /// Contacting fallback sources here makes merely opening Home run provider
  /// searches the viewer never requested.
  Future<List<VideoSource>> prewarmRememberedSource(
    String zmEpisodeUrl, {
    String category = 'sub',
  }) async {
    final parsed = ZmodeIds.parseEpisode(zmEpisodeUrl);
    if (parsed == null) return const [];
    final remembered = _store.bestFor(parsed.show);
    if (remembered == null) return const [];
    final title = await _titleLookup(parsed.show);
    await _hasEpisode(parsed, remembered.sourceId, title, category: category);
    return const [];
  }

  /// [body] with the blocking Cloudflare solver disabled, when the JS provider
  /// manager is available to disable it. A no-op otherwise (tests, TV boot)
  /// rather than a hard dependency — suppression is an optimisation, never a
  /// correctness gate.
  Future<T> _passively<T>(Future<T> Function() body) =>
      sl.isRegistered<ProviderManager>()
      ? sl<ProviderManager>().asPassiveSweep(body)
      : body();

  /// Does [sourceId] LIST this episode? Deliberately stops there.
  ///
  /// The expensive half of resolving a source is the streams: server
  /// enumeration, the extractor round-trips, the host that answers in its own
  /// time. Measured on device, that turned a single probe into three to
  /// thirteen seconds — for a list whose only question is "who has it".
  ///
  /// So this asks the title and the episode list and stops. The answer is
  /// slightly optimistic — a source can list an episode and still have no
  /// working server — but that is the failure the player already handles with
  /// failover and an honest message, and it is worth trading for a list that
  /// answers in well under a second per source.
  Future<({SourceMatch? match, Episode? ep})> _probeNuvioEpisode(
    ({ZCanonical show, int episode}) p,
    String sourceId,
    ({String title, String? alt, int? malId}) t,
  ) async {
    final nuvio = _effectiveNuvio;
    if (nuvio == null || !_isNuvioTargetEnabled(nuvio, sourceId)) {
      return (match: null, ep: null);
    }
    final query = await _resolveNuvioQuery(p.show, p.episode);
    if (query == null) return (match: null, ep: null);
    final ref = NuvioProvider.buildNuvioEpisodeRef(
      tmdbId: query.tmdbId,
      mediaType: query.mediaType,
      season: query.season,
      episode: query.episode,
    );
    return (
      match: SourceMatch(
        sourceId: sourceId,
        showUrl: ref,
        showId: query.tmdbId,
        showTitle: t.title,
        pinned: false,
      ),
      ep: Episode(id: '${p.episode}', title: t.title, url: ref),
    );
  }

  Future<(SourceMatch?, Episode?)> _hasEpisode(
    ({ZCanonical show, int episode}) p,
    String sourceId,
    ({String title, String? alt, int? malId}) t, {
    String category = 'sub',
  }) async {
    if (_isNuvioId(sourceId)) {
      final probed = await _probeNuvioEpisode(p, sourceId, t);
      return (probed.match, probed.ep);
    }
    final match = await _matcher.matchOn(
      p.show,
      sourceId,
      title: t.title,
      altTitle: t.alt,
      malId: t.malId,
    );
    if (match == null) return (null, null);
    final eps = await _sources.episodes(
      match.showUrl,
      sourceId: match.sourceId,
      category: category,
    );
    return (match, _episodeAtIndex(eps, p.episode));
  }

  /// Make [sourceId]'s already-probed result the one playback uses, so opening
  /// the player after a pick doesn't re-resolve anything.
  /// The winner cache holds only (episode url, source id), so a probe that
  /// stopped short of the streams is enough — the player resolves them for the
  /// one source that was picked, which is the work that had to happen anyway.
  Future<void> useProbed(String zmEpisodeUrl, SourceProbe probe) async {
    final url = probe.episodeUrl;
    final m = probe.match;
    if (url == null || m == null) return;
    _noSource.remove(zmEpisodeUrl);
    _winners[zmEpisodeUrl] = (episodeUrl: url, sourceId: m.sourceId, match: m);
    final p = ZmodeIds.parseEpisode(zmEpisodeUrl);
    if (p != null && !m.pinned) {
      await _store.rememberLastPlayed(p.show, m.sourceId);
      await _scores?.bump(m.sourceId);
    }
  }

  /// One candidate's whole attempt — title match, episode list, streams — as a
  /// single future, so [perSourceBudget] can cap all three together. Null when
  /// this source simply doesn't have the title or the episode; it throws only
  /// when the source itself failed.
  Future<_Attempt?> _tryCandidate(
    ({ZCanonical show, int episode}) p,
    String sourceId,
    ({String title, String? alt, int? malId}) t, {
    required bool fast,
    required void Function() onTitleMatch,
    required void Function(SweepReason) onMiss,
    String category = 'sub',
    Future<NuvioTmdbQuery?> Function()? resolveNuvioQuery,
    CancelToken? nuvioCancelToken,
  }) async {
    if (_isNuvioId(sourceId)) {
      final nuvio = _effectiveNuvio;
      if (nuvio == null || !_isNuvioTargetEnabled(nuvio, sourceId)) {
        onMiss(SweepReason.failed);
        return null;
      }
      final query =
          await (resolveNuvioQuery?.call() ??
              _resolveNuvioQuery(p.show, p.episode));
      if (query == null || (nuvioCancelToken?.isCancelled ?? false)) {
        onMiss(SweepReason.noTitleMatch);
        return null;
      }
      final streams = await nuvio.fetchStreamsForTmdb(
        query,
        cancelToken: nuvioCancelToken,
        specificScraperUid: _nuvioScraperUid(sourceId),
        specificRepoId: _nuvioRepoId(sourceId),
      );
      if (streams.isEmpty) {
        onMiss(SweepReason.noStreams);
        return null;
      }
      final ref = NuvioProvider.buildNuvioEpisodeRef(
        tmdbId: query.tmdbId,
        mediaType: query.mediaType,
        season: query.season,
        episode: query.episode,
      );
      onTitleMatch();
      return _Attempt(
        match: SourceMatch(
          sourceId: sourceId,
          showUrl: ref,
          showId: query.tmdbId,
          showTitle: t.title,
          pinned: _matcher.pinnedSource(p.show) == sourceId,
        ),
        episodeUrl: ref,
        streams: streams,
      );
    }

    final match = await _matcher.matchOn(
      p.show,
      sourceId,
      title: t.title,
      altTitle: t.alt,
      malId: t.malId,
    );
    if (match == null) {
      debugPrint('[playback] _resolve · $sourceId → no title match');
      onMiss(SweepReason.noTitleMatch);
      return null;
    }
    onTitleMatch();

    final srcEp = _episodeAtIndex(
      await _sources.episodes(
        match.showUrl,
        sourceId: match.sourceId,
        category: category,
      ),
      p.episode,
    );
    if (srcEp == null) {
      debugPrint(
        '[playback] _resolve · $sourceId → episode ${p.episode} not found',
      );
      onMiss(SweepReason.episodeMissing);
      return null;
    }

    final streams = await _sources.sources(
      srcEp.url,
      sourceId: match.sourceId,
      fast: fast,
    );
    if (streams.isEmpty) {
      debugPrint(
        '[playback] _resolve · $sourceId → 0 streams for ep ${p.episode}',
      );
      onMiss(SweepReason.noStreams);
      return null;
    }
    return _Attempt(match: match, episodeUrl: srcEp.url, streams: streams);
  }

  String? _rememberedPlaybackSource(ZCanonical c, List<String> ordered) {
    if (ordered.isEmpty ||
        (c.kind == ZKind.manga || c.kind == ZKind.novel) ||
        _matcher.sourceForTitle(c) != null) {
      return null;
    }
    final last = _store.lastPlayed(c);
    if (last == null || ordered.first != last) return null;
    if (_isNuvioId(last)) return last;
    final match = _store.get(c, last);
    return match != null && match.showUrl.isNotEmpty ? last : null;
  }

  /// Try the remembered source without starting unrelated provider requests.
  Iterable<List<String>> _candidateWaves(
    List<String> ordered, {
    bool firstAlone = false,
  }) sync* {
    var start = 0;
    if (firstAlone && ordered.isNotEmpty) {
      yield [ordered.first];
      start = 1;
    }
    for (; start < ordered.length; start += sweepWaveSize) {
      yield ordered.skip(start).take(sweepWaveSize).toList();
    }
  }

  List<String> _orderedCandidates(ZCanonical c) {
    final all = _candidates(c.kind);
    if (all.isEmpty) return const [];

    final ids = all.map((s) => s.id).toList();
    final pinned = _matcher.pinnedSource(c);
    final last = _store.lastPlayed(c);
    final preferred = _prefs.get(c.kind);

    int rank(String id) {
      if (id == pinned) return 0;
      if (id == last) return 1;
      if (id == preferred) return 2;
      return 3 + _healthRank(id);
    }

    // Position in the incoming list IS the user's Source Priority order (see
    // `orderedCandidates` in zmode_module). Dart's List.sort is only stable
    // below 32 elements — past that it switches to quicksort — and a real
    // library has more candidates than that, so ranking without an explicit
    // positional tiebreak silently scrambled the priority the user set.
    final position = {for (var i = 0; i < ids.length; i++) ids[i]: i};
    final sorted = ids.toList()
      ..sort((a, b) {
        final byRank = rank(a).compareTo(rank(b));
        return byRank != 0 ? byRank : position[a]!.compareTo(position[b]!);
      });
    // Bounded by the SAME number the Source Priority screen shows. It used to
    // cap only the title-match sweep, so "Try the top 3 sources" still asked
    // all 32 here — the setting meant one thing on that screen and another in
    // the player, which makes it not a setting.
    //
    // A pinned source and the last one that played rank 0 and 1 above, so the
    // sources most likely to work are inside any cap, however small.
    //
    // The cost, deliberately taken: set it low and if those few serve dead
    // links the episode does not play, even though a source further down
    // would have. The failure sheet says only the top sources were checked,
    // and the slider is the fix. A hidden floor here would put the lie back.
    return sorted.take(_sweepCap(c.kind)).toList();
  }

  /// How many sources a sweep may walk, from the user's Source Priority
  /// setting. Falls back to the whole list where that store is not registered
  /// — several tests build this resolver without DI, and bounding them to a
  /// number they never set would change what they are testing.
  int _sweepCap(ZKind kind) => sl.isRegistered<SourceOrderPrefs>()
      ? sl<SourceOrderPrefs>().cap(kind)
      : 1 << 30;

  int _healthRank(String id) => switch (_health.statusOf(id)) {
    SourceHealth.ok => 0,
    SourceHealth.slow => 1,
    SourceHealth.dead => 2,
  };
}

/// One candidate's successful attempt, before it is promoted to the sweep's
/// answer. Separate from [ResolvedPlayback] because it carries only what the
/// candidate itself produced — the show/episode are the sweep's to add.
class _Attempt {
  const _Attempt({
    required this.match,
    required this.episodeUrl,
    required this.streams,
  });
  final SourceMatch match;
  final String episodeUrl;
  final List<VideoSource> streams;
}

/// One source's answer while [PlaybackResolver.probeEach] walks the list.
class SourceProbe {
  const SourceProbe({
    required this.sourceId,
    required this.name,
    this.pending = false,
    this.checking = false,
    this.skipped = false,
    this.episodeUrl,
    this.match,
  });

  final String sourceId;
  final String name;

  /// Queued but not reached yet. Never emitted by [PlaybackResolver.probeEach]
  /// — the sheet seeds its list with these from [candidatesForEpisode] so the
  /// whole queue is visible from the first frame.
  final bool pending;

  /// Emitted before the work starts, so the row can show what's happening.
  final bool checking;

  /// Never asked: Cloudflare-blocked, marked unhealthy, or over budget too
  /// recently. Reported rather than hidden — "not asked" is not "hasn't got it".
  final bool skipped;

  final String? episodeUrl;
  final SourceMatch? match;

  /// This source lists the episode. Not a promise that it will play — see
  /// [PlaybackResolver._hasEpisode] for why the check stops there.
  bool get hasEpisode => episodeUrl != null;
}
