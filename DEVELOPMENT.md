# Development

How to build, test and investigate. What the app does and why is in `DESIGN.md`.

## Code map

| File | Contents |
| --- | --- |
| `src/main.odin` | App state, UI tabs, confirmations, background jobs (save/load/autosave), game polling |
| `src/saves.odin` | Stored saves: capture, restore, hashing, Recent, autosave groups and pruning |
| `src/noita.odin` | Noita specifics: autosave marker, resume files, run id, FastLZ (`unflz`), set-piece reset |
| `src/config.odin` | Settings and state JSON |
| `src/game.odin`, `game_windows.odin` | Process detection, close (SIGTERM then kill), Steam/proxy launch |
| `src/fsutil.odin` | File helpers, `Err` |
| `src/render.odin` | raylib drawing of microui commands, HiDPI scale, embedded font |
| `src/harness.odin` | Test harness, compiled only with `-define:HARNESS=true` |
| `src/saves_test.odin` | Unit tests on temp folders |

## Build

`./build.sh linux | release | windows | test | run | harness`

- Debug builds take about 0.5 s. Keep it that way; slow builds are a reason to change tools.
- `windows` cross-compiles: Odin emits an object, `lld-link` links it against xwin's MSVC CRT and SDK in `~/.xwin` (hybrid CRT: static `libcmt`/`libvcruntime` plus `ucrt.lib`, so no VC++ redistributable).
- Odin lives in `~/src/vendor/Odin`. If it fails to start with a missing `libLLVM.so.NN`, rebuild it with `./build_odin.sh release` there.
- Jobs run on threads. Anything they or `poll_job` keep past the frame must use `heap` (or the job arena), never `context.temp_allocator`, which is freed each frame. Two crashes came from this.

## Harness

`./build.sh harness` builds `build/noita-multiverse-harness`. All harness code sits behind `HARNESS :: #config(HARNESS, false)`; check that normal builds stay clean with `strings build/noita-multiverse | grep -c shiftclick` (expect 0).

The harness ignores real input and reads commands from `$NMV_HARNESS_DIR` (default `.tmp/harness`). Drive it with `./harness.sh 'cmd' 'cmd' ...`, which sends one batch and prints the result:

| Command | Effect |
| --- | --- |
| `click TEXT`, `shiftclick TEXT`, `clicknth N TEXT`, `clickoff DX DY TEXT` | Click drawn text (exact match, including notes like `[mid-run: restores like a crash]`) |
| `clickat X Y` | Click a UI position. Text boxes have no text to match: the Runs name box is `clickat 100 68` |
| `type TEXT`, `key NAME [N]`, `scroll DY` | Keyboard and wheel |
| `wait S`, `idle [T]` | Wait seconds; wait until no job runs |
| `dump` | Print status, open confirmation and all drawn text with positions (`*` = dimmed) |
| `shot FILE`, `quit` | Screenshot (absolute path); exit |

Run it against a separate data folder so real stored saves aren't touched:

```
XDG_DATA_HOME=$PWD/.tmp/xdg ./build/noita-multiverse-harness &
```

For a fake Noita, point the save root setting at a folder under `.tmp/` and use shell scripts named `noita.exe` / `noita_proxy` that loop forever as stand-ins for the processes. Only ever signal those by verified PID, never by name: the real game uses the same name.

## Investigating Noita's saves

- `tools/watch.sh SAVE00 LOG` logs every file change in `save00` once a second. This is how the autosave timing and the death behaviour in `DESIGN.md` were found. Stop it when done.
- `tools/unflz.py FILE` decompresses Noita's FastLZ files (`.autosave_*`, `*.bin`) to stdout.
- Linux save root: `~/.local/share/Steam/steamapps/compatdata/881100/pfx/drive_c/users/steamuser/AppData/LocalLow/Nolla_Games_Noita`. Back it up before experiments.
- The modding reference is `<Noita install>/tools_modding/lua_api_documentation.txt`. It has no way to trigger a save; `AutosaveDisable()` is the only autosave call.
- Simulating a crash: SIGKILL the real `noita.exe` by PID while a run is open, then start Noita and choose Restore. Useful to compare Noita's own recovery with the app's copies.

## Status

Tested end to end on Linux with real Noita under Proton and gamescope (see "Verified with Noita" in `DESIGN.md`). Not yet tested: unlocks swap under an unrelated run, Entangled Worlds with the real proxy, the Windows build on Windows.

Known UX rough edges: Recent entries repeat the timestamp; the "Live save:" log line goes stale after a settings change; the single-slot `autosave/data` from earlier builds is ignored but not cleaned up.
