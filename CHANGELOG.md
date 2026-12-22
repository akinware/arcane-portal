# Changelog

User-visible changes to Arcane Portal are recorded here, newest first. Arcane Portal is a fork of
[Arcane](https://github.com/Bium23/NxLibrary) (formerly NX Library); the entries from 0.2.1 down are Arcane's own
releases, kept as they were. Engine changes also have their own [upgrade notes](docs/history/engine-upgrades/README.md).

## Unreleased

### Added

- **Release checksums (`SHA256SUMS.txt`).** `scripts/release.sh` now writes and verifies `work/release/SHA256SUMS.txt` for both `ArcanePortal-<version>.dmg` and `NXLibrary-<version>.zip`, prints both SHA-256 digests during dry runs and uploads `SHA256SUMS.txt` alongside the archives when publishing.

### Changed

- **Achievements list projection.** Focus movement reuses the active filtered/sorted rows, rarity counts and recent icons; fresh unlocks, rarity or localized rows get a new projection while the selected achievement retains its identity.

- **Non-blocking Steam process and session tracking.** `SteamPlayCoordinator` now resolves running macOS process paths and Steam game targets off `@MainActor` inside coalesced background snapshots (`CoalescedSnapshotRefresh`) with incremental PID/target caching and indexed O(1) lookups (`SteamProcessIndex`, `SteamPlayTarget`), keeping Spotlight and Collection smooth during system app launches, quits, catalog reloads, and 30-second heartbeats.
- **Focused Windows settings and distinct sidebar labels.** Split `Windows (GamePort)` settings into three focused pages (`Engines & tools`, `Storefronts & bridge`, and `Windows storage`) with per-page controller/keyboard navigation, renamed colliding Porting sections to `Folders & scans` and `Build caches` while preserving persisted section identifiers, indexed every Windows control in Settings Search, and surfaced non-default Windows storage, D3DMetal licence, and telemetry preferences in Settings Changed.
- **Non-blocking GamePort library and playtime refreshes.** `GamePortConsoleModel` now computes storage, engine, bottle, launcher, artwork, depot, and playtime scans in coalesced background snapshots (`CoalescedSnapshotRefresh`) instead of synchronously on `@MainActor`, keeping startup animations, drive mounts, Settings edits, and post-game playtime updates responsive while discarding stale snapshots.
- **Responsive library browsing during Windows downloads and background jobs.** `GamePortConsoleModel` now uses Swift `@Observable` with equality-guarded refreshes and tracked preference state (`hubFavorites`, `hubHidden`, `hubRunners`), so high-frequency console logs, Steam download ticks, storage-move progress, and unchanged refreshes no longer redraw Spotlight, Collection, or other unrelated screens.
- **Faster library and playtime lookups.** `PlaySessionStore` now indexes per-game session aggregates so browsing Spotlight, Collection, Search, Game Details, and the Windows hub no longer linearly scans recent sessions on every refresh.

### Fixed

- **Filter & Sort keyboard hint.** With no controller, Spotlight and Collection display F for Filter & Sort; E remains the next shoulder tab. Controller glyphs and input routing are unchanged.

- **Find a game blank queries.** Spaces and newlines alone leave search idle instead of showing an unrelated library or a false no-match message; existing search text, ranking, focus and announcements for real queries are preserved.

- **Screenshot viewer loading and recovery.** The selected screenshot shows an explicit loading or failure message and Try again restores only the failed screenshot without losing neighboring images. PC keyboard, controller and focus restoration are preserved; late or cancelled loads cannot replace the selected image.

- **Inline loading, empty, and retry states for online wallpapers and Windows game discovery.** Online wallpaper browsing (`OnlineBrowsePanel` / `ThemePickerView+Online`) and the Windows Games Console (`WindowsGamesConsoleView` / `WindowsAddSteamOverlay`) now share `AsyncBrowsePhase` and `SeleneAsyncStateView` to display Reduce-Motion-aware loading placeholders, clear empty states, plain-language network/add errors, and working mouse, keyboard, and gamepad Retry / Clear Search recovery actions without layout shift.
- **Launch cover input isolation and dismiss controls.** While the fullscreen launch cover is visible, controller, keyboard, and mouse-wheel input no longer reaches hidden library screens or shell menus, while macOS system shortcuts (`⌘Q`, `⌘H`) remain available. Pressing `Esc`, the controller cancel button (`B` / Circle), or VoiceOver escape now dismisses a stalled launch cover with the same fade-out and focus restoration as clicking, accompanied by a subtle bottom dismiss hint that appears only after 4 seconds.

## 0.3.13 — 2026-12-18

### Added

- **Windows games with a controller, everywhere.** A Windows game's Options is now a full Selene screen instead of a
  macOS window, in four levels: Main, Graphics & Engine, Run History & Diagnostics, and Maintenance & Files. The
  Windows games screen works with a controller or the keyboard: LB and RB change tabs, the list and the actions
  beside it are both reachable, A confirms and B steps back. Every row in Settings → Windows (GamePort) can be reached
  and used with a controller too.
- **Selene dialogs for GamePort.** Moving your games to another drive, signing in to Epic Games or GOG, adding a
  Steam game and downloading a Steam game now open as Selene dialogs that a controller can use, instead of macOS
  windows.
- **GamePort in every language.** The Windows (GamePort) screens and settings are translated into all seven
  languages Arcane Portal speaks.
- **VoiceOver.** Switches, sliders, pickers and tabs say their name and their state. VoiceOver also reads status
  changes as they happen: launch stages, errors, search and filter result counts, Copied, and the notices of Mods
  and Cheats.

### Changed

- **Clearer GamePort errors.** When something in Settings → Windows (GamePort) fails, such as installing an engine
  or signing in, a notice says what went wrong in plain words, with **Retry**. When a Windows game fails to start,
  download or stop, its Spotlight page shows the problem with **Dismiss** and **Retry**, instead of a raw error line.

### Fixed

- **Safer downloads.** Artwork, logos, online backgrounds and their thumbnails, Nintendo Store details and the GameTDB
  cover index come only over HTTPS from the sites they belong to, with size limits, and every redirect is checked.
  Store and source links open only web pages.
- **Safer mods and settings files.** The mod installer refuses archives that are too large, hold too many files or
  contain unexpected file types. A game's environment variables and mod folder names can no longer contain line
  breaks or control characters, which could have split them into extra settings.

## 0.3.12 — 2026-12-06

### Added

- **Your whole Steam library.** All games now lists every game in your Steam library, the ones you own but never
  played too; before, only played games showed up. They come from Mac Steam's own library cache, so no Steam API key
  or sign-in is needed. Installed leaves them out, and Play installs them as for any game not installed. Settings → Games
  → Uninstalled Steam games turns them off, leaving only the Steam games on this Mac.

## 0.3.11 — 2026-12-04

### Fixed

- **Play time of Windows games.** Windows games no longer show as never played after Arcane restarts. Their
  play time and last played now come from the launcher that runs each one: the Windows Steam inside a GamePort
  profile, a CrossOver bottle or a Highball environment, Highball's own session log, and GamePort's record of the
  games it starts. A Windows Steam game's time no longer waits for Mac Steam to sync it. Arcane also keeps its own
  sessions of these games, so a game no launcher counts (Epic, GOG, CrossOver programs) gets its time too. Counts
  of the same play are never added together: the larger total and the later date win. Time played before this
  update in a game no launcher counts was not kept and cannot come back.

## 0.3.10 — 2026-12-01

### Fixed

- **Highball duplicate window on cold launch.** When Highball is closed or has no library window open, Play now opens
  or reopens Highball first, waits until its single library window is up, and then sends the `highball://play` link.
  When a Highball window is already open, Play sends the link immediately.

## 0.3.9 — 2026-12-01

### Fixed

- **Highball launch handoff.** Play uses the same macOS URL handler as Highball’s own shortcuts when the discovered
  copy is registered. This change addresses a report that Play opened two identical Highball library windows.
  The window count still needs a live check with Highball quit and with its library already open.

## 0.3.8 — 2026-12-01

### Added

- **Names from Highball.** A game you renamed in Highball now has that name in Arcane Portal too, in the library,
  search and Details. Arcane Portal still finds the game's files by its own name, and a game keeps its place,
  artwork and play history when it is renamed.

## 0.3.7 — 2026-11-30

There is no 0.3.6: it was never published, and its changes are part of this release.

### Added

- **Games in Highball's library.** With [Highball](https://github.com/gauthierpiarrette/highball) installed, the
  Windows Steam games in its environments and the programs added to them show up next to your other games, counted
  on the welcome screen. Play asks Highball to start them, so they run with the environment, graphics mode and fixes
  set up there; Options says so and has Show in Finder. Games hidden in Highball stay hidden, and Highball's files
  are only read, never changed.
- **Add a Windows game.** Add Game takes a Windows game's installer (`.exe` or `.msi`) or the game's own `.exe`,
  picked or dropped there. The game gets a Windows environment of its own: an installer runs in it and, once it
  closes, the game it installed is what Play starts; a game that needs no installing is played where it is. It
  lands in the library like any other Windows game. Options shows the program, with Choose Program and Run
  Installer (for an update, a patch or DLC).

### Fixed

- Builds again with Xcode 26.6, translations included: every build now uses Swift Build, which compiles the string
  catalog (the older build system only copied it, and the app showed English).
- A game apps folder saved inside a temporary folder (`/tmp`, `/var/folders`) is no longer kept: Add Game would have
  installed ported games where macOS deletes them at the next restart. Arcane Portal goes back to `~/Applications`.

## 0.3.5 — 2026-11-29

### Fixed

- A Windows game's critic score no longer names Nintendo Switch as its platform in its hover text and for VoiceOver:
  it names the release the score is for (Windows, macOS, Nintendo Switch or Switch 2). The score itself was right.
- Change Artwork's Icon tab no longer says "The Mac app's own icon" for a Windows game: Automatic is LaunchBox's
  square icon, else the cover.

## 0.3.4 — 2026-11-27

### Changed

- **Use GamePort's settings, a switch in Options.** A Windows game that Mac Steam (NotProton) or CrossOver can run
  has **Use GamePort's settings** in Options, showing which way Play uses now. Off, Play keeps NotProton's or
  CrossOver's way and Options leaves out GamePort's sessions, recipe and Wine settings, which do not apply. On, Play
  runs the game with GamePort's Wine (the Steam Bridge, Windows Steam or GamePort's Wine for a bottle) and the
  settings show. The choice is kept per game. Options also has **Show in Finder** when the game's folder is known.

### Fixed

- **The game opens over every other window.** When the game's window appears, Arcane takes the front for a moment
  and hands it to the game, so it is no longer left behind Steam or another open app (and can go full screen). For
  20 seconds after, Steam or Arcane coming in front of it puts the game back in front.
- **The launch screen no longer leaves for another program's window.** For a Windows game in Mac Steam's library
  only a window of the game's own processes counts, not one of NotProton's, Wine's or a helper's.
- Options no longer says "Steam for Mac starts the Mac version" for a Windows game Mac Steam runs with NotProton.
- **Steam's library no longer opens with the game.** Steam running with its window closed now counts as out of view
  with **Keep Steam in the background**: its window is hidden again when it opens with the game.

## 0.3.3 — 2026-11-27

### Added

- **Icons for Windows games on Spotlight.** Spotlight's row and Find a game show a Windows game's square icon, as for
  Mac games: your icon pick (Options → Change Artwork… → Icon), else LaunchBox's. Collection keeps the cover.
- **More Details for Windows games.** Size on disk, Installed in and **Reveal in Finder** for a Windows game in Mac
  Steam's library, a store's install or GamePort's download, and the critic score (from its PC release).

### Fixed

- **The launch screen waits for the game's window.** With Mac Steam (NotProton) and Windows Steam the screen used to
  leave as soon as the game's process started, seconds before its window. It now waits for the window (up to a
  minute).
- **Mac Steam stays in the background and the game comes to the front.** Play asks Mac Steam in the background, as
  for Mac games: with **Keep Steam in the background** Steam starts without its library and goes back out of view
  once the game is up, and again when it quits. The game's window is brought to the front when it appears, so a
  full-screen game covers the menu bar and Dock instead of opening behind Steam.

## 0.3.2 — 2026-11-25

### Added

- **Windows games in Collection.** Collection shows Windows games after the library's own, as Spotlight does: A plays,
  Y opens Options, and search lands on them there.
- **Change Artwork for Windows games.** A Windows game's Options has **Change Artwork…**: Steam's own art, SteamGridDB
  (with your key), LaunchBox, the other online sources or a file, for the cover, background and logo. **Automatic**
  takes the pick back.
- **Launch screen and session card for Windows games.** Play shows the game's art and logo while it starts, as for
  Arcane's own and Steam games, and leaves once the game's window is up (or at once if the start failed). When the
  game quits, the session card shows this session and the total. Settings → Library → Games sets both up.
- **About this game for Windows games.** A Windows game with a Steam ID has Spotlight's page below the screenshots:
  the store description, Details, the store and HowLongToBeat links, and More like this.

### Fixed

- A Steam game without a library cover shows its store header instead of a blank tile; a Windows game without a
  background shows the wallpaper instead of the previous game's.

## 0.3.1 — 2026-11-25

### Added

- **Hide Windows games.** A Windows game's Options has **Hide from Library**: the game leaves Spotlight and search,
  and **Settings → Library → Games → Hidden games** brings it back.
- **Find a game finds Windows games.** Search lists CrossOver, Mac Steam, GamePort and store games after the
  library's own; choosing one selects it on Spotlight.

### Fixed

- A Windows game Mac Steam installed no longer asks to be downloaded again after GamePort was set up, or after Mac
  Steam failed to start it once: Play uses the copy Mac Steam installed unless GamePort has a copy of its own.

## 0.3.0 — 2026-11-23

Arcane Portal's first release, based on Arcane 0.2.1. Alpha: ad-hoc signed and not notarised (see the README).

### Added

- **Arcane Portal.** The fork has its own name, icon (a glowing ring of runes, a portal), project
  page and data: `~/Library/Application Support/ArcanePortal`, bundle ID `io.github.akinware.arcaneportal`. It sits
  beside Arcane without either changing the other, and updates only from `akinware/arcane-portal` releases.
- **Windows games** through GamePortKit: games downloaded with a Steam QR sign-in, GamePort profiles, CrossOver
  bottles and Windows games that Mac Steam installed with NotProton appear in one library and start the way they
  were installed. A NotProton game that has not started after 90 seconds offers the other ways to play it.
- **Move to Another Drive…** and **Move Back to Internal SSD** in **Settings → Windows & Engines** move every
  Windows game, engine and Windows copy, with progress and **Cancel**; nothing changes until the copy is verified.
  An ejected drive is noticed, and automatic snapshots never make full copies on drives without APFS.
- Contributions are open to everyone: issue forms for bugs, Windows game reports and features, a pull request
  template, and checks that run on every pull request, forks included.

### Changed

- Windows-game favourites in Spotlight are stored with the app's other preferences.

### Fixed

- The PowerA **Lic Pro Controller** can navigate Arcane when macOS does not expose it through GameController. GameController remains the first choice, and game input is unchanged.

## 0.2.1 — 2026-11-20

See the [validation checklist](docs/working-on-it/validation.md) for the state of manual checks.

### Added

- Arcane is available in **Simplified Chinese (简体中文)**. **Automatic** chooses it when the Mac prefers Simplified Chinese; a Mac set to Traditional Chinese keeps following its next preferred language. Steam descriptions and achievements are requested in Simplified Chinese. The Nintendo Store has no Chinese descriptions, so those stay in English with the usual notice. The translation is a first draft awaiting review by a native speaker.
- When a store has no description in your language, **About this game** shows the game's Wikipedia introduction in that language, credited with a link to the article. Simplified Chinese gets descriptions for Switch games this way, and Steam games without a text in your language too. Nothing is machine-translated, and a description you chose is always kept.

### Changed

- Arcane now requires **macOS 26 or later**. On an older Mac the current copy keeps working; when it offers this update, the download stops with "needs macOS 26 or later" and nothing is changed.
- If macOS runs Arcane as a temporary copy, because it was opened where it was downloaded, Arcane says so at launch: that copy can never update itself. **Open Applications** opens the folder to move it to.
- Updates keep working if the project's GitHub repository is later renamed to **Arcane**: this version also accepts releases served under `Bium23/Arcane`.
- **Updated nxnative to `99224562`.** Upstream adds or reports as playable on the Mac Resident Evil, The Witcher 3, L.A. Noire, LEGO Star Wars: The Skywalker Saga, Persona 5 Strikers and Tactica, Bloodstained games and more, and refreshes the shader maps of Pokémon Legends: Arceus, Pikmin 4, Ocarina of Time, Sonic Frontiers and FINAL FANTASY XII. It also improves audio pacing, controller layouts and stick diagonals. The required Metal compiler is still `32023.922`; rebuild a game to use the new engine. If you chose **Newest engine** at an nxnative commit this one includes, that choice ends and Setup offers **Update** to the tested engine. [Upgrade note](docs/history/engine-upgrades/2026-11-20-461a5f9f-99224562-review.md)

### Fixed

- Changing the app language now brings every Switch game's description in the new language, not only the selected game's, and a game not read yet in that language shows its last description with the language notice instead of an empty page. This also happens at launch when the Mac's language changed while Arcane was closed. If the connection or the provider fails, Arcane stops after a few attempts and tries again when you are back online. Steam pages opened offline in a new language keep their text, with the notice. **Clear** for the metadata cache also clears the Wikipedia texts.
- A porting that stops because the engine's game profile expects other shaders than the game files hold now says so, instead of "The porting stopped". It names both possible causes, game files of another version or a profile the engine has not updated yet, and what to do.
- Opening **Game options** could close Arcane: the Cheats row asked git about the engine while the screen was being drawn. Arcane now asks off the main thread and shows the Cheats state once the answer is in.
- The **Internal resolution** note in Game options no longer says native 1440p/4K is missing from the engine. It appears only for a build without a 3D render scale and now says so.
- On **Ready to play**, Esc and B now leave Add Game for the screen you came from. After a Rebuild they did nothing, and after a new porting they went back to its options. A failed Rebuild closes the same way; a failed new porting still returns to its options.
- **Open project docs** in About opens the online guide on every Mac. It used to look for a source folder that only exists on the developer's Mac and showed "Docs unavailable".

## 0.2.0 — 2026-11-18

See the [validation checklist](docs/working-on-it/validation.md) for the state of manual checks.

### Added

- Add installed Steam games for Mac to the shared Spotlight and Collection catalog alongside nxnative games. Arcane watches Steam install manifests to reflect downloads and installed games, and shows playtime and achievements when available.
- Steam game pages show **More like this** below About and Details, with related Steam games first and a fallback to matching Switch titles in your library.
- Steam achievements have a controller-friendly view with filters, sorting, public rarity, crystal tiers and an animated Arcane for unlocking every achievement.
- Shared game details show critic scores from Wikidata and optional IGDB. The metadata picker offers field-by-field suggestions from IGDB, LaunchBox and TheGamesDB.
- **Settings → About → Support Arcane** opens the project's optional Buy Me a Coffee page in your browser.

### Changed

- **Updated nxnative to `461a5f9f`.** The upstream update includes shader and texture fixes, audio output-route fixes, more game profiles and improvements in package discovery and pipeline preparation. The required Metal compiler is still `32023.922`. The new engine applies to games built with this pin.

- **New app icon.** Arcane's icon is now a crystal inside a glass sphere, framed by navy and plum ink strokes on light paper. The Light, Dark and Mono choices in **App icon** follow it.
- The shell keeps the same background renderer when opening Settings and returning home, preserving its frame and motion clock.
- Changing the theme updates the shared background and its shades even when the wallpaper and selected card stay the same.

- **Arcane** keeps the original blue moonlight as the default. Optional **Arcane Crystal** and **Arcane Flow** draw fine light threads bending in slow travelling waves, with faint ambient light and no broad beams or glass planes. Pink and cyan stay local, with very small colour changes over three minutes. Both are rendered live, with soft particles and the shared motion controls; no pictures or video. The existing theme identity and preferences stay compatible.

- The app opens on the moving backdrop and brings the first Spotlight library in with growing tiles and a gradual game background. The welcome and Setup share that backdrop during the entrance; fullscreen waits for the window to be drawn. **Entrance animation** replaces the old Intro animation label while keeping its saved value and boot sound. The separate intro and preparation message are removed. The entrance always plays to its end: keys, clicks, the wheel and the controller wait for it, and the top bar and button hints come in last.
- Native alerts and file pickers take priority over controller actions as well as the keyboard and menu commands, so actions do not reach the library or an Arcane dialog underneath.
- The remembered **Game files** folder is kept for the picker without scanning it at launch. Choosing a folder or files in Add game starts the source scan; library refresh continues to discover installed apps.
- The app is now called **Arcane** in every visible place: window, menus, Settings, About and texts in all six languages. Your library, settings and data stay where they are. The development copy is Arcane Dev.
- Settings are grouped into **General**, **Library**, **Porting** and **System**. Launch screen, Surprise me, session card and hidden games are in Library → Games; keys, cloud saves and build caches have their own Porting pages; Rumble sits with the other new-game defaults; Console is in System. Every setting keeps its value.
- Players coming from NX Library see **Welcome to Arcane** once: the new name, what's new, and an offer to add Steam games for Mac when Steam is found and still off.
- A first launch starts from what is already on the Mac: installed Steam games for Mac and games you already ported, each with a count. Choose whether Steam joins the library, then open it; **Porting** leads to the setup for converting Switch games. Nothing changes on disk until you open the library.
- After an update, the app file becomes **Arcane.app** the next time you quit, in the same folder; the Dock keeps opening it. It stays as it is when the folder is read-only or an Arcane.app is already there.

### Fixed

- Steam receives Play once Arcane submits the launch cover, so a fast Space change can stay behind the waiting screen.
- The waiting screen stays up when a cold Steam launch pauses during its startup interstitials.
- Steam can finish opening windows behind the waiting screen without Arcane repeatedly hiding them and switching macOS Spaces.
- The waiting screen leaves the bottom-right corner free of app branding.
- Spotlight loads installed mods and the lower game page when the page opens. Moving on the game row skips the Details calculations. Spotlight and Collection save the last selected game in the background.
- Open library remains available during the initial scan, so an unresponsive folder cannot hold up first launch. Leaving cancels the request; sources can be added later in Settings.

- Updating the app preserves existing copies beside it, including files named `(new)` or `(old)`. Each update uses its own staging directory; a failed Trash operation keeps the previous app.
- If an older copy changes the legacy library after migration, **Keep Arcane’s library** preserves the current games and sources and archives both versions before continuing. The libraries are not merged.

- Spotlight reuses decoded game artwork on its first frame after returning from Settings, preserving personal picks and Steam icons. The Mods card keeps its prepared cover across navigation instead of briefly returning to its empty background.
- Porting shows **Preparing the first launch** during the engine's prewarm phase instead of estimating it from an older build's finishing time. A prewarm warning explains that missing pipelines are prepared when the game first starts.
- NUP discovery keeps a selected program separate from its application and DLC identities. Rebuilds explicitly select that program when the engine supports it; older NUP records keep program zero.
- Local save backups include additional users and their registry. Restoring an older backup preserves other local users; interrupted replacements and interrupted recovery retain verified backups and unexpected external changes. Cloud sync remains limited to the primary user and device save.

- First launch keeps the Steam switch choice after quitting during Porting and uses the saved Steam folder for discovery and activation. An incomplete Steam read offers **Retry** instead of saying no games were found.
- Notification permission is requested when a porting starts, rather than when opening the library.
- Scrolling a game page can keep focus on its achievements card; Game Details is disabled while another panel owns input.
- Achievement requests made before Steam is configured are retried when its source becomes available.
- The achievements list keeps following the selected row after quickly closing and reopening the screen. Validated in Dev by the maintainer on 16 November.
- Automatic logo searches use the game's Switch or Switch 2 platform.
- Steam libraries that return after a scan join file watching on the next scan, even when their paths have not changed. Event paths under `/var` and `/tmp` are recognized consistently.
- Steam achievement and playtime readers reject unsafe or changing files through the shared bounded reader.

## 0.1.4.3 — 2026-11-12

### Added

- **Six interface languages and independent region preferences.** English, Italian, French, German, Spanish and Brazilian Portuguese, selected from the Mac automatically or in **Settings → Start-up → Language & region**. Dates, numbers and sizes use the selected region. Language is selected directly from a list; Regional formats explains its scope and previews dates, numbers and sizes. Game language stays separate. Known catalog genres translate locally without changing saved metadata. Supported Nlib descriptions are requested in the interface language, with cached descriptions reused across regions sharing a language and an explicitly labelled fallback when unavailable. Language changes preserve the visible page and reuse fresh metadata instead of repeating English searches; Switch 2 IDs are included in localized lookups. Translation resources and placeholders are checked in packaged apps.
- **Storage by game.** Settings → Storage lists each game's app, build cache and logs, with the largest caches first, including hidden games. **Delete cache** removes only that game's build cache after confirmation, preserving the app, original game files, saves and logs. A shared cache is explained before deletion; unavailable folders are labelled rather than shown as empty. Cleanup runs without blocking the interface and waits until builds finish. File sizes include hidden files, shared paths count once in totals, and free space refers to the selected Game apps volume.

### Fixed

- **Adding NSP, XCI, NSZ and XCZ files works with the newest engine.** With **Newest engine** at a recent nxnative, every package add stopped with an error about `configure_dotnet`, a function the engine removed. NX Library now reads packages with old and new engines alike.
- **Cancelling or quitting during a build stops the engine's tools.** The engine now runs each tool in its own session. NX Library gives it time to stop them, then stops anything left, so quitting mid-build no longer leaves a shader build or `xcodebuild` running in the background.
- **Saves are not replaced while a cloud download is unfinished.** If the engine's download of a cloud save was cut short, the next game start puts this Mac's save back. Import and restore wait for that start and say so.

### Changed

- **Updated nxnative to `8a5c5e7e`.** Building no longer needs .NET, so Setup has no .NET card and its downloader is gone. Upstream reports fixes for rendering, shaders, textures and memory across many games, including Ocarina of Time terrain and Star Fox scene changes, steadier movies and ProMotion full screen at 60 fps. Red Dead Redemption, TUNIC, both Ori games, Metroid Prime 4: Beyond, The Binding of Isaac: Rebirth, PRAGMATA, Diablo III, Diablo II: Resurrected and Nintendo Switch Sports Resort are newly playable. The Metal compiler remains **32023.922**. Every game translates its shaders again at its next build, and installed game apps keep their engine until rebuilt. NX Library starts games without the engine's own settings window, so the engine's new cloud-save question does not appear yet. See the [engine review](docs/history/engine-upgrades/2026-11-12-79741184-8a5c5e7e-review.md).

## 0.1.4.2 — 2026-11-09

### Fixed

- **The session card fits after a short session.** A game played for under a minute showed "Less than a minute" twice, which pushed the card's words past its left edge. It now says **<1m**, like the other times (10m, 34h 5m).
- **The update dialog no longer asks to update an Xcode that is current.** It read the installed Xcode as "Xcode 27.2", took it for an older version, and said "New portings need Xcode 27.2; this Mac has Xcode 27.2". The warning now appears only when Xcode really is older. The update itself was never blocked.
- **A full disk is no longer mistaken for missing keys.** A game that runs out of space while its Mac app is packed now offers **Open Storage**. Failures on NUP files and extracted dumps no longer blame keys they do not need. Based on [@eduardomozart’s #13](https://github.com/Bium23/NxLibrary/pull/13).
- **Play waits for the game's icon.** If its app is being signed with a new icon, **Play** shows **Preparing** and starts it when ready. **Cancel** cancels the launch while letting the icon finish safely. A failed icon update does not launch the game.

### Changed

- **Updated nxnative to `79741184`.** Upstream reports fewer Ocarina of Time startup and first-draw stalls, lower memory use, lighting/fog/foliage fixes, improved frame pacing and safer pipeline reuse. Rebuilt games can offer Switch 2 controllers over Bluetooth in **Game options → More settings → Controls**, and supported profiles offer 120 fps through **Frame rate**. Cloud sync avoids overwriting saves changed after launch; other fixes cover controller rumble, H.264 movies, bracketed folder names and multi-program DLC. The Metal compiler remains **32023.922**. The next rebuild updates shader data as needed; existing game apps keep their engine until rebuilt. See the [full engine review](docs/history/engine-upgrades/2026-11-09-bd979ced-79741184-review.md) for per-game support and validation limits.
- **Choose where a game icon changes.** **Change artwork → Icon → Icon location** offers **Only here** or **Use on the Mac** for every game, including Switch 2 NUPs and dumps without an original icon. **Only here** keeps the image inside NX Library and restores the original app icon (or its absence). The choice survives restarts and rebuilds; existing libraries keep their previous behavior until you make a new choice.
- **Automatic keeps your icon location choice.** It removes the personal image and uses the game's own icon, then available Title DB artwork. An app without an original icon can use the online image when its location choice allows it. Cached artwork works offline; if no replacement is found, the old personal image is removed and the original or standard macOS icon remains. The picker and finished build log explain when no icon is available. Missing artwork does not prevent Play.
- **Long builds are easier to follow.** Stage times count up while a stage runs and show hours beyond one hour, as do time estimates. Counters include a percentage. **Pipeline archive** reports batches the engine has confirmed ready, including reused batches, and estimates the remaining compilation when it has a measured rate. An unsupported log format leaves the stage indeterminate. Based on [@eduardomozart’s #11](https://github.com/Bium23/NxLibrary/pull/11), with pipeline tracking revised to ignore old caches and in-flight compiler files.

## 0.1.4.1 — 2026-11-07

### Added

- **Session card.** When you close a game, a card in the top right says how long you played this time and in total, over the game's faint art with its logo, as in Selene. It waits until NX Library is in front, stays 8 seconds and takes no input. Sessions under 10 seconds show none. Switch: Settings → Games → **Session card** (on by default).
- **Back to NX Library when a game closes.** A game you quit while playing it brings NX Library back to the front, in its own Space, instead of leaving you wherever macOS chooses. If you had moved to another app while the game ran, or another game is still open, NX Library stays where it is.

### Changed

- **Mods that need a loader are left out.** Some GameBanana file mods list requirements on their page: a loader or a PC tool (exlaunch, Skyline, ARCropolis, TKMM, a mod manager, TotK Recomp, ReShade). The engine runs none of them, so such a mod would install and then not work, or break the game. NX Library now reads those requirements and doesn't list the mod. A tool the author only recommends doesn't hide it.
- **A mod's panel shows its requirements,** such as the game version it was made for or another mod it needs, under its version line, so a mismatch shows before the download. Notes about a modded Switch or an emulator are left out.
- The DMG is made with `diskutil image`, as macOS 26 asks.
- Updated the pinned nxnative engine to `bd979ced`. Ocarina of Time (Switch 2) loses the dotted rows across fog and light, the holes in the ground, Kokiri Forest's white blotches and the wrong colours of the Poe Sisters' and Phantom Ganon's paintings; its first start now prepares its pipelines before the first frame, it uses less memory, and its foliage draws without flashing white. Upstream also reports fixes for Donkey Kong Bananza's ambient occlusion, Mario Kart World, Mario Kart 8 Deluxe's shader build time, Super Smash Bros. Ultimate's first start, Hyrule Warriors: Age of Calamity's cutscenes, The Great Ace Attorney Chronicles, Monster Jam Steel Titans 2, Little Nightmares II, Ori and the Will of the Wisps, Tetris 99, Pokémon Friends, Splatoon Raiders and Cuphead 1.3.7; DRAGON BALL: Sparking! ZERO now plays, and Pikmin 4 runs at 60 fps (up to 120 on the Mac, in **Game options → Frame rate** after a rebuild). Two identical controllers over USB are two players, 30 fps in full screen is steadier, and a NUP is no longer unpacked again when it hasn't changed. Rebuilt games get **Press a button to join** in **Game options → Controls**. The Metal compiler is the same; every game translates its shaders again at its next build, and installed apps keep their engine until rebuilt.
- **Game files are read by what they contain.** The engine now takes each game file's title and version from inside the file, not from its name, and NX Library does the same when you add games, so both agree on the version to build. A file named with the wrong `[v…]` tag is no longer a problem, and a base game that is already version 1.1.0 builds as such. Games added before this version rebuild without asking you to add their files again.

### Fixed

- **.NET in your home folder is found.** Setup and builds now also look for .NET in `~/.dotnet`, where Microsoft's install script puts it, as the engine does. Before, Setup said .NET was missing.
- **The newest engine can be updated in place.** While you use **Newest engine** (Settings → Engine) and nxnative main moves on, **Check** now offers **Update** beside **Back to tested**, saying how many commits newer main is. With the keyboard or a controller, Left and Right move between the two buttons and Return or A presses the one in focus. In the upstream list, the commit you are on is tagged **In use** in green and those above it **New** in orange. Before, the only way forward was back to the tested engine and then **Use newest** again. A main that needs another Metal compiler is still refused.
- **A mod you installed from GameBanana always shows in the game's Mods band,** with **Update** when its author replaced the file. Before, it vanished while GameBanana left it out of the game's list (as it can while an update waits for approval) or when it was past the band's first twelve mods.
- A library file that can no longer be read is kept beside it as `library.json.damaged-…` instead of being written over by the next save when there was no backup.
- When NX Library cannot save the library (a full disk, for example), it now says so instead of losing recent changes at the next start in silence.
- The private copy of `prod.keys` is created readable only by you from its first byte, not made private just after it is written.
- A game's total play time and last played date no longer shrink after many sessions. NX Library keeps only the latest 200 sessions; older ones now count toward each game's total instead of disappearing from it. Play time already lost before this fix can't be recovered.

## 0.1.4 — 2026-11-06

### Added

- **Mods.** Put file mods (a folder with `romfs` inside) into a game's mods folder, turn them on in the game's new **Mods** band or in **Game options → Mods**, and play: no rebuild. The order decides which mod wins when two change the same file, and **Remove** moves a mod to the Trash. Mods that patch code (`exefs`, such as 60 fps patches) don't work with the engine.
- **Mods from GameBanana.** A game's **Mods** band also lists the GameBanana mods that work with the engine (file mods only). Open one to see its images, author and version, and press **Install**: it downloads into the game's mods folder and is on at the next launch. **Update** appears when the author replaces the file. When the game's GameBanana page isn't certain, the band asks once; **Wrong game?** picks another. Every mod links to its page on GameBanana.
- **Cheats or mods.** A line under the Cheats panel’s title tells them apart: cheats change values while you play, for one version only; new items, looks or gameplay are mods.
- **Cheats on imported games.** A game added from an app built elsewhere no longer asks for a rebuild when its engine already has cheats: NX Library reads the engine version the app carries.
- **Mod store.** A new **Mods** card in Spotlight's row. Go down from it into a store of the mods that work with your games: a large Featured banner, the most popular mods for your games, a row per category (characters, worlds, graphics, music, interface, gameplay) and a row for each of your games, last played first. Sort by Popular, Most liked, Newest or Recently updated at the top. It opens at once from what it found last time and checks GameBanana again in the background. The card shows the art of the best mods, and the background glides to gold while it is selected. Hide the card in **Settings → Spotlight** or with its Y menu.
- **Game app icons follow your Icon choice.** A game whose app has no icon (Switch 2 games and dumps) shows the Icon you choose in **Change artwork** in Finder and the Dock. For a game with its own icon, a question after choosing lets you use yours on the Mac too. The icon stays after a rebuild, and **Automatic** brings back the game's own. Updating a large game's app takes about a minute.

### Changed

- Updated the pinned nxnative engine to `b2d46b86`. Ocarina of Time (Switch 2) no longer crashes at the first note of the ocarina and runs lighter in the village; a NUP or a dump with damaged files now stops the build with **Some game files are damaged** and **Port anyway**, instead of making a game that reloads an asset for ever (the check reads the files once, about 16 s for Ocarina of Time). Sonic Superstars gets a provisional profile. Since `04df08d4`: New game profiles: Kirby Air Riders and Ocarina of Time (Switch 2, from a NUP), ŌKAMI HD and Minecraft Dungeons II. Upstream also reports fixes for games such as Trails in the Sky 1st Chapter and Just Dance (a crash at launch), Super Mario Galaxy 2 (the picture shape of its cutscenes) and Super Smash Bros. Ultimate 13.0.5 (a build stopped on its offline pages). A game's shader cache and shader libraries are now one file each, so a build writes far fewer files. The Metal compiler is the same; every game translates its shaders again at its next build, and installed apps keep their engine until rebuilt.
- The first build of a game after this update first moves its shader cache into the engine's new one-file format. The porting shows **Updating shader cache** meanwhile instead of a time estimate; on a large cache or an external drive it takes longer.
- The intro shows only the moving background, without the app icon.
- Game options tell the two upscalers apart: **MetalFX upscaling** enlarges the finished picture to your screen, while **Game's upscaler** (only in games with an upscaler of their own, such as Donkey Kong Bananza) keeps that upscaler or swaps it for MetalFX's, which is faster. Both can be on. Rows with an explanation show an info button beside them: click it, or press Y on the focused row.
- The mod store's rows show a small arrow at their right end while more mods are hidden past the edge.

### Fixed

- Spotlight's genres leave and come back with the game's buttons when you move to another game, instead of staying on screen.
- Games build on the drive their app goes to. With the **Game apps** folder on an external drive (APFS or Mac OS Extended), the extracted game, the shader cache and the new app stay on that drive, in a hidden `.nxlibrary-build` folder: the Mac's own disk needs no free space for the build, and the finished app is moved into place instead of copied. A game whose build files were on the Mac's disk moves them at its next rebuild and frees that space. On an exFAT drive builds still use the Mac's disk, and the space warning says why.
- Moving between games no longer makes the background art jump or flash for an instant.
- In the mod store, each category's icon sits level with its title, and the row titles are larger.
- The Mods band under **About this game** no longer scrambles its tiles when you scroll quickly: they move as one grid.
- The GameBanana mods in a game's **Mods** band come in calmly: a first row beside **Add mods**, then the rest together, each with its picture already loaded, fading in as a group instead of one tile at a time.
- **Read more** in a mod's panel sits right under the description and opens all of it; the files, under their own **Files** title, move down. A mod with a long description or many files no longer runs off the screen: the panel scrolls with the wheel or the trackpad, Up and Down read on before moving to the next row, the edges fade where there is more, and a thin bar shows where you are.
- Installing one file of a mod with several no longer shows every file as downloading: only the file you chose shows its progress and result, and the others wait until it ends.
- The mod store's rows sit closer together.
- Cards no longer shake in a quick run of presses: the Add Game card's icon, and a game's lock or build progress, move with their card as it grows and glides, in Spotlight and in Collection.
- Spotlight's and Collection's rows move as one piece: cards coming in at the edge no longer drift into line with their neighbours, and a quick run of presses glides on instead of surging at every press.
- In a quick run of presses in Spotlight, the card you reach no longer pulls away from the card on its right or runs over the one on its left for an instant: every card grows, shrinks and slides on the same glide, so the gaps between them hold. A selection that jumps several cards now glides across the cards between.
- The Mods card no longer changes its art when you select it: the cover at launch is the one the store picks, and new art crossfades in whole, never one square at a time.
- NX Library no longer keeps a quarter of a core busy while it sits still. The selected card's ring and shine now run in Core Animation, as smooth as before, instead of being redrawn by the app at the screen's rate.
- macOS no longer turns Game Mode on for NX Library itself: it is a launcher, not a game, and Game Mode lowers the priority of background work such as builds. Games keep Game Mode off as the engine sets it, because it holds the GPU at its lowest clock after a few minutes. If macOS already remembers NX Library as a game, turn it off once in full screen: Command-Esc, Game Overlay, Game Mode.

## 0.1.3.3 — 2026-11-05

### Fixed

- Extracted games (dumps) are recognised in every layout the engine accepts. Before, only a folder holding `base/exefs` and `base/romfs` worked, and choosing the `base` folder itself said "No NSP, XCI, NSZ, XCZ or NUP files were found in this folder". Now these work too:
  - a folder with `exefs` and `romfs` directly in it (the `base` folder, or what `nup extract` writes); a `base` folder inside a dump with updates or DLC brings them along;
  - a dump with only an update (`updates/<version>/`), played as the whole game like a NUP without a base game;
  - a `base` with only its code, when an update has the RomFS.
- A folder with no game says what NX Library looks for, extracted folders included.

## 0.1.3.2 — 2026-11-05

### Fixed

- Games and updates for system 22.0.0 and later, whose code Nintendo compresses with ZBIC (its own zstd variant), now build. Before, the porting stopped with "The engine needs the zbic package to read this game's code", even after `pip install zbic`: NX Library uses only its built-in Python, which lacked the package. The built-in Python now includes zbic 1.0.1.post1 (GPLv2; its source ships in `Runtime/sources/`), and Setup checks it with the other modules.
- NSZ and XCZ files build without a separate nsz install. The engine converts them with the nsz tool, which the built-in Python lacked, so they worked only where nsz happened to be installed. The built-in Python now includes nsz 5.0.0 and its dependencies.
- Setup and the build check test every package and tool the engine needs (zbic, nsz and `make` too), so **All set** no longer appears when one is missing.
- A game built with a Language it does not have explains it and points to Game options (Game Default or one of the game's languages), instead of "The porting stopped".
- A package too damaged for Port anyway (cut off, or its own tables fail their hash check) asks for a new dump or download and no longer offers Port anyway.

## 0.1.3.1 — 2026-11-05

### Fixed

- Add Game accepts Switch 2 NUP files that hold only updates, as the engine does. Before, such a file stopped with "The NUP file could not be read: AttributeError: 'NoneType' object has no attribute 'meta'". Review lists the file's updates (the newest is selected; one always stays selected) and its DLC, and notes **No base game in this NUP**: the selected update is played as the whole game, and if the game stops on missing files, a NUP that includes the base game is needed.

## 0.1.3 — 2026-11-05

### Changed

- **Game options follow each game's build.** For games built with a current engine, NX Library keeps your choices where the game itself keeps them (its saved choices), so a change made in the game's own settings window, opened from Finder, shows in NX Library, and NX Library's choices apply from Finder too. Only choices that differ from the game's tested default are kept, so a rebuild with better defaults reaches you. Rows appear only when the game offers them: Frame rate (with 120 fps where a game supports it) replaces the 60 FPS switch, a new Game's upscaler row appears where available, and the other settings a game offers are under **More settings**. Your existing choices are moved over automatically; lines you wrote yourself in `env.txt` stay and are shown as fixed. Games built with an older engine keep working as before until rebuilt. Thanks to PR #1 for showing that Game options should read the game's own settings list.
- Switch 2 games get their description, genres, background and cover automatically: the Nintendo store's Switch 2 pages are used, and a cover GameTDB lacks is taken from TheGamesDB.
- Switch 2 games show **Nintendo Switch 2** as their platform.
- Updated the pinned nxnative engine to `4a0551e4`: fixes and updated profiles for games such as Super Mario Odyssey, Breath of the Wild, Tears of the Kingdom and Donkey Kong Bananza, new Switch 2 profiles, Mac apps no longer held at low GPU clocks by Game Mode, and work folders that stop growing. Certified Metal `32023.922` and Xcode 27.2 remain the requirements. Existing apps receive the new runtime only when rebuilt, and every game rebuilds its shaders at its next build. After a game is rebuilt and played with this engine, an older build of that game may not read some of its saves.
- A build stage that finishes with a warning shows ⚠ instead of ✓, and **Ready to play** explains it. The engine uses it when a game's pipeline archive cannot be made: the app is still built, and the game prepares its shaders when it first needs them.
- NUP files and extracted folders for a game the engine has no profile for are accepted: the engine makes a provisional one. Review shows **Not tested with this engine yet** for any source without a profile, NSP included, because the porting may stop or the game may not start. A folder without a profile is named after itself.
- The controls guide lists quitting a game with the controller: hold Home for 2 seconds, then A, in games built with the current engine.
- Release notes in the update dialog are easier to read: section headings, and each item with a dot and aligned wrapped lines. Updates after 0.1.3 show their notes this way.
- Development builds show the version in progress, marked **(development build)**, instead of 0.1.0. They never offer app updates.

### Added

- **Newest engine.** Settings → Engine can switch to nxnative's newest `main` before NX Library has tested it, for players who want new engine fixes early. It is your choice, never automatic: an orange dot and one sentence say it is not yet tested by NX Library, it usually works but something may not, and its new features reach NX Library in a future version. The untested-toolchain override stays on and builds are recorded as untested; **Back to tested** returns to the tested engine (also from Setup), and games you built keep playing. It is not offered when `main` needs a different Metal compiler, which needs a newer NX Library. Setup still installs the tested engine and shows your choice without treating it as a problem.
- **Switch 2 NUP files.** Add Game accepts a `.nup` file, chosen on its own or as the only one in a folder. Review lists its base game, updates and DLC: one update is chosen at a time, and every DLC in the file is included, as the engine builds it. A NUP that carries the game's icon gives the app that icon; a plain dump folder still builds without one.
- **Browse LaunchBox and SteamGridDB in Change artwork.** Two **Browse online** tiles, right after Automatic, open a source's own grid, as the Theme screen browses wallpaper sites: the search starts with the game's name and can be changed, results follow the open tab (Cover, Background, Icon, Logo), each image shows its kind and region (LaunchBox) or its author (SteamGridDB) and its full size, and X opens the game's page on the source. The grid loads small previews; the full image is downloaded only when you choose it. SteamGridDB needs your free API key: without one, its tile asks for it first (it can also be added in Settings → Look). The key stays on this Mac in a private file and is sent only to SteamGridDB; only still images are listed, and art tagged NSFW, humor or epilepsy is left out.
- **Screenshots for Switch 2 games.** When Title DB has no screenshots for a game, LaunchBox's gameplay screenshots are used at full size, in Spotlight and Details (credited there as **Screenshots · LaunchBox**). They are looked up with the game's other details, when you select or open it, once per game; the answer is kept for 30 days. Library scans never ask.

### Fixed

- Refreshing the library no longer takes minutes for large game apps on an external drive: app sizes are measured the way `du` does, and each measured size is kept even if you quit during the scan (issue #2).
- The Cheats switch and **All off** no longer show an error for a game that has no cheat file yet.
- The Collection card in Spotlight now says "in one row": Collection is a single row of covers, not a grid (issue #3).

## 0.1.2 — 2026-11-03

### Added

- **Check for Updates…** in the macOS app menu, using the same dialog as About: checking, release notes, up-to-date results, errors and download progress, with keyboard/controller support.
- **Start in fullscreen** in Start-up settings, applied at the next launch and kept separate from game display options.

### Changed

- Updated the pinned nxnative engine to `b64a5ff0`: audio-start and memory-alignment fixes, renderer/shader corrections, updated game profiles and lower shader-build memory use. Certified Metal `32023.922` and Xcode 27.2 remain the requirements. Existing apps receive the new runtime only when rebuilt.
- Native menus wait until they close before opening screens and keep the library selection still while active. Game Details follows Spotlight’s existing page, Game Options uses its normal overlay, and unavailable commands are disabled. The upstream changelog stays in Engine settings; the duplicate native View menu is removed.
- The launcher uses one window; File → Add Game replaces the unsupported New Window command.
- **Scan game apps** in Library settings combines existing-build discovery and library refresh into one action.
- Shader-cache cleanup is shown as an activity without an estimated remaining time.

- Existing nxnative apps are discovered inside subfolders of the selected Game apps folder. Scans have depth and directory limits, skip app contents and explain skipped folders in Library settings while retaining the saved library.
- The pointer hides after three seconds without movement in the fullscreen launcher. Moving the mouse reveals it; keyboard/controller navigation keeps it hidden. Native system panels and leaving fullscreen or the app restore it.

### Fixed

- When multiple builds of a title are discovered, library refresh keeps the installed app and its own metadata together. Existing references outside the newly selected folder remain intact while the app exists.
- New engine diagnostics explain outdated keys with the required firmware when known, and distinguish a missing package ticket from a key-file problem.

## 0.1.1 — 2026-11-02

### Changed

- Updated the pinned nxnative engine to `65501fbb`, including AV1 movie decoding with an automatic dav1d fallback, shader-cache and texture-lifetime fixes, more robust rewriting and updated game profiles. Xcode 27.2 and certified Metal `32023.922` remain the requirements.
- Existing game apps remain playable. Setup prepares the new engine; rebuilding a game applies it to that game. No new everyday settings are required.

## 0.1.0 — 2026-11-02

First public alpha for Apple-silicon Macs, with a DMG for installation and a ZIP for app updates. See the [release notes and downloads](https://github.com/Bium23/NxLibrary/releases/tag/v0.1.0).

### Added

- Two-step setup: **Get ready** for tools and keys, then **Your games** for the app folder, existing games and a first source-file or folder choice. **Skip for now** is remembered; interrupted setup resumes, and both steps can be reopened from Settings without resetting the library.

- Public GitHub app-update channel on `Bium23/NxLibrary`, without a separate user login. Packaged release copies can offer, download, verify and install newer versions.

- Integration for nxnative `163a9905`: extracted-folder inputs without keys, registered-profile checks, multi-title package selection, bundled-content review and unique source-size accounting.

- A native macOS library with Spotlight, Collection, search, favourites, hidden games and game details.
- Guided Setup and local nxnative builds from user-supplied sources, with base/update/DLC review, progress, logs and cancellation. Existing game apps can be imported and played without their sources.
- Per-game launch options, artwork and metadata; library themes, wallpapers, interface sounds and keyboard/controller navigation.
- Local save backups, folder-import previews and restores, including recovery after an interrupted replacement.
- Cheat-file import and per-cheat switches, with changes applied at the next launch.
- Selene-style setup and error dialogs, separate Library and In game controls guides, and a brief **Imported successfully** notice after verified save imports.
- An illustrated user guide with screenshots and planned next steps, an architecture guide, a file catalog, contribution and security policies, publication checks and continuous integration.

### Changed

- Add Game accepts individual NSP/XCI/NSZ/XCZ files as well as folders. File picks stage only the selected packages and preserve the global Game files folder. A first single-title selection opens Review; multi-title scans require an explicit choice. Key rescans retain update/DLC selections, and cancelling or discarding a draft preserves folder preferences.
- An empty Spotlight initially focuses Add Game; Collection keeps an **Add your first game** prompt after setup is skipped.

- **Game apps** is the single folder for existing nxnative apps and new builds, chosen in Setup or Settings → Library (default `~/Applications`). Changing it does not move installed games; rebuilds update the existing app where it is. Review and disk checks use the actual destination, and disconnected or read-only folders stop installation while preserving a ready build for retry. **Game files** remains separate and optional.
- Unavailable games keep their library entry and use the existing blurred, locked artwork with a short reason. Missing apps no longer send the primary action to Attach sources; missing inputs disable rebuilding while existing apps remain playable.

- New-game defaults and each game's **Next launch** settings have explicit scopes. Rebuild review retains the selected title's saved options; **Use new game defaults** copies defaults once.
- The Saves page keeps one **Backup folder** row showing the latest backup's date and time. Imports use a centred From → To preview with outlined paths and a subtle directional animation.
- The engine is pinned to `163a9905`, with Xcode 27.2 and certified Metal `32023.922`. Adoption and verification are recorded in the [2026-11-02 upgrade note](docs/history/engine-upgrades/2026-11-02-2716f78-163a9905-review.md); newer upstream commits are not adopted automatically. The main app replaces the separate EnginePreview launcher.
- App-update preparation and background snapshot preparation run outside the main UI work. Source builds do not update themselves; packaged releases use the project's public GitHub release channel.

### Fixed

- Automatic controller prompts discard shape-only variants such as `capsule.portrait` and use the controller brand's readable symbols. Collection/Menu prompts no longer accept those shapes as black filled badges; meaningful PlayStation face-button glyphs remain unchanged.

- Missing configured folders remain remembered, and a folder selected during the startup scan is scanned before results are published. Unbuilt workspaces and active portings are no longer mistaken for missing installed apps during refresh.

- A saved untested-toolchain override can be turned off after the gate becomes certified. Restaged source workspaces discard deselected links and empty DLC containers while preserving their build cache. Sources that require new engine capabilities cannot silently rebuild through an older engine.

- Library scans preserve pending installations and previous build failures. Ready builds can be installed again after an installation failure without recompiling.
- Game apps and development app builds are installed through a staged, atomic replacement. A running game delays replacement of its app.
- Ryujinx save imports recognise the complete committed save tree even when a nested folder was selected, validate title metadata and retain all save slots. The import flow is shared across titles; game/version compatibility still applies.
- Save snapshots preserve guest-name metadata, and interrupted imports recover before Play. Import previews and refresh status no longer add shifting rows to the page.
- Cloud sync set to Off is reapplied before launch. Settings writes report failures with Retry; unreadable preferences are preserved before defaults are saved.
- Build events containing UTF-8 characters split across pipe reads are retained, including the final line at end of output.
- Settings rows with identical labels remain independently reachable. Intro, controls, dialogs and Reduce Motion handling have been aligned with the shared interface components.

### Security

- Updates require a GitHub-hosted asset with a valid digest and bounded size, reject unsafe paths and bound actual decompressed output while extracting to staging. The sealed app signature is verified before replacement. Failed update checks do not suppress retries for a full day.

- Managed key replacement preserves the existing file on failure and enforces private `0600` permissions. Key values are never included in diagnostics.
- Cheat title IDs and downloaded background filenames are validated. Custom cheat destinations require confirmation.
- .NET installer downloads verify their expected hash and restrict download hosts and redirects.
- App updates and save operations exclude each other. Publication checks reject recognised private/game-content paths and secret patterns; bundled runtime metadata is checked against `runtime.lock` before packaging.

Verification details and remaining distribution checks are recorded in the [development guide](docs/working-on-it/development.md). Automated checks do not certify game compatibility, visual behaviour or a first installation on another Mac.

<!-- When the first release is actually published, move the relevant entries under
     a heading such as "## [0.1.0] - YYYY-MM-DD", add its real release link, and
     leave a fresh Unreleased section above it. Do not date a release in advance. -->
