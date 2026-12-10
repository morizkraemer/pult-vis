extends SceneTree
## Look test without a built stage: floor plane, a riser box, a back wall,
## test fixtures hanging at y = 6, driven over Art-Net by tools/scenes/look.py.
##
## python3 tools/send_test.py --py tools/scenes/look.py &
## xvfb-run -a -s "-screen 0 1600x900x24" godot --path . --resolution 1600x900 \
##   --script res://tools/look_v2.gd -- <gdtf dir> <out.png> [quality] [view foh|into|gobo|side] [frames]

const StageScript := preload("res://src/stage.gd")
const DmxInputScript := preload("res://src/dmx_input.gd")
const VisFixtureScript := preload("res://src/vis_fixture.gd")
const GdtfScript := preload("res://src/gdtf.gd")

## file prefix, mode, address, x, z
const PATCH := [
	["mh1", "Standard 17ch", 1, -4.5, 1.0],
	["involight", "14 Channel", 18, -2.7, 1.0],
	["remus", "10CH", 32, -0.9, 1.0],
	["cameo", "7 CH", 42, 0.9, 1.0],
	["alpha", "Standard", 49, 2.7, 1.0],
	["ultra-hex", "36", 71, 4.5, 1.0],
]

var _dmx: Node
var _fixtures: Array = []
var _frames := 0
var _shot_at := 40
var _out := "/tmp/look2/shot.png"
var _dir := "/tmp/gdtf"
var _view := "foh"
var _t0 := 0


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() > 0: _dir = a[0]
	if a.size() > 1: _out = a[1]
	var q := a[2] if a.size() > 2 else "medium"
	if a.size() > 3: _view = a[3]
	if a.size() > 4: _shot_at = int(a[4])
	_build.call_deferred(q)


func _mat(c: Color, rough: float, metal_spec := 0.5) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic_specular = metal_spec
	return m


func _solid(mesh: Mesh, pos: Vector3, mat: Material, shape: Shape3D) -> void:
	var body := StaticBody3D.new()
	body.position = pos
	root.add_child(body)
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	body.add_child(mi)
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)


func _build(q: String) -> void:
	var stage: Node3D = StageScript.new()
	if "venue" in stage:
		stage.venue = false
	stage.quality = q
	root.add_child(stage)
	if not ("venue" in stage):
		# Old Stage (before v2): drop its venue so shots compare like for like.
		for c in stage.get_children():
			if not (c is WorldEnvironment):
				c.queue_free()
	stage.set_haze(0.5)
	var tm := OS.get_environment("VIS_TONEMAP")
	if tm != "":
		stage.environment.tonemap_mode = {"aces": Environment.TONE_MAPPER_ACES, "filmic": Environment.TONE_MAPPER_FILMIC, "agx": Environment.TONE_MAPPER_AGX, "reinhard": Environment.TONE_MAPPER_REINHARDT}[tm]
	if OS.get_environment("VIS_WHITE") != "":
		stage.environment.tonemap_white = float(OS.get_environment("VIS_WHITE"))
	# Floor: glossy dark, collider so beams end on it.
	var floor_mat := _mat(Color(0.08, 0.08, 0.085), 0.18, 0.7)
	var pm := PlaneMesh.new()
	pm.size = Vector2(40, 40)
	var fs := BoxShape3D.new()
	fs.size = Vector3(40, 0.02, 40)
	_solid(pm, Vector3.ZERO, floor_mat, fs)
	# Riser 4 x 2 x 1 m.
	var bm := BoxMesh.new()
	bm.size = Vector3(4, 1, 2)
	var bs := BoxShape3D.new()
	bs.size = bm.size
	_solid(bm, Vector3(0, 0.5, -1.5), _mat(Color(0.14, 0.14, 0.15), 0.6), bs)
	# Back wall.
	var wm := BoxMesh.new()
	wm.size = Vector3(20, 9, 0.2)
	var ws := BoxShape3D.new()
	ws.size = wm.size
	_solid(wm, Vector3(0, 4.5, -4.0), _mat(Color(0.1, 0.1, 0.105), 0.9, 0.2), ws)

	var cam := Camera3D.new()
	cam.fov = 50
	root.add_child(cam)
	match _view:
		"into":
			cam.position = Vector3(-0.6, 1.4, 4.0)
			cam.look_at(Vector3(0.6, 5.6, 0.6))
		"gobo":
			cam.position = Vector3(3.2, 2.2, 5.0)
			cam.look_at(Vector3(2.0, 1.6, -0.5))
		"side":
			cam.position = Vector3(13, 3.0, 4)
			cam.look_at(Vector3(0, 2.8, -0.5))
		_:
			cam.position = Vector3(0, 2.4, 13.5)
			cam.look_at(Vector3(0, 2.9, 0))
	cam.current = true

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
				continue
			var fx: Node3D = VisFixtureScript.new()
			fx.name = String(p[0])
			root.add_child(fx)
			fx.setup(t, p[1])
			fx.position = Vector3(p[3], 6.0, p[4])
			_fixtures.append([fx, 1, p[2]])
	process_frame.connect(_on_frame)


func _on_frame() -> void:
	_frames += 1
	for f in _fixtures:
		f[0].apply_dmx(_dmx, f[1], f[2], 1.0)
	if _frames == _shot_at - 10:
		_t0 = Time.get_ticks_usec()
	if _frames == _shot_at:
		var img := root.get_viewport().get_texture().get_image()
		DirAccess.make_dir_recursive_absolute(_out.get_base_dir())
		img.save_png(_out)
		var ms := float(Time.get_ticks_usec() - _t0) / 10000.0
		print("saved %s  (%.0f ms/frame over the last 10 frames, CPU renderer)" % [_out, ms])
		quit()

