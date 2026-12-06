# Noita Save Manager: Design

## Goal

A small desktop GUI app, for Windows and Linux, that keeps multiple named Noita runs (with their progress), attaches the Entangled Worlds proxy's world state to the runs played through it, and launches the game.

Noita has one save slot (`save00`). Save & Quit resumes that run, and dying wipes it. Progress (unlocked spells, perks, orbs) sit in the same slot, under `persistent/`.

This first version is a prototype for working out the workflow. The UI will be iterated on for usability afterwards.

Building, the test harness and tools for investigating Noita's saves are in `DEVELOPMENT.md`.

## Features

The app manages one kind of save, the run. It copies the live state to Recent after every Save & Quit and launches the game. A run played through Entangled Worlds (EW) is a normal run that may also carry the proxy's `save_state/`.

### Terms

| Term | What it is | Source on disk |
| --- | --- | --- |
| Live save | The slot the game reads and writes | `save00/` |
| Run | The in-progress game you resume with Continue, including which mods are enabled | `save00/` minus `stats/`: `world/`, `player.xml`, `world_state.xml`, `mod_config.xml`, ... |
| Progress | Permanent progress: discovered and unlocked spells, perks, orbs, flags. Stored with every run, restored separately | `save00/persistent/` |
| EW state | The proxy's host world: seed, world chunks, entities, flags. Opaque to the app except the seed | proxy's `save_state/` |
| EW entry | A run entry from an EW session. Has `save_state/` once the proxy has written one for it | entry folder |
| Stored save | A named entry kept by the app. Made by moving an entry from Recent | app data folder |
| Recent | Automatic copies after Save & Quit and of states a load replaced, 32 entries | app data folder |

### Actions

| Action | Effect | With the game open |
| --- | --- | --- |
| Save & Quit (in Noita) | The app copies the live state to Recent | Detected by `player.xml` changing; copied once Noita has exited |
| Save | Move a Recent entry into Saves under a name you give | Allowed |
| Load | Back up the live run + progress (+ `save_state/` if present) to Recent (also when only progress or `save_state/` is left, as after a death), then swap in the entry's run, plus its `save_state/` if it has one; the live `persistent/` stays | Disabled, with the reason: "Close Noita to load", "Close the proxy to load" or "Close Noita and the proxy to load" |
| Restore progress | Back up the same, then swap in only the entry's `persistent/`; the live run stays | Disabled |
| Launch | Start Noita, or the Entangled Worlds proxy | Disabled |

The mod list and mod settings (`mod_config.xml`, `mod_settings.bin`) are part of the run: Load restores them, Restore progress doesn't. A load never touches the other half: loading a run keeps the live progress, and restoring progress keeps the live run. Entries made before progress was stored have no `persistent/` and can't restore it.

`stats/` (run history, play time) is never saved, loaded or swapped. It stays with the live save.

### Noita's crash recovery

Noita writes `player.xml` and `world_state.xml` only on Save & Quit. During a run it keeps its own crash-recovery save in `save00/world/`, rewritten every 3 minutes (fixed, not a setting):

| File | Contents |
| --- | --- |
| `.autosave` | Marker: exists while the autosave is newer than `player.xml`. Removed on a clean Save & Quit. |
| `.autosave_player`, `.autosave_world_state`, `.autosave_world_pixel_scenes` | Binary versions of the player, world state and pixel scenes (FastLZ-compressed entity data) |

World chunks (`area_*`, `entities_*`, `*.png_petri`) stream to disk continuously, independent of either save. When Noita starts and finds the marker, it shows "Autosave found... Restore / Nah. Destroy it". **Restore** rewrites `player.xml` and `world_state.xml` from the autosave and resumes there; **Nah** deletes the run.

So a state copied mid-run could only ever resume from Noita's last autosave, through Restore. The app never copies mid-run: it copies after Save & Quit. A mid-run entry can still exist in Recent (a backup on load of a state left by a crash or Alt-F4), and it is marked `[mid-run: restores like a crash]`:

- Restore is lossy: Noita's own crash recovery brings holy mountains back out of sync (verified with a SIGKILL, no app involved). `world/world_pixel_scenes.bin` (with `.autosave_world_pixel_scenes`) records which set pieces have been loaded. Deleting both before Restore fixes the holy mountains (verified), but Noita places every set piece again, so mountains already used come back restocked.
- Loading one says in the confirmation to choose Restore at Noita's popup. It offers a "Reset holy mountains" checkbox, off by default, that deletes the two pixel-scene files after the swap.
- After a clean Save & Quit there is no marker, and an entry is an ordinary copy that loads without the popup.
- The detail pane reads such an entry's binary `.autosave_*` files (`autosave.odin`) when they are newer than `player.xml`.

Loading needs the game closed: the app writes `save00` (and `save_state/`) only while `noita.exe` and the proxy aren't running, so there is no close or relaunch.

### Recent ring buffer

Recent gets a copy of the live state (run + progress) in two cases:

- **After Save & Quit.** Noita writes `player.xml` only on Save & Quit. The app polls its modification time every 2 seconds and, once Noita has exited (Save & Quit closes the game; nothing is copied while it may still be writing), copies the live state (note "Save & Quit"). A change seen while a job runs stays pending. If the session was EW, the entry is marked EW (see Entangled Worlds); `save_state/` is attached later.
- **On every load**, the outgoing live state, with a note ("loaded from A, then played").

- **On app start**, a clean Save & Quit run in `save00` (`player.xml` present, no crash-recovery marker) whose hash (run + progress) matches no Saves or Recent entry is copied. It has no `save_state/`. If Noita is running at start the check waits until it has exited; the Save & Quit poll's baseline is set at start so the two can't both fire, and the hash check keeps it to one entry. Mid-run (crash) states are not copied.
- **On app start (EW):** if the live `save_state/` has `run_info_v2.bit` and its content hash matches neither an entry's attached `save_state/` nor the pending one, it is staged and associated like a proxy write. This runs after the start-up run copy, and waits until the proxy has exited if it's running.

A copy is skipped when its content hash equals a stored save or the newest Recent entry (for example, you load run A and quit without playing). Each entry's `meta.json` keeps `run_hash` (run + progress), used for the "already stored" check, besides the full `hash`, which also covers `save_state/`. The hash covers run + progress + `save_state/`, so a progress-only change still produces an entry. A load's own swap is not taken as a Save & Quit.

Recent keeps the last 32 entries (fixed, not a setting) and drops the oldest. Each entry records a timestamp and where it came from. Entries are ordered and pruned by `created_unix` (UTC seconds in `meta.json`), so a clock change or DST fall-back can't mis-order them; old entries without it use their local `created` string, which is also what the list shows. The Save button moves an entry out of Recent into Saves, so it is no longer subject to the limit.

### Launcher

- **Play:** by default, start Noita through Steam (`steam://rungameid/881100`), which applies the Steam launch options. With "Custom", run `noita_cmd` detached, with no shell, in the Noita install folder (the app's own working folder when the install isn't found): split with POSIX shell rules on Linux and Windows command-line rules (CommandLineToArgvW) on Windows. After a launch, Play and Play EW stay disabled (tooltip "Starting...") until a poll sees the game or the proxy, at most 10 s, so a double-click can't start two.
- **Play EW:** start the proxy executable set in settings. The proxy then launches the game (its Start game button) or the user starts Noita some other way; the mod connects either way. There is no default path, so the button stays disabled until it is set. Play EW's radio sets the proxy's launch command:
  - "Default": no flag; the proxy runs its own Noita command.
  - "Match Steam's command": `--launch-cmd <cmd>`, with the command built from Steam's config (launch options, compat tool, runtime) at click time.
  - "Custom": `--launch-cmd <cmd>` with the field's text.

  `<cmd>` goes as one argument. The proxy splits it with POSIX rules on every OS (the Rust shlex 1.3 crate: only space, tab and newline separate; `#` at the start of a word starts a comment). On Windows, Steam's launch options are a Windows command line, so the built command splits them with Windows rules and re-quotes every argument for the proxy. The built command is refreshed in the background on each poll tick while the header or settings need it (and after Apply); the UI only reads the cached value. When it is longer than the Custom field holds (1024 bytes), switching to Custom doesn't prefill and logs an error.
- The app tracks whether the game is running by polling for the `noita.exe` process.

### Entangled Worlds

There is no separate EW save kind, tab or Recent buffer. Every Save & Quit goes into the one Recent list. An entry from an EW session is a normal run entry (run + `persistent/`) that may also carry `save_state/`. It shows an EW icon in the list row and in the detail pane. The icon is gray while the entry has no `save_state/`, and stays gray for client sessions (clients never write `save_state/`; accepted). In multiplayer only the host's world counts.

To continue a world, the proxy shows Continue / New game when `run_info_v2.bit` exists. That choice is in the proxy window, not in Noita.

#### Detecting an EW session

While `noita.exe` runs, the 2 s poll looks for an established loopback TCP connection to a port the proxy process listens on. Seeing it once marks the session EW. It works however Noita was launched (Play EW, the proxy's Start game, Steam).

| OS | How |
| --- | --- |
| Linux | `/proc/net/tcp` and `tcp6`, matched to the proxy's socket inodes from `/proc/<pid>/fd` |
| Windows | `GetExtendedTcpTable` (owning PID) |

The proxy's listening port is looked up, not hardcoded (default 127.0.0.1:21251; it can differ). Processes are matched by name, never by command line: the proxy's command line can contain `noita.exe`. Verified on Linux; Windows not yet.

#### When the proxy writes `save_state/`

Only when the host leaves the hosted game: Back out, or closing the proxy cleanly. Not on Noita's Save & Quit; the proxy stays in its lobby after Noita exits. Not on a crash or kill. Verified: Save & Quit at 18:36:40, proxy closed at 18:37:10, all four files written within 3 ms in the order `flags.bit`, `world_chunks.bit`, `des_entity_storage.bit`, `run_info_v2.bit`.

| File | Contents |
| --- | --- |
| `run_info_v2.bit` | The seed |
| `world_chunks.bit`, `des_entity_storage.bit`, `flags.bit` | World chunks, entities, flags |

All are lz4 + bitcode, opaque except the seed. Only the host writes them. The proxy deletes the folder at startup if `run_info_v2.bit` is missing, and resets it on death, game over or New game.

`run_info_v2.bit` is written last, so a change of its modification time is the trigger. The app then runs the usual before/after stability check with retries and copies the files to a staging folder on disk, `ew-pending/` in the app data folder. One staged state is kept; a newer write replaces it. Nothing is held in RAM; only the association is resolved later. The staged state and its link survive app restarts.

#### Association by seed

- **EW seed:** `run_info_v2.bit` is u32 LE uncompressed size, then one LZ4 block that is a single literal run (token high nibble = length, low nibble 0). Its payload is a bitcode header byte (`06` = 1 byte, `04` = 2, `02` = 4, `00` = 8) and then the u64 LE at that width. Anything that doesn't match counts as "no seed", and the state can't be associated. Sample: `09 00 00 00 | 90 | 00 87 47 af 3c c5 85 2b 2e` is 3326899831916414855.
- **Noita seed:** the mod calls `SetWorldSeed(tonumber(seed))`, which under LuaJIT is the low 32 bits of the IEEE-754 bit pattern of `double(ew_seed) + 6755399441055744.0` (2^52 + 2^51), read as u32. An EW seed of 0 becomes 1. Verified: 3326899831916414855 gives 3802027940, the run's `world_seed`.
- **Run seed:** `save00/stats/sessions/<session>_stats.xml` (`world_seed`); the session id is `session_stat_file` in `world_state.xml`. That file is written at Save & Quit (and death), not during the run. Stored entries don't keep `stats/`, so the seed is read when the entry is created and stored in the entry's `meta.json`.
- **Rule:** seeds are not assumed unique. A staged state attaches to the most recent entry (Recent or Saves) from an EW session whose seed matches. On a new proxy write, existing entries are checked newest first. When a new EW entry is created at Save & Quit and a staged state with a matching seed is waiting, it is attached then (the proxy wrote during the run). A staged state that matches nothing stays staged until replaced: on death the proxy resets to a new seed, so its next write matches nothing and the earlier entry isn't polluted.
- **Attaching:** hash the staged copy, swap `save_state/` into the entry folder (atomic swap as elsewhere) and write `meta.json` with those hashes right after (the swap is undone if that write fails), turn the icon from gray to colored. The staged copy is then removed (a failure is logged); an entry whose `state_hash` already equals the staged one isn't attached again.
- **When it runs:** after a proxy write, after each Save & Quit entry, and after the start-up copy and start-up staging (also when the staged state already matches the live one).

#### Load

Load swaps in the run, plus `save_state/` if the entry has one. It is allowed only while Noita and the proxy are both closed, for every entry: a running proxy would overwrite `save_state/` when it saves. The live `persistent/` stays, as for runs (Restore progress is separate). Loading an entry without `save_state/` backs up the live `save_state/`, then clears it, so the proxy doesn't offer Continue on a world that doesn't match the run.

#### Launching the proxy

- The proxy accepts `--launch-cmd '<cmd>'`, on the command line only (not in its UI or `proxy.ron`). It is split with POSIX shell rules on every OS and replaces the proxy's own Noita command entirely: there is no `%command%` placeholder. With it the proxy no longer sets `STEAM_COMPAT_CLIENT_INSTALL_PATH` or `STEAM_COMPAT_DATA_PATH`; it still sets `NP_NOITA_ADDR`, `SteamAppId` and `SteamGameId`.
- While the proxy runs, Steam considers Noita running (the proxy uses the Steam API as app 881100), so Steam can't launch Noita.
- The proxy's default Linux launch hardcodes `SteamLinuxRuntime_sniper`, but current Proton Experimental needs Steam Linux Runtime 4.0 (`SteamLinuxRuntime_4`).
- Steam stores per-game launch options in `<steam>/userdata/<id>/config/localconfig.vdf`, apps, 881100, `LaunchOptions`.
- Working command from the test (`<library>` is the Steam library with `compatdata/881100`, preferably the one holding the Noita install, else the Steam root):

```
env STEAM_COMPAT_CLIENT_INSTALL_PATH=<steam> STEAM_COMPAT_DATA_PATH=<library>/steamapps/compatdata/881100 <launch options before %command%> <steam>/steamapps/common/SteamLinuxRuntime_4/_v2-entry-point --verb=waitforexitandrun -- "<steam>/steamapps/common/Proton - Experimental/proton" waitforexitandrun <noita install>/noita.exe
```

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
  runs/<name>/          stored entries: run, persistent/ (progress), optional save_state/
  recent/<timestamp>/   ring buffer, 32 entries, same layout as stored entries
  ew-pending/           save_state/ + pending.json (EW seed, content hash, time), one state, until attached
  ew-session.json       whether the current Noita session is EW (kept across app restarts)
  state.json            last loaded save
```

The folder can be changed in settings, for example to keep saves in a synced or backed-up place.

### Paths the app reads

| What | Linux (Steam + Proton) | Windows |
| --- | --- | --- |
| Noita save root | `<steam library>/steamapps/compatdata/881100/pfx/drive_c/users/steamuser/AppData/LocalLow/Nolla_Games_Noita` | `%USERPROFILE%\AppData\LocalLow\Nolla_Games_Noita` |
| Live save | `<save root>/save00` | same |
| Shared settings (not touched) | `<save root>/save_shared` | same |
| Game install | `<steam library>/steamapps/common/Noita` | same pattern |
| EW `save_state` | `~/.local/share/entangledworlds/save_state` (confirmed; `<exe folder>/save_state` if `proxy.ron` is next to the proxy) | `%APPDATA%\quant\entangledworlds\data\save_state` (from the `directories` crate, `ProjectDirs("", "quant", "entangledworlds")`; unverified) |
| EW settings | `~/.config/entangledworlds/proxy.ron` | `%APPDATA%\quant\entangledworlds\config\proxy.ron` (unverified) |
| EW proxy executable | Required setting, no default | Required setting, no default |

Notes:

- Noita saves to `LocalLow`, not `%APPDATA%` (Roaming).
- The Steam root is the first of one fixed list that holds `steamapps` plus `config` or `userdata`: `~/.local/share/Steam`, `~/.steam/steam`, `~/.steam/root`, Flatpak `~/.var/app/com.valvesoftware.Steam/...`; on Windows `Program Files (x86)\Steam`, `Program Files\Steam` and `Steam` on drives C to F. Library folders (Windows `SteamLibrary`) are not roots. They come from `libraryfolders.vdf`, read with the VDF parser. Every path can be overridden in settings.
- The Entangled Worlds proxy has no installer or standard location; users unzip it anywhere. The app never searches for it (no PATH lookup, running processes or folder scans): the user types the path or picks it with Browse, and it is stored in `settings.json` on Apply. Its `save_state` goes to the fixed per-user folder above, except when a `proxy.ron` sits next to the proxy executable (symlinks resolved, as the proxy does): then it is `<exe folder>/save_state`. The app's default follows the same rule, and the "EW states" row shows the effective default. It also accepts `--save-state-path`. The settings override wins over both.
- The Windows EW paths come from the proxy's source and the `directories` crate, not from a Windows machine. Check them there.

## Constraints and safety

The app never loses data without a warning. Every write to the live save happens with the game closed and after a backup to Recent.

- **Game running:** loading is disabled (Load and Restore progress show the reason, e.g. "Close Noita to load"). The app detects the game by the `noita.exe` process name, which also covers Proton on Linux.
- **Consistent copies:** the Save & Quit copy and the start-up copy are taken after the game exited, and checks the files Noita resumes from (`player.xml`, `world_state.xml`, `world/.autosave*`, and, for an EW entry, the staged `save_state/`) before and after, retrying up to 3 times a few seconds apart. The entry's hash, and the check against stored entries, come from that verified copy.
- **Proxy running:** any load is also disabled. The proxy writes `save_state/` when the host leaves, and edits `save00/mod_config.xml` (it enables quant.ew) and `save_shared/config.xml`; it only reads `save00/persistent/flags/`. The EW mod inside Noita writes persistent flags through Noita's own `AddFlagPersistent`.
- **Steam Cloud:** Steam syncs `save00`. After a swap, the next launch may show a sync conflict or pull the cloud copy over the swapped save. The app shows a one-time warning that recommends turning off Steam Cloud for Noita, or choosing the local copy when Steam asks.
- **Proton uninstall wipe (Linux):** Steam deletes `compatdata/881100`, including all saves, when Noita is uninstalled. This happened on 2026-12-05. Stored saves live outside it, in the app data folder.
- **Atomic swaps:** a load copies the source to a temporary folder next to `save00`, then renames it into place (old aside as `<name>.mv-old`, removed once the new one is in). A crash mid-copy leaves the old live save intact. A load swaps `save_state/` first and puts it back if the `save00` swap then fails. On start, and before every swap, a missing target with a `.mv-old` beside it (a crash between the two renames) gets its copy renamed back; afterwards leftover `*.mv-new` and `*.mv-old` of existing targets in `save00`'s and `save_state/`'s parents, the app data folder, Recent, Saves and their entries' `data/` are removed.
- **Marker files:** the game places `DONT PLACE ANY FILES HERE...` files in `world/` and `persistent/`, and Steam places `steam_autocloud.vdf` in each folder. These are copied like any other file.

## Language and GUI library

**Odin with raylib and Clay.** raylib comes from Odin's vendor collection; Clay (single-header C layout library, a git submodule in `vendor/clay`) lays out every screen. A debug build takes about 0.5 s and a release build about 5 s; build time decided the choice. Clay only produces rectangles, text and custom elements; our own renderer draws them through raylib in pixel units, and our own widgets handle input. microui was used until the Clay migration.

The UI follows the OS display scale (per-monitor DPI on Windows, `Xft.dpi` under X11/XWayland); a UI scale setting overrides it (0 = auto, the default: the detected scale, re-resolved when the window moves to another monitor; Settings shows `0 = auto (N)`). The minimum window size is computed from the layout and the active font (`min_ui_size`), reapplied when scale or font changes, and the window grows if it is smaller; the first-launch size is 1.5x the minimum in both dimensions, clamped to 90% of the monitor and never below the minimum. The UI is drawn on a pixel grid like Noita's own: one layout unit is one pixel of the art, scaled by the integer `round(2 * scale)` with point filtering, so text and sprites are always crisp.

The Windows exe is cross-compiled from Fedora. Odin compiles to a Windows object file, and `lld-link` links it against the MSVC CRT and Windows SDK libraries downloaded with `xwin`. `build.sh windows` runs both steps.

Rust with egui was tried first and dropped because builds took minutes. Also considered: Rust with Slint, Python with Tkinter or PySide6, Go with Fyne, C# with Avalonia, and Free Pascal with Lazarus.

## UI

Styled after Noita's own UI, with as little text as possible. Everything sits on a pixel grid (1 unit = 1 art pixel, drawn at an integer scale, no filtering, no rounded corners); spacing uses one scale (2/4/6/8/12): 2 between rows, 6 between panels and the window margin, 8 inside panels and between detail blocks, 12 in dialogs. Row and button heights follow the active font's line height.

- **Look:** the palette and shapes come from the game's assets, read at runtime from the user's install (`data.wak` and `data/fonts/`); nothing of Nolla's is stored in the repo. Panels are the `9piece0` 9-slice (gray for the header and the panes, gold for dialogs), slots are drawn in code (see Detail pane), tooltips follow `info_box`, list rows follow the `save_slot` banners (flat `#212332`, 1px `#9d9ea4` hover outline, gold outline when selected), tabs and buttons are flat boxes in the tab colours, text is `font_pixel` tinted `#cccccc` (dim `#948064`, titles `#eda949`). Icons not in the game (clock, save, location, heart, more, pencil, check, arrows, orb, EW) are drawn in code from small bitmaps. The EW icon is two linked rings: gold when the entry has `save_state/`, gray without.
- **Without the install** the same layout is drawn with flat rectangles in the same palette, the embedded Departure Mono font (SIL OFL, `assets/FONTS.txt`) and "?" where icons are missing.
- **Font setting:** Settings has a Font button that cycles through Noita (`font_pixel` from the install, the default when found), Departure Mono (pixel; default without an install) and IBM Plex Sans. It applies with Apply and is stored as `font` in `settings.json`; an unknown value falls back to the default. All fonts share Noita's 11-unit line, baseline and cap middle, so row heights and layout are identical. Sizes are matched to font_pixel (caps 6 units, x-height 5): Departure Mono is rasterized at its native em and each of its pixels drawn as a whole number of physical pixels (`floor(0.75 S + 0.5)`: 2 at scale 1.0, 2 at 1.5, 3 at 2.0; caps 8 / 5.3 / 6 units), so it is crisp at every scale; Plex Sans (bilinear, re-rasterized per scale) gets caps halfway between Noita's and Departure Mono's. Fonts and licences are listed in `assets/FONTS.txt`.
- **Header:** status squares (Noita, Proxy when configured) left, Play and Play EW right (Play EW starts the proxy). Each is disabled with a tooltip giving the reason: empty Custom command, proxy path not set, or the Steam build error. Tabs: Runs, Settings, and a filter box. One log line at the bottom (click it for the history).
- **List:** sections Recent and Saves, in that order. A row is the name (Recent: the time) and a dim relative time; an EW entry also has the EW icon after the name (gold with `save_state/`, gray without; tooltips "Entangled Worlds: world saved" / "Entangled Worlds: no world saved yet"). No other badges: the section says what it is. The filter also matches the run id. Click selects, double-click or Enter loads (when Noita is closed), Up/Down move.
- **Detail pane**, laid out like Noita's inventory: name left, with the EW icon after it for EW entries, and clock + age right on one line (exact time and note in the tooltip); below them the run id (`meta.run`, e.g. `20261206-182511`) right-aligned, same size, in the disabled colour, hidden when unknown; heart and HP, gold icon and gold (dimmed with a clock icon when they are as of the last Save & Quit, tooltip "as of HH:MM") left and location icon + biome right on one line (the biome drops to its own line if it doesn't fit); perks as a wrapping icon row with stack counts; loose spells and flasks/items in wrapping slot grids; last, each wand as its sprite plus a wrapping grid of slots aligned under the first slot (always-cast first, in highlighted slots) holding spell icons; then a Mods section when any mod is enabled: names from the run's `mod_config.xml` (enabled, load order) as wrapping comma-separated text, resolved to `mod.xml` display names in `<install>/mods/<name>/` or `<library>/steamapps/workshop/content/881100/<id>/` (cached per session, `mods.odin`); not installed ones are drawn disabled with the tooltip "not installed", installed ones show the shortened description. It sits last among the run details, before the progress sections, so the run's own content stays together and the progress block follows. No other section titles. Hovering a wand shows an info box with the stat grid (icon, dim label, right-aligned value); spells, items and perks show their name and details. Run perks are the `PERK_PICKED_<id>` run flags of `world_state.xml` (counts from the `PERK_PICKED_<id>_PICKUP_COUNT` globals); the plain `PERK_<id>` flags only mean the perk was spawned (offered) in a holy mountain. Data comes from `player.xml` and the game's `data.wak` (`runinfo.odin`), and from the binary `.autosave_*` files when the save is newer than `player.xml` (`autosave.odin`, best effort). Small dim section labels head each group: Items, Wands, Perks, Spells (loose), Mods; perks use `perk_icon`, its 14x14 visible block (offset 1,1 in the 16x16 file, uniform across all perks) scaled to 16x16 units with nearest neighbour (non-integer, accepted), count bottom right, in the same 18 unit grid; spells and items are drawn as is (16x16); every icon in the pane sits in one slot style drawn in code: 18x18 units, 16x16 icon inside a 1 unit solid border `#794738` (`COL_SLOT_LINE`) around a `#3d302b` fill at alpha 218 (`COL_SLOT_FILL`), both sampled from `quick_inventory_box.png`, the four corner pixels of the border left out; hovering turns the border gold (`COL_GOLD_LINE`), and always-cast spells have a blue one (`#677c9c`, `COL_SLOT_CAST`) on a dark blue opaque fill (`#222933`, `COL_SLOT_CAST_FILL`), both sampled from `progress_menu/grid_box.png`. No item-type backgrounds and no slot art from `data.wak`; wand sprites are scaled to fit a fixed 30x14 unit area (1 unit padding, so 28x12 inside it) by their raw file size (aspect kept, nearest neighbour, non-integer allowed, centred), so the slot grid starts at the same x for every wand. A wand row is as tall as its slot rows (min 18). Below the run details, when the entry has `persistent/`, the progress sections in one list: Spells discovered (`flags/action_<id>`, "26/490"), Perks discovered (`flags/perk_picked_<id>`), Spells unlocked (gated by `spawn_requires_flag = "card_unlocked_*"` whose flag exists), and "Orbs N/?" (N = files in `orbs_new/`; the total isn't known). Nothing else from `persistent/` is shown; it is read on the same worker as the run details. Buttons: Load and Rename (stored) or Save (Recent) as an icon on the left; Restore progress and a more menu with Delete on the right. Load and Restore progress are disabled while Noita or the proxy runs, with the reason as tooltip (see Actions). Stored saves ask before deleting; Recent entries don't.
- **Dialogs:** Cancel is the default (Enter and Escape cancel; the rename and save dialogs take Enter). Load asks `Load "name"?` (`Restore progress of "name"?`) and, for mid-run entries, "On launch choose Restore" plus a "Reset holy mountains" checkbox (tooltip: "Restocks used ones"). Save from Recent opens a name dialog like Rename's and moves the entry into Saves. The Steam Cloud caution is a one-line notice after the first load, with "Don't show again".
- Settings fields show the auto-detected value as their placeholder. "Noita" there overrides install detection.
- **Launch commands:** Settings has two radio groups, Play (Launch through Steam / Custom + field) and Play EW (Default / Match Steam's command / Custom + field), as in the Launcher section. The field is enabled only with Custom. "Match Steam's command" shows the built command in dim wrapped text, or the error in red. Switching to Custom with an empty field fills it with the Steam-built command. On Windows the EW Custom field's tooltip says "parsed by the proxy with POSIX quoting: use / or quote backslashes". Stored as `noita_launch` (`steam` | `custom`), `noita_cmd`, `ew_launch` (`default` | `steam` | `custom`) and `ew_cmd`; unknown values fall back to steam and default.
- **File picker:** our own, not the OS dialog (Linux dialogs depend on the desktop). Every path row in Settings has Browse. It opens the picker as a modal over the window: folder rows pick a folder (starting at the typed path, else the auto value), the EW proxy row picks any file (starting at the typed path, else home). A path field on top (always focused) and a list: typing a path goes into the folder it names and filters the list by the name typed after it (case-insensitive prefix; the first match is current); Tab completes; Up/Down/PageUp/PageDown move; Enter or double-click enters a folder or picks a file, and a name that doesn't exist takes the current row; Escape cancels. Up button, Hidden toggle (dot files; not on Windows), Cancel, Open. On Windows the parent of a drive root is the drive list. Only the rows in view are laid out. The picked path fills the field; Apply stores it.

## Open questions and next steps

### Verified with Noita (2026-12-05, Linux, Proton, gamescope)

- A run lives in `player.xml`, `world_state.xml`, `world/`, `mod_config.xml`, `mod_settings.bin` and `session_numbers.salakieli`; progress in `persistent/`.
- "No run": a deleted run leaves no `player.xml`, `world_state.xml` or `world/` files; `persistent/` and `stats/` stay.
- Noita's autosave cycle and the Restore popup, as described in Noita's crash recovery. Mid-run states resume through Restore, but Restore itself is lossy: after a real crash (SIGKILL, no app involved) holy mountains come back out of sync, exactly as with a mid-run copy. A run with no Save & Quit yet restores worse (no `world_tree.bin` etc.). Only saves taken after a clean Save & Quit are exact.
- Noita exits on a normal close request (SIGTERM) under Proton in under a second; relaunching through Steam works, including with a gamescope launch option (from when the app restarted Noita for a load).
- No Steam Cloud dialog appeared after a swap.
- Death: Noita writes the run's `stats/sessions/<run>_stats.xml` and a `persistent/bones_new/` item, deletes `player.xml` and `world_state.xml`, and stops autosaving. On the death screen the pre-death `.autosave*` files and marker are still there; leaving the death screen (which closes the game) or starting a new game deletes all run files, and the menu has no Continue. The app only copies after Save & Quit, so there is no pre-death restore point beyond the last Save & Quit copy.

### Still to verify

- [ ] Whether swapping `persistent/` alone, under an unrelated run, loads cleanly (Restore progress)
- [ ] What `save01` to `save06` are for: they hold only `steam_autocloud.vdf` now
- [x] Entangled Worlds with the real proxy, Linux: save timing, seed conversion, connection detection
- [ ] EW paths on Windows (`save_state`, `proxy.ron`)
- [ ] The Windows connection check (`GetExtendedTcpTable`)
- [ ] Whether Noita exits cleanly on a normal close request on Windows

### Out of scope for the prototype

An installer. These come after the prototype shows what the workflow should be.
