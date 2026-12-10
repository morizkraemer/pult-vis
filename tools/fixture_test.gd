extends SceneTree
## Renders the test GDTFs hanging on the front truss, driven over Art-Net.
##
## python3 tools/send_test.py --py tools/scenes/demo.py &
## xvfb-run -a -s "-screen 0 1600x900x24" godot --path . --resolution 1600x900 \
##   --script res://tools/fixture_test.gd -- <gdtf dir> <out dir> [quality] [frames] [closeups 0/1]

const StageScript := preload("res://src/stage.gd")
const OrbitCameraScript := preload("res://src/orbit_camera.gd")
const DmxInputScript := preload("res://src/dmx_input.gd")
const VisFixtureScript := preload("res://src/vis_fixture.gd")
const GdtfScript := preload("res://src/gdtf.gd")

## file prefix -> [mode, address, x]
const PATCH := [
	["mh1", "Standard 17ch", 1, -5.0],
	["involight", "14 Channel", 18, -3.0],
	["remus", "10CH", 32, -1.0],
	["cameo", "7 CH", 42, 1.0],
	["alpha", "Standard", 49, 3.0],
	["ultra-hex", "36", 71, 5.0],
]

var _dmx: Node
var _fixtures: Array = []  # [VisFixture, universe, address]
var _frames := 0
var _shot_at := 40
var _out := "/tmp/fixtures"
var _dir := "/tmp/gdtf"
var _closeups := true
var _cam: Camera3D
var _close_cam: Camera3D
var _queue: Array = []  # [frame, callable]
var _fill: OmniLight3D


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() > 0: _dir = args[0]
	if args.size() > 1: _out = args[1]
	var q := args[2] if args.size() > 2 else "medium"
	if args.size() > 3: _shot_at = int(args[3])
	if args.size() > 4: _closeups = args[4] != "0"
	_build.call_deferred(q)


func _build(q: String) -> void:
	var stage: Node3D = StageScript.new()
	stage.quality = q
	root.add_child(stage)
	stage.set_haze(0.5)
	_cam = OrbitCameraScript.new()
	root.add_child(_cam)
	_cam.current = true
	_cam.set_view("front", true)
	_dmx = DmxInputScript.new()
	root.add_child(_dmx)
	_dmx.set_wanted_universes([1])
	var files := DirAccess.get_files_at(_dir)
	for p in PATCH:
		for f in files:
			if not f.begins_with(p[0]):
				continue
			var t = GdtfScript.load_file(_dir.path_join(f))
			if t == null:
				print("FAIL ", f, ": ", GdtfScript.last_error)
				continue
			var fx: Node3D = VisFixtureScript.new()
			fx.name = String(p[0])
			root.add_child(fx)
			fx.setup(t, p[1])
			fx.floor_y = 1.0  # stage deck (no colliders in the look-test stage)
			fx.position = Vector3(p[3], 7.0 - 0.15, 2.5)
			_fixtures.append([fx, 1, p[2]])
			print("patch %-12s %-28s mode %-14s 1.%03d  (%d ch)" % [p[0], t.name, fx.mode_name, p[2], fx.channel_count()])
	_close_cam = Camera3D.new()
	_close_cam.fov = 40
	root.add_child(_close_cam)
	# Fill light for the close-ups only (so the models can be checked).
	_fill = OmniLight3D.new()
	_fill.light_energy = 2.0
	_fill.omni_range = 6.0
	_fill.light_volumetric_fog_energy = 0.0
	_fill.visible = false
	root.add_child(_fill)
	process_frame.connect(_on_frame)


func _shot(path: String) -> void:
	var img := root.get_viewport().get_texture().get_image()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	img.save_png(path)
	print("saved ", path)


func _on_frame() -> void:
	_frames += 1
	var dt := 1.0 / 30.0
	for f in _fixtures:
		f[0].apply_dmx(_dmx, f[1], f[2], dt)
	if _frames == 5:
		print("dmx: ", _dmx.stats(), " ", _dmx.status_text)
	if _frames == _shot_at:
		_shot(_out.path_join("overview.png"))
		if not _closeups:
			quit()
			return
		var i := 0
		for f in _fixtures:
			var fx: Node3D = f[0]
			var at := _shot_at + 12 * (i + 1)
			_queue.append([at - 10, _aim_close.bind(fx)])
			_queue.append([at, _shot.bind(_out.path_join("close-%s.png" % fx.name))])
			i += 1
		_queue.append([_shot_at + 12 * (i + 1) + 1, quit])
	for item in _queue.duplicate():
		if item[0] == _frames:
			item[1].call()
			_queue.erase(item)


func _aim_close(fx: Node3D) -> void:
	var box: AABB = fx.get_aabb()
	var c := box.get_center()
	var r := maxf(box.size.length(), 0.4)
	_close_cam.global_position = c + Vector3(0.35, -0.25, 1.0).normalized() * r * 1.6
	_close_cam.look_at(c, Vector3.UP)
	_close_cam.current = true
	_fill.global_position = _close_cam.global_position + Vector3(0.3, 0.6, 0.0)
	_fill.visible = true
