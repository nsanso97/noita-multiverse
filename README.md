# Noita Multiverse

A desktop save manager for Noita (Linux and Windows) that keeps your runs and their progress, and launches the game.

## What it does

- **Recent**: one list of 32 entries. Every Save & Quit is copied there, and so is the live state before a load replaces it. A run found in `save00` at start that isn't stored yet is copied too.
- **Saves**: move any Recent entry into a named save with the Save button.
- **Progress** (`persistent/`: unlocked and discovered spells, perks, orbs) is stored with each run. "Restore progress" swaps it in alone; loading a run keeps your current progress.
- **Mods**: the enabled mod list and mod settings are part of the run. Load restores them; Restore progress doesn't.
- Loading is blocked while Noita or the proxy runs. The app backs up the live state (run, progress, EW world) to Recent before any load.
- Run details like in Noita's inventory: HP, gold, perks, spells, items, wands, run id, enabled mods, and the progress of that entry.
- Entangled Worlds:
  - EW sessions are detected automatically (via the proxy connection). Their entries get an EW icon: gold once the proxy's world (`save_state/`) is attached, gray until then.
  - The proxy writes its world only when you Back out or close it. The app captures it then, including at app start, and attaches it to the matching run by seed.
  - Loading an entry swaps in its world, or clears the live one.
  - Only the host's world is saved.
- Launching: Play through Steam or a custom command. Play EW with the proxy's default, a command matching Steam's launch options (Proton, runtime and e.g. gamescope options), or a custom one.

## Build

Needs [Odin](https://odin-lang.org). Windows builds are cross-compiled from Linux. Windows support is built but not yet tested on Windows.

```
git submodule update --init
./build.sh linux | windows | release | test
```

See `DEVELOPMENT.md` for the build, test harness and code map, and `DESIGN.md` for the behaviour. Releases: see "Release" in `DEVELOPMENT.md`.

## Data

Stored saves live in the app data folder (changeable in Settings):

- Linux: `$XDG_DATA_HOME/noita-multiverse`, default `~/.local/share/noita-multiverse`
- Windows: `%USERPROFILE%\AppData\LocalLow\noita-multiverse`

`settings.json` stays in that default folder. Noita's own saves are read from `Nolla_Games_Noita/save00` (Steam/Proton path auto-detected on Linux, `LocalLow` on Windows).

The Entangled Worlds proxy has no standard location, so set its path in Settings (the app never searches for it). The proxy's world (`save_state/`) is read from:

- Linux: `~/.local/share/entangledworlds/save_state`
- Windows: `%APPDATA%\quant\entangledworlds\data\save_state` (unverified)
- Either way, `<proxy folder>/save_state` when a `proxy.ron` sits next to the proxy.

## License

The code in this repository is licensed under [0BSD](LICENSE).

**No Nolla Games assets are included in this repository or in its releases.** Noita's sprites, UI graphics, fonts, translations and game data are © Nolla Games and are not covered by this license. At runtime the app reads them, read-only, from your own Noita installation (`data/data.wak` and `data/fonts`). If no installation is found, it falls back to its own drawings and fonts.

Bundled fonts: Departure Mono and IBM Plex Sans, both under the SIL Open Font License (see `assets/`).
