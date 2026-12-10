extends Node3D
## "Try it" scene until the editor lands: loads patch.json (fixtures + planes,
## boxes, haze boxes), listens for Art-Net / sACN and shows a small HUD.
## Keys: 1/2/3 quality low/medium/high, +/- haze, F front, T top, S side,
## R reload patch.json, H hide HUD. Mouse/touch: orbit, pan, zoom.

const HazeBoxScript := preload("res://src/haze_box.gd")

var _stage: Stage
var _dmx: DmxInput
var _cam: OrbitCamera
var _scene_root: Node3D
var _fixtures: Array = []   # [VisFixture, universe, address, name]
var _haze_boxes: Array = []
var _hud: Label
var _errors: PackedStringArray = []
var _patch_path := ""


func _ready() -> void:
	_stage = Stage.new()
	_stage.venue = false
	_stage.quality = "medium"
	add_child(_stage)
	_cam = OrbitCamera.new()
	add_child(_cam)
	_cam.reset_view(true)
	_dmx = DmxInput.new()
	add_child(_dmx)
	var layer := CanvasLayer.new()
	add_child(layer)
	_hud = Label.new()
	_hud.position = Vector2(12, 10)
	_hud.add_theme_color_override("font_color", Color(0.85, 0.87, 0.9))
	_hud.add_theme_color_override("font_shadow_color", Color.BLACK)
	_hud.add_theme_font_size_override("font_size", 14)
	layer.add_child(_hud)
	_load_patch()


func _find_patch() -> String:
	# Next to the app first (exported builds), then the project folder.
	for p in [OS.get_executable_path().get_base_dir().path_join("patch.json"), ProjectSettings.globalize_path("res://patch.json")]:
		if FileAccess.file_exists(p):
			return p
	return ""


func _expand(p: String) -> String:
	if p.begins_with("~"):
		var home := OS.get_environment("HOME")
		if home == "":
			home = OS.get_environment("USERPROFILE")
		return home + p.substr(1)
	return p


func _gdtf_files(dirs: Array) -> PackedStringArray:
	var out: PackedStringArray = []
	var stack: Array = dirs.duplicate()
	while not stack.is_empty():
		var d: String = stack.pop_back()
		if not DirAccess.dir_exists_absolute(d):
			continue
		for f in DirAccess.get_files_at(d):
			if f.get_extension().to_lower() == "gdtf":
				out.append(d.path_join(f))
		for sub in DirAccess.get_directories_at(d):
			stack.append(d.path_join(sub))
	return out


func _load_patch() -> void:
	if _scene_root:
		_scene_root.queue_free()
	_scene_root = Node3D.new()
	add_child(_scene_root)
	_fixtures.clear()
	_errors.clear()
	_patch_path = _find_patch()
	if _patch_path == "":
		_errors.append("patch.json not found")
		return
	var data = JSON.parse_string(FileAccess.get_file_as_string(_patch_path))
	if typeof(data) != TYPE_DICTIONARY:
		_errors.append("patch.json is not valid JSON")
		return
	var dirs: Array = [ProjectSettings.globalize_path("res://fixtures"), _patch_path.get_base_dir().path_join("fixtures")]
	for s in data.get("search", []):
		dirs.append(_expand(String(s)))
	var files := _gdtf_files(dirs)
	var cache := {}
	var universes := {}
	for o in data.get("objects", []):
		_add_object(o)
	for f in data.get("fixtures", []):
		var key := String(f.get("gdtf", "")).to_lower()
		var path := ""
		for p in files:
			if key != "" and key in p.get_file().to_lower():
				path = p
				break
		if path == "":
			_errors.append("%s: no .gdtf matching \"%s\"" % [f.get("name", "?"), key])
			continue
		if not cache.has(path):
			cache[path] = GdtfType.load_file(path)
		var t: GdtfType = cache[path]
		if t == null:
			_errors.append("%s: %s" % [path.get_file(), GdtfType.last_error])
			continue
		var fx := VisFixture.new()
		_scene_root.add_child(fx)
		var mode := String(f.get("mode", ""))
		if not (mode in t.mode_names()):
			_errors.append("%s: mode \"%s\" not in %s, using %s" % [f.get("name", "?"), mode, t.mode_names(), t.mode_names()[0]])
			mode = t.mode_names()[0]
		fx.setup(t, mode)
		var pos: Array = f.get("pos", [0, 6, 0])
		var rot: Array = f.get("rot", [0, 0, 0])
		fx.position = Vector3(pos[0], pos[1], pos[2])
		fx.rotation_degrees = Vector3(rot[0], rot[1], rot[2])
		var u := int(f.get("universe", 1))
		universes[u] = true
		_fixtures.append([fx, u, int(f.get("address", 1)), String(f.get("name", t.name)), mode, fx.channel_count()])
	_dmx.set_wanted_universes(universes.keys())


func _add_object(o: Dictionary) -> void:
	var type := String(o.get("type", "box"))
	var size: Array = o.get("size", [1, 1, 1])
	var pos: Array = o.get("pos", [0, 0, 0])
	var p := Vector3(pos[0], pos[1], pos[2])
	if type == "haze":
		var hb: Node3D = HazeBoxScript.new()
		hb.size = Vector3(size[0], size[1], size[2])
		hb.position = p
		hb.density = float(o.get("density", 0.5))
		hb.variation = float(o.get("variation", 0.7))
		_scene_root.add_child(hb)
		return
	var mat := StandardMaterial3D.new()
	var shade := float(o.get("shade", 0.09 if type == "plane" else 0.13))
	mat.albedo_color = Color(shade, shade, shade + 0.005)
	mat.roughness = float(o.get("roughness", 0.2 if type == "plane" else 0.6))
	var body := StaticBody3D.new()
	body.position = p
	var mi := MeshInstance3D.new()
	var shape := BoxShape3D.new()
	if type == "plane":
		var pm := PlaneMesh.new()
		pm.size = Vector2(size[0], size[1])
		mi.mesh = pm
		shape.size = Vector3(size[0], 0.02, size[1])
	else:
		var bm := BoxMesh.new()
		bm.size = Vector3(size[0], size[1], size[2])
		mi.mesh = bm
		shape.size = bm.size
	mi.material_override = mat
	body.add_child(mi)
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)
	_scene_root.add_child(body)


func _process(delta: float) -> void:
	for f in _fixtures:
		f[0].apply_dmx(_dmx, f[1], f[2], delta)
	if not _hud.visible:
		return
	var lines: PackedStringArray = ["Pult Vis  ·  %d fps  ·  quality %s  ·  haze %.0f %%   (1/2/3 quality, +/- haze, F/T/S views, R reload, H hide)" % [Engine.get_frames_per_second(), _stage.quality, _stage.haze * 100.0]]
	var st := _dmx.stats()
	if st.is_empty():
		lines.append("No DMX yet: send Art-Net (UDP 6454, universe 1 = Art-Net 0) or sACN to this computer.")
	for u in st:
		var s: Dictionary = st[u]
		lines.append("U%d  %s  %.0f fps  from %s" % [u, s.proto, s.fps, s.source])
	for f in _fixtures:
		lines.append("  %s  %d.%03d  %s (%d ch)" % [f[3], f[1], f[2], f[4], f[5]])
	for e in _errors:
		lines.append("! " + e)
	if _dmx.status_text != "" and "cannot" in _dmx.status_text:
		lines.append("! " + _dmx.status_text)
	_hud.text = "\n".join(lines)


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	match k.keycode:
		KEY_1: _stage.set_quality("low")
		KEY_2: _stage.set_quality("medium")
		KEY_3: _stage.set_quality("high")
		KEY_EQUAL, KEY_PLUS, KEY_KP_ADD: _set_haze(_stage.haze + 0.1)
		KEY_MINUS, KEY_KP_SUBTRACT: _set_haze(_stage.haze - 0.1)
		KEY_F: _cam.set_view("front")
		KEY_T: _cam.set_view("top")
		KEY_S: _cam.set_view("side")
		KEY_R: _load_patch()
		KEY_H: _hud.visible = not _hud.visible


func _set_haze(v: float) -> void:
	v = clampf(v, 0.0, 1.0)
	_stage.set_haze(v)
	for hb in _scene_root.find_children("*", "", true, false):
		if hb.get_script() == HazeBoxScript:
			hb.set_density(v)
