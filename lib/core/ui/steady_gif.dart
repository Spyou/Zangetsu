import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// A [ResizeImage] that plays GIFs without wasted redraws.
///
/// Flutter asks for a screen redraw as soon as the next GIF frame is decoded,
/// finds it is too early, and asks again when it is due. Every GIF frame then
/// draws the whole screen twice. Handing the frame over when it is due plays
/// the same GIF at the same speed with half the drawing.
class SteadyGifImage extends ResizeImage {
  const SteadyGifImage(
    super.imageProvider, {
    super.width,
    super.height,
    super.policy,
  });

  @override
  ImageStreamCompleter loadImage(
    ResizeImageKey key,
    ImageDecoderCallback decode,
  ) => super.loadImage(key, (buffer, {getTargetSize}) async {
    final codec = await decode(buffer, getTargetSize: getTargetSize);
    return codec.frameCount > 1 ? SteadyGifCodec(codec) : codec;
  });
}

@visibleForTesting
class SteadyGifCodec implements ui.Codec {
  SteadyGifCodec(this._codec);

  final ui.Codec _codec;

  /// How long the frame on screen stays up.
  Duration _hold = Duration.zero;
  Future<ui.FrameInfo>? _pending;

  @override
  int get frameCount => _codec.frameCount;

  @override
  int get repetitionCount => _codec.repetitionCount;

  /// Asking again while a frame is on its way returns that same frame, so a
  /// picture that is hidden and shown again never skips one.
  @override
  Future<ui.FrameInfo> getNextFrame() =>
      _pending ??= _next().whenComplete(() => _pending = null);

  Future<ui.FrameInfo> _next() async {
    final due = Future<void>.delayed(_hold);
    final frame = await _codec.getNextFrame();
    await due;
    _hold = frame.duration;
    return frame;
  }

  @override
  void dispose() => _codec.dispose();
}
