part of 'search_screen.dart';

/// Which ecosystem's per-source filter sheet [sourceId] opens — Aniyomi for
/// `ani:` ids, Mihon for `mihon:` ids, or null for everything else (no
/// per-source filter button shown). Drives the filter icon on the
/// single-source control row ([_SearchViewState._sourceFilterAction]) and both
/// source-section headers. A top-level function (same pattern as
/// [searchFilterSections]) so it's unit-testable without pumping the sheet.
enum SourceFilterEcosystem { aniyomi, mihon }

SourceFilterEcosystem? sourceFilterEcosystemOf(String sourceId) {
  if (sourceId.startsWith('ani:')) return SourceFilterEcosystem.aniyomi;
  if (sourceId.startsWith('mihon:')) return SourceFilterEcosystem.mihon;
  return null;
}

/// The filter sheet's "no sources" state. Anime mode's wording (a bare,
/// button-less line) is unchanged; a reading mode gets a reading-specific
/// message and an install CTA — same wording/route as the source picker's
/// install CTA and Home's [HomeLoadedEmptyView].
class SearchSourcesEmptyView extends StatelessWidget {
  const SearchSourcesEmptyView({
    super.key,
    required this.mode,
    required this.onInstallSources,
  });

  final ContentMode mode;
  final VoidCallback onInstallSources;

  @override
  Widget build(BuildContext context) {
    if (!mode.isReading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Center(
          child: Text(context.l10n.noSourcesInstalled, style: AppText.body),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: EmptyState(
        icon: Icons.source_outlined,
        message: context.l10n.noModeSourcesYet(
          contentModeLabel(context.l10n, mode),
        ),
        actionLabel: context.l10n.browseRepositories,
        onAction: onInstallSources,
      ),
    );
  }
}
