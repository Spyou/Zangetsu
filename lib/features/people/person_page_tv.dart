part of 'person_page.dart';

// ─────────────────────────────────────────────────────────────────────────────
// _PersonPageTv — the person page laid out for the TV.
//
// The phone page is a touch grid of GestureDetectors, which the D-pad cannot
// focus: on the TV nothing on it could take focus, so the page could not
// scroll and the three-column grid sized for a phone sat below the first
// screen, out of reach. This layout keeps the same data but shows the titles
// as a row of focusable poster cards (only what the TV can play: anime,
// films and series, never manga or novels), then the voice actors as a row
// of focusable portraits. OK on a card opens the title like the detail
// page's Relations row does; Back pops the page.
// ─────────────────────────────────────────────────────────────────────────────

/// Width of a title card in the TV "Appears in" row.
const double _kTvPersonCardWidth = 132;

/// Left and right inset of the TV person page.
const double _kTvPersonEdge = 48;

/// The TV body of [PersonPage]: header, short bio, a focusable row of the
/// titles the person appears in, and a focusable row of linked people.
class _PersonPageTv extends StatelessWidget {
  const _PersonPageTv({
    required this.person,
    required this.future,
    required this.onOpenWork,
    required this.onOpenRelated,
    this.backdrop,
  });

  /// The show's full-screen art drawn behind the page, or null for the plain
  /// page colour.
  final Widget? backdrop;

  /// The person whose page this is; its name shows while the profile loads.
  final PersonRef person;

  /// The profile load started by [PersonPage]'s state.
  final Future<PersonProfile?> future;

  /// Opens one of the person's titles.
  final void Function(PersonWork) onOpenWork;

  /// Opens a linked person's page (a character's voice actor).
  final void Function(PersonRef) onOpenRelated;

  @override
  Widget build(BuildContext context) {
    final page = Scaffold(
      backgroundColor: backdrop == null ? AppColors.bg : Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        automaticallyImplyLeading: false,
        toolbarHeight: 60,
        titleSpacing: 16,
        title: Row(
          children: [
            const TvBackButton(),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                person.name,
                style: AppText.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
      body: FutureBuilder<PersonProfile?>(
        future: future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return Center(
              child: CircularProgressIndicator(color: AppColors.accent),
            );
          }
          final p = snap.data;
          if (p == null) {
            return const EmptyState(
              icon: Icons.person_off_outlined,
              message: 'Couldn’t load this profile',
            );
          }
          return _content(context, p);
        },
      ),
    );
    final art = backdrop;
    if (art == null) return page;
    return ColoredBox(
      color: AppColors.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // The show's art fills the whole screen, dimmed evenly so the
          // header reads anywhere, and a little more towards the rows.
          art,
          ColoredBox(color: AppColors.bg.withValues(alpha: 0.55)),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  AppColors.bg.withValues(alpha: 0),
                  AppColors.bg.withValues(alpha: 0.6),
                ],
                stops: const [0.35, 1],
              ),
            ),
          ),
          page,
        ],
      ),
    );
  }

  /// The loaded page. The header stays pinned at the top, whole, and only
  /// the rows under it scroll: the header has nothing to focus, so when it
  /// scrolled with the rows the first focused row pushed the portrait off
  /// the top and Up could never bring it back. Only watchable titles are
  /// listed: the TV cannot open manga or novels, so reading works are left
  /// out.
  Widget _content(BuildContext context, PersonProfile p) {
    final works = tvWatchableWorks(p.works);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(p),
        Expanded(child: _rows(p, works)),
      ],
    );
  }

  /// The scrolling part of the page: the titles row and the linked people.
  /// Clipped at its top edge so rows scrolled up slide under the header
  /// instead of over it.
  Widget _rows(PersonProfile p, List<PersonWork> works) {
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      clipBehavior: Clip.hardEdge,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (works.isNotEmpty) ...[
            _label(
              person.source == PersonSource.anilistStaff
                  ? 'Roles'
                  : 'Appears in',
            ),
            _TvPersonWorksRow(works: works, onOpen: onOpenWork),
          ],
          if (p.related.isNotEmpty) ...[
            _label('Voiced by'),
            _TvPersonRelatedRow(
              people: p.related,
              onOpen: onOpenRelated,
              autofocusFirst: works.isEmpty,
            ),
          ],
        ],
      ),
    );
  }

  /// Portrait, names, the subtitle chip and up to three lines of bio, kept
  /// short so the rows below get most of the screen.
  Widget _header(PersonProfile p) {
    final bio = p.description;
    return Padding(
      padding: const EdgeInsets.fromLTRB(_kTvPersonEdge, 8, _kTvPersonEdge, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: SizedBox(
              width: 90,
              height: 120,
              child: (p.photo != null && p.photo!.isNotEmpty)
                  ? CachedNetworkImage(
                      imageUrl: p.photo!,
                      fit: BoxFit.cover,
                      memCacheWidth: 336,
                      placeholder: (_, _) =>
                          Container(color: AppColors.surface2),
                      errorWidget: (_, _, _) => const _PortraitFallback(),
                    )
                  : const _PortraitFallback(),
            ),
          ),
          const SizedBox(width: 24),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(p.name, style: AppText.title),
                if (p.nativeName != null && p.nativeName!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(p.nativeName!, style: AppText.body),
                ],
                if (p.subtitle != null && p.subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.accentSoft,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      p.subtitle!,
                      style: AppText.caption.copyWith(
                        color: AppColors.accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
                if (bio != null && bio.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    bio,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.body,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// A section title above a row.
  Widget _label(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(_kTvPersonEdge, 18, _kTvPersonEdge, 8),
    child: Text(text, style: AppText.overline),
  );
}

/// The works the TV can open: anime, films and series. Manga and novels are
/// dropped, since the TV has no reader for them.
@visibleForTesting
List<PersonWork> tvWatchableWorks(List<PersonWork> works) => [
  for (final w in works)
    if (!w.isReading) w,
];

/// The person's titles as a row of D-pad poster cards. The first card takes
/// focus when the page opens; OK opens the title.
class _TvPersonWorksRow extends StatelessWidget {
  const _TvPersonWorksRow({required this.works, required this.onOpen});

  /// The titles to show, already filtered to watchable ones.
  final List<PersonWork> works;

  /// Opens a title.
  final void Function(PersonWork) onOpen;

  @override
  Widget build(BuildContext context) {
    final wide = posterLayout(context) == PosterCardLayout.wide;
    final artHeight = wide
        ? _kTvPersonCardWidth * 9 / 16
        : _kTvPersonCardWidth * 3 / 2;
    return SizedBox(
      // Art, the title line under it, and room for the focus lift.
      height: artHeight + 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsets.symmetric(horizontal: _kTvPersonEdge),
        itemCount: works.length,
        separatorBuilder: (_, _) => const SizedBox(width: 18),
        itemBuilder: (context, i) {
          final w = works[i];
          final role = w.subtitle;
          return SizedBox(
            key: ValueKey('tv-person-work-$i'),
            width: _kTvPersonCardWidth,
            child: TvPosterTile(
              autofocus: i == 0,
              title: w.title,
              imageUrl: w.cover,
              tags: [if (role != null && role.isNotEmpty) role],
              onTap: () => onOpen(w),
            ),
          );
        },
      ),
    );
  }
}

/// Linked people (a character's voice actors) as a row of focusable round
/// portraits; OK opens that person's page.
class _TvPersonRelatedRow extends StatelessWidget {
  const _TvPersonRelatedRow({
    required this.people,
    required this.onOpen,
    this.autofocusFirst = false,
  });

  /// The people to show.
  final List<PersonRef> people;

  /// Opens a person's page.
  final void Function(PersonRef) onOpen;

  /// Focus the first portrait on open, for pages with no titles row.
  final bool autofocusFirst;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return SizedBox(
      height: 120,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: const EdgeInsets.fromLTRB(
          _kTvPersonEdge,
          4,
          _kTvPersonEdge,
          0,
        ),
        itemCount: people.length,
        separatorBuilder: (_, _) => const SizedBox(width: 18),
        itemBuilder: (context, i) {
          final r = people[i];
          final photo = r.photo;
          return TvFocusable(
            key: ValueKey('tv-person-related-$i'),
            autofocus: autofocusFirst && i == 0,
            variant: TvFocusVariant.none,
            onTap: () => onOpen(r),
            semanticLabel: r.name,
            builder: (focused) => ExcludeSemantics(
              child: SizedBox(
                width: 84,
                child: Column(
                  children: [
                    AnimatedScale(
                      scale: focused ? 1.08 : 1,
                      duration: const Duration(milliseconds: 160),
                      child: Container(
                        width: 72,
                        height: 72,
                        padding: const EdgeInsets.all(2.5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: focused ? Colors.white : Colors.transparent,
                        ),
                        child: ClipOval(
                          child: photo != null && photo.isNotEmpty
                              ? CachedNetworkImage(
                                  imageUrl: photo,
                                  fit: BoxFit.cover,
                                  memCacheWidth: (72 * dpr).round(),
                                  placeholder: (_, _) =>
                                      ColoredBox(color: AppColors.surface2),
                                  errorWidget: (_, _, _) =>
                                      const _PortraitFallback(),
                                )
                              : const _PortraitFallback(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      r.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
