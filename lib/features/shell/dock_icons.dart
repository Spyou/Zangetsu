import 'package:flutter/material.dart';
import 'package:solar_icons/solar_icons.dart';

import '../../core/ui/nav_prefs.dart';

/// Mobile dock and Settings preview use the same filled glyph in both states.
IconData dockIconFor(DockTab tab) => switch (tab) {
  DockTab.home => SolarIconsBold.home,
  DockTab.myList => SolarIconsBold.bookmark,
  DockTab.downloads => SolarIconsBold.download,
  DockTab.history => SolarIconsBold.history,
  DockTab.sources => SolarIconsBold.widget,
  DockTab.search => SolarIconsOutline.roundedMagnifier,
  DockTab.profile => SolarIconsBold.userRounded,
};

/// Balances the visible silhouette inside Solar Bold's common font box.
double dockIconSizeFor(DockTab tab) => switch (tab) {
  DockTab.myList => 21.0,
  _ => 22.5,
};
