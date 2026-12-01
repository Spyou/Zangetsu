import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/reading/reader_prefs.dart';
import '../../l10n/l10n.dart';
import 'piper_downloads.dart';
import 'piper_store.dart';
import 'system_tts.dart';
import 'tts_cubit.dart';
import 'tts_theme.dart';

const _store = PiperStore();

/// Opens the voice sheet. Nothing downloads until a voice is tapped.
class VoicePicker extends StatelessWidget {
  const VoicePicker({super.key, required this.voice, required this.cubit});

  final SystemTts voice;
  final TtsCubit cubit;

  @override
  Widget build(BuildContext context) {
    final scheme = ttsScheme();
    return TextButton.icon(
      icon: const Icon(Icons.graphic_eq),
      label: Text(context.l10n.ttsVoice),
      onPressed: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        backgroundColor: scheme.surfaceContainerLow,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        builder: (_) => Theme(
          data: Theme.of(context).copyWith(colorScheme: scheme),
          child: _VoiceSheet(voice: voice, cubit: cubit),
        ),
      ),
    );
  }
}

enum _Filter { all, female, male, us, uk }

class _VoiceSheet extends StatefulWidget {
  const _VoiceSheet({required this.voice, required this.cubit});
  final SystemTts voice;
  final TtsCubit cubit;

  @override
  State<_VoiceSheet> createState() => _VoiceSheetState();
}

class _VoiceSheetState extends State<_VoiceSheet> {
  final _downloads = PiperDownloads.instance;
  final _ready = <String>{};
  var _engineReady = true;
  var _filter = _Filter.all;
  String? _starting; // voice being loaded after it was picked

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final ready = <String>{
      for (final v in piperVoices)
        if (await _store.voiceReady(v)) v.id,
    };
    final engine = await _store.engineReady();
    if (!mounted) return;
    setState(() {
      _ready
        ..clear()
        ..addAll(ready);
      _engineReady = engine;
    });
  }

  bool _shown(PiperVoice v) => switch (_filter) {
    _Filter.all => true,
    _Filter.female => v.gender == VoiceGender.female,
    _Filter.male => v.gender == VoiceGender.male,
    _Filter.us => v.accent == 'US',
    _Filter.uk => v.accent == 'UK',
  };

  String _genderLabel(VoiceGender g) => switch (g) {
    VoiceGender.female => context.l10n.ttsFemale,
    VoiceGender.male => context.l10n.ttsMale,
    VoiceGender.neutral => context.l10n.ttsNeutral,
  };

  IconData _genderIcon(VoiceGender g) => switch (g) {
    VoiceGender.female => Icons.female,
    VoiceGender.male => Icons.male,
    VoiceGender.neutral => Icons.person_outline,
  };

  Future<void> _use(String id) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final cubit = widget.cubit;
    final resume = cubit.state.playing;
    setState(() => _starting = id);
    await cubit.pause();
    if (cubit.isClosed || cubit.state.stopped) return;
    final used = await widget.voice.useVoice(id);
    await sl<ReaderPrefs>().setNovelVoice(used);
    if (used != id) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.ttsVoiceUnavailable)));
    }
    if (mounted) navigator.pop();
    if (resume && !cubit.isClosed && !cubit.state.stopped) await cubit.play();
  }

  Future<void> _tap(PiperVoice v) async {
    if (_downloads.busy || _starting != null) return;
    if (!_ready.contains(v.id)) {
      final l10n = context.l10n;
      final messenger = ScaffoldMessenger.of(context);
      if (!_store.supported) {
        messenger.showSnackBar(
          SnackBar(content: Text(l10n.ttsVoiceUnavailable)),
        );
        return;
      }
      // Runs in PiperDownloads, so closing the sheet doesn't stop it.
      if (!await _downloads.download(v)) {
        messenger.showSnackBar(
          SnackBar(content: Text(l10n.ttsVoiceDownloadFailed)),
        );
        return;
      }
      if (!mounted) return; // finished in the background; ready next time
      await _refresh();
    }
    if (mounted) await _use(v.id); // download and use in one go
  }

  Future<void> _remove(PiperVoice v) async {
    if (widget.voice.voiceId == v.id) {
      await widget.cubit.pause();
      await widget.voice.useVoice('');
      await sl<ReaderPrefs>().setNovelVoice('');
    }
    await _store.removeVoice(v);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final labels = {
      _Filter.all: l10n.ttsAllVoices,
      _Filter.female: l10n.ttsFemale,
      _Filter.male: l10n.ttsMale,
      _Filter.us: 'US',
      _Filter.uk: 'UK',
    };
    final hint = l10n.ttsVoiceSheetHint(21);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.8,
      maxChildSize: 0.95,
      builder: (_, controller) => ListenableBuilder(
        listenable: _downloads,
        builder: (context, _) {
          final current = widget.voice.voiceId;
          return ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.ttsVoice, style: text.headlineSmall),
                    const SizedBox(height: 4),
                    Text(
                      _engineReady || !_store.needsEngine
                          ? hint
                          : '$hint ${l10n.ttsEngineNote(10)}',
                      style: text.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  spacing: 8,
                  children: [
                    for (final f in _Filter.values)
                      FilterChip(
                        label: Text(labels[f]!),
                        selected: _filter == f,
                        onSelected: (_) => setState(() => _filter = f),
                      ),
                  ],
                ),
              ),
              _tile(
                icon: Icons.phone_android,
                title: l10n.ttsSystemVoice,
                selected: current.isEmpty,
                onTap: _downloads.busy || _starting != null
                    ? null
                    : () => _use(''),
                trailing: current.isEmpty
                    ? Icon(Icons.check_circle, color: scheme.primary)
                    : null,
              ),
              for (final v in piperVoices)
                if (_shown(v)) _voiceTile(v, current == v.id),
            ],
          );
        },
      ),
    );
  }

  Widget _voiceTile(PiperVoice v, bool selected) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final dl = _downloads.of(v);
    final ready = _ready.contains(v.id);
    final starting = _starting == v.id;
    final percent = ((dl?.progress ?? 0) * 100).round();
    final status = starting
        ? l10n.ttsStartingVoice
        : dl == null
        ? null
        : dl.unpacking
        ? l10n.ttsUnpacking
        : l10n.ttsDownloadingPercent(percent);
    return _tile(
      icon: _genderIcon(v.gender),
      title: v.label,
      subtitle: '${v.accent} · ${_genderLabel(v.gender)} · ${v.megabytes} MB',
      selected: selected,
      onTap: () => _tap(v),
      status: status,
      // A bar with a value while downloading; endless while unpacking/starting.
      progress: status == null
          ? null
          : (starting || dl!.unpacking ? -1 : dl.progress),
      trailing: status != null
          ? null
          : !ready
          ? IconButton.filledTonal(
              tooltip: l10n.ttsDownload,
              icon: const Icon(Icons.download_outlined),
              onPressed: () => _tap(v),
            )
          : selected
          ? Icon(Icons.check_circle, color: scheme.primary)
          : PopupMenuButton<void>(
              icon: const Icon(Icons.more_vert),
              onSelected: (_) => _remove(v),
              itemBuilder: (_) => [
                PopupMenuItem(value: null, child: Text(l10n.ttsRemoveVoice)),
              ],
            ),
    );
  }

  // One M3 list card: tonal avatar, two lines, optional progress under them.
  Widget _tile({
    required IconData icon,
    required String title,
    String? subtitle,
    required bool selected,
    required VoidCallback? onTap,
    Widget? trailing,
    String? status,
    double? progress, // null = none, -1 = indeterminate
  }) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected
            ? scheme.secondaryContainer
            : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Column(
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: selected
                          ? scheme.primary
                          : scheme.tertiaryContainer,
                      foregroundColor: selected
                          ? scheme.onPrimary
                          : scheme.onTertiaryContainer,
                      child: Icon(icon),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: text.titleMedium?.copyWith(
                              color: selected
                                  ? scheme.onSecondaryContainer
                                  : scheme.onSurface,
                            ),
                          ),
                          if (subtitle != null)
                            Text(
                              status ?? subtitle,
                              style: text.bodySmall?.copyWith(
                                color: selected
                                    ? scheme.onSecondaryContainer
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    ?trailing,
                  ],
                ),
                if (progress != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(56, 10, 8, 0),
                    child: LinearProgressIndicator(
                      value: progress < 0 ? null : progress,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
