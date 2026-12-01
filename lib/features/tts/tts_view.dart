import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../l10n/l10n.dart';
import 'tts_cubit.dart';

class TtsView extends StatefulWidget {
  const TtsView({
    super.key,
    required this.cubit,
    required this.style,
    required this.names,
    required this.onNamesChanged,
  });

  final TtsCubit cubit;
  final TextStyle style;
  final Map<String, String> names;
  final ValueChanged<Map<String, String>> onNamesChanged;

  @override
  State<TtsView> createState() => _TtsViewState();
}

class _TtsViewState extends State<TtsView> {
  final _list = ItemScrollController();
  final _offset = ScrollOffsetController();
  final _viewport = GlobalKey();
  final _activeText = GlobalKey();

  TtsCubit get _cubit => widget.cubit;

  @override
  void initState() {
    super.initState();
    _follow(_cubit.state);
  }

  void _follow(TtsState state) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_list.isAttached || state.index != _cubit.state.index) {
        return;
      }
      if (_activeText.currentContext == null) {
        _list.jumpTo(index: state.paragraph);
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _revealSentence(state),
        );
      } else {
        _revealSentence(state);
      }
    });
  }

  void _revealSentence(TtsState state) {
    if (!mounted || state.index != _cubit.state.index || !_list.isAttached) {
      return;
    }
    final text = _activeText.currentContext?.findRenderObject();
    final viewport = _viewport.currentContext?.findRenderObject();
    if (text is! RenderParagraph || viewport is! RenderBox) return;
    final sentences = _cubit.paragraphs[state.paragraph];
    final start = sentences
        .take(state.sentence)
        .fold(0, (length, sentence) => length + sentence.length + 1);
    final boxes = text.getBoxesForSelection(
      TextSelection(
        baseOffset: start,
        extentOffset: start + sentences[state.sentence].length,
      ),
    );
    if (boxes.isEmpty) return;
    final top =
        text.localToGlobal(Offset(0, boxes.first.top)).dy -
        viewport.localToGlobal(Offset.zero).dy;
    final bottom = top + boxes.last.bottom - boxes.first.top;
    if (top < 0 || bottom > viewport.size.height) {
      unawaited(
        _offset.animateScroll(
          offset: top - 16,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  Future<void> _editNames() async {
    var text = widget.names.entries
        .map((e) => '${e.key}=${e.value}')
        .join('\n');
    final names = await showDialog<Map<String, String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.ttsNamePronunciations),
        content: TextFormField(
          initialValue: text,
          minLines: 3,
          maxLines: 8,
          decoration: InputDecoration(hintText: context.l10n.ttsNameHint),
          onChanged: (value) => text = value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.cancel),
          ),
          TextButton(
            onPressed: () {
              final replacements = <String, String>{};
              for (final line in text.split('\n')) {
                final separator = line.indexOf('=');
                if (separator < 0) continue;
                final name = line.substring(0, separator).trim();
                final value = line.substring(separator + 1).trim();
                if (name.isNotEmpty && value.isNotEmpty) {
                  replacements[name] = value;
                }
              }
              Navigator.pop(context, replacements);
            },
            child: Text(context.l10n.save),
          ),
        ],
      ),
    );
    if (mounted && names != null) widget.onNamesChanged(names);
  }

  @override
  Widget build(BuildContext context) => BlocConsumer<TtsCubit, TtsState>(
    bloc: _cubit,
    listenWhen: (previous, current) => previous.index != current.index,
    listener: (_, state) => _follow(state),
    builder: (context, state) {
      final scheme = Theme.of(context).colorScheme;
      return SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: context.l10n.ttsBackToReading,
                  onPressed: _cubit.stop,
                  icon: const Icon(Icons.close),
                ),
                const Spacer(),
                IconButton(
                  tooltip: context.l10n.ttsPreviousSentence,
                  onPressed: state.index > 0 ? _cubit.previous : null,
                  icon: const Icon(Icons.skip_previous),
                ),
                IconButton(
                  tooltip: state.playing
                      ? context.l10n.pause
                      : context.l10n.play,
                  onPressed: state.playing ? _cubit.pause : _cubit.play,
                  icon: Icon(state.playing ? Icons.pause : Icons.play_arrow),
                ),
                IconButton(
                  tooltip: context.l10n.ttsNextSentence,
                  onPressed: state.index + 1 < _cubit.sentenceCount
                      ? _cubit.next
                      : null,
                  icon: const Icon(Icons.skip_next),
                ),
                const Spacer(),
                PopupMenuButton<double>(
                  tooltip: context.l10n.ttsPlaybackSpeed,
                  initialValue: state.speed,
                  onSelected: _cubit.setSpeed,
                  itemBuilder: (_) => [
                    for (final speed in [0.75, 1.0, 1.25, 1.5, 2.0])
                      PopupMenuItem(value: speed, child: Text('$speed×')),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 12,
                    ),
                    child: Text('${state.speed}×'),
                  ),
                ),
                PopupMenuButton<TtsSleep>(
                  tooltip: context.l10n.sleepTimer,
                  initialValue: state.sleep,
                  onSelected: _cubit.setSleep,
                  icon: Icon(
                    state.sleep == TtsSleep.off
                        ? Icons.bedtime_outlined
                        : Icons.bedtime,
                  ),
                  itemBuilder: (_) => [
                    for (final (mode, label) in [
                      (TtsSleep.off, context.l10n.off),
                      (TtsSleep.minutes15, context.l10n.ttsMinutes(15)),
                      (TtsSleep.minutes30, context.l10n.ttsMinutes(30)),
                      (TtsSleep.endOfChapter, context.l10n.ttsEndOfChapter),
                    ])
                      PopupMenuItem(value: mode, child: Text(label)),
                  ],
                ),
                IconButton(
                  tooltip: context.l10n.ttsNamePronunciations,
                  icon: const Icon(Icons.record_voice_over_outlined),
                  onPressed: _editNames,
                ),
              ],
            ),
            if (state.failed) Text(context.l10n.ttsVoiceFailedRetry),
            Expanded(
              child: SizedBox.expand(
                key: _viewport,
                child: ScrollablePositionedList.builder(
                  itemScrollController: _list,
                  scrollOffsetController: _offset,
                  initialScrollIndex: state.paragraph,
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  itemCount: _cubit.paragraphs.length,
                  itemBuilder: (_, paragraph) => _SpeechParagraph(
                    textKey: paragraph == state.paragraph ? _activeText : null,
                    sentences: _cubit.paragraphs[paragraph],
                    active: paragraph == state.paragraph
                        ? state.sentence
                        : null,
                    style: widget.style,
                    highlight: scheme.primaryContainer,
                    onTap: (sentence) => _cubit.startAt(paragraph, sentence),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _SpeechParagraph extends StatefulWidget {
  const _SpeechParagraph({
    required this.textKey,
    required this.sentences,
    required this.active,
    required this.style,
    required this.highlight,
    required this.onTap,
  });

  final Key? textKey;
  final List<String> sentences;
  final int? active;
  final TextStyle style;
  final Color highlight;
  final ValueChanged<int> onTap;

  @override
  State<_SpeechParagraph> createState() => _SpeechParagraphState();
}

class _SpeechParagraphState extends State<_SpeechParagraph> {
  final _taps = <TapGestureRecognizer>[];

  @override
  void dispose() {
    for (final tap in _taps) {
      tap.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    while (_taps.length < widget.sentences.length) {
      final index = _taps.length;
      _taps.add(TapGestureRecognizer()..onTap = () => widget.onTap(index));
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Text.rich(
        key: widget.textKey,
        TextSpan(
          children: [
            for (final (index, sentence) in widget.sentences.indexed)
              TextSpan(
                text: index == 0 ? sentence : ' $sentence',
                style: index == widget.active
                    ? TextStyle(
                        backgroundColor: widget.highlight,
                        color: Theme.of(context).colorScheme.onPrimaryContainer,
                      )
                    : null,
                recognizer: _taps[index],
              ),
          ],
        ),
        style: widget.style,
      ),
    );
  }
}
