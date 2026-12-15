import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive/hive.dart';

typedef TorboxStreamFilters = ({
  String streamSortMode,
  String minQuality,
  int maxResults,
  String dolbyVisionFilter,
  String hdrFilter,
  String codecFilter,
});

class TorboxPrefs {
  TorboxPrefs(this._box, [this._storage = const FlutterSecureStorage()]);

  static const boxName = 'torbox_prefs';
  static const _keyName = 'torbox_instant_api_key';

  final Box<dynamic> _box;
  final FlutterSecureStorage _storage;
  String? _apiKey;

  String? get apiKey => _apiKey;
  bool get enabled => _box.get('enabled') == true;
  bool get excludeUncachedP2p => _box.get('excludeUncachedP2p') == true;
  int get prepareLinksLimit {
    final value = _box.get('prepareLinksLimit', defaultValue: 1);
    return value is int ? value.clamp(0, 3) : 1;
  }

  static const _sortModes = ['default', 'quality', 'size_desc', 'size_asc'];
  static const _qualities = ['any', '720p', '1080p', '2160p'];
  static const _limits = [0, 5, 10, 20];
  static const _rangeFilters = ['any', 'exclude', 'prefer', 'only'];
  static const _codecFilters = ['any', 'hevc', 'avc', 'av1'];

  String get streamSortMode => _filterValue('streamSortMode', _sortModes);
  String get minQuality => _filterValue('minQuality', _qualities);
  int get maxResults => _filterValue('maxResults', _limits);
  String get dolbyVisionFilter =>
      _filterValue('dolbyVisionFilter', _rangeFilters);
  String get hdrFilter => _filterValue('hdrFilter', _rangeFilters);
  String get codecFilter => _filterValue('codecFilter', _codecFilters);

  TorboxStreamFilters get streamFilters => (
    streamSortMode: streamSortMode,
    minQuality: minQuality,
    maxResults: maxResults,
    dolbyVisionFilter: dolbyVisionFilter,
    hdrFilter: hdrFilter,
    codecFilter: codecFilter,
  );

  Future<void> setStreamSortMode(String value) =>
      _setFilter('streamSortMode', value, _sortModes);
  Future<void> setMinQuality(String value) =>
      _setFilter('minQuality', value, _qualities);
  Future<void> setMaxResults(int value) =>
      _setFilter('maxResults', value, _limits);
  Future<void> setDolbyVisionFilter(String value) =>
      _setFilter('dolbyVisionFilter', value, _rangeFilters);
  Future<void> setHdrFilter(String value) =>
      _setFilter('hdrFilter', value, _rangeFilters);
  Future<void> setCodecFilter(String value) =>
      _setFilter('codecFilter', value, _codecFilters);

  T _filterValue<T>(String key, List<T> options) {
    final value = _box.get(key);
    return value is T && options.contains(value) ? value : options.first;
  }

  Future<void> _setFilter<T>(String key, T value, List<T> options) =>
      _box.put(key, options.contains(value) ? value : options.first);

  static const _nameTemplateKey = 'streamNameTemplate';
  static const _descriptionTemplateKey = 'streamDescriptionTemplate';

  String get streamNameTemplate => _box.get(_nameTemplateKey) as String? ?? '';
  String get streamDescriptionTemplate =>
      _box.get(_descriptionTemplateKey) as String? ?? '';

  Future<void> setStreamNameTemplate(String value) =>
      _box.put(_nameTemplateKey, value);
  Future<void> setStreamDescriptionTemplate(String value) =>
      _box.put(_descriptionTemplateKey, value);
  Future<void> resetFormattingTemplates() =>
      _box.putAll({_nameTemplateKey: '', _descriptionTemplateKey: ''});

  Future<void> load() async {
    try {
      _apiKey = await _storage.read(key: _keyName);
    } on Exception {
      // Keep the persisted P2P guard active if secure storage is unavailable.
      _apiKey = null;
    }
  }

  Future<void> connect(String key) async {
    await _storage.write(key: _keyName, value: key);
    _apiKey = key;
    await setEnabled(true);
  }

  Future<void> disconnect() async {
    await _storage.delete(key: _keyName);
    _apiKey = null;
    await setEnabled(false);
  }

  Future<void> setEnabled(bool value) => _box.put('enabled', value);
  Future<void> setExcludeUncachedP2p(bool value) =>
      _box.put('excludeUncachedP2p', value);
  Future<void> setPrepareLinksLimit(int value) =>
      _box.put('prepareLinksLimit', value.clamp(0, 3));
}
