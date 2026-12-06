# Noita Multiverse

A desktop save manager for Noita (Linux and Windows) that keeps your runs and their progress, and launches the game.

## What it does

- Copies the live run to **Recent** after every Save & Quit (32 per kind). A run found in `save00` at start that isn't stored yet is copied too.
- **Saves**: move any Recent entry into a named save with the Save button.
- **Progress** (`persistent/`: unlocked and discovered spells, perks, orbs) is stored with each run and restored separately ("Restore progress"); loading a run keeps your current progress.
- Loading only works while Noita is closed; the live state is backed up to Recent first.
- Run details like in Noita's inventory: HP, gold, perks, spells, items, wands, plus the progress of that entry.
- Launches Noita (Steam) or the Entangled Worlds proxy.

## Build

Needs [Odin](https://odin-lang.org). Windows builds are cross-compiled from Linux.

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

## License

The code in this repository is licensed under [0BSD](LICENSE).

**No Nolla Games assets are included in this repository or in its releases.** Noita's sprites, UI graphics, fonts, translations and game data are © Nolla Games and are not covered by this license. At runtime the app reads them, read-only, from your own Noita installation (`data/data.wak` and `data/fonts`). If no installation is found, it falls back to its own drawings and fonts.

Bundled fonts: Departure Mono and IBM Plex Sans, both under the SIL Open Font License (see `assets/`).
