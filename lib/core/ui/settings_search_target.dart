import 'dart:async';

import 'package:flutter/material.dart';

import '../tv/tv_settings_panel.dart';
import 'animation_prefs.dart';
import 'settings_widgets.dart';

/// Carries a single search result into its destination route.
class SettingsSearchTarget extends InheritedWidget {
  SettingsSearchTarget({
    super.key,
    required String title,
    String? id,
    required super.child,
  }) : _match = _SearchMatch(title, id);

  final _SearchMatch _match;

  static SettingsSearchTarget? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsSearchTarget>();

  static Widget reveal(
    BuildContext context,
    String title,
    Widget Function(FocusNode?) buildRow, {
    bool focus = false,
    String? id,
    bool onlyById = false,
  }) {
    final match = _of(context)?._match;
    if (match == null ||
        (match.id == null
            ? onlyById || title != match.title
            : id != match.id)) {
      return buildRow(null);
    }
    return _SearchReveal(match: match, focus: focus, buildRow: buildRow);
  }

  @override
  bool updateShouldNotify(SettingsSearchTarget oldWidget) =>
      _match != oldWidget._match;
}

class _SearchMatch {
  _SearchMatch(this.title, this.id);

  final String title;
  final String? id;
  bool revealed = false;
}

/// Search destinations lay out their finite row list eagerly so a match can
/// be revealed even when it starts outside the viewport.
class SettingsSearchList extends StatelessWidget {
  const SettingsSearchList({
    super.key,
    required this.children,
    this.padding,
    this.clipBehavior = Clip.hardEdge,
    this.scrollDirection = Axis.vertical,
  });

  final List<Widget> children;
  final EdgeInsetsGeometry? padding;
  final Clip clipBehavior;
  final Axis scrollDirection;

  List<Widget> _buildChildren(BuildContext context) =>
      SettingsSearchTarget._of(context) == null
      ? children
      : [
          if (scrollDirection == Axis.vertical)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            )
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
        ];

  Widget asSliver(BuildContext context, {double maxWidth = 720}) =>
      SliverLayoutBuilder(
        builder: (context, constraints) {
          final gutter = ((constraints.crossAxisExtent - maxWidth) / 2).clamp(
            0.0,
            double.infinity,
          );
          return SliverPadding(
            padding: (padding ?? EdgeInsets.zero).add(
              EdgeInsets.symmetric(horizontal: gutter),
            ),
            sliver: SliverList.list(children: _buildChildren(context)),
          );
        },
      );

  @override
  Widget build(BuildContext context) => ListView(
    padding: padding,
    // Rows scrolled out of the TV settings panel must not paint over its title.
    clipBehavior:
        scrollDirection == Axis.vertical &&
            TvSettingsPanel.maybeOf(context) != null
        ? Clip.hardEdge
        : clipBehavior,
    scrollDirection: scrollDirection,
    children: _buildChildren(context),
  );
}

class _SearchReveal extends StatefulWidget {
  const _SearchReveal({
    required this.match,
    required this.focus,
    required this.buildRow,
  });

  final _SearchMatch match;
  final bool focus;
  final Widget Function(FocusNode?) buildRow;

  @override
  State<_SearchReveal> createState() => _SearchRevealState();
}

class _SearchRevealState extends State<_SearchReveal> {
  late final FocusNode? _focusNode = widget.focus ? FocusNode() : null;
  bool _highlighted = false;
  Timer? _clearHighlight;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  Future<void> _reveal() async {
    if (!mounted || widget.match.revealed) return;
    widget.match.revealed = true;
    await Scrollable.ensureVisible(
      context,
      alignment: 0.35,
      duration: _reduceMotion(context)
          ? Duration.zero
          : const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    _focusNode?.requestFocus();
    setState(() => _highlighted = true);
    _clearHighlight = Timer(
      const Duration(milliseconds: 1000),
      () => setState(() => _highlighted = false),
    );
  }

  @override
  void dispose() {
    _clearHighlight?.cancel();
    _focusNode?.dispose();
    super.dispose();
  }

  bool _reduceMotion(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context) ||
      (widget.match.id != null && !AnimationPrefs.listAnimations);

  @override
  Widget build(BuildContext context) {
    final accent = SettingsPresentation.accent(
      context,
      SettingsPresentation.cardColor(context),
    );
    return AnimatedContainer(
      key: const ValueKey('settings-search-highlight'),
      duration: _reduceMotion(context)
          ? Duration.zero
          : const Duration(milliseconds: 260),
      foregroundDecoration: BoxDecoration(
        color: _highlighted
            ? accent.withValues(alpha: 0.18)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(16),
      ),
      child: widget.buildRow(_focusNode),
    );
  }
}
