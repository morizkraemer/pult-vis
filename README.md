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

## Try it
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
Tests: `godot --headless --path . --script res://tools/test_dmx_input.gd`.
