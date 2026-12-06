# Development

How to build, test and investigate. What the app does and why is in `DESIGN.md`.

## Code map

| File | Contents |
| --- | --- |
| `src/main.odin` | App state, confirmations (`request`), background jobs (load, Save & Quit copy, delete), game polling (Save & Quit = `player.xml` mtime change, copied once Noita exited), main loop |
| `src/ui.odin` | The screens as Clay declarations in pixel units: `ui` (root column), header, tabs plus filter, list pane (sections, rows, keyboard, scroll-to-selection), detail pane, settings, log strip; `fit`, time helpers, tooltip content (`tip_*`, drawn by `tooltip`), `Btn` styles, spacing scale `SP1`..`SP5` |
| `src/details.odin` | Run details in the detail pane: `draw_run_details` (vitals row, wrapped perk / spell / item / wand grids built as explicit rows from the known content width; `perk_grid`, `spell_grid`, `section_label`, `wand_sprite_el` (fit to 28x12 in 30x14)), per-save `Run_Info` + `Progress_Info` cache (worker threads), `slot_el`, wand/spell/item tooltips |
| `src/pixel.odin` | Pixel-art drawing: shapes (9-slice panels, slots, boxes), code-drawn bitmap icons (`Bmp`), Noita sprites from `data.wak` (`sprite_idx`), `assets_load` (skin, fonts); placed by `paint.odin` |
| `src/runinfo.odin`, `gamedata.odin`, `wak.odin`, `noita_install.odin` | Data layer: reads `player.xml` and Noita's `data.wak` (perks, spells, icons, names) |
| `src/autosave.odin` | Best-effort reader for the binary `.autosave_player` / `_world_state` (`read_autosave`): wands, spells, perks, visited biomes, session. Entity headers are scanned, the tree is rebuilt from child counts, anchors give the rest; any failed check returns false. Merged into `Run_Info` by `merge_autosave` in `runinfo.odin` |
| `src/mods.odin`, `src/mods_test.odin` | Mods section: `read_mods` (enabled mods of `mod_config.xml`, worker), `resolve_mod` (display name, description, installed from `mods/<name>/` or the workshop folder), per-session cache, `draw_mods` |
| `src/progress.odin` | `read_progress` (persistent/: discovered spells/perks from `flags/`, unlocked gated spells, orb file count; worker thread) and `draw_progress` (labelled sections) |
| `src/saves.odin` | Stored saves: capture (run + `persistent/`), restore (run only) and `restore_progress`, hashing, Recent and its pruning, `save_from_recent` |
| `src/noita.odin` | Noita specifics: crash-recovery marker, resume files, run id, FastLZ (`unflz`), set-piece reset |
| `src/config.odin` | Settings and state JSON |
| `src/game.odin`, `game_windows.odin` | Process detection, Steam/proxy/custom launch |
| `src/shlex.odin` | Argument splitting for launch commands: `shlex_split` (POSIX shell rules) and `winargs_split` (Windows CommandLineToArgvW rules) |
| `src/steam.odin` | Steam roots, VDF parser, Noita launch command from Steam's config |
| `src/ew.odin`, `ew_linux.odin`, `ew_windows.odin` | EW seed decoding, seed conversion, proxy connection check (per OS: `/proc/net/tcp`, `GetExtendedTcpTable`) |
| `src/ew_saves.odin` | EW staging (`ew-pending/`), association by seed, session flag (`ew-session.json`), load block reasons |
| `src/fsutil.odin` | File helpers, `Err` |
| `src/render.odin` | Own `Rect`/`Color` types, `ui_input` (raylib to `gin`), `ui_render` (clear, then `gui_render`), integer pixel scale `S` (units to physical px), the Font setting (`Font_Id`, `FONT_DEFS`: Noita's `font_pixel` / `font_small_numbers` atlases from `<install>/data/fonts`, or embedded Departure Mono / IBM Plex Sans from `assets/`; all share an 11-unit line; `set_metrics` derives row/button heights from the line height), palette |
| `src/gui.odin` | Clay core: init and error handler, text measure callback (fontId = `Face`, fontSize = `LINE_H`; `clay_fonts_changed` resets its cache), `Input`/`gin` (this frame's pointer, edges, edit keys, typed text; fed by `ui_input` or the harness), `Gui` state (hot/active/focus), `interact` (hover/press/click from the last layout), `box` (deferred-close element wrapper, `Box` declaration), `label`, `spacer`, `element_rect`. Layout is in units; Clay floats are snapped with `snapu` (floor, so x.5 centring matches integer division) |
| `src/paint.odin` | Per-frame Custom-element table (`Paint`: shapes, boxed, bitmaps, sprites, outlines, list rows, slot cells, perks) and `gui_render`, the pass over Clay's render commands (rect, border, text, custom, scissor with an intersecting clip stack; text scrolled out of its clip is skipped) |
| `src/widgets.odin` | Clay widgets: `button_el`, `icon_el`, `check_el`, `number_field` (drag, shift+click edits), `text_field` (caret, focus, blur frame), the pure `fld_*` editing on `Field`, and `scroll_view` (clipped column, wheel, 4 unit bar; offsets kept in `scrolls`, sizes from the last layout) |
| `src/overlays.odin` | Overlays as floating elements on Root: `tooltip` (placed from last frame's size, `tip_place`), `confirm_dialog` (backdrop + centred dialog; Cancel is default, Enter cancels except in rename, Esc closes), `more_popup` |
| `vendor/clay`, `vendor/clay-odin` | Clay (git submodule, pinned like moonlight's) and its Odin binding, imported as the collection `clay:.` (`build.sh` passes `-collection:clay=vendor/clay-odin`) (`clay.odin`, only the `foreign import` altered) plus `clay_impl.c`, the single C translation unit |
| `src/filepicker/` | Reusable file picker package: imports Clay and Odin's core only (no raylib, no assets). `model.odin` is the behaviour without Clay (folder listing, filter, typed-path navigation, Tab completion, submit/OK rules); `filepicker.odin` lays it out: `layout(state, input, style) -> Result` handles input against last frame's layout, then declares the elements; mouse actions found while declaring wait for the next frame (applying them at once would change strings already handed to Clay). Every element carries its `Part` in `userData`; looks come from `Style` (a Clay declaration and text config per part); icons are empty boxes for the renderer. `style.odin` has `default_style(measure, data, font_id, font_size)`, a plain look sized from the font that any Clay renderer draws (icons are coloured boxes). `close` hides it from outside. `fs.odin` is the `Fs` interface (`OS_FS`, fakes in tests), `path.odin` the path helpers, `field.odin` its own text field. Tests: `filepicker_test.odin` (fake tree; one test runs real Clay layouts with the default style). To reuse it, copy the folder and build with `-collection:clay=<dir of clay.odin>` |
| `src/picker.odin` | The app's use of it: `picker_open(field, options)`, `picker_ui` (each frame, after the main layout), input from `gin`, and `picker_style` (`default_style` with every part re-dressed in Noita looks as `Paint` entries, so it draws through `paint.odin`) |
| `src/harness.odin` | Test harness, compiled only with `-define:HARNESS=true` |
| `src/saves_test.odin`, `app_test.odin`, `runinfo_test.odin`, `autosave_test.odin` | Unit tests on temp folders; autosave tests use `.tmp/autosave-re/samples/001` (skipped if absent) and fuzz truncated/corrupt input |

## Build

`./build.sh linux | release | windows | test | run | harness`

- After cloning run `git submodule update --init`. `build.sh` builds Clay's C once (`vendor/clay-odin/clay.a` on Linux with `cc -O1 -g -fPIE`, about 1 s; `build/win/clay.obj` for Windows with `clang -ffreestanding`, linked by name on the `lld-link` line) and only rebuilds it when `clay.h` or `clay_impl.c` change. Every mode goes through it, including `test` (which also runs `odin test src/filepicker`).
- Debug builds take about 0.5 s. Keep it that way; slow builds are a reason to change tools.
- `windows` cross-compiles: Odin emits an object, `lld-link` links it against xwin's MSVC CRT and SDK in `~/.xwin` (hybrid CRT: static `libcmt`/`libvcruntime` plus `ucrt.lib`, so no VC++ redistributable; `iphlpapi.lib` for the TCP table).
- Odin lives in `~/src/vendor/Odin`. If it fails to start with a missing `libLLVM.so.NN`, rebuild it with `./build_odin.sh release` there.
- Jobs run on threads. Anything they or `poll_job` keep past the frame must use `heap` (or the job arena), never `context.temp_allocator`, which is freed each frame. Two crashes came from this.

## Harness

`./build.sh harness` builds `build/noita-multiverse-harness`. All harness code sits behind `HARNESS :: #config(HARNESS, false)`; check that normal builds stay clean with `strings build/noita-multiverse | grep -c shiftclick` (expect 0).

The harness ignores real input and reads commands from `$NMV_HARNESS_DIR` (default `.tmp/harness`). Run it headless so no window appears on the desktop:

```
./harness.sh --start    # gamescope --backend headless 1280x800, ~8 s; uses XDG_DATA_HOME=$PWD/.tmp/xdg unless set
./harness.sh 'click Runs' dump 'shot /abs/path.png'
./harness.sh --stop     # quit, then kill gamescope by the PID in .tmp/harness/gamescope.pid
```

Headless has an OS scale of 1.00, so test other sizes with `ui_scale` in the sandbox `settings.json` (0 or missing = auto, the detected display scale) (restart to apply). One UI unit is one pixel of Noita's UI art and `S = round(2 * scale)` physical pixels (scale 1 is 2x, 1.5 is 3x); the first-launch window is 1.5x the minimum from `min_ui_size` in both dimensions (`win_px(min) * 3 / 2` px), clamped to 90% of the monitor and never below the minimum (`dump` prints it). A headless X server has no window manager, so `size` clamps to that minimum itself. raylib's window calls go to GLFW in physical px on X11 and Windows (not the logical units of `GetScreenWidth`), so sizes use `win_px` = units * S. To check hints at OS scale 2, wrap the app in `sh -c 'echo "Xft.dpi: 192" | xrdb -merge; exec ...'` under gamescope and read `xprop -name "Noita Multiverse" WM_NORMAL_HINTS`. `NMV_DEBUG_SCALE=1` prints os scale, S, k, window, render, monitor and minimum to stderr on each change. Coordinates in harness commands are units. For the no-Noita fallback start with `HOME=$PWD/.tmp/nohome` (an empty dir) so the install isn't found.

`./harness.sh 'cmd' 'cmd' ...` sends one batch and prints the result:

| Command | Effect |
| --- | --- |
| `click TEXT`, `click #ID`, `dblclick TEXT`, `shiftclick TEXT` (edits the UI scale number), `clicknth N TEXT`, `clickoff DX DY TEXT` | Click drawn text (exact match; list rows are their name, e.g. `click Cave dive v2`). Text buttons: `Load`, `Restore progress`, `Delete` (in the More menu), `Play`, `Play EW`, `Cancel`, `OK`. Icon buttons have harness-only names, listed by `dump`: `Rename` (saves), `Save` (Recent: opens the name dialog, type a name and `click #confirm.ok`), `More`. Clay elements have string ids (`dump` lists them with rects): `click #confirm.ok`, `#confirm.cancel`, `#more.delete`, `#confirm.name`. The detail pane's `Load` comes first, so a dialog's is `clicknth 2 Load` (or `click #confirm.ok`). Other ids: `#filter`, `#rows`, `#details`, `#set.*`; icon button names are matched before text so a tooltip doesn't steal the click. Text scrolled out of its view isn't clickable |
| `hover TEXT`, `hoverat X Y` | Move the cursor (tooltips). Wand sprites have no text: use `hoverat` |
| `clickat X Y`, `drag X Y X2 Y2` | Click a UI position in units; `drag` presses, moves and releases (scrollbar). Text boxes: `click #name`, `#filter` |
| `type TEXT`, `key NAME [N]`, `scroll DY` | Keyboard (`up`, `down`, `pageup`, `pagedown`, `tab`, `enter`, `escape`, `backspace`, ...) and wheel |
| `wait S`, `idle [T]` | Wait seconds; wait until no job runs |
| `size W H` | Resize the window (units) |
| `dump` | Print status, window size, open confirmation and all drawn text with positions (`*` = dimmed) |
| `shot FILE`, `quit` | Screenshot (absolute path); exit |

Use a sandbox save root: copy the real one into `.tmp/fake-root/` and set `noita_save_root` in `.tmp/xdg/noita-multiverse/settings.json` to it. To simulate Save & Quit, rewrite the sandbox `save00/player.xml` (the app copies to Recent once no `noita.exe` runs). For a fake Noita, copy `sleep` to a file named `noita.exe` / `noita_proxy` and run it (load buttons go disabled). Only ever signal those by verified PID, never by name: the real game uses the same name.

## Investigating Noita's saves

- `tools/watch.sh SAVE00 LOG` logs every file change in `save00` once a second. This is how Noita's autosave timing and the death behaviour in `DESIGN.md` were found. Stop it when done.
- `tools/unflz.py FILE` decompresses Noita's FastLZ files (`.autosave_*`, `*.bin`) to stdout.
- Linux save root: `~/.local/share/Steam/steamapps/compatdata/881100/pfx/drive_c/users/steamuser/AppData/LocalLow/Nolla_Games_Noita`. Back it up before experiments.
- The modding reference is `<Noita install>/tools_modding/lua_api_documentation.txt`. It has no way to trigger a save; `AutosaveDisable()` is the only autosave call.
- Simulating a crash: SIGKILL the real `noita.exe` by PID while a run is open, then start Noita and choose Restore. Useful to compare Noita's own recovery with the app's copies.

## Release

Tag the commit `vX.Y.Z` (or `vX.Y.Z-rc.1`), push the commit and the tag, then run `./release.sh --dry-run` and, if it looks right, `./release.sh`. It checks the tree and tag, runs tests, builds Linux and Windows, packages into `build/release/` and publishes with `gh release create` (needs `gh auth login`). Notes come from the annotated tag message, else the commit subjects since the previous tag.

## Status

Tested end to end on Linux with real Noita under Proton and gamescope (see "Verified with Noita" in `DESIGN.md`). EW tested end to end on Linux with the real proxy: session detection, Save & Quit entry, save_state attach by seed, Play EW with the Steam-matching command. Not yet tested: progress swap under an unrelated run, the Windows build on Windows.

Known UX rough edges: Recent entries repeat the timestamp; the "Save:" log line goes stale after a settings change; `autosave/` and `unlocks/` folders (old name) from earlier builds are ignored but not cleaned up; "loaded from A, then played" always says played, since a run load keeps the live progress and the hashes differ.
