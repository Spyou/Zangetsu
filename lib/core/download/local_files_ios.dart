import 'package:flutter/services.dart';

import '../mode/content_mode.dart';
import 'download_prefs.dart';
import 'local_videos.dart';

const _device = MethodChannel('com.spyou.watch_app/device');

/// Asks for a folder in Files. Null when the user backed out.
Future<Uri?> pickFolderIos() async {
  final folder = await _device.invokeMethod<String>('pickFolder');
  return folder == null ? null : Uri.parse(folder);
}

/// The path to play [uri] from. A video in Photos has none of its own, and one
/// in iCloud has to be fetched first.
Future<String> playableVideoIos(String uri) async =>
    (await _device.invokeMethod<String>('playableVideo', {'uri': uri}))!;

/// An iPhone has no list of every video on it: there is Photos, which asks
/// like Android does, and a folder the user picks in Files.
class IosVideoLibrary extends LocalVideoLibrary {
  IosVideoLibrary({
    required super.downloaded,
    required DownloadPrefs prefs,
    Future<Uri?> Function() pick = pickFolderIos,
  }) : _prefs = prefs,
       _pick = pick,
       super(
         query: () =>
             _device.invokeMethod('localVideos', {'folder': _folderOf(prefs)}),
         access: _photosAccess,
       );

  final DownloadPrefs _prefs;
  final Future<Uri?> Function() _pick;

  static String? _folderOf(DownloadPrefs prefs) =>
      prefs.bookFolder(ContentMode.anime.name);

  @override
  bool get picksFolder => true;

  @override
  String? get folder => _folderOf(_prefs);

  @override
  Future<bool> chooseFolder() async {
    final uri = await _pick();
    if (uri == null) return false;
    await _prefs.setBookFolder(ContentMode.anime.name, uri.toString());
    return true;
  }

  static Future<LocalVideoAccess> _photosAccess({required bool ask}) async =>
      LocalVideoAccess.values.byName(
        (await _device.invokeMethod<String>('photosAccess', {'ask': ask}))!,
      );
}
