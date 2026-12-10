extends SceneTree
## Renders the default rig, all fixtures on, from a low camera, for checking
## floor reflections. DMX is injected directly (no network).
## xvfb-run -a -s "-screen 0 1600x1000x24" godot --path . --resolution 1600x1000 --script res://tools/floor_shot.gd -- <out.png> [low|medium|high] [yaw pitch dist]

var ed
var _out := "/tmp/floor.png"
var _q := "medium"
var _cam := [0.0, 0.08, 13.0]


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() > 0: _out = a[0]
	if a.size() > 1: _q = a[1]
	if a.size() > 4: _cam = [float(a[2]), float(a[3]), float(a[4])]
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://settings.json"))
	_go.call_deferred()


func _go() -> void:
	ed = load("res://main.tscn").instantiate()
	root.add_child(ed)
	for i in 10:
		await process_frame
	ed.set_layout(1)
	ed.set_quality(_q)
	ed.select([])
	var d := PackedByteArray()
	d.resize(512)
	for it in ed.rig.fixtures():
		var t := RigScene.gdtf_type(it.gdtf)
		var m := t.get_mode(it.mode)
		for ch in m.channels:
			var v := -1
			match String(ch.attribute):
				"Dimmer", "ColorAdd_R", "ColorAdd_G", "ColorAdd_B", "ColorAdd_W": v = 255
				"Pan", "Tilt": v = 128
				"Shutter1":
					v = open_value(ch) >> (8 * (ch.offsets.size() - 1))
			if v >= 0:
				for k in ch.offsets.size():
					d[int(it.address) - 1 + ch.offsets[k] - 1] = v if k == 0 else 0
	ed.dmx.artnet_enabled = false   # only the injected values (no other sender on localhost)
	ed.dmx.sacn_enabled = false
	ed.dmx._universes[1] = d
	var o: OrbitCamera = ed.panes[1].orbit
	o._yaw = _cam[0]
	o._pitch = _cam[1]
	o._dist = _cam[2]
	o._target = Vector3(0, 2.0, 0)
	o._s_yaw = o._yaw
	o._s_pitch = o._pitch
	o._s_dist = o._dist
	o._s_target = o._target
	if OS.get_environment("FLOOR_ROUGH") != "":
		for it in ed.rig.objects():
			if it.kind == "plane":
				var mi: MeshInstance3D = ed.scene.node_for(it.uid).get_node("Mesh")
				(mi.material_override as StandardMaterial3D).roughness = float(OS.get_environment("FLOOR_ROUGH"))
	if OS.get_environment("NO_SSR") != "":
		ed.scene.stage.environment.ssr_enabled = false
	if OS.get_environment("SPEC") != "":
		for l in ed.scene.find_children("*", "SpotLight3D", true, false):
			l.light_specular = float(OS.get_environment("SPEC"))
	print("fixtures: ", ed.rig.fixtures().size())
	for i in 60:
		await process_frame
	for it in ed.rig.fixtures():
		var n: VisFixture = ed.scene.node_for(it.uid)
		print(it.name, " beams ", n._beams.map(func(b): return [b.light.visible, b.light.light_energy, b.cone.visible]), " dim ", n._values.values().map(func(v): return v.get("Dimmer", {}).get("frac", -1)))
	root.get_viewport().get_texture().get_image().save_png(_out)
	print("shot ", _out)
	quit()


## DMX value of the first plain Shutter1 function that is not "closed"
## ("Open", "No strobe" …): 255 is a strobe on many fixtures.
static func open_value(ch: Dictionary) -> int:
	for f in ch.functions:
		var nm := String(f.name).to_lower()
		if f.attribute == "Shutter1" and not (nm.contains("close") or nm.contains("blackout")):
			return f.dmx_from
	return 255
