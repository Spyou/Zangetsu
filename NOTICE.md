Zangetsu
Copyright (C) 2026 Krishna Vishwakarma (https://github.com/Spyou)

This program is free software: you can redistribute it and/or modify it under
the terms of the GNU General Public License version 3.0 (GPL-3.0) as published
by the Free Software Foundation. See the LICENSE file for the full text.

The vast majority of this project is original work. The notices below cover the
third-party code it incorporates, and the licenses that apply to those parts.

────────────────────────────────────────────────────────────────────────────
Third-party components
────────────────────────────────────────────────────────────────────────────

Nuvio plugin integration
  Source targeting, title pickers, profile lists, plugin tester, TV recovery guidance, and anime episode mapping adapted from PR #232 by Goutam Bohra (frmewtwo).

Nuvio plugin runtime
  crypto-js 4.2.0 (Jeff Mott and Evan Vosberg), MIT
  https://github.com/brix/crypto-js
  Full license in assets/js/nuvio_cryptojs.js.

Novel read-aloud
  audio_service and audio_session (Ryan Heise and contributors), MIT
  https://pub.dev/packages/audio_service
  https://pub.dev/packages/audio_session
  flutter_tts (Daniel Lutton), MIT
  https://pub.dev/packages/flutter_tts
  scrollable_positioned_list (Dart project authors), BSD-3-Clause
  https://pub.dev/packages/scrollable_positioned_list
  sherpa-onnx (k2-fsa), Apache-2.0 — runs the downloadable Piper voices
  https://github.com/k2-fsa/sherpa-onnx
  Piper voices (downloaded on demand, not bundled). Voice datasets:
    LJSpeech (Keith Ito), Kristin, Norman, John, Bryce (LibriVox), public domain
    Kathleen, Joe (OHF-Voice), CC0
    Cori (NVIDIA Hi-Fi Multi-Speaker English TTS), CC BY 4.0, https://www.openslr.org/109/
    Alba (University of Edinburgh), CC BY 4.0, https://datashare.ed.ac.uk/handle/10283/3270
    Aru (University of Liverpool Acoustics Research Unit), CC BY 4.0
    Northern English male, CC BY-SA 4.0, http://www.openslr.org/83/
    Sam (Accenture non-binary voice), Apache-2.0
  espeak-ng data shipped with each voice, GPL-3.0

Rubik (The Rubik Project Authors), SIL Open Font License 1.1
  https://github.com/googlefonts/rubik
  Bundled at one fixed weight (assets/fonts/Rubik-SemiBold.ttf) for the
  episode card. License: https://openfontlicense.org

Android video engine
  spyou_mpv (Krishna Vishwakarma), GPL-3.0
  https://github.com/Spyou/Spyou-MPV
  mpv, GPL-2.0-or-later, https://mpv.io
  FFmpeg, built --enable-gpl --enable-version3, GPL-3.0-or-later, https://ffmpeg.org
  mpv-android-lib (JNI wrapper around libmpv), MIT
  https://github.com/abdallahmehiz/mpv-android

AndroidX Jetpack Compose
  https://developer.android.com/jetpack/compose
  License: Apache-2.0
  Compose UI, Material 3, and Activity integration provide runtime support for
  Android extension settings screens.

Nuvio Mobile (NuvioMedia)
  https://github.com/NuvioMedia/NuvioMobile
  License: GPL-3.0
  The custom poster URL resolver (placeholder syntax, RPDB-style id fallbacks and
  pattern validation) in `lib/core/poster_source/` is adapted from this project.

CloudStream (recloudstream)
  https://github.com/recloudstream/cloudstream
  License: GPL-3.0
  Zangetsu bundles the CloudStream `library` artifact and includes app-internal
  compatibility classes under the `com.lagradost.cloudstream3` namespace so that
  CloudStream `.cs3` extensions load and run against it. Because CloudStream is
  licensed under GPL-3.0 (copyleft), Zangetsu as a combined work is likewise
  licensed under GPL-3.0.

Aniyomi / Tachiyomi
  https://github.com/aniyomiorg/aniyomi
  https://github.com/tachiyomiorg/tachiyomi
  https://github.com/quickdesh/Animiru        (extensions-lib v17 API files)
  https://github.com/mihonapp/mihon           (Mihon manga-source runtime)
  License: Apache-2.0
  Portions of the Android extension-loading code (files under
  android/app/src/main/kotlin/com/spyou/watch_app/aniyomi/) are derived from
  Aniyomi/Tachiyomi and retain their original Apache-2.0 headers.

  The vendored extension runtime under
  android/app/src/main/kotlin/eu/kanade/tachiyomi/ is likewise derived from
  Aniyomi/Tachiyomi and Mihon. Its extensions-lib v16 baseline comes from
  itsmechinmoy/Dantotsu, and the extensions-lib v17 API files added on top of
  it are copied verbatim from quickdesh/Animiru branch animiru-new-main, path
  source-api/, pinned at commit 662e889c9cc8d4be7990f5c130767fc32f182318:
  animesource/model/{AnimeRelation, SAnimeEpisodeUpdate, SAnimeSeasonUpdate,
  ThumbnailInfo}.kt and util/JsonExtensions.kt.

  Two v17 files are not vendored (HttpServer, VideoInfo) and AnimeSource.kt
  carries deliberate deviations, so the vendored surface is v17 minus HttpServer
  rather than a verbatim v17. See the "Deviations" section of the full
  attribution for the reasoning and for a known runtime limitation that follows
  from the missing HttpServer. The full attribution, per-file provenance, and
  the commit pins for every vendored tree, are in
  docs/licenses/aniyomi-extensions-lib-NOTICE.md. The full Apache License 2.0
  text is included as LICENSE-Apache-2.0.txt.

  The Mihon manga-source runtime, which lives under that same
  eu/kanade/tachiyomi/ path, is a separate ecosystem on a separate version
  line and was not touched by this change.

Other dependencies (Flutter/Dart packages and Android libraries) are used under
their respective open-source licenses; refer to each package for details.

Liquid Glass Widgets
  https://pub.dev/packages/liquid_glass_widgets
  License: MIT
  Used for the optional phone navigation style.

KLIPY proxy (server-side Python dependencies)
  PyJWT 2.15.1 — MIT
  https://github.com/jpadilla/pyjwt
  cryptography 50.0.2 — Apache-2.0 OR BSD-3-Clause
  https://github.com/pyca/cryptography
  cffi 2.1.1 — MIT-0
  https://github.com/python-cffi/cffi
  pycparser 3.12 — BSD-3-Clause
  https://github.com/eliben/pycparser
  Pinned versions are listed in server/sync/requirements-klipy.txt.

Mozilla CA certificate bundle
  https://curl.se/docs/caextract.html
  Source: Mozilla NSS certdata, extracted by curl's mk-ca-bundle.
  License: Mozilla Public License 2.0 (https://www.mozilla.org/MPL/2.0/).
  The dated, unmodified PEM is bundled at
  android/app/src/main/res/raw/trusted_roots.pem for Android/Dart HTTPS trust.

Runtime-loaded profile teaser GIF (not bundled)
  Source: https://custom-doodle.com/wp-content/uploads/doodle/auto-draft/one-piece-dancing-roronoa-zoro-doodle.gif
  Loaded from Custom Doodle when the profile screen is shown and cached on the
  device. The GIF is not included in the repository or app package.

Runtime-loaded voice-search GIF (not bundled)
  Source: https://media.tenor.com/EjowFmPUajMAAAAj/death-note-l-lawliet.gif
  L Lawliet voice-search animation hosted by Tenor, fetched when phone voice
  search opens and cached on the device. Not included in the repository or APK.

Runtime-loaded Zoro voice-search GIF (not bundled)
  Source: https://media1.tenor.com/m/9Y5b3kVpNzsAAAAC/zoro-baron-omatsuri.gif
  Transparent redraw hosted at:
  https://avatars.zangetsu.online/voice-search/zoro-hearing-bf88c2298404.gif
  Fetched when selected for phone voice search and cached on the device.
  Not included in the repository or app package.

────────────────────────────────────────────────────────────────────────────
Keeping this file current
────────────────────────────────────────────────────────────────────────────

Any pull request that adds a new third-party dependency, incorporates code
derived from another project, or bundles another project's assets must update
this file in the same PR — see CONTRIBUTING.md. This file is treated as the
authoritative record of what's bundled and under what terms; if it's out of
date, that's considered a bug, not a formality.

────────────────────────────────────────────────────────────────────────────
Reporting a concern
────────────────────────────────────────────────────────────────────────────

If you believe this project incorporates third-party code, assets, or content
without proper attribution or in violation of its license, please open an
issue or contact Spyou directly (https://github.com/Spyou) so it can be
corrected or removed.

Phone remote additions

ZXing Android Embedded
  https://github.com/journeyapps/zxing-android-embedded
  Dependency: com.journeyapps:zxing-android-embedded:4.3.0
  License: Apache-2.0. Used for the phone remote QR pairing scanner.

ZXing core
  https://github.com/zxing/zxing
  Dependency: com.google.zxing:core:3.5.3
  License: Apache-2.0. Barcode decoding used by ZXing Android Embedded.

AndroidX Test runner 1.6.2 and ext:junit 1.2.1
  https://github.com/android/android-test
  License: Apache-2.0. Used for Android instrumentation tests.

Android Bluetooth HID keyboard
  API reference: https://developer.android.com/reference/android/bluetooth/BluetoothHidDevice
  RemoteConnectionService.java implements a Bluetooth HID keyboard using the public
  android.bluetooth.BluetoothHidDevice API.

Lucide dock icons
  https://lucide.dev
  Six dock icons are rendered from Lucide SVGs with a 1.8 stroke.
  Licenses: ISC (Lucide) and MIT (Feather-derived icons).
  Full notices: assets/icons/lucide/LICENSE

socks_socket
  https://pub.dev/packages/socks_socket
  MIT license. Used for optional SOCKS5 connections for Dart source requests.
  Full license: assets/licenses/socks_socket.txt

Local Authentication (Flutter)
  https://pub.dev/packages/local_auth
  License: BSD-3-Clause
  Used for optional device-local profile unlock with biometrics.

Contains data from IntroDB (introdb.app), available under the ODbL.

Connected services logos
  MangaBaka site icon: https://mangabaka.org/images/maomao/96x96.png
  Discord symbol: https://discord.com/branding
  The marks belong to their respective owners and identify integrations.

Source provider logos (Sources tab and Providers page)
  From each project's GitHub profile picture, background removed:
  recloudstream, mihonapp, LNReader, NuvioMedia, mangayomi-forked.
  Aniyomi: launcher icon from https://github.com/aniyomiorg/aniyomi
  The marks belong to their respective owners and identify integrations.

TorBox Instant architecture reference
------------------------------------
The separation of availability checks, file selection, link preparation, and
playback resolution was modeled on NuvioMobile's debrid feature
(https://github.com/NuvioMedia/NuvioMobile). The Dart implementation is original.
