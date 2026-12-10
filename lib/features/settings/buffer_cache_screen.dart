import 'settings_controls.dart';
import 'settings_page_sections.dart';
import '../../core/ui/settings_search_target.dart';
import 'settings_scaffold.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/settings_widgets.dart';
import '../../l10n/l10n.dart';

/// Whether this is the TV build; false when no [AppMode] is set up.
bool get _isTv => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

/// "45 s", "150 s", "1200 s": the buffer sliders always read in seconds.
String formatBufferSeconds(int secs) => '$secs s';

String formatBufferMemory(int mb) =>
    mb >= 1024 && mb % 1024 == 0 ? '${mb ~/ 1024} GB' : '$mb MB';

/// One page for everything about buffering and caching: the memory cache, the
/// playback buffer (Custom switch + sliders) and the disk cache, each with a
/// plain sentence saying what it does.
class BufferCacheScreen extends StatefulWidget {
  const BufferCacheScreen({super.key, this.showCaches = true});

  /// The memory and disk caches belong to the Android phone player only; TV and
  /// other platforms show just the buffer group.
  final bool showCaches;

  @override
  State<BufferCacheScreen> createState() => _BufferCacheScreenState();
}

class _BufferCacheScreenState extends State<BufferCacheScreen> {
  static const _channel = MethodChannel('zangetsu/phone_player');
  PlaybackPrefs get _prefs => sl<PlaybackPrefs>();
  late double _diskGb = _prefs.phoneDiskCacheGb.toDouble();
  int _nativeLimitMb = 0;
  int _deviceMemoryMb = 0;
  int _javaLimitMb = 0;
  int _diskBytes = 0;
  bool _loaded = false;
  bool _unavailable = false;
  bool _clearing = false;

  late double _min = _prefs.customBufMinSecs.toDouble();
  late double _max = _prefs.customBufMaxSecs.toDouble();
  late double _start = _prefs.customBufStartSecs.toDouble();
  late double _rebuffer = _prefs.customBufRebufferSecs.toDouble();
  late double _back = _prefs.customBufBackSecs.toDouble();
  late double _memory = _prefs.customBufMemoryMb.toDouble();

  @override
  void initState() {
    super.initState();
    if (widget.showCaches) _loadInfo();
  }

  Future<void> _loadInfo() async {
    try {
      final info = await _channel.invokeMapMethod<String, dynamic>(
        'cacheInfo',
        {'diskCacheGb': _prefs.phoneDiskCacheGb},
      );
      if (!mounted) return;
      setState(() {
        final limit = info?['nativeLimitMb'];
        _nativeLimitMb = limit is num ? limit.toInt().clamp(0, 2000) : 0;
        final java = info?['javaLimitMb'];
        _javaLimitMb = java is num ? java.toInt().clamp(0, 2000) : 0;
        final dev = info?['deviceMemoryMb'];
        _deviceMemoryMb = dev is num ? dev.toInt().clamp(0, 1 << 20) : 0;
        final bytes = info?['diskBytes'];
        _diskBytes = bytes is num ? bytes.toInt().clamp(0, 1 << 50) : 0;
        _unavailable = info?['cacheError'] == true;
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _unavailable = true);
    }
  }

  Future<void> _clear() async {
    setState(() => _clearing = true);
    try {
      final cleared = await _channel.invokeMethod<bool>('clearPlaybackCache', {
        'diskCacheGb': _prefs.phoneDiskCacheGb,
      });
      if (!mounted) return;
      if (cleared == true) {
        await _loadInfo();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.androidCacheClearBusy)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.androidCacheUnavailable)),
        );
      }
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  void _syncSliders() {
    _min = _prefs.customBufMinSecs.toDouble();
    _max = _prefs.customBufMaxSecs.toDouble();
    _start = _prefs.customBufStartSecs.toDouble();
    _rebuffer = _prefs.customBufRebufferSecs.toDouble();
    _back = _prefs.customBufBackSecs.toDouble();
    _memory = _prefs.customBufMemoryMb.toDouble();
  }

  /// The Target Buffer Size ceiling: with native
  /// memory on it follows the phone's RAM (up to 2000 MB); with it off the
  /// buffer lives in the app's Java heap, so only a quarter of that is real.
  /// Without those figures (TV, other platforms) fall back to 1 GB.
  double get _bufferMemoryMax {
    final heap = _javaLimitMb > 0 ? _javaLimitMb : 1024;
    final real = _prefs.phoneNativeCacheEnabled && _nativeLimitMb >= 32
        ? (_nativeLimitMb > heap ? _nativeLimitMb : heap)
        : heap;
    return (real ~/ 32 * 32).clamp(64, 2000).toDouble();
  }

  // ── Small building blocks ────────────────────────────────────────────────

  Widget _valueBadge(String value, {bool enabled = true}) => Container(
    constraints: const BoxConstraints(minWidth: 72),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: enabled ? AppColors.accentSoft : AppColors.hairline,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Text(
      value,
      style: AppText.body.copyWith(
        color: enabled ? AppColors.accent : AppColors.textSecondary,
        fontSize: 14,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  Widget _divider() => _isTv
      ? const Padding(
          padding: EdgeInsets.only(left: 16),
          child: Divider(height: 1, thickness: 0.5, color: AppColors.hairline),
        )
      : const SizedBox.shrink();

  /// A slider row: name and a value pill on top, the track, then the two ends
  /// of the range in small type.
  Widget _sliderRow({
    String? searchId,
    required String title,
    required double value,
    required double min,
    required double max,
    required double step,
    required bool enabled,
    required String Function(double) format,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onChangeEnd,
  }) {
    final divisions = ((max - min) / step).round().clamp(1, 100000);
    if (!_isTv) {
      return SettingsSearchTarget.reveal(
        context,
        title,
        (_) => SettingsSlider(
          title: title,
          value: value.clamp(min, max),
          min: min,
          max: max,
          step: step,
          trackDirection: TextDirection.ltr,
          divisions: divisions,
          format: format,
          onChanged: enabled ? onChanged : null,
          onChangeEnd: enabled ? onChangeEnd : null,
        ),
        id: searchId,
      );
    }
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: AppText.body.copyWith(
                      color: enabled
                          ? AppColors.textPrimary
                          : AppColors.textTertiary,
                    ),
                  ),
                ),
                _valueBadge(format(value), enabled: enabled),
              ],
            ),
            // On the TV a remote has no touch: Up/Down must move between rows
            // and only Left/Right change the value. Flutter's slider does that
            // in directional navigation mode; otherwise Up/Down adjust it and
            // focus can never leave the slider.
            MediaQuery(
              data: MediaQuery.of(context).copyWith(
                navigationMode: _isTv
                    ? NavigationMode.directional
                    : MediaQuery.navigationModeOf(context),
              ),
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: AppColors.accent,
                  thumbColor: AppColors.accent,
                  inactiveTrackColor: AppColors.hairline,
                  overlayColor: AppColors.accentSoft,
                  trackHeight: 4,
                ),
                child: Slider(
                  value: value.clamp(min, max),
                  min: min,
                  max: max,
                  divisions: divisions,
                  label: format(value),
                  onChanged: enabled ? onChanged : null,
                  onChangeEnd: enabled ? onChangeEnd : null,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return _TvSliderFrame(child: row);
  }

  Widget _bufferSlider({
    String? searchId,
    required String title,
    required double value,
    required double min,
    required double max,
    required double step,
    required String Function(double) format,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onChangeEnd,
  }) => _sliderRow(
    searchId: searchId,
    title: title,
    value: value,
    min: min,
    max: max,
    step: step,
    enabled: _prefs.customBufferEnabled,
    format: format,
    onChanged: onChanged,
    onChangeEnd: onChangeEnd,
  );

  // ── Groups ───────────────────────────────────────────────────────────────

  Widget _memoryGroup(AppLocalizations l10n) {
    final canUse = _nativeLimitMb >= 32;
    return SettingsCard(
      children: [
        SettingsTile(
          icon: Icons.memory_rounded,
          searchId: 'androidNativeCache',
          title: l10n.androidNativeCache,
          subtitle: canUse
              ? l10n.androidNativeCacheDescription
              : l10n.androidNativeCacheUnavailable,
          subtitleMaxLines: null,
          trailing: Switch(
            activeThumbColor: useMobileSettings ? null : AppColors.accent,
            value: _prefs.phoneNativeCacheEnabled,
            onChanged: !canUse && !_prefs.phoneNativeCacheEnabled
                ? null
                : (value) async {
                    await _prefs.setPhoneNativeCacheEnabled(value);
                    if (mounted) setState(() {});
                  },
          ),
        ),
        if (canUse && _deviceMemoryMb > 0) ...[
          if (_isTv) _divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: Text(
              l10n.bufferMemoryInfo(
                (_deviceMemoryMb / 1024).ceil().toString(),
                _nativeLimitMb.toString(),
              ),
              style: AppText.caption.copyWith(
                color: _isTv
                    ? AppColors.textTertiary
                    : SettingsPresentation.subtitleColor(context),
                height: 1.4,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _bufferGroup(AppLocalizations l10n) {
    final on = _prefs.customBufferEnabled;
    return SettingsCard(
      children: [
        SettingsTile(
          icon: Icons.tune_rounded,
          searchId: 'customBuffer',
          title: l10n.customBuffer,
          subtitle: l10n.customBufferDescription,
          subtitleMaxLines: null,
          trailing: Switch(
            activeThumbColor: useMobileSettings ? null : AppColors.accent,
            value: on,
            onChanged: (v) async {
              if (v) await _prefs.seedCustomBufferFromPresetsIfNew();
              await _prefs.setCustomBufferEnabled(v);
              if (!mounted) return;
              setState(_syncSliders);
            },
          ),
        ),
        if (on) ...[
          if (_isTv) _divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
            child: Text(
              l10n.customBufferWarning,
              style: AppText.caption.copyWith(
                color: _isTv
                    ? AppColors.textTertiary
                    : SettingsPresentation.subtitleColor(context),
                height: 1.4,
              ),
            ),
          ),
          _bufferSlider(
            searchId: 'customBufMin',
            title: l10n.customBufMin,
            value: _min,
            min: 5,
            max: 1200,
            step: 5,
            format: (v) => formatBufferSeconds(v.round()),
            onChanged: (v) => setState(() => _min = v),
            onChangeEnd: (v) => _prefs.setCustomBufMinSecs(v.round()),
          ),
          _bufferSlider(
            searchId: 'customBufMax',
            title: l10n.customBufMax,
            value: _max,
            min: 5,
            max: 1200,
            step: 5,
            format: (v) => formatBufferSeconds(v.round()),
            onChanged: (v) => setState(() => _max = v),
            onChangeEnd: (v) => _prefs.setCustomBufMaxSecs(v.round()),
          ),
          _bufferSlider(
            searchId: 'customBufStart',
            title: l10n.customBufStart,
            value: _start,
            min: 1,
            max: 30,
            step: 1,
            format: (v) => formatBufferSeconds(v.round()),
            onChanged: (v) => setState(() => _start = v),
            onChangeEnd: (v) => _prefs.setCustomBufStartSecs(v.round()),
          ),
          _bufferSlider(
            searchId: 'customBufRebuffer',
            title: l10n.customBufRebuffer,
            value: _rebuffer,
            min: 1,
            max: 60,
            step: 1,
            format: (v) => formatBufferSeconds(v.round()),
            onChanged: (v) => setState(() => _rebuffer = v),
            onChangeEnd: (v) => _prefs.setCustomBufRebufferSecs(v.round()),
          ),
          _bufferSlider(
            searchId: 'customBufBack',
            title: l10n.customBufBack,
            value: _back,
            min: 0,
            max: 120,
            step: 5,
            format: (v) => formatBufferSeconds(v.round()),
            onChanged: (v) => setState(() => _back = v),
            onChangeEnd: (v) => _prefs.setCustomBufBackSecs(v.round()),
          ),
          _bufferSlider(
            searchId: 'customBufMemory',
            title: l10n.customBufMemory,
            value: _memory,
            min: 32,
            max: _bufferMemoryMax,
            step: 32,
            format: (v) => formatBufferMemory(v.round()),
            onChanged: (v) => setState(() => _memory = v),
            onChangeEnd: (v) => _prefs.setCustomBufMemoryMb(v.round()),
          ),
          SettingsAnchoredRow(
            id: 'bufferResetDefaults',
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  onPressed: () async {
                    await _prefs.resetCustomBuffer();
                    if (mounted) setState(_syncSliders);
                  },
                  icon: const Icon(Icons.restart_alt_rounded, size: 18),
                  key: const ValueKey('buffer-reset'),
                  label: Text(l10n.bufferResetDefaults),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.accent,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _diskGroup(AppLocalizations l10n) => SettingsCard(
    children: [
      SettingsTile(
        icon: Icons.storage_rounded,
        searchId: 'androidDiskCache',
        title: l10n.androidDiskCache,
        subtitle: l10n.androidDiskCacheDescription,
        subtitleMaxLines: null,
        trailing: Switch(
          activeThumbColor: useMobileSettings ? null : AppColors.accent,
          value: _prefs.phoneDiskCacheEnabled,
          onChanged: (value) async {
            await _prefs.setPhoneDiskCacheEnabled(value);
            if (mounted) setState(() {});
          },
        ),
      ),
      if (_isTv) _divider(),
      _sliderRow(
        searchId: 'bufferCacheSize',
        title: l10n.bufferCacheSize,
        value: _diskGb,
        min: 1,
        max: 20,
        step: 1,
        enabled: _prefs.phoneDiskCacheEnabled,
        format: (v) => '${v.round()} GB',
        onChanged: (v) => setState(() => _diskGb = v),
        onChangeEnd: (v) => _prefs.setPhoneDiskCacheGb(v.round()),
      ),
    ],
  );

  Widget _prefetchSwitch({
    required IconData icon,
    String? searchId,
    required String title,
    required String subtitle,
    required bool value,
    required Future<void> Function(bool) onChanged,
  }) => SettingsTile(
    icon: icon,
    searchId: searchId,
    title: title,
    subtitle: subtitle,
    subtitleMaxLines: null,
    trailing: Switch(
      activeThumbColor: useMobileSettings ? null : AppColors.accent,
      value: value,
      onChanged: (v) async {
        await onChanged(v);
        if (mounted) setState(() {});
      },
    ),
  );

  Widget _prefetchGroup(AppLocalizations l10n) => SettingsCard(
    children: [
      _prefetchSwitch(
        icon: Icons.downloading_rounded,
        searchId: 'cacheNextEpisodeEarly',
        title: l10n.cacheNextEpisodeEarly,
        subtitle: l10n.cacheNextEpisodeEarlyDescription,
        value: _prefs.cacheNextEpisodeEarly,
        onChanged: (v) => _prefs.setCacheNextEpisodeEarly(v),
      ),
    ],
  );

  Widget _sectionLabel(String label, {bool first = false}) =>
      SettingsSectionLabel(label, first: first);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final caches = widget.showCaches && _loaded;
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: l10n.bufferAndCache,
      body: SettingsSearchList(
        padding: const EdgeInsets.only(top: 4, bottom: 32),
        children: [
          if (caches) ...[
            _sectionLabel(l10n.bufferSectionMemory, first: true),
            _memoryGroup(l10n),
          ],
          _sectionLabel(l10n.bufferSectionBuffer, first: !caches),
          _bufferGroup(l10n),
          if (caches) ...[
            _sectionLabel(l10n.bufferSectionDisk),
            _diskGroup(l10n),
            const SizedBox(height: 16),
            SettingsCard(
              children: [
                SettingsTile(
                  icon: Icons.delete_outline_rounded,
                  searchId: 'androidCacheClear',
                  title: l10n.androidCacheClear,
                  subtitle:
                      '${(_diskBytes / (1024 * 1024)).toStringAsFixed(1)} MB',
                  onTap: _clearing ? null : _clear,
                ),
              ],
            ),
          ],
          _sectionLabel(l10n.bufferSectionPrefetch),
          _prefetchGroup(l10n),
          if (widget.showCaches && !_loaded && !_unavailable)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (widget.showCaches && _unavailable)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Text(
                l10n.androidCacheUnavailable,
                style: AppText.caption.copyWith(
                  color: _isTv
                      ? AppColors.textTertiary
                      : SettingsPresentation.subtitleColor(context),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: Text(
              widget.showCaches
                  ? l10n.androidPlayerCacheNote
                  : l10n.customBufNote,
              style: AppText.caption.copyWith(
                color: _isTv
                    ? AppColors.textTertiary
                    : SettingsPresentation.subtitleColor(context),
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// TV only: outlines a slider row while its slider has focus, the same way
/// settings rows show focus. A bare slider shows almost nothing on focus, so
/// the remote gave no sign of which slider Left/Right would change.
class _TvSliderFrame extends StatefulWidget {
  const _TvSliderFrame({required this.child});

  final Widget child;

  @override
  State<_TvSliderFrame> createState() => _TvSliderFrameState();
}

class _TvSliderFrameState extends State<_TvSliderFrame> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (f) {
      if (f != _focused) setState(() => _focused = f);
    },
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: BoxDecoration(
        color: _focused ? AppColors.accentSoft : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _focused ? AppColors.accent : Colors.transparent,
          width: 2,
        ),
      ),
      child: widget.child,
    ),
  );
}
