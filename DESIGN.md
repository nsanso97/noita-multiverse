# Noita Save Manager: Design

## Goal

A small desktop GUI app, for Windows and Linux, that keeps multiple named Noita runs, unlock sets and Entangled Worlds saves, and launches the game.

Noita has one save slot (`save00`). Save & Quit resumes that run, and dying wipes it. Unlocks (spells, perks, progress) sit in the same slot, under `persistent/`.

This first version is a prototype for working out the workflow. The UI will be iterated on for usability afterwards.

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
| Autosave | One slot, refreshed every 5 minutes during play | app data folder |

### Actions

| Action | Effect | With the game open |
| --- | --- | --- |
| Save run | Copy the live run to a stored run under a name you give | Allowed, with the consistency check |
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

Save works while Noita is open, using the same consistency check as autosave. Load works by restarting the game:

1. A confirmation dialog says Noita will be closed and that progress since the game last wrote its save will be lost. Cancel is the default button.
2. The app closes Noita: a normal close request first, then a forced kill if it hasn't exited after 10 seconds.
3. It waits for `noita.exe` to exit, backs up the live state to Recent, and swaps in the selected save.
4. It relaunches Noita the way it was started: plain, or through the Entangled Worlds proxy.

### Recent ring buffer

On every load, the outgoing live state goes into Recent unless it already exists unchanged as a stored save. Example: you load run A and quit without playing, so nothing new needs keeping. The app checks this by comparing a content hash of the live state with the stored saves.

Recent keeps the last 32 entries per kind and drops the oldest. Runs, unlocks and Entangled Worlds saves have separate buffers so one can't push another out. Each entry records a timestamp and where it came from ("loaded from A, then played").

### Launcher

- **Play:** start Noita through Steam (`steam://rungameid/881100`), which applies the Steam launch options.
- **Play with Entangled Worlds:** start the proxy executable set in settings, which then launches the game. There is no default path, so the button stays disabled until it is set.
- The app tracks whether the game is running by polling for the `noita.exe` process.

### Autosave

While Noita and the app are both running, the app copies the live run into a single autosave slot every 5 minutes, overwriting the previous one. The interval is a setting, and 0 turns it off. This gives a restore point from before a death, since dying wipes `save00`.

- The slot is `autosave/` in the app data folder, separate from Recent.
- The slot isn't rewritten when the run's hash hasn't changed since the last autosave.
- The slot isn't overwritten when `save00` holds no run, for example right after a death. Otherwise the death would erase the pre-death restore point.
- One extra autosave is taken when `noita.exe` exits. That copy is always consistent because the game has finished writing.
- During an Entangled Worlds session the autosave is a combined one: `save_state/` plus the Noita run.
- Autosave only reads the live save. It never writes to it.

Copies taken during play use the consistency check in Constraints and safety. Whether mid-game snapshots load correctly can only be tested once Noita runs.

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
  autosave/             single slot: a run, or save_state/ + run/
  state.json            what is live, hashes, settings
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
- **Consistent copies:** the game writes to `save00` while it runs. Any copy taken during play checks file sizes and modification times before and after. If anything changed, it retries up to 3 times a few seconds apart, then reports failure (manual save) or skips the round (autosave).
- **Proxy running:** loading an Entangled Worlds save also closes and relaunches the proxy, under the same confirmation. The proxy writes `save_state/` and edits `save00/mod_config.xml` and `save00/persistent/flags/`.
- **Steam Cloud:** Steam syncs `save00`. After a swap, the next launch may show a sync conflict or pull the cloud copy over the swapped save. The app shows a one-time warning that recommends turning off Steam Cloud for Noita, or choosing the local copy when Steam asks.
- **Proton uninstall wipe (Linux):** Steam deletes `compatdata/881100`, including all saves, when Noita is uninstalled. This happened on 2026-12-05. Stored saves live outside it, in the app data folder.
- **Atomic swaps:** a load copies the source to a temporary folder next to `save00`, then renames it into place. A crash mid-copy leaves the old live save intact.
- **Marker files:** the game places `DONT PLACE ANY FILES HERE...` files in `world/` and `persistent/`, and Steam places `steam_autocloud.vdf` in each folder. These are copied like any other file.

## Language and GUI library

**Odin with raylib and microui**, both from Odin's vendor collection. A debug build takes about 0.5 s and a release build about 5 s; build time decided the choice. microui handles layout and widgets, raylib draws them and handles input.

The UI follows the OS display scale (per-monitor DPI on Windows, `Xft.dpi` under X11/XWayland). Text uses an embedded Open Sans (Apache-2.0), rasterized at the physical size so it stays sharp at fractional scales. A UI scale setting (0 = auto) overrides the detected value.

The Windows exe is cross-compiled from Fedora. Odin compiles to a Windows object file, and `lld-link` links it against the MSVC CRT and Windows SDK libraries downloaded with `xwin`. `build.sh windows` runs both steps.

Rust with egui was tried first and dropped because builds took minutes. Also considered: Rust with Slint, Python with Tkinter or PySide6, Go with Fyne, C# with Avalonia, and Free Pascal with Lazarus.

## Open questions and next steps

The prototype is being built. The points below can only be settled once Noita runs on this PC.

### To verify once Noita runs

- [ ] How to detect "no run in `save00`", to protect the autosave slot after a death. First guess: `player.xml` is missing.
- [ ] Which files a real run creates in `save00`, and that unlocks live only in `persistent/`. The current `save00` is nearly empty after the reinstall.
- [ ] Whether swapping `persistent/` alone, under an unrelated run, loads cleanly
- [ ] What `save01` to `save06` are for: they hold only `steam_autocloud.vdf` now
- [ ] Steam Cloud behavior after a swap
- [ ] Entangled Worlds paths on Windows
- [ ] When Noita writes `save00` during play, and whether autosave snapshots taken mid-game load correctly
- [ ] Whether Noita exits cleanly on a normal close request under Proton and on Windows, or always needs the forced kill

### Out of scope for the prototype

Usability polish, run previews (depth, health, wand list from `player.xml`), and an installer. These come after the prototype shows what the workflow should be.

Noita doesn't start on this PC yet (`Window creation failed: Invalid window`, probably missing 32-bit NVIDIA GL libraries). End-to-end testing waits for that fix.
