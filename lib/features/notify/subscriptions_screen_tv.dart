import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/repository/catalogue_repository.dart';
import '../../core/models/media_item.dart';
import '../../core/models/provider_info.dart';
import '../../core/notify/subscription_store.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_back_button.dart';
import '../../core/tv/tv_list_focusable.dart';
import '../../core/tv/tv_settings_panel.dart';
import '../../core/ui/states.dart';
import '../detail/detail_screen.dart';
import '../../l10n/l10n.dart';

/// TV Notifications / Subscriptions list — D-pad focusable vertical list of
/// subscribed shows. Reuses the existing subscription row widget (ListTile +
/// cover) and [_openDetail] logic from the phone screen unchanged; only the
/// interaction model shifts from tap to D-pad + OK via [TvFocusable].
///
/// The phone [SubscriptionsScreen] stays byte-identical except for the single
/// `if (sl<AppMode>().isTv) return const SubscriptionsScreenTv();` branch
/// added at the top of [_SubscriptionsScreenState.build].
class SubscriptionsScreenTv extends StatefulWidget {
  const SubscriptionsScreenTv({super.key});

  @override
  State<SubscriptionsScreenTv> createState() => _SubscriptionsScreenTvState();
}

class _SubscriptionsScreenTvState extends State<SubscriptionsScreenTv> {
  SubscriptionStore get _store => sl<SubscriptionStore>();

  Future<void> _openDetail(Subscription s) async {
    // From the settings panel the show needs the full width.
    final host = TvSettingsPanel.maybeOf(context)?.host();
    await (host ?? Navigator.of(context)).push(
      DetailScreen.route(
        MediaItem(
          id: s.url,
          title: s.title,
          url: s.url,
          type: ProviderType.anime,
          sourceId: s.sourceId,
          cover: s.cover,
          coverHeaders: s.coverHeaders,
        ),
      ),
    );
    if (mounted) setState(() {}); // reflect an unsubscribe done from the detail
  }

  String _sourceLabel(Subscription s) =>
      s.sourceName ??
      (s.sourceId.startsWith('cs:') ? s.sourceId.substring(3) : s.sourceId);

  static const _empty = EmptyState(
    icon: Icons.notifications_none_rounded,
    message:
        'No notifications yet.\nTap the bell on a show to get alerted '
        'when a new episode is out.',
  );

  /// What to say when the show's source isn't installed here.
  String? _missingSource(Subscription s) {
    if (!sl.isRegistered<CatalogueRepository>() ||
        sl<CatalogueRepository>().hasSource(s.sourceId)) {
      return null;
    }
    return s.sourceName != null
        ? context.l10n.installSourceForAlerts(s.sourceName!)
        : context.l10n.installShowSourceForAlerts;
  }

  Widget _cover(Subscription s) => ClipRRect(
    borderRadius: BorderRadius.circular(6),
    child: SizedBox(
      width: 44,
      height: 62,
      child: (s.cover != null && s.cover!.isNotEmpty)
          ? CachedNetworkImage(
              imageUrl: s.cover!,
              httpHeaders: s.coverHeaders,
              fit: BoxFit.cover,
              // 44x62 thumb: decode small, not full poster.
              memCacheWidth: 132,
              errorWidget: (_, _, _) => ColoredBox(color: AppColors.surface2),
            )
          : ColoredBox(color: AppColors.surface2),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final subs = _store.all();
    if (TvSettingsPanel.maybeOf(context) != null) {
      if (subs.isEmpty) return _empty;
      return ListView(
        padding: const EdgeInsets.only(bottom: 14),
        children: [
          for (final s in subs)
            TvSettingsRow(
              height: 70,
              title: s.title,
              detail: _missingSource(s) ?? _sourceLabel(s),
              leading: _cover(s),
              onTap: () => _openDetail(s),
            ),
        ],
      );
    }
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TvBackHeader(title: context.l10n.notifications),
            // ── Subscription list ─────────────────────────────────────────
            Expanded(
              child: subs.isEmpty
                  ? _empty
                  : ListView.separated(
                      clipBehavior: Clip.none,
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      itemCount: subs.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, color: AppColors.hairline),
                      itemBuilder: (context, i) {
                        final s = subs[i];
                        return TvListFocusable(
                          autofocus: i == 0,
                          semanticLabel: s.title,
                          onTap: () => _openDetail(s),
                          child: ListTile(
                            leading: _cover(s),
                            title: Text(
                              s.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.body.copyWith(
                                color: AppColors.textPrimary,
                              ),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(_sourceLabel(s), style: AppText.caption),
                                // The source isn't installed here, so alerts
                                // can't run until it is.
                                if (_missingSource(s) case final message?)
                                  Text(
                                    message,
                                    style: AppText.caption.copyWith(
                                      color: AppColors.accent,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
