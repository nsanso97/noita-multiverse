# Noita Save Manager: Design

## Goal

A small desktop GUI app, for Windows and Linux, that keeps multiple named Noita runs (with their progress) and Entangled Worlds saves, and launches the game.

Noita has one save slot (`save00`). Save & Quit resumes that run, and dying wipes it. Progress (unlocked spells, perks, orbs) sit in the same slot, under `persistent/`.

This first version is a prototype for working out the workflow. The UI will be iterated on for usability afterwards.

Building, the test harness and tools for investigating Noita's saves are in `DEVELOPMENT.md`.

## Features

The app manages two kinds of save (run, Entangled Worlds), copies the live state to Recent after every Save & Quit, and launches the game.

### Terms

| Term | What it is | Source on disk |
| --- | --- | --- |
| Live save | The slot the game reads and writes | `save00/` |
| Run | The in-progress game you resume with Continue, including which mods are enabled | `save00/` minus `stats/`: `world/`, `player.xml`, `world_state.xml`, `mod_config.xml`, ... |
| Progress | Permanent progress: discovered and unlocked spells, perks, orbs, flags. Stored with every run, restored separately | `save00/persistent/` |
| Entangled Worlds save | The proxy's multiplayer state plus the Noita run (no progress), as one unit | `save_state/` + run minus `persistent/` |
| Stored save | A named run or Entangled Worlds save, kept by the app. Made by moving an entry from Recent | app data folder |
| Recent | Automatic copies after Save & Quit and of states a load replaced, 32 per kind | app data folder |

### Actions

| Action | Effect | With the game open |
| --- | --- | --- |
| Save & Quit (in Noita) | The app copies the live state to Recent | Detected by `player.xml` changing; copied once Noita has exited |
| Save | Move a Recent entry into Saves under a name you give | Allowed |
| Load | Back up the live run + progress to Recent, then swap in the entry's run; the live `persistent/` stays | Disabled ("Close Noita to load") |
| Restore progress | Back up the same, then swap in only the entry's `persistent/`; the live run stays | Disabled |
| Load Entangled Worlds | Like Load, for `save_state/` + run | Disabled while Noita or the proxy runs |
| Launch | Start Noita, plain or through the Entangled Worlds proxy | Disabled |

A load never touches the other half: loading a run keeps the live progress, and restoring progress keeps the live run. Entries made before progress was stored have no `persistent/` and can't restore it.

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

Loading needs the game closed: the app writes `save00` only while `noita.exe` (and the proxy, for Entangled Worlds) isn't running, so there is no close or relaunch.

### Recent ring buffer

Recent gets a copy of the live state (run + progress) in two cases:

- **After Save & Quit.** Noita writes `player.xml` only on Save & Quit. The app polls its modification time every 2 seconds and, once Noita has exited (Save & Quit closes the game; nothing is copied while it may still be writing), copies the live state (note "Save & Quit"). A change seen while a job runs stays pending. During an Entangled Worlds session the copy is `save_state/` + run.
- **On every load**, the outgoing live state, with a note ("loaded from A, then played").

- **On app start**, a clean Save & Quit run in `save00` (`player.xml` present, no crash-recovery marker) whose hash (run + progress) matches no Saves or Recent entry is copied, for runs only, not Entangled Worlds. If Noita is running at start the check waits until it has exited; the Save & Quit poll's baseline is set at start so the two can't both fire, and the hash check keeps it to one entry. Mid-run (crash) states are not copied.

A copy is skipped when its content hash equals a stored save or the newest Recent entry (for example, you load run A and quit without playing). The hash covers run + progress, so a progress-only change still produces an entry. A load's own swap is not taken as a Save & Quit.

Recent keeps the last 32 entries per kind (fixed, not a setting) and drops the oldest. Runs and Entangled Worlds saves have separate buffers so one can't push another out. Each entry records a timestamp and where it came from. The Save button moves an entry out of Recent into Saves, so it is no longer subject to the limit.

### Launcher

- **Play:** start Noita through Steam (`steam://rungameid/881100`), which applies the Steam launch options.
- **Play with Entangled Worlds:** start the proxy executable set in settings, which then launches the game. There is no default path, so the button stays disabled until it is set.
- The app tracks whether the game is running by polling for the `noita.exe` process.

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
  runs/<name>/          stored runs, with persistent/ (progress)
  ew/<name>/            stored Entangled Worlds saves: save_state/ + run/
  recent/runs/          ring buffer, 32 entries each
  recent/ew/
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
- The Entangled Worlds proxy has no installer or standard location; users unzip it anywhere. The app never searches for it (no PATH lookup, running processes or folder scans): the user types the path or picks it with Browse, and it is stored in `settings.json` on Apply. Its run state still goes to a fixed per-user folder, wherever the proxy itself is, so the app reads `save_state` from the standard path. The proxy falls back to storing next to its executable only when it can't find those folders, and accepts `--save-state-path`; a settings override covers both cases.
- The Windows Entangled Worlds paths are inferred from the Linux ones and the proxy's use of standard project folders. Check them on a Windows machine.

## Constraints and safety

The app never loses data without a warning. Every write to the live save happens with the game closed and after a backup to Recent.

- **Game running:** loading is disabled (Load and Restore progress show "Close Noita to load"). The app detects the game by the `noita.exe` process name, which also covers Proton on Linux.
- **Consistent copies:** the Save & Quit copy is taken after the game exited, and checks the files Noita resumes from (`player.xml`, `world_state.xml`, `world/.autosave*`, and `save_state/` for Entangled Worlds) before and after, retrying up to 3 times a few seconds apart.
- **Proxy running:** loading an Entangled Worlds save is also disabled. The proxy writes `save_state/` and edits `save00/mod_config.xml` and `save00/persistent/flags/`.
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

- **Look:** the palette and shapes come from the game's assets, read at runtime from the user's install (`data.wak` and `data/fonts/`); nothing of Nolla's is stored in the repo. Panels are the `9piece0` 9-slice (gray for the header and the panes, gold for dialogs), slots are drawn in code (see Detail pane), tooltips follow `info_box`, list rows follow the `save_slot` banners (flat `#212332`, 1px `#9d9ea4` hover outline, gold outline when selected), tabs and buttons are flat boxes in the tab colours, text is `font_pixel` tinted `#cccccc` (dim `#948064`, titles `#eda949`). Icons not in the game (clock, save, location, heart, more, pencil, check, arrows, orb) are drawn in code from small bitmaps.
- **Without the install** the same layout is drawn with flat rectangles in the same palette, the embedded Departure Mono font (SIL OFL, `assets/FONTS.txt`) and "?" where icons are missing.
- **Header:** status squares (Noita, Proxy when configured) left, Play and Play EW right. Tabs: Runs, EW, Settings, and a filter box. One log line at the bottom (click it for the history).
- **List:** sections Recent and Saves, in that order. A row is the name (Recent: the time) and a dim relative time. No badges: the section says what it is. Click selects, double-click or Enter loads (when Noita is closed), Up/Down move.
- **Detail pane**, laid out like Noita's inventory: name left and clock + age right on one line (exact time and note in the tooltip); heart and HP, gold icon and gold (dimmed with a clock icon when they are as of the last Save & Quit, tooltip "as of HH:MM") left and location icon + biome right on one line (the biome drops to its own line if it doesn't fit); perks as a wrapping icon row with stack counts; loose spells and flasks/items in wrapping slot grids; last, each wand as its sprite plus a wrapping grid of slots aligned under the first slot (always-cast first, in highlighted slots) holding spell icons. No section titles. Hovering a wand shows an info box with the stat grid (icon, dim label, right-aligned value); spells, items and perks show their name and details. Run perks are the `PERK_PICKED_<id>` run flags of `world_state.xml` (counts from the `PERK_PICKED_<id>_PICKUP_COUNT` globals); the plain `PERK_<id>` flags only mean the perk was spawned (offered) in a holy mountain. Data comes from `player.xml` and the game's `data.wak` (`runinfo.odin`), and from the binary `.autosave_*` files when the save is newer than `player.xml` (`autosave.odin`, best effort). Small dim section labels head each group: Items, Wands, Perks, Spells (loose); perks use `perk_icon`, its 14x14 visible block (offset 1,1 in the 16x16 file, uniform across all perks) scaled to 16x16 units with nearest neighbour (non-integer, accepted), count bottom right, in the same 18 unit grid; spells and items are drawn as is (16x16); every icon in the pane sits in one slot style drawn in code: 18x18 units, 16x16 icon inside a 1 unit solid border `#794738` (`COL_SLOT_LINE`) around a `#3d302b` fill at alpha 218 (`COL_SLOT_FILL`), both sampled from `quick_inventory_box.png`, the four corner pixels of the border left out; hovering turns the border gold (`COL_GOLD_LINE`), and always-cast spells have a blue one (`#677c9c`, `COL_SLOT_CAST`) on a dark blue opaque fill (`#222933`, `COL_SLOT_CAST_FILL`), both sampled from `progress_menu/grid_box.png`. No item-type backgrounds and no slot art from `data.wak`; wand sprites are scaled to fit a fixed 30x14 unit area (1 unit padding, so 28x12 inside it) by their raw file size (aspect kept, nearest neighbour, non-integer allowed, centred), so the slot grid starts at the same x for every wand. A wand row is as tall as its slot rows (min 18). Below the run details, when the entry has `persistent/`, the progress sections in one list: Spells discovered (`flags/action_<id>`, "26/490"), Perks discovered (`flags/perk_picked_<id>`), Spells unlocked (gated by `spawn_requires_flag = "card_unlocked_*"` whose flag exists), and "Orbs N/?" (N = files in `orbs_new/`; the total isn't known). Nothing else from `persistent/` is shown; it is read on the same worker as the run details. Buttons: Load and Rename (stored) or Save (Recent) as an icon on the left; Restore progress and a more menu with Delete on the right. Load and Restore progress are disabled while Noita runs (tooltip "Close Noita to load"). Stored saves ask before deleting; Recent entries don't.
- **Dialogs:** Cancel is the default (Enter and Escape cancel; the rename and save dialogs take Enter). Load asks `Load "name"?` (`Restore progress of "name"?`) and, for mid-run entries, "On launch choose Restore" plus a "Reset holy mountains" checkbox (tooltip: "Restocks used ones"). Save from Recent opens a name dialog like Rename's and moves the entry into Saves. The Steam Cloud caution is a one-line notice after the first load, with "Don't show again".
- Settings fields show the auto-detected value as their placeholder. "Noita" there overrides install detection.
- **File picker:** our own, not the OS dialog (Linux dialogs depend on the desktop). Every path row in Settings has Browse. It opens the picker as a modal over the window: folder rows pick a folder (starting at the typed path, else the auto value), the EW proxy row picks a file named `noita_proxy*` (starting at the typed path, else home). A path field on top (always focused) and a list: typing a path goes into the folder it names and filters the list by the name typed after it (case-insensitive prefix; the first match is current); Tab completes; Up/Down/PageUp/PageDown move; Enter or double-click enters a folder or picks a file, and a name that doesn't exist takes the current row; Escape cancels. Up button, Hidden toggle (dot files; not on Windows), Cancel, Open. On Windows the parent of a drive root is the drive list. Only the rows in view are laid out. The picked path fills the field; Apply stores it.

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
- [ ] Entangled Worlds with the real proxy, and its paths on Windows
- [ ] Whether Noita exits cleanly on a normal close request on Windows

### Out of scope for the prototype

An installer. These come after the prototype shows what the workflow should be.
- **Font setting:** Settings has a Font button that cycles through Noita (`font_pixel` from the install, the default when found), Departure Mono (pixel; default without an install) and IBM Plex Sans. It applies with Apply and is stored as `font` in `settings.json`; an unknown value falls back to the default. All fonts share Noita's 11-unit line, baseline and cap middle, so row heights and layout are identical. Sizes are matched to font_pixel (caps 6 units, x-height 5): Departure Mono is rasterized at its native em and each of its pixels drawn as a whole number of physical pixels (`floor(0.75 S + 0.5)`: 2 at scale 1.0, 2 at 1.5, 3 at 2.0; caps 8 / 5.3 / 6 units), so it is crisp at every scale; Plex Sans (bilinear, re-rasterized per scale) gets caps halfway between Noita's and Departure Mono's. Fonts and licences are listed in `assets/FONTS.txt`.
