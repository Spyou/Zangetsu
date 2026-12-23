import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/app_mode.dart';
import '../../core/ui/source_icon_tile.dart';
import '../../core/di/injector.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/provider/provider_registry.dart';
import '../../core/provider/provider_repo_registry.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_action_chip.dart';
import '../../core/tv/tv_back_button.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/tv/tv_list_focusable.dart';
import '../../core/tv/tv_row_list_nav.dart';
import '../../core/tv/tv_text_field.dart';
import '../../core/ui/states.dart';
import 'bloc/sources_bloc.dart';
import 'locked_sources_banner.dart';
import 'bloc/sources_event.dart';
import 'bloc/sources_state.dart';
import 'source_settings_screen.dart';
import 'sources_search_field.dart';
import 'repo_sources_view.dart';
import '../../core/profiles/profile_sources.dart';
import '../../core/ui/global_messenger.dart';
import '../../core/ui/app_dialog.dart';
import '../../l10n/l10n.dart';
import 'package:watch_app/features/settings/settings_route.dart';

part 'zangetsu_sources_screen_phone.dart';
part 'zangetsu_sources_screen_tv.dart';

/// Dedicated Zangetsu (JS provider) ecosystem screen — Installed and
/// Repositories as two tabs. Self-contained: creates its own [SourcesBloc]
/// so it works whether pushed standalone or from the Providers hub.
///
/// Phone and TV share this file (`if (sl<AppMode>().isTv)`); every lifted
/// widget below is copied byte-identical from `sources_screen.dart` /
/// `sources_screen_tv.dart` — only the host screen around them is new.
class ZangetsuSourcesScreen extends StatelessWidget {
  const ZangetsuSourcesScreen({super.key, this.openToRepos = false});

  /// Opens straight to the Repositories tab (phone only — TV keeps its own
  /// default) — used by the reading-mode source picker's install CTA, which
  /// has nothing to show on Installed anyway.
  final bool openToRepos;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => SourcesBloc(
        registry: sl<ProviderRegistry>(),
        repos: sl<ProviderReposRegistry>(),
      ),
      child: sl<AppMode>().isTv
          ? const _ZTvView()
          : _ZPhoneView(openToRepos: openToRepos),
    );
  }
}
