# Noita Save Manager: Design

## Goal

A small desktop GUI app, for Windows and Linux, that keeps multiple named Noita runs, unlock sets and Entangled Worlds saves, and launches the game.

Noita has one save slot (`save00`). Save & Quit resumes that run, and dying wipes it. Unlocks (spells, perks, progress) sit in the same slot, under `persistent/`.

This first version is a prototype for working out the workflow. The UI will be iterated on for usability afterwards.

Building, the test harness and tools for investigating Noita's saves are in `DEVELOPMENT.md`.

## Features

The app manages three kinds of save (run, unlocks, Entangled Worlds), keeps automatic backups, and launches the game.

### Terms

| Term | What it is | Source on disk |
| --- | --- | --- |
| Live save | The slot the game reads and writes | `save00/` |
| Run | The in-progress game you resume with Continue, including which mods are enabled | `save00/` minus `persistent/` and `stats/`: `world/`, `player.xml`, `world_state.xml`, `mod_config.xml`, ... |
| Unlocks | Permanent progress: unlocked spells, perks, orbs, flags | `save00/persistent/` |
| Entangled Worlds save | The proxy's multiplayer state plus the Noita run, as one unit | `save_state/` + run |
| Stored save | A named copy of any of the three, kept by the app | app data folder |
| Recent | Automatic backups of saves that a load replaced, 32 per kind | app data folder |
| Autosave | A copy taken after each of Noita's own autosaves (every 3 minutes) and on exit; 8 per run, last 8 runs | app data folder |

### Actions

| Action | Effect | With the game open |
| --- | --- | --- |
| Save run | Copy the live run to a stored run under a name you give | Allowed; mid-run it copies the latest autosave (see below) |
| Load run | Back up the live run to Recent, then swap in the selected run | Restarts Noita after a confirmation |
| Save unlocks | Like Save run, for `persistent/` only | Allowed |
| Load unlocks | Like Load run, for `persistent/` only | Restarts Noita after a confirmation |
| Save Entangled Worlds | Like Save run, for `save_state/` + run | Allowed |
| Load Entangled Worlds | Like Load run, for `save_state/` + run | Restarts Noita and the proxy after a confirmation |
| Restore from Recent or Autosave | Same as Load, with that entry as the source | Restarts Noita after a confirmation |
| Launch | Start Noita, plain or through the Entangled Worlds proxy | Disabled |

A load never touches the other half: loading a run keeps the live unlocks, and loading unlocks keeps the live run.

`stats/` (run history, play time) is never saved, loaded or swapped. It stays with the live save.

### Saving and loading while the game runs

Noita writes `player.xml` and `world_state.xml` only on Save & Quit. During a run it keeps its own crash-recovery save in `save00/world/`, rewritten every 3 minutes (fixed, not a setting):

| File | Contents |
| --- | --- |
| `.autosave` | Marker: exists while the autosave is newer than `player.xml`. Removed on a clean Save & Quit. |
| `.autosave_player`, `.autosave_world_state`, `.autosave_world_pixel_scenes` | Binary versions of the player, world state and pixel scenes (FastLZ-compressed entity data) |

World chunks (`area_*`, `entities_*`, `*.png_petri`) stream to disk continuously, independent of either save. When Noita starts and finds the marker, it shows "Autosave found... Restore / Nah. Destroy it". **Restore** rewrites `player.xml` and `world_state.xml` from the autosave and resumes there; **Nah** deletes the run.

So a save taken mid-run can only ever resume from Noita's last autosave, through Restore. The app matches that:

- Saving mid-run copies the app's newest autosave of the current run if it holds the same Noita autosave as the live save (it was taken right after it, so it's consistent); otherwise it copies the live save.
- Restore is lossy: Noita's own crash recovery brings holy mountains back out of sync (verified with a SIGKILL, no app involved). `world/world_pixel_scenes.bin` (with `.autosave_world_pixel_scenes`) records which set pieces have been loaded. Deleting both before Restore fixes the holy mountains (verified), but Noita places every set piece again, so mountains already used come back restocked. The modding API has no way to trigger a save (`AutosaveDisable()` is the only save call). So a mid-run save is only as good as a crash restore; only a save after Save & Quit is exact.
- Saving mid-run asks first ("Save anyway", or Save & Quit in Noita for an exact save). Autosaves don't ask: they are the only protection against death.
- Saves taken mid-run are marked `[mid-run: restores like a crash]`. Loading one says in the confirmation to choose Restore at Noita's popup, and that set pieces may come back broken. It offers a "Reset set pieces" checkbox, off by default, that deletes the two pixel-scene files after the swap: mountains come back intact but restocked.
- After a clean Save & Quit there is no marker, and a save is an ordinary copy that loads without the popup.

Load works by restarting the game:

1. A confirmation dialog says Noita will be closed and that progress since Noita's last autosave (up to 3 minutes) will be lost. Cancel is the default button.
2. The app closes Noita: a normal close request first, then a forced kill if it hasn't exited after 10 seconds.
3. It waits for `noita.exe` to exit, backs up the live state to Recent, and swaps in the selected save.
4. It relaunches Noita the way it was started: plain, or through the Entangled Worlds proxy.

### Recent ring buffer

On every load, the outgoing live state goes into Recent unless it already exists unchanged as a stored save. Example: you load run A and quit without playing, so nothing new needs keeping. The app checks this by comparing a content hash of the live state with the stored saves.

Recent keeps the last 32 entries per kind (fixed, not a setting) and drops the oldest; pinned entries are exempt. Runs, unlocks and Entangled Worlds saves have separate buffers so one can't push another out. Each entry records a timestamp and where it came from ("loaded from A, then played").

### Launcher

- **Play:** start Noita through Steam (`steam://rungameid/881100`), which applies the Steam launch options.
- **Play with Entangled Worlds:** start the proxy executable set in settings, which then launches the game. There is no default path, so the button stays disabled until it is set.
- The app tracks whether the game is running by polling for the `noita.exe` process.

### Autosave

The app follows Noita's own autosaves. It polls the modification time of `save00/world/.autosave_player` every 2 seconds and, once it has held still for one poll, copies the live run. Noita writes its four autosave files within one second, so the copy lands about 2 seconds after Noita's autosave. This gives restore points from before a death, since dying wipes `save00`. Autosave is on by default and can be turned off in settings.

- Copies are grouped by run under `autosave/<run start>/`. The run is identified by `session_stat_file` (`??STA/sessions/20261205-214455`, the run's start time), read from `world/.autosave_world_state` mid-run or `world_state.xml` after Save & Quit.
- Each run keeps its newest 8 copies; only the 8 most recent runs are kept.
- A copy is skipped when the run's hash equals that run's newest copy, and when `save00` holds no run (no `player.xml` and no autosave marker, for example right after a death).
- One extra copy is taken when `noita.exe` exits, unless the app closed it for a load (Recent already has that state).
- During an Entangled Worlds session the copy is a combined one: `save_state/` plus the Noita run.
- Autosave only reads the live save. It never writes to it.

### Entangled Worlds

An Entangled Worlds save is the proxy's `save_state/` folder together with the Noita run from `save00`, saved and loaded as one unit. In multiplayer only the host's world counts, so this matters mostly when you host.

## Platforms and storage

The app runs on Windows and Linux. It keeps its stored saves in `$XDG_DATA_HOME` on Linux and in `LocalLow` on Windows, next to Noita's own saves.

### App data folder

`xdg-user-dir` is the wrong convention here. It returns user-facing folders like Documents and Music. App-owned data goes in `$XDG_DATA_HOME`, from the XDG Base Directory spec, which defaults to `~/.local/share`. On Windows the app uses `LocalLow`, the same place Noita saves to.

| OS | App data folder |
| --- | --- |
| Linux | `$XDG_DATA_HOME/noita-multiverse`, default `~/.local/share/noita-multiverse` |
| Windows | `%USERPROFILE%\AppData\LocalLow\noita-multiverse` |

Layout inside it:

```
noita-multiverse/
  runs/<name>/          stored runs
  unlocks/<name>/       stored unlocks
  ew/<name>/            stored Entangled Worlds saves: save_state/ + run/
  recent/runs/          ring buffer, 32 entries each
  recent/unlocks/
  recent/ew/
  autosave/<run>/<time>/  copies after Noita's autosaves, 8 per run, last 8 runs
  state.json            last loaded save per kind
```

The folder can be changed in settings, for example to keep saves in a synced or backed-up place.

### Paths the app reads

| What | Linux (Steam + Proton) | Windows |
| --- | --- | --- |
| Noita save root | `<steam library>/steamapps/compatdata/881100/pfx/drive_c/users/steamuser/AppData/LocalLow/Nolla_Games_Noita` | `%USERPROFILE%\AppData\LocalLow\Nolla_Games_Noita` |
| Live save | `<save root>/save00` | same |
| Shared settings (not touched) | `<save root>/save_shared` | same |
| Game install | `<steam library>/steamapps/common/Noita` | same pattern |
| Entangled Worlds run state | `~/.local/share/entangledworlds/save_state` | probably `%APPDATA%\entangledworlds\data\save_state` (unverified) |
| Entangled Worlds settings | `~/.config/entangledworlds/proxy.ron` | probably `%APPDATA%\entangledworlds\config` (unverified) |
| Entangled Worlds proxy executable | Required setting, no default | Required setting, no default |

Notes:

- Noita saves to `LocalLow`, not `%APPDATA%` (Roaming).
- The Steam path is found from the default install (`~/.local/share/Steam`, `~/.steam/steam`, Flatpak `~/.var/app/com.valvesoftware.Steam/...`), or from the registry on Windows. Extra libraries come from `libraryfolders.vdf`. Every path can be overridden in settings.
- The Entangled Worlds proxy has no installer or standard location; users unzip it anywhere. Its run state still goes to a fixed per-user folder, wherever the proxy itself is, so the app reads `save_state` from the standard path. The proxy falls back to storing next to its executable only when it can't find those folders, and accepts `--save-state-path`; a settings override covers both cases.
- The Windows Entangled Worlds paths are inferred from the Linux ones and the proxy's use of standard project folders. Check them on a Windows machine.

## Constraints and safety

The app never loses data without a warning. Every write to the live save happens with the game closed and after a backup to Recent.

- **Game running:** saving is allowed. Loading closes and relaunches Noita, after a confirmation that warns about losing unsaved progress (see Saving and loading while the game runs). The app detects the game by the `noita.exe` process name, which also covers Proton on Linux.
- **Consistent copies:** the game writes to `save00` while it runs. Any copy taken during play checks the files Noita resumes from (`player.xml`, `world_state.xml`, `world/.autosave*`, and `save_state/` for Entangled Worlds) before and after. If any changed, it retries up to 3 times a few seconds apart, then reports failure (manual save) or skips the round (autosave). World chunks stream constantly and are not checked; Noita's own Restore tolerates them being newer too.
- **Proxy running:** loading an Entangled Worlds save also closes and relaunches the proxy, under the same confirmation. The proxy writes `save_state/` and edits `save00/mod_config.xml` and `save00/persistent/flags/`.
- **Steam Cloud:** Steam syncs `save00`. After a swap, the next launch may show a sync conflict or pull the cloud copy over the swapped save. The app shows a one-time warning that recommends turning off Steam Cloud for Noita, or choosing the local copy when Steam asks.
- **Proton uninstall wipe (Linux):** Steam deletes `compatdata/881100`, including all saves, when Noita is uninstalled. This happened on 2026-12-05. Stored saves live outside it, in the app data folder.
- **Atomic swaps:** a load copies the source to a temporary folder next to `save00`, then renames it into place. A crash mid-copy leaves the old live save intact.
- **Marker files:** the game places `DONT PLACE ANY FILES HERE...` files in `world/` and `persistent/`, and Steam places `steam_autocloud.vdf` in each folder. These are copied like any other file.

## Language and GUI library

**Odin with raylib and Clay.** raylib comes from Odin's vendor collection; Clay (single-header C layout library, a git submodule in `vendor/clay`) lays out every screen. A debug build takes about 0.5 s and a release build about 5 s; build time decided the choice. Clay only produces rectangles, text and custom elements; our own renderer draws them through raylib in pixel units, and our own widgets handle input. microui was used until the Clay migration.

The UI follows the OS display scale (per-monitor DPI on Windows, `Xft.dpi` under X11/XWayland); a UI scale setting overrides it (0 = auto, the default: the detected scale, re-resolved when the window moves to another monitor; Settings shows `0 = auto (N)`). The minimum window size is computed from the layout and the active font (`min_ui_size`), reapplied when scale or font changes, and the window grows if it is smaller; the first-launch size is 1.5x the minimum in both dimensions, clamped to 90% of the monitor and never below the minimum. The UI is drawn on a pixel grid like Noita's own: one layout unit is one pixel of the art, scaled by the integer `round(2 * scale)` with point filtering, so text and sprites are always crisp.

The Windows exe is cross-compiled from Fedora. Odin compiles to a Windows object file, and `lld-link` links it against the MSVC CRT and Windows SDK libraries downloaded with `xwin`. `build.sh windows` runs both steps.

Rust with egui was tried first and dropped because builds took minutes. Also considered: Rust with Slint, Python with Tkinter or PySide6, Go with Fyne, C# with Avalonia, and Free Pascal with Lazarus.

## UI

Styled after Noita's own UI, with as little text as possible. Everything sits on a pixel grid (1 unit = 1 art pixel, drawn at an integer scale, no filtering, no rounded corners); spacing uses one scale (2/4/6/8/12): 2 between rows, 6 between panels and the window margin, 8 inside panels and between detail blocks, 12 in dialogs. Row and button heights follow the active font's line height.

- **Look:** the palette and shapes come from the game's assets, read at runtime from the user's install (`data.wak` and `data/fonts/`); nothing of Nolla's is stored in the repo. Panels are the `9piece0` 9-slice (gold for the header and dialogs, gray for the panes), slots are `quick_inventory_box` (hover and highlight variants), tooltips follow `info_box`, list rows follow the `save_slot` banners (flat `#212332`, 1px `#9d9ea4` hover outline, gold outline when selected), tabs and buttons are flat boxes in the tab colours, text is `font_pixel` tinted `#cccccc` (dim `#948064`, titles `#eda949`). Icons not in the game (clock, pin, location, heart, more, pencil, check, arrows) are drawn in code from small bitmaps.
- **Without the install** the same layout is drawn with flat rectangles in the same palette, the embedded Departure Mono font (SIL OFL, `assets/FONTS.txt`) and "?" where icons are missing.
- **Header:** status squares (Noita, Proxy when configured), Play, Play EW, Latest (newest save of the tab's kind, with the usual confirmation). Tabs: Runs, Unlocks, EW, Settings, and a filter box. One log line at the bottom (click it for the history).
- **List:** a name box with Save, then sections Saves, Autosaves (current run, or the latest if the live save has none), earlier runs (collapsed, "Run MM-DD HH:MM"), Recent. A row is the name and a dim relative time; pinned rows get a pin icon. No badges: the section says what it is. Click selects, double-click or Enter loads, Up/Down move.
- **Detail pane**, laid out like Noita's inventory: name left and clock + age right on one line (exact time and note in the tooltip); heart and HP, gold icon and gold (dimmed with a clock icon when they are as of the last Save & Quit, tooltip "as of HH:MM") left and location icon + biome right on one line (the biome drops to its own line if it doesn't fit); perks as a wrapping icon row with stack counts; loose spells and flasks/items in wrapping slot grids; last, each wand as its sprite plus a wrapping grid of slots aligned under the first slot (always-cast first, in highlighted slots) holding spell icons on item-type backgrounds. No section titles. Hovering a wand shows an info box with the stat grid (icon, dim label, right-aligned value); spells, items and perks show their name and details. Data comes from `player.xml` and the game's `data.wak` (`runinfo.odin`), and from the binary `.autosave_*` files when the save is newer than `player.xml` (`autosave.odin`, best effort). Buttons: Load, Rename (stored) or Pin (autosave, Recent) as an icon, and a more menu with Delete. Stored saves ask before deleting; Recent and autosave entries don't.
- **Dialogs:** Cancel is the default (Enter and Escape cancel; the rename dialog takes Enter). Load asks `Load "name"?`, with a warning line when it closes Noita ("losing recent progress") and, for mid-run saves, "On launch choose Restore" plus a "Reset holy mountains" checkbox (tooltip: "Restocks used ones"). Saving while Noita is mid-run asks "Save mid-run?" with "Restores like a crash". The Steam Cloud caution is a one-line notice after the first load, with "Don't show again".
- **Pin:** `pinned` in `meta.json`; pruning of Recent and autosaves skips pinned entries and they don't count toward the limits.
- Settings fields show the auto-detected value as their placeholder. "Noita" there overrides install detection.

## Open questions and next steps

### Verified with Noita (2026-12-05, Linux, Proton, gamescope)

- A run lives in `player.xml`, `world_state.xml`, `world/`, `mod_config.xml`, `mod_settings.bin` and `session_numbers.salakieli`; unlocks in `persistent/`.
- "No run": a deleted run leaves no `player.xml`, `world_state.xml` or `world/` files; `persistent/` and `stats/` stay.
- Noita's autosave cycle and the Restore popup, as described in Saving and loading while the game runs. Mid-run saves resume through Restore, but Restore itself is lossy: after a real crash (SIGKILL, no app involved) holy mountains come back out of sync, exactly as with the app's mid-run copies. A run with no Save & Quit yet restores worse (no `world_tree.bin` etc.). Only saves taken after a clean Save & Quit are exact.
- Noita exits on a normal close request (SIGTERM) under Proton in under a second; relaunching through Steam works, including with a gamescope launch option.
- No Steam Cloud dialog appeared after a swap.
- Death: Noita writes the run's `stats/sessions/<run>_stats.xml` and a `persistent/bones_new/` item, deletes `player.xml` and `world_state.xml`, and stops autosaving. On the death screen the pre-death `.autosave*` files and marker are still there; leaving the death screen (which closes the game) or starting a new game deletes all run files, and the menu has no Continue. The app's last autosave copy of the run is then the only pre-death restore point (load it, choose Restore); the exit copy is skipped as "no run".

### Still to verify

- [ ] Whether swapping `persistent/` alone, under an unrelated run, loads cleanly
- [ ] What `save01` to `save06` are for: they hold only `steam_autocloud.vdf` now
- [ ] Entangled Worlds with the real proxy, and its paths on Windows
- [ ] Whether Noita exits cleanly on a normal close request on Windows

### Out of scope for the prototype

An installer. These come after the prototype shows what the workflow should be.
- **Font setting:** Settings has a Font button that cycles through Noita (`font_pixel` from the install, the default when found), Departure Mono (pixel; default without an install) and IBM Plex Sans. It applies with Apply and is stored as `font` in `settings.json`; an unknown value falls back to the default. All fonts share Noita's 11-unit line, baseline and cap middle, so row heights and layout are identical. Sizes are matched to font_pixel (caps 6 units, x-height 5): Departure Mono is rasterized at its native em and each of its pixels drawn as a whole number of physical pixels (`floor(0.75 S + 0.5)`: 2 at scale 1.0, 2 at 1.5, 3 at 2.0; caps 8 / 5.3 / 6 units), so it is crisp at every scale; Plex Sans (bilinear, re-rasterized per scale) gets caps halfway between Noita's and Departure Mono's. Fonts and licences are listed in `assets/FONTS.txt`.
