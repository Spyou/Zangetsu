import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_mode.dart';
import '../di/injector.dart';
import '../theme/app_colors.dart';
import 'tv_focusable.dart';
import 'tv_list_focusable.dart';
import 'tv_text_field.dart';

// For widgets shared by phone and TV: each helper returns the phone widget
// untouched off TV, and swaps in one the remote can use on TV.

bool get _isTv => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

/// [field] as a [TvTextField] on TV, where a plain one traps the arrows.
Widget tvTextField(TextField field) {
  if (!_isTv) return field;
  return TvTextField(
    key: field.key,
    controller: field.controller,
    focusNode: field.focusNode,
    decoration: _focusVisible(field.decoration ?? const InputDecoration()),
    autofocus: field.autofocus,
    enabled: field.enabled ?? true,
    obscureText: field.obscureText,
    keyboardType: field.keyboardType,
    textInputAction: field.textInputAction,
    textCapitalization: field.textCapitalization,
    autocorrect: field.autocorrect ?? true,
    enableSuggestions: field.enableSuggestions,
    enableIMEPersonalizedLearning: field.enableIMEPersonalizedLearning,
    inputFormatters: field.inputFormatters,
    maxLines: field.maxLines,
    minLines: field.minLines,
    maxLength: field.maxLength,
    style: field.style,
    cursorColor: field.cursorColor,
    onChanged: field.onChanged,
    onSubmitted: field.onSubmitted,
  );
}

/// Adds an accent outline while focused when the field has no focus look of
/// its own. The resting border is an outline too, so nothing shifts.
InputDecoration _focusVisible(InputDecoration base) {
  if (base.focusedBorder != null) return base;
  final border = base.border;
  final resting = border is OutlineInputBorder
      ? border
      : OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: border == InputBorder.none
              ? BorderSide.none
              : const BorderSide(color: AppColors.hairline),
        );
  return base.copyWith(
    border: resting,
    enabledBorder: base.enabledBorder ?? resting,
    focusedBorder: resting.copyWith(
      borderSide: BorderSide(color: AppColors.accent, width: 2),
    ),
  );
}

/// [card] as a [TvFocusable] on TV; a bare detector can't take focus.
Widget tvTapTarget(
  GestureDetector card, {
  required String label,
  double borderRadius = 16,
}) {
  if (!_isTv) return card;
  return TvFocusable(
    variant: TvFocusVariant.float,
    borderRadius: borderRadius,
    semanticLabel: label,
    onTap: card.onTap ?? () {},
    child: ExcludeSemantics(child: card.child),
  );
}

/// [row] as a [TvListFocusable] on TV, so its focus shows over opaque cards
/// and holding OK runs the long press.
Widget tvInkWell(InkWell row) {
  if (!_isTv) return row;
  return TvListFocusable(
    onTap: row.onTap ?? () {},
    onLongPress: row.onLongPress,
    child: row.child,
  );
}

/// On TV, Up/Down leave [slider] and only Left/Right change it.
Widget tvSlider(BuildContext context, Slider slider) {
  if (!_isTv) return slider;
  return MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(navigationMode: NavigationMode.directional),
    child: slider,
  );
}

/// Lets the remote scroll a page that has nothing to focus. Up/Down scroll
/// [child] until it reaches an end, then move on to the next control.
class TvScrollArea extends StatefulWidget {
  const TvScrollArea({super.key, required this.child});

  /// A vertical scroll view using the primary scroll controller.
  final Widget child;

  @override
  State<TvScrollArea> createState() => _TvScrollAreaState();
}

class _TvScrollAreaState extends State<TvScrollArea> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_scroll.hasClients) {
      return KeyEventResult.ignored;
    }
    final step = event.logicalKey == LogicalKeyboardKey.arrowDown
        ? 160.0
        : event.logicalKey == LogicalKeyboardKey.arrowUp
        ? -160.0
        : 0.0;
    if (step == 0) return KeyEventResult.ignored;
    final position = _scroll.position;
    final target = (position.pixels + step).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return KeyEventResult.ignored;
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (!_isTv) return widget.child;
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: PrimaryScrollController(controller: _scroll, child: widget.child),
    );
  }
}
