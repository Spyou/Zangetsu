import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import 'tv_settings_panel.dart';

/// Two rounded panels side by side: a short menu on the left, and what it
/// opens on the right. Right and OK go in, Left and Back come out.
class TvTwoPanels extends StatefulWidget {
  const TvTwoPanels({
    super.key,
    required this.left,
    required this.leftFocus,
    required this.page,
    required this.help,
    required this.open,
    required this.host,
    this.onInPanelChanged,
  });

  final Widget left;

  /// The menu row that matches [page]; focus returns to it.
  final FocusNode Function() leftFocus;

  /// The first page of the right panel, usually a [TvSettingsPanelPage].
  final Widget page;

  /// The line at the bottom of the right panel.
  final ValueNotifier<String?> help;

  /// See [TvSettingsPanel.open] and [TvSettingsPanel.host].
  final Future<void> Function(Widget page) open;
  final NavigatorState? Function() host;

  /// Focus went into the right panel or came back out.
  final VoidCallback? onInPanelChanged;

  @override
  State<TvTwoPanels> createState() => TvTwoPanelsState();
}

class TvTwoPanelsState extends State<TvTwoPanels> {
  final _navKey = GlobalKey<NavigatorState>();
  final _scope = FocusScopeNode(debugLabel: 'tv-right-panel');
  late final _policy = _TvPanelsPolicy(_onDirection);
  late final _observer = _TvPanelObserver(_onRoute);

  /// Focus is in the right panel. Until it is, that panel takes no focus at
  /// all, so changing its page can't pull the cursor over.
  bool _inPanel = false;

  bool get inPanel => _inPanel;
  BuildContext? get panelContext => _navKey.currentContext;

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  void _setInPanel(bool value) {
    if (_inPanel == value) return;
    setState(() => _inPanel = value);
    widget.onInPanelChanged?.call();
  }

  /// Moves focus to the first row of the right panel.
  void enter() {
    if (_inPanel) return;
    _setInPanel(true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_inPanel) return;
      final first = _scope.traversalDescendants
          .where((n) => n is! FocusScopeNode && n.canRequestFocus)
          .firstOrNull;
      if (first != null) {
        first.requestFocus();
      } else {
        _leave(); // an empty list, e.g. no notifications yet
      }
    });
  }

  /// Back to the menu, closing any page still open in the panel.
  void _leave() {
    _closePages();
    widget.leftFocus().requestFocus();
    _setInPanel(false);
  }

  void _closePages() =>
      _navKey.currentState?.popUntil((route) => route.isFirst);

  /// A menu row took focus by itself, by touch for example.
  void onLeftFocused() {
    if (!_inPanel) return;
    _closePages();
    _setInPanel(false);
  }

  /// One Back press: closes a page in the panel, then leaves the panel.
  void back() {
    final nav = _navKey.currentState;
    if (nav != null && nav.canPop()) {
      nav.maybePop();
    } else if (_inPanel) {
      _leave();
    }
  }

  /// Opens [page] on top of the right panel's first page.
  Future<void> push(Widget page) async {
    final nav = _navKey.currentState;
    if (nav == null) return;
    // Set before the page builds, so its first row can take focus.
    _setInPanel(true);
    await nav.push<void>(TvPanelRoute<void>(builder: (_) => page));
  }

  void _onRoute() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // A page can also be opened by touch, with focus still on the left.
      if (_navKey.currentState?.canPop() ?? false) _setInPanel(true);
    });
  }

  /// Left and Right between the panels. True when the move was made here.
  bool _onDirection(FocusNode node, TraversalDirection direction) {
    if (node != _scope && !node.ancestors.contains(_scope)) {
      if (direction == TraversalDirection.right) {
        enter();
        return true;
      }
      return false;
    }
    if (direction != TraversalDirection.left) return false;
    final from = node.rect;
    final hasLeftInRow =
        node.nearestScope?.traversalDescendants.any(
          (n) =>
              n != node &&
              n.canRequestFocus &&
              (n.rect.center.dy - from.center.dy).abs() <= from.height * 0.6 &&
              n.rect.left < from.left - 1,
        ) ??
        false;
    if (hasLeftInRow) return false;
    Route<dynamic>? top;
    _navKey.currentState?.popUntil((route) {
      top = route;
      return true;
    });
    // Left in a sheet only moves inside it; Back closes it.
    if (top is! PopupRoute) back();
    return true;
  }

  @override
  Widget build(BuildContext context) => FocusTraversalGroup(
    policy: _policy,
    child: Row(
      // The TV menu is always on the left, whatever the language, so this
      // one stays next to it.
      textDirection: TextDirection.ltr,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TvPanelBox(width: 250, child: widget.left),
        const SizedBox(width: 12),
        // The page in there blocks the semantics of whatever is painted before
        // it; without a container TalkBack would lose the menu.
        Expanded(
          child: Semantics(container: true, child: TvPanelBox(child: _right())),
        ),
      ],
    ),
  );

  Widget _right() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: Listener(
          // Touching the panel (some TVs have a touch screen) opens it too.
          onPointerDown: (_) => _setInPanel(true),
          child: ExcludeFocus(
            excluding: !_inPanel,
            child: FocusScope(
              node: _scope,
              child: TvSettingsPanel(
                help: widget.help,
                open: widget.open,
                host: widget.host,
                child: Navigator(
                  key: _navKey,
                  observers: [_observer],
                  pages: [_TvPanelRootPage(child: widget.page)],
                  onDidRemovePage: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
      Container(
        height: 54,
        margin: const EdgeInsets.symmetric(horizontal: 26),
        alignment: AlignmentDirectional.centerStart,
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
          ),
        ),
        child: ValueListenableBuilder<String?>(
          valueListenable: widget.help,
          builder: (context, help, _) => Text(
            help ?? '',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppText.body.copyWith(
              fontSize: 14,
              height: 1.35,
              color: const Color(0xFFD3D3DC),
            ),
          ),
        ),
      ),
    ],
  );
}

/// Sends Left and Right to the panels first, wherever focus is in them.
class _TvPanelsPolicy extends ReadingOrderTraversalPolicy {
  _TvPanelsPolicy(this.onDirection);

  final bool Function(FocusNode node, TraversalDirection direction) onDirection;

  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) =>
      onDirection(currentNode, direction) ||
      super.inDirection(currentNode, direction);
}

class _TvPanelObserver extends NavigatorObserver {
  _TvPanelObserver(this.onChange);

  final VoidCallback onChange;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      onChange();
}

/// The right panel's first page, under any page opened from it.
class _TvPanelRootPage extends Page<void> {
  const _TvPanelRootPage({required this.child})
    : super(key: const ValueKey('tv-panel-root'));

  final Widget child;

  @override
  Route<void> createRoute(BuildContext context) => PageRouteBuilder<void>(
    settings: this,
    transitionDuration: Duration.zero,
    pageBuilder: (context, _, _) =>
        (ModalRoute.settingsOf(context)! as _TvPanelRootPage).child,
    transitionsBuilder: (context, _, secondary, child) =>
        MediaQuery.disableAnimationsOf(context)
        ? child
        : tvPanelFadeUnder(secondary, child),
  );
}

/// One rounded panel.
class TvPanelBox extends StatelessWidget {
  const TvPanelBox({super.key, required this.child, this.width});

  final Widget child;
  final double? width;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(28),
    ),
    foregroundDecoration: BoxDecoration(
      borderRadius: BorderRadius.circular(28),
      border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
    ),
    child: Material(type: MaterialType.transparency, child: child),
  );
}
