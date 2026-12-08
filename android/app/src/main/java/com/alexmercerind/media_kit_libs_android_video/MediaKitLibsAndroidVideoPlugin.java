package com.alexmercerind.media_kit_libs_android_video;

import androidx.annotation.NonNull;
import io.flutter.embedding.engine.plugins.FlutterPlugin;

/**
 * Stand-in for media_kit's Android libs plugin, which is left out of the build
 * (see build.gradle.kts): video on Android is played by the spyou_mpv plugin and
 * its libmpv. Flutter's generated registrant still names this class, and the real
 * plugin has no Java code of its own (it only carried the native libs).
 */
public class MediaKitLibsAndroidVideoPlugin implements FlutterPlugin {
    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {}

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {}
}
