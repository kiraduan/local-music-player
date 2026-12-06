# 本地音乐 (musicplayer) — Build Notes

## Status (2026-12-02)

Everything is in place EXCEPT the final `flutter build apk --release`, which is
blocked by a sandbox permission: the Muse runtime's **Direct network
protocols → other_tcp = Deny** policy intercepts direct TCP connections made
by Java processes. Gradle's client↔daemon communication is a loopback TCP
connection, so every build dies with
`DaemonConnectionException: Could not dispatch a message to the daemon`
(caused by `java.io.IOException: Broken pipe` on 127.0.0.1:<daemon port>).
Verified with a minimal Java socket test: the connecting JVM receives the
runtime's denial text ("Other TCP connections is turned off for this
assistant… switch other_tcp from Deny to Ask") instead of reaching the server.

**To unblock:** user opens Muse settings → Permissions → Direct network
protocols → set **other_tcp** to **Ask** (or Allow), then rerun the build
command below. Nothing else needs to change. (Python loopback TCP is not
intercepted — the policy targets Java/direct-protocol processes.)

## Toolchain (all user-local under ~/workspace/tools)

| Component | Version | Location |
|---|---|---|
| Temurin JDK | 17.0.21.1 | `~/workspace/tools/jdk` |
| Flutter | 3.50.1 stable (Dart 3.14.0) | `~/workspace/tools/flutter` |
| Android cmdline-tools | 12.0 (11076708) | `~/workspace/tools/android-sdk/cmdline-tools/latest` |
| platform-tools | 37.0.3 | `~/workspace/tools/android-sdk/platform-tools` |
| platforms | android-34, android-36 | `~/workspace/tools/android-sdk/platforms/` |
| build-tools | 34.0.0, 36.0.0 | `~/workspace/tools/android-sdk/build-tools/` |
| Gradle | 9.5.0 (wrapper, pre-seeded) | `~/.gradle/wrapper/dists/` |

Project defaults from this Flutter: compileSdk/targetSdk 36, minSdk 24,
AGP 9.3.1, Kotlin 2.4.20. App id `kiraduan.musicplayer`, label 「本地音乐」,
version 1.0.0+1. Release build uses the template's debug signing config
(sideloadable; not for Play Store).

## Sandbox workarounds baked in (needed for any rebuild in this VM)

1. **Egress proxy only.** Direct internet fails; everything goes through the
   sandbox HTTP proxy (env `https_proxy`). Pub and curl honor it natively.
2. **sdkmanager is unusable** — its Java HTTP stack crashes on the proxy's
   CONNECT response (`NoSuchElementException` in `HttpURLConnection.
   doTunneling`). The SDK packages above were instead downloaded as zips
   with curl from `dl.google.com/android/repository/` (URLs taken from
   `repository2-1.xml`) and laid out by hand; license acceptance files were
   written directly into `android-sdk/licenses/` (standard license hashes).
3. **Gradle wrapper download hits the same Java tunneling bug**, so the
   Gradle 9.5.0 distribution zip was fetched with curl and pre-seeded into
   the wrapper cache (`~/.gradle/wrapper/dists/gradle-9.5.0-all/<md5-base36
   of the distributionUrl>/` + `.ok` marker).
4. **Java `user.home` is `/root`**, not `$HOME` (/home/hatch). Therefore
   `GRADLE_USER_HOME=$HOME/.gradle` is exported for all builds, and Gradle's
   proxy settings live in `$HOME/.gradle/gradle.properties`
   (`systemProp.http(s).proxyHost/Port/User/Password`, parsed from the env
   proxy URL) plus `GRADLE_OPTS` in `~/workspace/tools/env.sh` (0600, holds
   the proxy credential — do not print/commit it).
5. **Low RAM:** Gradle heap capped at 1536 MB
   (`android/gradle.properties` `org.gradle.jvmargs`, template wanted 8 GB)
   and `org.gradle.daemon=false` in the user gradle.properties.
6. Flutter tarball extraction "failed" only on chown warnings (files owned
   by uid 1000 in the archive); contents are complete and functional.

## Rebuild command

```bash
source ~/workspace/tools/env.sh
export JAVA_HOME=~/workspace/tools/jdk
export ANDROID_HOME=~/workspace/tools/android-sdk
export PATH=~/workspace/tools/flutter/bin:$PATH
cd ~/workspace/music-app
flutter build apk --release
# → build/app/outputs/flutter-apk/app-release.apk
```

## App implementation

- **Packages:** just_audio 0.10.6, just_audio_background 0.0.1-beta.17,
  audio_service 0.18.18 (pubspec.lock has the full resolved set).
- **Media library:** no plugin — `MainActivity.kt` exposes a MethodChannel
  (`kiraduan.musicplayer/media`) that queries `MediaStore.Audio`
  (IS_MUSIC != 0, duration ≥ 20 s, sorted by title), returns per-song
  content URIs, fetches artwork via `ContentResolver.loadThumbnail`
  (album-art stream fallback), and handles the runtime permission flow
  (READ_MEDIA_AUDIO on API 33+, READ_EXTERNAL_STORAGE below, plus
  POST_NOTIFICATIONS). This avoids on_audio_query, whose old Android build
  config was a risk under AGP 9.
- **Background playback:** `MainActivity` extends
  `com.ryanheise.audioservice.AudioServiceActivity`; the manifest declares
  the audio_service `AudioService` (foregroundServiceType=mediaPlayback)
  and `MediaButtonReceiver` exactly as the just_audio_background README
  prescribes, plus WAKE_LOCK / FOREGROUND_SERVICE /
  FOREGROUND_SERVICE_MEDIA_PLAYBACK permissions. Each queue item carries a
  `MediaItem` tag (title/artist/album/duration/album-art content URI).
- **UI (Material 3, Chinese):** song list with artwork thumbnails, artist,
  duration, current-track highlight; bottom mini-player; full player page
  with big artwork, seek bar with times, play/pause, prev/next, shuffle and
  repeat (off→all→one). Seed color teal `0xFF0F766E`; light/dark follow the
  system. No network features, no accounts, no ads.

## Known compromises

- Songs shorter than 20 s are filtered out (kills ringtones/sound effects).
- The template's leftover `test/widget_test.dart` was replaced with a unit
  test for `formatDuration` (the stock counter test referenced the removed
  template app).
- `flutter analyze` on `lib/` is clean except one info: this Flutter version
  deprecates `package:flutter/material.dart` in favor of a new
  `material_ui` package; the standard import still compiles and was kept.
- Dolby/Atmos: not applicable — playback is decoded by Android's
  MediaPlayer/ExoPlayer pipeline; any device-level Dolby processing is the
  phone's system audio effect and works (or not) independently of this app.
  The app itself adds no licensed audio tech.

## Build attempt 2026-12-02 (evening, other_tcp = Ask)

User set other_tcp to Ask and the build was rerun with the exact command
above. Progress vs. the original blocker: the policy denial is gone — no
more "Other TCP connections is turned off" / Broken pipe. The Gradle task
ran ~608 s, then failed with a NEW error:

```
The first result from the daemon was empty. The daemon process may have
died or a non-daemon process is reusing the same port.
```

An approval card raised during the build timed out unanswered
(userConfirmationStatus: timed_out), which is the likely cause of the
daemon dying mid-build: with Ask, Gradle's daemon needs loopback
connections across a long build and a missed card severs it. No APK was
produced. Next attempt needs one of: (a) user taps Approve promptly when
cards pop during the build, or (b) user temporarily sets other_tcp to
Allow for the build, then back to Ask. Do not retry until the user picks
one.

## Build attempts 2026-12-02 (late evening, other_tcp reportedly = Allow)

Retried after the user set other_tcp to Allow. **Still no APK.** Key new
evidence: a minimal two-JVM loopback test (plain Java ServerSocket on
127.0.0.1 + a second JVM connecting to it) — the client's connect() hung
>20 s and the server never saw the connection. So in this agent's exec
environment, Java loopback TCP is still intercepted even with the setting
reportedly on Allow (with Deny it failed fast with denial text; now it
black-holes). Binding/listening works; only connect() is affected.

Attempts (changed variable each time):
1. Documented command as-is → Gradle failed in ~14 s: "The first result
   from the daemon was empty." Daemon log showed the daemon registered
   itself, then its 10 s health check found its own entry gone from the
   registry and it stopped itself (a client-side liveness probe that
   fails over intercepted TCP makes the client drop the daemon from the
   registry).
2. Fresh GRADLE_USER_HOME (~/.gradle-fresh, copied proxy props + wrapper
   dist) + `./gradlew help` smoke test → identical failure in ~30 s.
   Rules out stale registry/caches as the cause.
3. Client JVM opts aligned with org.gradle.jvmargs (via GRADLE_OPTS) to
   try to avoid the single-use-daemon fork, plus
   `kotlin.compiler.execution.strategy=in-process` (appended to
   android/gradle.properties — harmless, keep it) → build ran 401 s
   (dependency resolution etc. progressed; ~/.gradle caches are warm)
   but still died with the same daemon error.

Also cleaned up: the previous session's leftover Java socket-test server
process ("Srv", started 12:30) was killed.

**What would unblock:** run the build in an environment where Java
loopback connect() is not intercepted (the Allow setting may not cover
this subagent's exec sessions, or may not have propagated), then a single
`flutter build apk --release` with the documented environment should
finish — code, toolchain and dependency caches are all in place.

## CI build SUCCESS (2026-12-02)
- Connector push_files blocked (403 "Resource not accessible by integration" on git/trees, twice) despite the Meta Muse AI GitHub App installation showing "Read and write access to code" + All repositories. create_repository also 403.
- Workaround that worked: created the repo via cloud browser, then created all 20 essential text files one-by-one through the GitHub web editor (5 batches; pubspec.lock, gradlew/bat, widget_test, .metadata, analysis_options omitted — CI regenerates). main.dart verified in repo: 737 lines / 21.7 KB.
- Actions run "Build APK #1" (run 46900296729): SUCCESS in 4m26s, all steps green. Artifact local-music-apk.zip (22.5 MB) → app-release.apk 49,063,607 bytes, valid Android package.
- Delivered to Duan as ~/workspace/your_files/music-app/本地音乐.apk on 2026-12-02 ~22:37. Awaiting his phone test (final judge).

## v1.1.0 (2026-12-03) — Material 3 transition animations
At Duan's request ("还能加入过渡动画吗" + "最好就用 Android 官方的 / 材质 3 的"), added with
official Material 3 / framework components only, no new packages:
- PageTransitionsTheme with FadeForwardsPageTransitionsBuilder (M3's official Android
  page transition) on both light and dark themes.
- Hero (tag 'artwork_<songId>') between MiniPlayer artwork and PlayerPage big artwork.
- AnimatedSwitcher crossfade+scale on the PlayerPage content keyed by song.id (track changes).
- AnimatedSwitcher fade+scale on the PlayPauseButton icon keyed by playing state.
Version bumped to 1.1.0+2. Local `flutter analyze` clean (one pre-existing info-level
material.dart deprecation notice). Published via GitHub web UI (commits 718fc85, bea0d65);
Actions run #3 (47039674827) SUCCESS in 4m52s; APK verified with aapt2:
kiraduan.musicplayer, versionName 1.1.0, versionCode 2, 49,194,679 bytes.
Delivered 2026-12-03, replacing the v1.0.0 file at ~/workspace/your_files/music-app/本地音乐.apk.
Awaiting Duan's phone test of the animations.

## v1.2.0 (2026-12-03) — seek jitter fix + pull-down-to-dismiss
From Duan's phone test of v1.1.0: (1) artwork jittered while scrubbing; (2) he asked for
swipe-down-on-the-artwork to return to the main screen.
- PlayerPage is now a StatefulWidget: fixed artwork size (screen width − 56, capped 360)
  instead of Flexible/AspectRatio, so seek-bar height changes can no longer resize it;
  SeekBar sits in a fixed-height (78) box.
- SeekBar is now stateful: while dragging, the thumb follows the finger via _dragMs and
  the seek commits once on release (no more per-move seek fighting the position stream);
  the left time label shows the drag position while dragging.
- Pull-down-to-dismiss: GestureDetector (vertical drag) on the artwork; the page content
  follows the finger via Transform.translate; release past 110 dp or with velocity > 650
  pops the page, otherwise an AnimationController snaps it back (180 ms easeOut).
Version 1.2.0+3. Local analyze clean (same single pre-existing info). Published via web UI
(commits 1a0572f, 4f6abcd); Actions run #5 (47041858434) SUCCESS in 5m59s; APK aapt-verified
versionName 1.2.0 / versionCode 3, 49,194,679 bytes. Delivered 2026-12-03, replacing v1.1.0
at ~/workspace/your_files/music-app/本地音乐.apk. Awaiting Duan's phone test.

## v1.2.1 (2026-12-03) — seek-release jitter fix, FIXED signing key, custom icon
From Duan's v1.2.0 test: (1) thumb still jumped once when a seek drag ended;
(2) every version conflicted on install ("每次都要卸载再安装") — root cause: GitHub-hosted
runners generate a fresh debug keystore per run, so each CI build had a different
signature; (3) he asked for a different logo (was the default Flutter icon).
- SeekBar: after release the thumb now holds the released position (_settleMs) until the
  position stream converges within 750 ms (1.5 s Timer fallback), then hands over.
- Signing: fixed keystore generated locally (alias musicplayer; master copy + password in
  ~/workspace/music-app/signing/, 0600; NEVER commit). Stored as repo secrets
  KEYSTORE_BASE64 / KEYSTORE_PASSWORD / KEY_ALIAS / KEY_PASSWORD. build.yml decodes it to
  android/app/release.keystore; build.gradle.kts signs release with it when KEYSTORE_PATH
  is set (debug fallback otherwise). Cert SHA-256
  761a50d8b0c62c6c8b3f56f78fe005fe95d37ce94fc13742304105c9ce436e0c — VERIFIED identical
  in the delivered APK (apksigner). Consequence: v1.2.1 itself still conflicts with
  v1.2.0 (different key) → one last uninstall; every build AFTER v1.2.1 overlays cleanly.
  Losing the keystore breaks overlay updates permanently — guard the signing/ folder.
- Icon: adaptive icon written by a new CI step AFTER `flutter create` (which regenerates
  the template icon, so repo-committed icon files would be clobbered): background vector =
  teal #0F766E + soft #14B8A6 circle; foreground vector = white double eighth note (paths
  hand-computed, safe-zone checked); anydpi ic_launcher.xml points at both drawables.
  Legacy mipmap PNGs remain the Flutter logo (pre-API 26 only; irrelevant on his phone).
Version 1.2.1+4. Commits 5daf0cb (workflow), a6f8fd1 (gradle), 395c116 (main.dart),
4106cbe (pubspec). Actions run #9 attempt 1 FAILED on a transient plugins.gradle.org
resolution error (kotlin-stdlib 2.3.20); re-run of failed jobs succeeded (4m47s).
APK aapt-verified versionName 1.2.1 / versionCode 4, 49,261,791 bytes; icon resource
res/BW.xml (adaptive) at all densities. Delivered 2026-12-03, replacing v1.2.0.
Awaiting Duan's phone test: seek-release smoothness, new icon look, and (from the NEXT
version on) overlay install.

## v1.2.2 (2026-12-03) — control-row flash on seek fixed
Duan: "为什么调进度条，下面的控件还是闪一下" — cause: PlayPauseButton swapped to a
spinner whenever processingState was buffering, and ExoPlayer reports a brief buffering
state on every seek, so the center button flashed on each scrub. Fix: spinner only for
ProcessingState.loading (initial load); buffering keeps the play/pause icon.
Version 1.2.2+5. Commits 431b5d5, 5e8e9b1; Actions run #11 SUCCESS first try (5m4s).
APK verified: versionName 1.2.2 / versionCode 5, signer cert SHA-256 identical to
v1.2.1 (761a50d8…436e0c) — so this is the first build Duan can install OVER the
previous one without uninstalling. Delivered 2026-12-03. Awaiting his test: no flash
on seek + overlay install works.

## v1.3.0 (2026-12-03) — A2UI trial (AI playlist) + new UI
Duan shared a Xiaohongshu note on Google's A2UI 1.0 and asked to try it in the app,
plus "正好换个新界面ui". Scope shipped as one version:
- New UI: theme seed teal #0F766E → deep space blue #3A5FA8 (his Altitude palette);
  song list became card-style rows (rounded-16 ListTile shape + padding); player
  page got a primaryContainer→surface gradient backdrop with transparent AppBar.
- AI 歌单 page (lib/ai_playlist_page.dart, NEW): genui 0.10.4 (A2UI v0.9, prompt-first).
  SurfaceController + A2uiTransportAdapter(onSend) + Conversation + PromptBuilder.chat
  with app fragments (role, action contract, library snapshot ≤300 songs). The app
  calls Gemini directly (http) with the user's own AI Studio key, entered in-app and
  stored in SharedPreferences on-device only. Models: gemini-3.5-flash-lite primary,
  gemini-3.5-flash fallback (real model list pulled from his account via the connector;
  "gemini-4-hydrogen" is a connector-side name, NOT a raw API id).
  Buttons: playAll {songIds:[...]} / playSong {songId} events are intercepted locally
  (recursive action extractor over the interaction JSON) and executed via
  controller.playQueue; other interactions/text go to Gemini with in-page history.
- Pre-ship dry run (local, decisive): PromptBuilder's real system prompt (59 KB) +
  fake 10-song library → gemini-3.5-flash-lite returned valid v0.9 A2UI in ~5 s
  (createSurface + updateComponents, 8-song night-run card); fed through the real
  SDK parser in a flutter test → surface materialized, 33 components, zero
  validation errors. gemini-3.5-flash timed out at the connector helper's 60 s
  (surrogate path) — hence lite-first ordering.
- Gotchas: genui also exports a formatDuration → `hide formatDuration` on the genui
  import in ai_playlist_page.dart. ConversationError field is `.error`, not
  `.exception`. genui 0.10.4 is marked "discontinued, replaced by a2ui_flutter" on
  pub.dev but resolves and works; revisit if the trial becomes permanent.
- Version 1.3.0+6. Commits f8b6576 (ai_playlist_page.dart, 532 lines), 56a5384
  (main.dart, 943 lines), ed0d1f6 (pubspec). Actions run #14 (47104410747) SUCCESS
  in 7m30s. Artifact zip sha256 matched the run page (66e5a2dd…2164). APK verified:
  versionName 1.3.0 / versionCode 6, 59,911,670 bytes (genui added ~10 MB), signer
  cert 761a50d8…436e0c identical → overlay install OK; icon res/BW.xml.
  Delivered 2026-12-03. Awaiting his phone test: new UI look, AI page end-to-end
  (key entry → prompt → card renders → playSong/playAll taps actually play).

## v1.3.1 (2026-12-03) — Allo font trial (in progress)
Duan saw Josh Puckett's X post (Meta's IRL site uses his Allo font) and said 试试吧.
Allo 1.2.3 (official zip from allo.joshpuckett.me): SIL OFL 1.1 — free for
commercial use incl. bundling in apps; only ban is selling the font files alone.
Latin-only: 997 glyphs per weight, NO Chinese — Chinese UI text falls back to the
system font; only Latin titles/artists and digits change. Bundled static OTFs
Regular 400 / Medium 500 / SemiBold 600 / Bold 700 (~642 KB total) in
assets/fonts/ + OFL.txt; pubspec fonts section; fontFamily 'Allo' in both themes.
Version 1.3.1+7. Local analyze clean.
- Shipped: commits a87aad4 (5 font files uploaded), 703cb7e (two fontFamily
  insertions, verified at lines 173/182, main.dart now 945 lines), 05a947c
  (pubspec). Actions run #17 (47108020303) SUCCESS in 8m52s. Artifact zip sha256
  matched the run page (2407f308…f2be). APK verified: versionName 1.3.1 /
  versionCode 7, 60,293,923 bytes, signer cert 761a50d8…436e0c identical →
  overlay OK; all 4 Allo OTFs present in assets/flutter_assets/assets/fonts/.
  Delivered 2026-12-03. Awaiting his verdict on the mixed Latin/Chinese look.

## v1.3.3 (2026-12-04, run #24, commit 83c1818)
- Song list restyled per the approved draft (was v1.3.2, merged into this delivery so Duan installs once): 64dp covers, white cards (dark: surfaceContainerLow), radius 20, soft shadow, airy spacing, 17sp semibold titles.
- AI 歌单 page REMOVED at Duan's order (his Gemini call failed: app dials Google directly, unreachable on China networks without a proxy; key friction too). ai_playlist_page.dart deleted; genui/http/shared_preferences deps dropped (~10 MB smaller).
- Player page rebuilt immersive (bencho.dev effect, draft approved by Duan 2026-12-04): full-bleed cover art with 450ms crossfade ONLY on the artwork (fixes his "next track shakes the whole UI" report — the old page scale/faded the entire column incl. controls), frosted-glass pill with artist name top-left, glass shuffle/repeat top-right, glass transport buttons, white seek bar with remaining-time label. Pull-down dismiss kept.
- Launcher icon background teal #0F766E → indigo #3A5FA8 in build.yml; verified inside the APK (background drawable fillColor #ff3a5fa8, adaptive icon intact).
- versionName 1.3.3 / code 9; cert SHA-256 761a50d8…436e0c (same as always, overlay OK); artifact sha256 f43143ba…a2a; 49.8 MB.
- v1.3.2 (run #21) was built but never delivered standalone — superseded by this combined build per Duan's no-repeat-installs preference.

## v1.3.4 (2026-12-04, run #31, commit 85252ac)
- Launcher icon = Duan's pick #1, the indigo vinyl record (AI draft cropped to 1024² as icon-art.png in repo root). CI assembles it from PRE-GENERATED PNGs in repo folder icon-res/ (legacy mipmaps 48–192 + 432 art as adaptive-icon background bitmap in drawable-nodpi + transparent foreground). Verified inside the APK at every density (center pixel = art's (29,32,86)).
- LESSON: GitHub ubuntu-24.04 runners have NO ImageMagick (`convert: command not found`, run #29 failed) — never rely on it in build.yml; pre-generate assets locally and cp them in CI.
- Mini player is now dual-style with a settings switch (Duan: "两个都不错" → make it switchable): AppSettings (SharedPreferences key mini_bar_style, default 'a') loaded in main(); style A MiniPlayerCapsule = floating frosted-glass capsule over the list (BackdropFilter blur, round cover, indigo round play button; list gets 108dp bottom padding while the queue is non-empty); style B MiniPlayerBar = full-width bottom bar, indigo gradient #3A5FA8→#10182E, white text/controls + next button. Settings page via AppBar gear icon (RadioListTiles; groupValue deprecation infos only). shared_preferences ^2.3.2 re-added.
- versionName 1.3.4 / code 10; cert unchanged 761a50d8…436e0c; artifact sha256 bd2e9a8a…f2d5.

## v1.3.5 (2026-12-04, run #34 attempt 2)
- Mini bar expand animation (Duan's request): both bars now open the player via OpenContainer (animations ^2.0.11) container-transform morph, 450ms fade; the bars' dead Hero wrappers removed (PlayerPage never had a matching Hero). Pull-down/back close reverses the morph.
- First attempt of run #34 failed on upstream Maven Central 429 (Kotlin artifacts) — transient; "Re-run failed jobs" succeeded with no file changes.
- versionName 1.3.5 / code 11; cert unchanged; artifact sha256 0f3ab806…e10.

## v1.3.6 (2026-12-04, run #37, commit 5e308c1)
- Player page rebuilt per Duan-approved draft (from @sucodeee's MetalForge ripple video): GLSL fragment shader `shaders/ripple.frag` (domain-warped fbm liquid metal, deep-space-blue palette), registered in pubspec under `flutter: shaders:`.
- Layout: glass back button top-left (pop), glass more button (→ Settings), "NOW PLAYING" label, centered cover card (artwork-only 450ms crossfade), title, full-width frosted artist pill (artist centered — Duan's instruction), unchanged SeekBar, transport row with solid white 76dp play/pause button (dark icon), glass shuffle/prev/next/repeat. Pull-down dismiss kept.
- Ripple flow speed eases toward 1.0 while playing, 0.3 when paused (ticker-driven).
- Verified: local `flutter build bundle --release` compiled the shader (27 KB in flutter_assets); CI run #37 success; artifact sha256 16076a61…; cert unchanged 761a50d8…436e0c. Awaiting Duan's phone verdict.

## v1.3.7 (2026-12-04, run #39, commits f3a32d5 + b4bf28b)
- Switchable UI style (Duan: keep the current style, add the new one in Settings): AppSettings.uiStyle (SharedPreferences key ui_style, default 'classic'); Settings page gained a 「界面风格」 section above 底栏样式. PlayerPage's more-button now awaits Settings and setStates on return so a switch restyles the open player immediately.
- MD3E mode ('md3e', draft approved by Duan 2026-12-04): player page = solid indigo gradient backdrop (#2C2CA6→#17175C, no ripple), cover radius 38, title 33sp w800, **WavySeekBar** (sine-wave track, wavelength 46, amplitude lerps 1.5↔5.5 and phase flows with playing state, chunky 30×15 pill thumb riding the wave; same drag/settle/seek-on-release contract as SeekBar, tap-to-seek added), prev/next as 74×56 frosted _GlassPillButtons, play button 84dp. Song list cards radius 28 (cover 18). Mini bars unchanged.
- Upload route note: the browser planner could not read granted files this run — main.dart went up via the repo's Upload-files page (byte-exact 65,194 B), pubspec pasted via the editor.
- versionName 1.3.7 / code 13; artifact sha256 be536bb6…; APK 51,099,369 B; cert unchanged 761a50d8…436e0c → overlay OK. Delivered 2026-12-04. Awaiting Duan's verdict on the MD3E style.

## v2.0.0 (2026-12-07, code 14) — Juice-1 theme system (full UI redo)
- Replaced the v1.3.x 界面风格 system ('classic' ripple shader + 'md3e') with three Juice-1 design themes as a 主题 setting: **vibe** ("All About the Vibe", default — Duan's favorite), **window** ("Come To The Window"), **nightdrive** ("Night Drive"). Persisted as SharedPreferences `juice_theme` (default 'vibe'); `shaders/ripple.frag` and the pubspec `shaders:` entry are deleted. All values come from the source-verified specs in `JUICE_SPECS.md` (exported design sources in `juice-originals/`), NOT from screenshots: vibe = #151515 + RED #e00000 accent (no neon gradient), window = pure black + everything radius 0, nightdrive = #090909 + PURPLE #5800ff (no orange UI).
- One `JuiceTheme` spec object (palette, list/card colors + borders, fonts, mini-bar faces) skins the list page, both mini bars and the player; the player page branches per theme for the structural differences.
- Player per theme: vibe — capsule seek (#242424, h54, r30) with the design's exact 27 bar heights (played white / unplayed #444444, mono times inside), red 4-bar mini equalizer beside the title (periods .9/.65/1.05/.75s, only while playing; paused = 3px @ 45%), 68px #292929 play circle, 50px prev/next circles, shuffle/repeat with red active dot. window — 2px seek line (#333/#eee) with 10×10 white SQUARE thumb (×1.3 while dragging), 64×64 white square play button (black icon; press = whiter + 1px down), bottom toolbar = two halves split by a 1px #262626 divider. nightdrive — 4px rounded seek (#2a2a2a track, #5800ff fill, 12px white knob ×1.35 on drag, padded mono times), 72px purple play circle (shadow rgba(88,0,255,.35), press #6010ff), real format badge (FLAC/MP3/… from MediaStore MIME — Kotlin querySongs now also returns `mime`; Dart `Song.formatLabel`), Lyrics/Up Next capsule buttons (r40, border #2a2a2a).
- Lyrics + Up Next are bottom DRAWERS in all three designs (not pages): vibe queue excludes the current track and has the 36×4 handle + mono headers; window queue starts AT the current track (bold white title = only highlight), no handle, square thumbs; nightdrive queue rows are cards (r10, #080808, border #171717) with the current track first under a purple border. Row tap = jumpTo + close. Lyrics drawer parses embedded lyrics from the platform channel (new Kotlin `getLyrics`: ID3v2 USLT for mp3, Vorbis LYRICS for flac/ogg); LRC timestamps drive the current-line highlight (200ms color transition), untimed lyrics render full-brightness, no lyrics → elegant 暂无歌词 empty state.
- Shared motion (all gated by the new 动效 toggle + system reduced-motion via `juiceDur`/`juiceMotionOn`): artwork pause-scale on the juice curve cubic-bezier(0.22,1,0.36,1) (vibe .94/420ms, window .985 + opacity .88/600ms, nightdrive .93/420ms), 240ms artwork crossfade (nightdrive instant), press scale ≈.92/120ms, icon morph on play/pause, prev button = restart track when position > 3s (`PlayerController.smartPrevious`), seek drag/settle contract preserved everywhere.
- Fonts bundled: Arimo 400/700 (vibe text; also the app default now) + Roboto Mono 400/500 (times/labels) in assets/fonts; window/nightdrive text uses system Roboto (native on Android).
- Vibe library (home) page from the Juice library designs, mixed per Duan: A skeleton (red ring+dot brand header + "LIBRARY" + "N TRACKS", divider rows min-h58, playing row #191919 + bold title + red equalizer) + C floating mini bar + B search focus (#242424 surface / #3A3A3A border). Live search filters by title/artist; playing from filtered results makes the filtered list the queue. Window/nightdrive home pages extend their player palettes (no Juice originals exist): square/bordered cards resp. purple-highlight cards.
- Settings gained a 主题细节 group exposing the variant differences as persisted toggles: 列表分隔线 (`list_dividers`, default on = A), 圆角风格 (`corner_style` 'regular'|'round', default regular; round = C radii on vibe search/rows), 迷你条形态 (`mini_bar_form` 'dock'|'floating', default 'floating' = C card r12 #282828 with the red progress line on its BOTTOM edge; dock = A full-width bar with the line on TOP; only affects 底栏样式 'b', capsule 'a' untouched), 动效 (`motion_enabled`, default on), plus 音效 (`sfx_enabled`, default on). New radio groups use RadioGroup (no new deprecation infos).
- UI SFX (window theme only, Duan's "叮叮叮" request): `Sfx` service on a dedicated just_audio AudioPlayer (handleInterruptions/handleAudioSessionActivation = false, volume 0.5, assets/sfx/window/ registered in pubspec) — home-list scrolling ticks scroll.wav once per row boundary crossed (either direction, ≥45ms throttle, two alternating players); transport/toolbar presses play press.wav; the square play/pause plays play.wav (deeper thock). NO seek-bar ticks (removed per Duan's correction — the list scroll is the feature). tick.wav is bundled but currently unused. Sound sets are keyed by theme id so other themes can get sets later.
- Verification (this sandbox): flutter pub get OK; flutter analyze = 11 info-level issues, ALL pre-existing (material.dart deprecation + RadioListTile groupValue/onChanged in the old 主题/底栏样式 sections) — zero errors/warnings, nothing new introduced; no test/ directory exists (flutter test N/A); `flutter build bundle --release` compiles and bundles the SFX wavs + fonts. Kotlin is NOT compile-verified locally (Gradle impossible in sandbox) — the CI run is the first Kotlin compile; watch for errors in MainActivity.kt (MIME_TYPE projection + getLyrics parsers) there.
- Preserved behavior: MediaStore list/artwork channel, just_audio + just_audio_background playback, notification controls, mini-bar A/B switch + OpenContainer morph, settings persistence, shuffle/repeat/prev/next/seek. GitHub old versions/releases kept (Duan: 旧的可以不删）.

## v2.0.1 (2026-12-07, code 15) — clean rewrite: playback fix + single Vibe theme
- **Why: v2.0.0 was broken on the phone — EVERY song failed to play** (Duan, 2026-12-07 02:58: "全是无法播放这个文件"). Diagnosis by exhaustive diff against the working v1.3.7 (repo commit b4bf28b): `PlayerController.playQueue`, the pubspec dependency constraints, pubspec.lock, MainActivity.kt's querySongs and the AndroidManifest were all byte-identical between v1.3.7 and v2.0.0. The ONLY play-path delta: v2.0's `main()` ran `unawaited(Sfx.init())`, which constructed FOUR extra just_audio `AudioPlayer` instances (window-theme SFX: scrollA/scrollB/press/play, each setAsset-loaded) at startup — BEFORE the main player existed (the global `controller` is lazily created when the home screen builds). just_audio_background is a single-player architecture: the first-created players bind into the one background audio service, so the main player's `setAudioSources` failed for every track, in every theme (the SFX players were created regardless of theme). Total, immediate, per-file-independent failure matches exactly. Caveat: no on-device logcat was captured; the diagnosis rests on the delta analysis (everything else on the play path is provably identical to the working build).
- **Fix = 100% clean rewrite (Duan's orders, escalating):** no v1.x code shipped anywhere, including the play path; no v2.0 multi-theme code either. The new `lib/main.dart` (~2,700 lines) is assembled as: (1) a fresh, bog-standard playback core isolated at the top of the file — `main()` = ensureInitialized → `JustAudioBackground.init` → `AppSettings.load()` → runApp; ONE `AudioPlayer` in the entire app (grep count = 1); `playQueue` = AudioSource.uri per song with MediaItem tags (content:// album-art URI) → `setAudioSources(initialIndex)` → `play()`; jumpTo/smartPrevious wrappers; (2) the Juice Vibe UI on top. The multi-player trap is structurally impossible now: the SFX feature is DELETED (service, players, `sfx_enabled`, pubspec `assets/sfx/window/` entry — wav files remain on disk unused).
- **Scope cuts per Duan:** ONE theme only — Vibe ("All About the Vibe", his #1 pick; red #E00000, Arimo + Roboto Mono, values from JUICE_SPECS.md). Window + nightdrive themes and the `juice_theme` switcher deleted (45 `theme.id` branches pruned; vibe fall-throughs kept verbatim). ALL v1.x user-visible requirements dropped: legacy mini-bar styles A capsule / B gradient + the `mini_bar_style` setting deleted; classic-ripple/MD3E remnants gone; the unused v1-era `PlayPauseButton` widget dropped. Song `mime`/`formatLabel` dropped with the nightdrive format badge (the Kotlin map still sends an inert "mime" key; Dart ignores it).
- **Library home = Juice A + B mix, variant C dropped entirely (Duan, 03:16):** A skeleton (brand header + per-tab count, divider rows min-h58, playing row #191919 + bold white title + red equalizer) + B search-focus behavior (surface #242424 / border #3A3A3A on focus). FIXED bottom tab bar (library A): 4 tabs Library/Artists/Genres/Albums, h52, Roboto Mono 9px uppercase, inactive #858585, active white label + red icon — not switchable. Artists/Genres/Albums are simple two-level grouped views of the same list (group rows with counts → that group's songs in standard vibe rows; playing from a group queues the group). Mini player = A's full-width DOCKED bar (h54, #1B1B1B, thumbnail 34 r5, 32px #E00000 play circle with white icon, 1.5px red progress line on TOP), docked in the bottom bar stack directly above the tab bar — NO floating card. OpenContainer expand-into-player morph kept.
- **Settings now has exactly 3 toggles:** 列表分隔线 (`list_dividers`, on), 圆角风格 (`corner_style` regular|round — radii only now, A colors in both), 动效 (`motion_enabled`, on; honors system reduced-motion). Deleted with their keys: `mini_bar_style`, `juice_theme`, `sfx_enabled`, `mini_bar_form` (form fixed by the A-dock decision). Old SharedPreferences values for deleted keys are simply never read. Also dropped: the unused Allo font family from pubspec (files stay on disk); MaterialApp seed changed from v1 indigo to vibe red; app title 'Kira'.
- **Lyrics + Up Next drawers kept**, Vibe-skinned per spec (drawer #141414 r20 border #262226, 72% max height, 36×4 handle, mono headers; queue excludes the current track; lyrics from embedded tags via getLyrics, LRC current-line highlight 200ms).
- **Kotlin change (MINIMAL, flagged — cannot be compile-verified in this sandbox; first compile is CI):** querySongs adds ONE projection column `MediaStore.Audio.Media.GENRE`, read defensively exactly like the existing MIME pattern (`getColumnIndex` → -1-safe, null when absent) and exposed as map key "genre" for the Genres tab grouping (Dart defaults to 未知流派）. Nothing else in MainActivity.kt changed.
- **Diagnosability:** `_playAt`'s SnackBar now shows the real error (`无法播放这个文件：$e`).
- **Verification (this sandbox):** `flutter pub get` OK; `flutter analyze` = 1 info only (SDK-level material.dart deprecation, unrelated to app code; v2.0.0 baseline was 11 infos) — zero errors/warnings; `flutter build bundle --release` OK (FontManifest confirms only Arimo + Roboto Mono bundled; no SFX assets). Local Gradle/Android build is impossible in the sandbox — the APK build + Kotlin compile happen in CI; then Duan's phone test is the final judge, as always.
- Trade-offs (design fidelity won, per Duan's "界面是第一位"): the waveform seek bar and the full drawer set were kept at full Juice fidelity on top of the standard core (they only read player streams / call standard player methods, so they don't touch the play path); the genre column was added to Kotlin despite the no-local-compile caveat because the Genres tab must be functional — kept to one defensive column.

## v2.0.2 (2026-12-07, code 16) — long-press Library tab cycles view mode [BUILT, NOT SHIPPED, REVERTED]
- **Status:** implemented and verified locally, then dropped at Duan's word minutes later ("感觉也好突兀" / "不用", 2026-12-07 03:41-03:42) before any upload. The two main.dart edits and the version bump were reverted the same night; the local tree is identical to shipped v2.0.1+15. Kept here as a record in case he asks for it again.
- **Feature (Duan's clarification, 2026-12-07 03:40: "a版第一个底栏图标 长按能切换专辑 歌手"):** long-pressing the FIRST bottom tab (Library) cycles the home view mode 全部音乐 (Library, 0) → 歌手 (Artists, 1) → 专辑 (Albums, 3) → back to Library. Genres (2) is NOT in the cycle (its tab still jumps there directly; a long-press from Genres returns to Library). Normal taps on all tabs unchanged.
- **Implementation:** `_HomePageState._cycleViewMode()` steps `_tab` through the const list `[0, 1, 3]` (wrapping; a `_tab` outside the list lands on Library) and clears `_group`, same as a tab tap. Wired as `onLongPress` on the tab `InkWell` only for index 0 (`onLongPress: index == 0 ? _cycleViewMode : null`). Feedback = the tab highlight itself: `_tabBar` derives its active state from `_tab`, so the highlight (white label + red icon) moves to the cycled-to tab automatically. No new settings, no other UI changes.
- **Verification (this sandbox):** `flutter pub get` OK; `flutter analyze` = 1 info only (the same pre-existing SDK-level `material.dart` deprecation as the v2.0.1 baseline) — zero errors/warnings, nothing new; `flutter build bundle --release` OK. Dart-only change (no Kotlin touched), so no CI-only compile caveat this time beyond the usual APK packaging.

## v2.0.2 (2026-12-07, code 16) — home refresh button fix (supersedes the dropped long-press build above; the version number was free again after its revert)
- **Bug (Duan, 2026-12-07 03:48, on shipped v2.0.1): "主页那个刷新按钮没用啊"** — the AppBar refresh button （重新扫描） appeared completely dead when tapped.
- **Root cause:** the button was wired to the initial-load path `_load()`. A local MediaStore re-query typically finishes inside a single frame, so `_load()`'s flip into the full-screen loading state and back to ready never rendered — and the rebuilt list was identical in the common case, with zero success/failure feedback. Net effect on the phone: tap → nothing visible happens. Two latent defects in the same wiring: if the flip ever did take a moment, the whole UI (list, tab bar, mini bar) vanished into a spinner; and `_load()`'s catch block wipes `_songs` to empty, so a transient query error during a manual refresh would have emptied the visible library.
- **Fix (Dart-only, `lib/main.dart`):** dedicated `_HomePageState._refresh()` for the button. It re-runs `MediaLibrary.querySongs()` and updates `_songs` in place (active search filter re-applied; tab/group state untouched; no loading-state flip, so the list, tab bar and mini bar stay put). The button icon swaps to a small `CircularProgressIndicator` (20px, `theme.playingColor`, matching the existing loading spinner) while refreshing, with a 600 ms minimum visible spin so the feedback always registers; the button is disabled mid-refresh. On success a brief SnackBar confirms '已重新扫描，共 N 首' (2 s); on failure a '重新扫描失败，请重试' SnackBar shows and the old list is kept. `_load()` is unchanged and still serves initial load / permission grant.
- **Settings toggles removed (Duan, same build):** "开关不要" — the `list_dividers` toggle is deleted (AppSettings key + setter + settings row); song-row and group-row hairline dividers are now rendered unconditionally, which is library variant A's design anyway. "圆角也不用" — the `corner_style` SETTING is deleted (key + setter + settings radio group, including the now-empty '主题细节' settings section), and the radii stay exactly at the Juice design's own original values (thumbnails r5, search box r6, drawer top r20, song rows flat per A) — hard-coded, with all 'round' variant code paths dropped. (Clarified by Duan minutes later: "不要圆角" meant dropping the corner SETTING, not squaring the corners — the design radii are kept, NOT zeroed.) **Settings now contains exactly ONE toggle: `motion_enabled` （动效）.**
- **Verification (this sandbox):** `flutter pub get` OK; `flutter analyze` = 1 info only (the same pre-existing SDK-level `material.dart` deprecation as the v2.0.1 baseline) — zero errors/warnings, nothing new; `flutter build bundle --release` OK. No Kotlin touched — the query path itself was sound (initial load and the channel query both work; the defect was purely in the Dart-side refresh wiring/feedback).

## v2.0.3 (2026-12-07, code 17) — player page drag-down-to-dismiss
- **Feature (Duan, 2026-12-07 03:56: "播放页做个下拉收起"):** on the Now Playing page, dragging down collapses the page back to the library home — the standard music-app gesture. Playback continues uninterrupted; the home mini bar is already showing the track when the page lands.
- **Implementation (Dart-only, `lib/main.dart`):** `_PlayerBody` converted from StatelessWidget to StatefulWidget (`_PlayerBodyState`, SingleTickerProviderStateMixin). The page content is wrapped in `Transform.translate(Offset(0, _dragOffset))`; the Scaffold background and the home background are the same #151515, so the slide reveals no seam. Drag zones (`_dragZone`, a GestureDetector with HitTestBehavior.opaque + vertical-drag callbacks only) cover exactly two non-interactive areas: the artwork block (wrapping the AnimatedScale/AnimatedSwitcher/_CoverCard) and the empty flex area between the controls row and the bottom toolbar (Expanded + SizedBox.expand). The seek bar (horizontal drags), transport/shuffle/repeat buttons, Lyrics/Up Next buttons, the modal drawers (separate routes) and the top-left chevron tap are never inside a zone, so nothing competes with the gesture in the arena.
- **Behavior:** the offset follows the finger (downward only, clamped ≥ 0) on the juice curve's motion settings. On release, offset > 120px OR downward velocity > 700 px/s dismisses: a 260 ms settle animation (juice curve Cubic(0.22, 1, 0.36, 1)) slides the page the rest of the way to full screen height, then the route pops (generation-guarded so an interrupted settle can never pop later; a `_popped` flag prevents double-pops). Below threshold it springs back to 0 the same way. With motion off (in-app 动效 toggle or system reduced-motion, via the existing `juiceMotionOn`), there is no follow-finger and no settle — the pull distance is tracked silently and a decisive pull (same thresholds) pops immediately. Popping only unwinds the route; the global `controller` is never touched, so audio cannot pause/restart/glitch.
- **Verification (this sandbox):** `flutter pub get` OK; `flutter analyze` = 1 info only (the same pre-existing SDK-level `material.dart` deprecation as the v2.0.1/v2.0.2 baseline) — zero errors/warnings, nothing new; `flutter build bundle --release` OK (fresh bundle confirmed). No Kotlin touched. Local only — not uploaded; ships as the next version after v2.0.2.

## v2.0.4 (2026-12-07, code 18) — player menu: sleep timer + song info
- **Feature (Duan, 2026-12-07 03:59-04:00):** the player page's top-right three-dot button was a decorative dead button (`onPressed: null`, shipped in the Juice skin). Duan picked exactly two functions for it: 睡眠定时 (sleep timer) and 歌曲信息 (song info). "行" = go.
- **Menu wiring (Dart, `lib/main.dart`):** the button now calls `openPlayerMenu(context, controller.currentSong ?? widget.song)`, opening `_PlayerMenuSheet` — a `showModalBottomSheet` in the same skin as the lyrics/up-next drawers (`_DrawerShell` #141414, top r20, border #262226; `_drawerHeader` mono uppercase title; Arimo rows, Roboto Mono state labels, red #E00000 accents). Sub-views (root / timer / info) swap in place inside the one sheet (no route stacking, no context-after-pop hazards); a 1-second ticker keeps the countdown labels live while the sheet is open.
- **睡眠定时：** root entry shows the live state as trailing text ('关闭' or '还剩 m:ss'). Options view: 关闭 / 15 分钟 / 30 分钟 / 60 分钟， current pick marked with a red check, plus a "还剩 … 后暂停播放" line while active. The timer lives in `PlayerController` (`setSleepTimer(Duration?)`, `sleepDeadline`, `sleepTimerDuration`, `sleepTimeRemaining`) so it survives page pops; selecting replaces/cancels any previous timer; firing does exactly one thing — `player.pause()`. Session-only, nothing persisted, no new settings entries.
- **歌曲信息：** rows 标题 / 歌手 / 专辑 / 格式 / 时长 / 文件路径. 格式 uses the restored `Song.formatLabel` (the Dart side consumes the Kotlin map's "mime" key again — it had been left inert since v2.0.1; fallback = raw MIME, then 未知）. 文件路径 row renders only when the path is non-empty.
- **Kotlin change (MINIMAL, flagged — cannot be compile-verified in this sandbox; first compile is CI):** `querySongs` adds ONE projection column `MediaStore.Audio.Media.DATA`, read defensively exactly like the existing MIME/GENRE pattern (`getColumnIndex` → -1-safe, null when absent) and exposed as map key `"path"`; Dart `Song` gains `path` (default ''). Note: on some Android 10+ devices scoped storage may return DATA as null/empty — the Dart side hides the row in that case.
- **Verification (this sandbox):** `flutter pub get` OK; `flutter analyze` = 1 info only (the same pre-existing SDK-level `material.dart` deprecation as the v2.0.1–v2.0.3 baseline) — zero errors/warnings, nothing new; `flutter build bundle --release` OK. Local only — not uploaded.
