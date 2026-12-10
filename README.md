# Pult Vis

Standalone 3D lighting visualizer built on Godot 4.7 (Forward+). Fixtures come from GDTF files,
values come in over Art-Net or sACN from any console. Work in progress.

## Status
- `src/dmx_input.gd`: Art-Net (UDP 6454, universe = port address + 1) and sACN (UDP 5568, multicast + unicast, priority merge).
- `src/gdtf.gd`: GDTF loader (geometry tree, glTF models, wheels, modes, channel functions).
- `src/vis_fixture.gd`: builds a fixture from GDTF and drives it from DMX (pan/tilt, dimmer, shutter/strobe, RGB/CMY/wheels, zoom, iris, gobo projection).
- `src/beams.gd`: volumetric beams (v2): per-pixel ray/cone intersection, ray-marched in-scattering with distance falloff, forward-scattering phase, soft beam/field edge, drifting 3D haze noise, gobo shafts in the beam, clipped at the scene depth; lens glare billboard.
- `src/stage.gd`: environment (ACES, bloom, SSR), haze amount, quality presets (low 6 / medium 12 / high 20 beam samples). `venue = false` gives just the environment. Godot's froxel fog is off by default (`froxel_haze`): it banded and the beam shader carries the look.
- `src/orbit_camera.gd`: orbit/pan/zoom with mouse, trackpad and touch.

- `src/rig.gd`: the show model. Fixtures and objects (plane, box, haze box), undo/redo, next free ID/address, conflict check, duplicate and array, `.pultvis` save/load (zip of rig.json + the GDTFs it uses), patch.json import.
- `src/editor/`: the editor (main scene). `editor.gd` top bar, side panel, Live mode; `view_pane.gd` one view with gizmo and picking; `rig_scene.gd` rig to 3D nodes; `library.gd` + Add pop-over; `array_dialog.gd`; `sheet.gd` patch sheet; `ui.gd` colours and widgets.

## Run the editor
1. Install Godot 4.7 (https://godotengine.org/download), open this folder as a project and press Play (or `godot --path .`).
2. The first start imports `patch.json` (later starts reopen the last saved show). Send Art-Net or sACN to this computer.
3. Editing:
   - Views 1/2/4 in the top bar. Each view header picks Top/Front/Side/Perspective and Solid/Rendered; double-click a header (or the corner button) to maximise.
   - Tap to select, Shift/Ctrl/Cmd to add, drag on empty ortho space for a box select. Drag a selected item to move it in the view plane; Alt-drag copies.
   - Q select, W move, E rotate, R scale (objects only). Snap 0.1 m / 15 degrees, toggle in the top bar.
   - + Add opens the library: tap a fixture to pick it, set mode, count and first ID, tap it again (or drag it into a view), then tap where it goes. Objects: plane, box, haze box. Import .gdtf copies a file into the library.
   - Selection panel: Dup (Ctrl/Cmd+D), Array (line, grid, circle, with live preview), Align, Spread, patch fields, position and rotation, hanging/standing/wall, live DMX readout, object size, haze density.
   - Sheet opens the whole rig as an editable table. Conflicts show red.
   - Ctrl/Cmd+Z undo, Shift+Ctrl/Cmd+Z redo, Ctrl/Cmd+S save, Ctrl/Cmd+O open, Delete removes, L toggles Live.
4. Live: one rendered view, FOH/Top/Side and Cam 1-4 presets (tap recalls, long-press stores), status HUD.

The earlier try-it scene still runs with `godot --path . try_it.tscn`:
1. Fixtures and objects come from `patch.json` (edit it and press R). GDTFs are found in `fixtures/`, a `fixtures/` folder next to patch.json and the `search` folders (Pult's library by default).
3. Send Art-Net (UDP 6454, universe 1 = Art-Net 0) or sACN to this computer. From Pult on the same Mac: Art-Net to 127.0.0.1.
Keys: 1/2/3 quality, +/- haze, F/T/S views, R reload patch, H hide HUD. Mouse: drag orbit, right-drag pan, wheel zoom.

## Test tools
```
godot --headless --import            # once, builds the class cache
python3 tools/send_test.py --py tools/scenes/demo.py &
godot --path . --script res://tools/fixture_test.gd -- <folder with .gdtf> /tmp/shots medium 40 1
```
Look test without a built stage (floor, riser, back wall):
```
python3 tools/send_test.py --py tools/scenes/look.py &
godot --path . --resolution 1600x900 --script res://tools/look_v2.gd -- <gdtf dir> /tmp/shot.png [low|medium|high] [foh|into|gobo|side]
```
Tests (stop any test sender first, it uses the same ports):
```
godot --headless --path . --script res://tools/test_dmx_input.gd
godot --headless --path . --script res://tools/test_rig.gd
```
Scripted editor run with screenshots (steps are listed in the script):
```
godot --path . --resolution 1600x1000 --script res://tools/editor_shot.gd -- /tmp/ed shot4,library,shotlib,addfx,array,shotarray,arraycreate,sheet,shotsheet,sheetoff,save,live,shotlive
```
