import '../../l10n/app_localizations.dart';

enum SettingsPageId {
  profiles,
  account,
  services,
  watchParty,
  sources,
  history,
  downloads,
  playback,
  playerAppearance,
  playerGestures,
  subtitles,
  playerEngine,
  manga,
  novel,
  appearance,
  interface,
  posters,
  notifications,
  privacy,
  about;

  String label(AppLocalizations l) => switch (this) {
    profiles => l.settingsProfiles,
    account => l.settingsAccountName,
    services => l.settingsConnectedServices,
    watchParty => l.watchParty,
    sources => l.sources,
    history => l.history,
    downloads => l.downloads,
    playback => l.playback,
    playerAppearance => l.settingsPlayerAppearance,
    playerGestures => l.settingsGesturesControls,
    subtitles => l.subtitles,
    playerEngine => l.settingsPlayerEngine,
    manga => l.settingsMangaReader,
    novel => l.settingsNovelReader,
    appearance => l.settingsAppearance,
    interface => l.settingsSectionInterface,
    posters => l.settingsPosterAppearance,
    notifications => l.notifications,
    privacy => l.settingsPrivacyAdvanced,
    about => l.about,
  };
}

enum SettingsGroup {
  account([
    SettingsPageId.profiles,
    SettingsPageId.account,
    SettingsPageId.services,
    SettingsPageId.watchParty,
  ]),
  content([
    SettingsPageId.sources,
    SettingsPageId.history,
    SettingsPageId.downloads,
  ]),
  personalisation([
    SettingsPageId.appearance,
    SettingsPageId.playerAppearance,
    SettingsPageId.interface,
    SettingsPageId.posters,
  ]),
  reading([SettingsPageId.manga, SettingsPageId.novel]),
  playback([
    SettingsPageId.playback,
    SettingsPageId.playerGestures,
    SettingsPageId.subtitles,
    SettingsPageId.playerEngine,
  ]),
  general([
    SettingsPageId.notifications,
    SettingsPageId.privacy,
    SettingsPageId.about,
  ]);

  const SettingsGroup(this.pages);
  final List<SettingsPageId> pages;

  String label(AppLocalizations l) => switch (this) {
    account => l.settingsAccountConnectivity,
    content => l.settingsContentMedia,
    playback => l.settingsPlaybackPlayer,
    reading => l.settingsSectionReading,
    personalisation => l.settingsPersonalisation,
    general => l.settingsGeneral,
  };

  static SettingsGroup forPage(SettingsPageId page) =>
      values.firstWhere((group) => group.pages.contains(page));
}
