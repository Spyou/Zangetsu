import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import 'remote_picker_sheet.dart';
import 'remote_session.dart';

/// Which section the TV settings sheet opens with.
enum RemoteTvSettingsFocus { subtitles, audio }

/// Bottom sheet that edits the TV player's settings over the remote. Every
/// change is sent to the TV ('setPlayerSetting'); the phone's own settings
/// are never touched.
///
/// The TV answers `playerSettings` and `setPlayerSetting` with a snapshot:
/// `{settingsVersion, player, supports, values, fonts, outlineTypes}`. Only
/// the keys listed in `supports` are shown.
class RemoteTvSettingsSheet extends StatefulWidget {
  /// Creates the sheet body for [session], opening with [focus] first.
  const RemoteTvSettingsSheet({
    super.key,
    required this.session,
    this.focus = RemoteTvSettingsFocus.subtitles,
  });

  /// The remote link used to read and change the TV's settings.
  final RemoteSession session;

  /// The section shown first.
  final RemoteTvSettingsFocus focus;

  /// Opens the sheet as a modal bottom sheet styled like the other remote
  /// sheets, at 85% of the screen height.
  static Future<void> show(
    BuildContext context,
    RemoteSession session, {
    RemoteTvSettingsFocus focus = RemoteTvSettingsFocus.subtitles,
  }) => showModalBottomSheet<void>(
    context: context,
    // Same background as the remote's list sheets.
    backgroundColor: RemotePickerSheet.background,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: SizedBox(
        height: MediaQuery.of(sheet).size.height * 0.85,
        child: RemoteTvSettingsSheet(session: session, focus: focus),
      ),
    ),
  );

  @override
  State<RemoteTvSettingsSheet> createState() => _RemoteTvSettingsSheetState();
}

/// Subtitle keys, in the TV settings table order.
const _subtitleKeys = [
  'subtitleDelayMs',
  'subtitleScale',
  'subtitlePosition',
  'subtitleFont',
  'subtitleColorHex',
  'subtitleTextOpacity',
  'subtitleOutlineColorHex',
  'subtitleOutlineType',
  'subtitleOutlineWidth',
  'subtitleBgOpacity',
  'styledSubtitles',
];

/// Audio keys, in the TV settings table order.
const _audioKeys = ['audioDelayMs', 'audioNormalize'];

/// Playback keys, in the TV settings table order.
const _playbackKeys = [
  'speed',
  'skipIntro',
  'megaSkip',
  'megaSkipSeconds',
  'sleepMinutes',
];

/// Colour swatches offered for text and outline colours (#RRGGBBAA).
const _swatches = [
  '#FFFFFFFF',
  '#FFFF00FF',
  '#00E5FFFF',
  '#7CFC00FF',
  '#FF6B6BFF',
  '#000000FF',
];

/// Display names for the outline styles the TV players report.
const _outlineLabels = {
  'none': 'None',
  'soft': 'Soft',
  'outline': 'Outline',
  'bold': 'Bold',
  'shadow': 'Drop shadow',
  'glow': 'Glow',
  'raised': 'Raised',
  'depressed': 'Depressed',
};

/// Playback speed presets.
const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

/// Sleep timer presets in minutes; -1 means end of episode and 0 off.
const _sleepPresets = [0, 15, 30, 45, 60, 90, -1];

/// Loads the TV snapshot, applies changes optimistically and reconciles
/// with the TV's reply.
class _RemoteTvSettingsSheetState extends State<RemoteTvSettingsSheet> {
  /// Last settings snapshot from the TV, or null while loading.
  Map<String, dynamic>? _snap;

  /// Message shown when the snapshot could not be loaded.
  String? _loadError;

  /// Message from the last failed change, shown above the settings.
  String? _banner;

  /// Number of the latest change; older replies do not overwrite newer
  /// optimistic values.
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Asks the TV for its current player settings.
  Future<void> _load() async {
    setState(() => _loadError = null);
    try {
      final r = await widget.session.command('playerSettings');
      if (!mounted) return;
      setState(() => _snap = _copy(r));
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadError = RemoteSession.userMessage(e));
    }
  }

  /// Copies a reply so local optimistic edits never mutate the original.
  static Map<String, dynamic> _copy(Map<String, dynamic> r) => {
    ...r,
    'values': Map<String, dynamic>.from(r['values'] as Map? ?? const {}),
  };

  /// Current values from the snapshot.
  Map<String, dynamic> get _values =>
      (_snap?['values'] as Map<String, dynamic>?) ?? const {};

  /// Keys the TV's current player supports.
  List<String> get _supports =>
      ((_snap?['supports'] as List?) ?? const []).map((e) => '$e').toList();

  /// Sends one setting to the TV. The value is shown at once; the TV's reply
  /// replaces the snapshot, and a failure shows a banner and reloads.
  Future<void> _set(String key, Object value) async {
    final snap = _snap;
    if (snap == null) return;
    final seq = ++_seq;
    setState(() {
      _banner = null;
      (snap['values'] as Map<String, dynamic>)[key] = value;
    });
    try {
      final r = await widget.session.command('setPlayerSetting', {
        'key': key,
        'value': value,
      });
      if (!mounted || seq != _seq) return;
      if (r.containsKey('values')) setState(() => _snap = _copy(r));
    } catch (e) {
      if (!mounted) return;
      setState(() => _banner = RemoteSession.userMessage(e));
      try {
        final r = await widget.session.command('playerSettings');
        if (mounted && seq == _seq) setState(() => _snap = _copy(r));
      } catch (_) {}
    }
  }

  /// Reads [key] as a double, or [fallback] when missing.
  double _num(String key, double fallback) =>
      (_values[key] as num?)?.toDouble() ?? fallback;

  @override
  Widget build(BuildContext context) {
    final player = _snap?['player'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          // Centred white heading, like the remote's list sheets.
          child: Column(
            children: [
              Text(
                'TV player settings',
                textAlign: TextAlign.center,
                style: AppText.headline.copyWith(color: Colors.white),
              ),
              if (player == 'native' || player == 'mpv')
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    player == 'native' ? 'Android player' : 'mpv player',
                    style: AppText.caption.copyWith(color: Colors.white54),
                  ),
                ),
            ],
          ),
        ),
        if (_banner != null) _errorBanner(_banner!),
        Expanded(child: _body()),
      ],
    );
  }

  /// Loading spinner, load error, empty notice or the setting sections.
  Widget _body() {
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _loadError!,
                textAlign: TextAlign.center,
                style: AppText.body.copyWith(color: AppColors.textSecondary),
              ),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }
    final snap = _snap;
    if (snap == null) return const Center(child: CircularProgressIndicator());
    final supports = _supports;
    if (snap['player'] == 'none' || supports.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Start a video on the TV to change its player settings.',
            textAlign: TextAlign.center,
            style: AppText.body.copyWith(color: AppColors.textSecondary),
          ),
        ),
      );
    }
    final subtitles = ('Subtitles', _subtitleKeys);
    final audio = ('Audio', _audioKeys);
    final order = widget.focus == RemoteTvSettingsFocus.audio
        ? [audio, subtitles, ('Playback', _playbackKeys)]
        : [subtitles, audio, ('Playback', _playbackKeys)];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        for (final (title, keys) in order)
          if (keys.any(supports.contains))
            _section(title, [
              for (final key in keys)
                if (supports.contains(key)) _control(key),
            ]),
      ],
    );
  }

  /// Red inline banner for a failed change.
  Widget _errorBanner(String message) => Container(
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: Colors.redAccent.withValues(alpha: 0.15),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      children: [
        const Icon(Icons.error_outline_rounded, color: Colors.redAccent),
        const SizedBox(width: 10),
        Expanded(child: Text(message, style: AppText.body)),
        IconButton(
          icon: const Icon(Icons.close_rounded, size: 18),
          tooltip: 'Dismiss',
          onPressed: () => setState(() => _banner = null),
        ),
      ],
    ),
  );

  /// A titled card holding [children] separated by hairlines.
  Widget _section(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Text(
            title,
            style: AppText.caption.copyWith(
              color: AppColors.textSecondary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Container(
          decoration: BoxDecoration(
            // A faint card: the sheet keeps the list sheets' dark
            // background, with only the rows' edges marked.
            color: const Color(0x08FFFFFF),
            border: Border.all(color: const Color(0x12FFFFFF)),
            borderRadius: BorderRadius.circular(20),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0)
                  const Divider(
                    height: 1,
                    thickness: 0.5,
                    color: Color(0x12FFFFFF),
                  ),
                children[i],
              ],
            ],
          ),
        ),
      ],
    ),
  );

  /// The control for one supported setting [key].
  Widget _control(String key) {
    switch (key) {
      case 'subtitleDelayMs':
        return _delay(key, 'Subtitle delay');
      case 'audioDelayMs':
        return _delay(key, 'Audio delay');
      case 'subtitleScale':
        return _SettingSlider(
          title: 'Subtitle size',
          value: _num(key, 1),
          min: 0.5,
          max: 3,
          divisions: 50,
          format: (v) => '${v.toStringAsFixed(2)}×',
          onEnd: (v) => _set(key, double.parse(v.toStringAsFixed(2))),
        );
      case 'subtitlePosition':
        return _SettingSlider(
          title: 'Subtitle position',
          value: _num(key, 100),
          min: 0,
          max: 100,
          divisions: 100,
          format: (v) => '${v.round()}%',
          onEnd: (v) => _set(key, v.round()),
        );
      case 'subtitleTextOpacity':
        return _SettingSlider(
          title: 'Text opacity',
          value: _num(key, 1),
          min: 0.1,
          max: 1,
          divisions: 18,
          format: (v) => '${(v * 100).round()}%',
          onEnd: (v) => _set(key, double.parse(v.toStringAsFixed(2))),
        );
      case 'subtitleOutlineWidth':
        return _SettingSlider(
          title: 'Outline width',
          value: _num(key, 2),
          min: 0,
          max: 8,
          divisions: 16,
          format: (v) => v.toStringAsFixed(1),
          onEnd: (v) => _set(key, double.parse(v.toStringAsFixed(1))),
        );
      case 'subtitleBgOpacity':
        return _SettingSlider(
          title: 'Background',
          value: _num(key, 0),
          min: 0,
          max: 1,
          divisions: 20,
          format: (v) => '${(v * 100).round()}%',
          onEnd: (v) => _set(key, double.parse(v.toStringAsFixed(2))),
        );
      case 'megaSkipSeconds':
        return _SettingSlider(
          title: 'Mega Skip length',
          value: _num(key, 85),
          min: 5,
          max: 180,
          divisions: 35,
          enabled: _values['megaSkip'] == true,
          format: (v) => '+${v.round()}s',
          onEnd: (v) => _set(key, v.round()),
        );
      case 'subtitleFont':
        final fonts = ((_snap?['fonts'] as List?) ?? const [''])
            .map((e) => '$e')
            .toList();
        return _chips<String>(
          'Font',
          [for (final f in fonts) (f, f.isEmpty ? 'Default' : f)],
          '${_values[key] ?? ''}',
          (v) => _set(key, v),
        );
      case 'subtitleColorHex':
        return _colors(key, 'Text colour');
      case 'subtitleOutlineColorHex':
        return _colors(key, 'Outline colour');
      case 'subtitleOutlineType':
        final types = ((_snap?['outlineTypes'] as List?) ?? const [])
            .map((e) => '$e')
            .toList();
        return _chips<String>(
          'Outline style',
          [for (final t in types) (t, _outlineLabels[t] ?? t)],
          '${_values[key] ?? ''}',
          (v) => _set(key, v),
        );
      case 'styledSubtitles':
        return _switch(
          key,
          'Styled subtitles',
          subtitle: 'Applies when the episode reopens',
        );
      case 'audioNormalize':
        return _switch(key, 'Audio normalization');
      case 'skipIntro':
        return _switch(key, 'Skip Intro');
      case 'megaSkip':
        return _switch(key, 'Mega Skip');
      case 'speed':
        final speed = _num(key, 1);
        var nearest = _speeds.first;
        for (final s in _speeds) {
          if ((s - speed).abs() < (nearest - speed).abs()) nearest = s;
        }
        return _chips<double>(
          'Playback speed',
          [for (final s in _speeds) (s, s == 1.0 ? 'Normal' : '$s×')],
          nearest,
          (v) => _set(key, v),
        );
      case 'sleepMinutes':
        final minutes = (_values[key] as num?)?.round() ?? 0;
        return _chips<int>(
          'Sleep timer',
          [
            for (final m in _sleepPresets)
              (
                m,
                m == 0
                    ? 'Off'
                    : m == -1
                    ? 'End of episode'
                    : '$m min',
              ),
            if (minutes > 0 && !_sleepPresets.contains(minutes))
              (minutes, '$minutes min left'),
          ],
          minutes,
          (v) {
            if (v > 0 && !_sleepPresets.contains(v)) return;
            _set(key, v);
          },
        );
    }
    return const SizedBox.shrink();
  }

  /// A switch row for the boolean setting [key].
  Widget _switch(String key, String title, {String? subtitle}) =>
      SwitchListTile(
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle),
        value: _values[key] == true,
        activeThumbColor: const Color(0xFF0B0B0F),
        activeTrackColor: Colors.white,
        onChanged: (v) => _set(key, v),
      );

  /// A titled row of choice chips; [selected] marks the chosen value and a
  /// value outside [options] leaves nothing selected.
  Widget _chips<T>(
    String title,
    List<(T, String)> options,
    T selected,
    ValueChanged<T> onPick,
  ) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: AppText.body.copyWith(color: AppColors.textPrimary)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (value, label) in options)
              ChoiceChip(
                label: Text(label),
                selected: value == selected,
                selectedColor: Colors.white,
                backgroundColor: const Color(0x17FFFFFF),
                side: const BorderSide(color: Color(0x12FFFFFF)),
                shape: const StadiumBorder(),
                labelStyle: AppText.caption.copyWith(
                  color: value == selected
                      ? const Color(0xFF0B0B0F)
                      : AppColors.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
                showCheckmark: false,
                onSelected: (_) => onPick(value),
              ),
          ],
        ),
      ],
    ),
  );

  /// A row of colour swatches for the #RRGGBBAA setting [key].
  Widget _colors(String key, String title) {
    final current = '${_values[key] ?? ''}'.toUpperCase();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: AppText.body.copyWith(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final hex in _swatches)
                Semantics(
                  button: true,
                  selected: hex == current,
                  label: hex,
                  child: GestureDetector(
                    onTap: () => _set(key, hex),
                    child: Container(
                      width: 34,
                      height: 34,
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: hex == current
                              ? Colors.white
                              : AppColors.hairline,
                          width: 2,
                        ),
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _hexColor(hex),
                          border: Border.all(color: AppColors.hairline),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// Converts `#RRGGBBAA` to a [Color]; white when malformed.
  static Color _hexColor(String hex) {
    final v = int.tryParse(hex.replaceFirst('#', ''), radix: 16);
    if (v == null || hex.length != 9) return Colors.white;
    return Color(((v & 0xFF) << 24) | (v >> 8));
  }

  /// A −/value/+ stepper for a delay [key] in milliseconds, in 100 ms steps,
  /// with a reset to zero; every tap is sent to the TV.
  Widget _delay(String key, String title) {
    final ms = (_values[key] as num?)?.round() ?? 0;
    final secs = (ms / 1000).toStringAsFixed(1);
    final shown = ms > 0 ? '+$secs s' : '$secs s';

    /// Sends the delay moved by [delta] milliseconds.
    void bump(int delta) => _set(key, (ms + delta).clamp(-60000, 60000));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: AppText.body.copyWith(color: AppColors.textPrimary),
            ),
          ),
          _stepButton(
            Icons.remove_rounded,
            'Decrease $title',
            () => bump(-100),
          ),
          SizedBox(
            width: 72,
            child: Text(
              shown,
              textAlign: TextAlign.center,
              style: AppText.body.copyWith(
                color: AppColors.textPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          _stepButton(Icons.add_rounded, 'Increase $title', () => bump(100)),
          IconButton(
            icon: const Icon(Icons.restart_alt_rounded),
            tooltip: 'Reset $title',
            color: AppColors.textSecondary,
            onPressed: ms == 0 ? null : () => _set(key, 0),
          ),
        ],
      ),
    );
  }

  /// A round stepper button used by the delay rows.
  Widget _stepButton(IconData icon, String tooltip, VoidCallback onTap) =>
      IconButton(
        icon: Icon(icon),
        tooltip: tooltip,
        style: IconButton.styleFrom(
          backgroundColor: const Color(0x17FFFFFF),
          foregroundColor: AppColors.textPrimary,
        ),
        onPressed: onTap,
      );
}

/// Slider row with a title and value badge that keeps the drag value local
/// and reports only the final value.
class _SettingSlider extends StatefulWidget {
  /// Creates a slider row; [onEnd] runs once when a drag ends.
  const _SettingSlider({
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.format,
    required this.onEnd,
    this.enabled = true,
  });

  /// Row name.
  final String title;

  /// Value from the TV snapshot and the slider's range.
  final double value, min, max;

  /// Number of slider steps.
  final int divisions;

  /// Formats a value for the badge and the slider label.
  final String Function(double) format;

  /// Called with the final value when the drag ends.
  final ValueChanged<double> onEnd;

  /// False greys the row out and ignores drags.
  final bool enabled;

  @override
  State<_SettingSlider> createState() => _SettingSliderState();
}

/// Holds the in-progress drag value apart from the TV snapshot.
class _SettingSliderState extends State<_SettingSlider> {
  /// Value while the user is dragging; null shows [_SettingSlider.value].
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final value = (_drag ?? widget.value).clamp(widget.min, widget.max);
    final enabled = widget.enabled;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  style: AppText.body.copyWith(
                    color: enabled
                        ? AppColors.textPrimary
                        : AppColors.textTertiary,
                  ),
                ),
              ),
              Container(
                constraints: const BoxConstraints(minWidth: 64),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  // Glass value pill, like the list sheets' rows.
                  color: enabled
                      ? const Color(0x17FFFFFF)
                      : AppColors.hairline,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  widget.format(value),
                  style: AppText.body.copyWith(
                    color: enabled ? Colors.white : AppColors.textSecondary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              // White, like the selected rows of the list sheets.
              activeTrackColor: Colors.white,
              thumbColor: Colors.white,
              inactiveTrackColor: const Color(0x26FFFFFF),
              overlayColor: const Color(0x1FFFFFFF),
              valueIndicatorColor: Colors.white,
              valueIndicatorTextStyle: AppText.caption.copyWith(
                color: const Color(0xFF0B0B0F),
                fontWeight: FontWeight.w700,
              ),
              trackHeight: 4,
            ),
            child: Slider(
              value: value,
              min: widget.min,
              max: widget.max,
              divisions: widget.divisions,
              label: widget.format(value),
              onChanged: enabled ? (v) => setState(() => _drag = v) : null,
              onChangeEnd: enabled
                  ? (v) {
                      setState(() => _drag = null);
                      widget.onEnd(v);
                    }
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}
