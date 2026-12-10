# Pult Vis

Standalone 3D lighting visualizer built on Godot 4.7 (Forward+). Fixtures come from GDTF files,
values come in over Art-Net or sACN from any console. Work in progress.

## Status
- `src/dmx_input.gd`: Art-Net (UDP 6454, universe = port address + 1) and sACN (UDP 5568, multicast + unicast, priority merge).
- `src/gdtf.gd`: GDTF loader (geometry tree, glTF models, wheels, modes, channel functions).
- `src/vis_fixture.gd`: builds a fixture from GDTF and drives it from DMX (pan/tilt, dimmer, shutter/strobe, RGB/CMY/wheels, zoom, iris, gobo projection).
- `src/stage.gd`: environment, haze, quality presets (low/medium/high), beam cone shader. Demo stage only; the editor will let you build your own from planes and boxes.
- `src/orbit_camera.gd`: orbit/pan/zoom with mouse, trackpad and touch.

## Try it
```
godot --headless --import            # once, builds the class cache
python3 tools/send_test.py --py tools/scenes/demo.py &
godot --path . --script res://tools/fixture_test.gd -- <folder with .gdtf> /tmp/shots medium 40 1
```
Tests: `godot --headless --path . --script res://tools/test_dmx_input.gd`.
