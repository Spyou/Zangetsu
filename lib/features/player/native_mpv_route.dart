import 'dart:io';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/playback/playback_prefs.dart';

/// On an Android phone the built-in "mpv" choice (an empty player id) runs in the native
/// player screen with the mpv engine, so routing treats it like the Android player.
/// iOS and TV keep the Flutter mpv player. Use on a stored choice or an override.
bool isNativeMpvChoice(String package) =>
    package.isEmpty && Platform.isAndroid && !sl<AppMode>().isTv;

/// [package] as the routing code should see it: mpv on an Android phone becomes the
/// native screen's id, everything else is unchanged.
String routedPlayer(String package) =>
    isNativeMpvChoice(package) ? PlaybackPrefs.androidPlayerId : package;
