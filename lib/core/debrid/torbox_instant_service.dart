import '../logging/app_logger.dart';
import 'torbox_api_client.dart';
import 'torbox_file_selector.dart';
import 'torbox_prefs.dart';

enum TorboxAvailability { cached, uncached, unknown }

enum TorboxResolutionState { resolved, notCached, authError, networkError }

typedef TorboxResolution = ({TorboxResolutionState state, String? url});
typedef TorboxStream = ({
  String hash,
  int? fileIndex,
  String? filenameHint,
  int? season,
  int? episode,
});

class TorboxPreparation {
  bool _cancelled = false;

  void cancel() => _cancelled = true;
}

class _ResolutionFlight {
  bool foreground = false;
  final preparations = <TorboxPreparation>{};
  late final Future<TorboxResolution> result;

  bool get wanted => foreground || preparations.any((job) => !job._cancelled);
}

class TorboxInstantService {
  TorboxInstantService(
    this.prefs, {
    TorboxApiClient? api,
    DateTime Function()? now,
  }) : api = api ?? TorboxApiClient(),
       _now = now ?? DateTime.now;

  final TorboxPrefs prefs;
  final TorboxApiClient api;
  final DateTime Function() _now;
  TorboxAccount? account;

  static const availabilityTtl = Duration(minutes: 5);
  static const linkTtl = Duration(minutes: 15);

  final _availability =
      <String, ({DateTime expires, TorboxAvailability state})>{};
  final _links = <TorboxStream, ({DateTime expires, String url})>{};
  final _inFlight = <TorboxStream, _ResolutionFlight>{};
  int _generation = 0;

  (int, bool, bool, TorboxStreamFilters) get playbackRevision =>
      (_generation, isReady, blocksP2p, prefs.streamFilters);

  bool get isConnected => prefs.apiKey != null;
  bool get isReady => prefs.enabled && isConnected;
  bool get blocksP2p => prefs.enabled && prefs.excludeUncachedP2p;

  bool allowsTorrent({
    required bool allowP2p,
    required TorboxAvailability availability,
  }) =>
      (isReady && availability == TorboxAvailability.cached) ||
      (allowP2p && !blocksP2p);

  Future<bool> connect(String input) async {
    final key = input.trim();
    if (key.isEmpty) return false;
    final validated = await api.validateApiKey(key);
    if (validated == null) return false;
    await prefs.connect(key);
    _clear();
    account = validated;
    return true;
  }

  Future<bool> testConnection() async {
    final key = prefs.apiKey;
    if (key == null) return false;
    final validated = await api.validateApiKey(key);
    if (key != prefs.apiKey) return false;
    account = validated;
    return validated != null;
  }

  Future<void> disconnect() async {
    await prefs.disconnect();
    _clear();
    account = null;
  }

  void _clear() {
    _generation++;
    _availability.clear();
    _links.clear();
    _inFlight.clear();
  }

  TorboxAvailability availabilityFor(String? hash) {
    if (!isReady) return TorboxAvailability.unknown;
    final entry = _availability[normalizeTorboxHash(hash)];
    return entry != null && entry.expires.isAfter(_now())
        ? entry.state
        : TorboxAvailability.unknown;
  }

  Future<Map<String, TorboxAvailability>> checkAvailability(
    Iterable<String?> hashes,
  ) async {
    final normalized = hashes
        .map(normalizeTorboxHash)
        .whereType<String>()
        .toSet();
    final missing = normalized
        .where((hash) => availabilityFor(hash) == TorboxAvailability.unknown)
        .toList();
    final key = prefs.apiKey;
    final generation = _generation;
    if (isReady && key != null && missing.isNotEmpty) {
      try {
        final cached = await api.checkCached(key, missing);
        if (generation == _generation && key == prefs.apiKey && isReady) {
          final now = _now();
          _availability.removeWhere((_, entry) => !entry.expires.isAfter(now));
          for (final hash in missing) {
            _availability[hash] = (
              expires: now.add(availabilityTtl),
              state: cached.contains(hash)
                  ? TorboxAvailability.cached
                  : TorboxAvailability.uncached,
            );
          }
        }
      } on TorboxFailure {
        // Unavailable checks stay unknown so the guard continues to block them.
      }
    }
    return {for (final hash in normalized) hash: availabilityFor(hash)};
  }

  Future<TorboxResolution> resolveStream(
    TorboxStream stream, {
    bool forceRefresh = false,
  }) => _resolve(stream, forceRefresh: forceRefresh);

  Future<TorboxResolution> _resolve(
    TorboxStream stream, {
    bool forceRefresh = false,
    TorboxPreparation? preparation,
  }) async {
    final key = prefs.apiKey;
    final hash = normalizeTorboxHash(stream.hash);
    if (!isReady || key == null) return _failure(TorboxFailure.authError);
    if (hash == null) return _failure(TorboxFailure.notCached);
    final normalized = (
      hash: hash,
      fileIndex: stream.fileIndex,
      filenameHint: stream.filenameHint,
      season: stream.season,
      episode: stream.episode,
    );
    final now = _now();
    _links.removeWhere((_, link) => !link.expires.isAfter(now));
    if (forceRefresh) _links.remove(normalized);
    final cached = _links[normalized];
    if (cached != null)
      return (state: TorboxResolutionState.resolved, url: cached.url);

    final existing = _inFlight[normalized];
    final flight = existing ?? _ResolutionFlight();
    if (preparation == null) {
      flight.foreground = true;
    } else {
      flight.preparations.add(preparation);
    }
    if (identical(flight, existing)) return flight.result;

    _inFlight[normalized] = flight;
    flight.result = _fetchLink(key, normalized, flight, _generation);
    try {
      return await flight.result;
    } finally {
      if (identical(_inFlight[normalized], flight))
        _inFlight.remove(normalized);
    }
  }

  Future<TorboxResolution> _fetchLink(
    String key,
    TorboxStream stream,
    _ResolutionFlight flight,
    int generation,
  ) async {
    void checkActive() {
      if (generation != _generation || key != prefs.apiKey || !isReady) {
        throw TorboxFailure.authError;
      }
      if (!flight.wanted) throw TorboxFailure.networkError;
    }

    var stage = 'createTorrent';
    try {
      checkActive();
      final torrentId = await api.createTorrent(
        key,
        'magnet:?xt=urn:btih:${stream.hash}',
      );
      checkActive();
      stage = 'getTorrent';
      final files = await api.getTorrent(key, torrentId);
      checkActive();
      stage = 'selectFile';
      final file = selectTorboxFile(
        files,
        fileIndex: stream.fileIndex,
        filenameHint: stream.filenameHint,
        season: stream.season,
        episode: stream.episode,
      );
      if (file == null) throw TorboxFailure.networkError;
      stage = 'requestdl';
      final url = await api.requestDownloadLink(
        key,
        torrentId: torrentId,
        fileId: file.id,
      );
      checkActive();
      _links[stream] = (expires: _now().add(linkTtl), url: url);
      return (state: TorboxResolutionState.resolved, url: url);
    } on TorboxFailure catch (failure) {
      if (flight.wanted) {
        AppLogger.instance.log('[torbox] $stage: $failure', level: 'W');
      }
      if (failure == TorboxFailure.notCached &&
          generation == _generation &&
          isReady) {
        _availability[stream.hash] = (
          expires: _now().add(availabilityTtl),
          state: TorboxAvailability.uncached,
        );
      }
      return _failure(failure);
    }
  }

  Future<void> prepareTopCached(
    Iterable<TorboxStream> streams,
    TorboxPreparation preparation,
  ) async {
    if (preparation._cancelled || !isReady) return;
    await Future.wait([
      for (final stream
          in streams
              .toSet()
              .where(
                (stream) =>
                    availabilityFor(stream.hash) == TorboxAvailability.cached,
              )
              .take(prefs.prepareLinksLimit))
        _resolve(stream, preparation: preparation),
    ]);
  }

  TorboxResolution _failure(TorboxFailure failure) => (
    state: switch (failure) {
      TorboxFailure.notCached => TorboxResolutionState.notCached,
      TorboxFailure.authError => TorboxResolutionState.authError,
      TorboxFailure.networkError => TorboxResolutionState.networkError,
    },
    url: null,
  );
}
