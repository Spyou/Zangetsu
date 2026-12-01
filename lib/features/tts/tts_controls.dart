import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'system_tts.dart';
import 'tts_cubit.dart';
import 'tts_theme.dart';
import 'voice_picker.dart';

const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

String _speedLabel(double speed) =>
    '${speed == speed.roundToDouble() ? speed.round() : speed}×';

/// The listening controls, docked at the bottom like a music player: a seek
/// bar, playback, speed, sleep timer, voice selection, and pronunciations.
class TtsControls extends StatefulWidget {
  const TtsControls({
    super.key,
    required this.cubit,
    required this.state,
    required this.voice,
    required this.onEditNames,
  });

  final TtsCubit cubit;
  final TtsState state;
  final SystemTts? voice; // null in tests: no audio service there
  final VoidCallback onEditNames;

  @override
  State<TtsControls> createState() => _TtsControlsState();
}

class _TtsControlsState extends State<TtsControls> {
  double? _drag; // slider position while the thumb is held

  TtsCubit get _cubit => widget.cubit;
  TtsState get _state => widget.state;

  String _sleepLabel(BuildContext context) => switch (_state.sleep) {
    TtsSleep.off => context.l10n.sleepTimer,
    TtsSleep.minutes15 => context.l10n.ttsMinutes(15),
    TtsSleep.minutes30 => context.l10n.ttsMinutes(30),
    TtsSleep.endOfChapter => context.l10n.ttsEndOfChapter,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = ttsScheme();
    return Theme(
      data: Theme.of(context).copyWith(colorScheme: scheme),
      child: Builder(builder: (context) => _panel(context, scheme)),
    );
  }

  Widget _panel(BuildContext context, ColorScheme scheme) {
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final count = _cubit.sentenceCount;
    final last = math.max(1, count - 1).toDouble();
    final position = (_drag ?? _state.index.toDouble()).clamp(0.0, last);
    return Material(
      color: scheme.surfaceContainer,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_state.failed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    l10n.ttsVoiceFailedRetry,
                    style: text.bodySmall?.copyWith(color: scheme.error),
                  ),
                ),
              Slider(
                value: position,
                max: last,
                onChanged: count > 1
                    ? (value) => setState(() => _drag = value)
                    : null,
                semanticFormatterCallback: (value) =>
                    '${value.round() + 1} / $count',
                onChangeEnd: (value) {
                  setState(() => _drag = null);
                  _cubit.seekTo(value.round());
                },
              ),
              Text(
                '${count == 0 ? 0 : position.round() + 1} / $count',
                style: text.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton.filledTonal(
                    tooltip: l10n.ttsPreviousSentence,
                    onPressed: _state.index > 0 ? _cubit.previous : null,
                    icon: const Icon(Icons.skip_previous_rounded),
                  ),
                  const SizedBox(width: 16),
                  IconButton.filled(
                    tooltip: _state.playing ? l10n.pause : l10n.play,
                    onPressed: _state.playing ? _cubit.pause : _cubit.play,
                    style: IconButton.styleFrom(
                      fixedSize: const Size(64, 64),
                      iconSize: 32,
                    ),
                    icon: Icon(
                      _state.playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                  ),
                  const SizedBox(width: 16),
                  IconButton.filledTonal(
                    tooltip: l10n.ttsNextSentence,
                    onPressed: _state.index + 1 < count ? _cubit.next : null,
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  PopupMenuButton<double>(
                    tooltip: l10n.ttsPlaybackSpeed,
                    initialValue: _state.speed,
                    onSelected: _cubit.setSpeed,
                    itemBuilder: (_) => [
                      for (final speed in _speeds)
                        PopupMenuItem(
                          value: speed,
                          child: Text(_speedLabel(speed)),
                        ),
                    ],
                    child: Chip(
                      avatar: const Icon(Icons.speed, size: 18),
                      label: Text(_speedLabel(_state.speed)),
                    ),
                  ),
                  PopupMenuButton<TtsSleep>(
                    tooltip: l10n.sleepTimer,
                    initialValue: _state.sleep,
                    onSelected: _cubit.setSleep,
                    itemBuilder: (_) => [
                      for (final (mode, label) in [
                        (TtsSleep.off, l10n.off),
                        (TtsSleep.minutes15, l10n.ttsMinutes(15)),
                        (TtsSleep.minutes30, l10n.ttsMinutes(30)),
                        (TtsSleep.endOfChapter, l10n.ttsEndOfChapter),
                      ])
                        PopupMenuItem(value: mode, child: Text(label)),
                    ],
                    child: Chip(
                      avatar: Icon(
                        _state.sleep == TtsSleep.off
                            ? Icons.bedtime_outlined
                            : Icons.bedtime,
                        size: 18,
                      ),
                      label: Text(_sleepLabel(context)),
                    ),
                  ),
                  if (widget.voice case final voice?)
                    VoicePicker(voice: voice, cubit: _cubit),
                  IconButton(
                    tooltip: l10n.ttsNamePronunciations,
                    onPressed: widget.onEditNames,
                    icon: const Icon(Icons.record_voice_over_outlined),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
