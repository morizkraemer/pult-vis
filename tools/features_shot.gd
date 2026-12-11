extends SceneTree
## Fixture features: prism, frost, focus, gobo rotation, both gobo wheels.
## Needs the GDTF Share Alpha Beam 700 (not in the repo) as the first user arg.
## xvfb-run -a -s "-screen 0 1600x1000x24" godot --path . --resolution 1600x1000 --script res://tools/features_shot.gd -- /tmp/gdtf/alpha-beam-700.src.gdtf <out dir>
var ed
var n := 0
var alpha := "/tmp/gdtf/alpha-beam-700.src.gdtf"
var out := "/tmp/features"
var uids: Array = []
var mh_uid := 0


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() > 0:
		alpha = a[0]
	if a.size() > 1:
		out = a[1]
	_go.call_deferred()


func _go() -> void:
	DirAccess.make_dir_recursive_absolute(out)
	ed = load("res://main.tscn").instantiate()
	root.add_child(ed)
	process_frame.connect(_frame)


func shot(name: String) -> void:
	root.get_viewport().get_texture().get_image().save_png(out.path_join(name + ".png"))
	print("shot ", name)


func _build() -> void:
	var r: Rig = ed.rig
	r.reset([
		{"kind": "plane", "size": [40.0, 40.0], "pos": [0, 0, 0], "name": "Floor"},
		{"kind": "haze", "size": [20.0, 8.0, 12.0], "pos": [0, 4.0, 0], "density": 0.3, "variation": 0.6},
	])
	var t := RigScene.gdtf_type(alpha)
	var m: String = t.mode_names()[0]
	print("alpha modes ", t.mode_names(), " ch ", t.channel_count(m))
	r.begin()
	for i in 5:
		uids.append(r.add_fixture(alpha, t.name, m, t.channel_count(m), Vector3(-6 + i * 3, 6.5, 0), {"id": 101 + i, "address": 1 + i * 30, "beam_angle": 6.6}))
	var mh := "res://fixtures/Martin@Rush_MH_1_Profile_Plus.gdtf"
	var tm := RigScene.gdtf_type(mh)
	mh_uid = r.add_fixture(mh, tm.name, tm.mode_names()[0], 17, Vector3(9, 6.5, 0), {"id": 201, "address": 200})
	r.end()


## Alpha Beam 700 Standard: 4 colour, 5 shutter, 6-7 dimmer, 9 gobo1, 10 gobo2,
## 11 gobo2 index/rotate, 12 prism, 13 prism rot, 14 frost, 15 focus, 16-19 pan/tilt.
func _alpha(u: PackedByteArray, i: int, set: Dictionary) -> void:
	var a := i * 30
	u[a + 4] = 105          # shutter open (104-107)
	u[a + 5] = 255; u[a + 6] = 255
	u[a + 15] = 128; u[a + 17] = 128   # pan/tilt centre = straight down
	for k in set:
		u[a + int(k) - 1] = int(set[k])


func _dmx(focus: int) -> void:
	var u := PackedByteArray()
	u.resize(512)
	_alpha(u, 0, {})                                     # open beam
	_alpha(u, 1, {12: 140})                              # 5-facet prism
	_alpha(u, 2, {10: 20, 11: 230, 4: 30})               # rotating gobo, turning, CTB
	_alpha(u, 3, {9: 20, 14: 255})                       # gobo + full frost
	_alpha(u, 4, {9: 20, 10: 40, 15: focus})   # both gobos multiplied, focus
	# MH1: pan/tilt centre, dimmer, shutter open, gobo 3, 3-facet prism.
	var b := 199
	u[b] = 128; u[b + 2] = 128; u[b + 5] = 255; u[b + 6] = 32
	ed.dmx._universes[1] = u
	var mh: VisFixture = ed.scene.node_for(mh_uid)
	for ch in mh._mode.channels:
		var fn: Dictionary = ch.functions[-1]
		match String(ch.attribute):
			"Shutter1":
				for f in ch.functions:
					if String(f.name).to_lower().contains("open"):
						u[b + ch.offsets[0] - 1] = f.dmx_from
			"Gobo1": u[b + ch.offsets[0] - 1] = ch.functions[0].sets[3].dmx_from
			"Prism1": u[b + ch.offsets[0] - 1] = 140


func _frame() -> void:
	n += 1
	match n:
		10:
			ed.set_view_count(1) if ed.has_method("set_view_count") else null
		20:
			_build()
		25:
			_dmx(128)
			var o: OrbitCamera = ed.panes[1].orbit
			ed.set_live(true)
			o._set_from_position(Vector3(0, 7.5, 15.0), Vector3(1.5, 2.5, 0), true)
		60:
			for uu in uids:
				print(uu, " ", ed.scene.live_values(uu))
		120:
			shot("features-live")
			var o: OrbitCamera = ed.panes[1].orbit
			o._set_from_position(Vector3(6, 2.2, 1.6), Vector3(6, 0, 0), true)
		200:
			shot("features-floor")
			print("gobo A ", ed.scene.node_for(uids[4])._beams[0].main.light.light_projector, " ", ed.scene.node_for(uids[4])._gobo_cache.keys())
			_dmx(0)
		260:
			shot("features-floor-defocus")
			print("gobo B ", ed.scene.node_for(uids[4])._beams[0].main.light.light_projector, " ", ed.scene.node_for(uids[4])._gobo_cache.keys())
			var fx: VisFixture = ed.scene.node_for(uids[4])
			for uu in uids:
				var fz: VisFixture = ed.scene.node_for(uu)
				print(uu, " ", ed.scene.live_values(uu), " beams ", fz._beams.size(), " vis ", fz._beams[0].light.visible if fz._beams.size() else "-", " fac ", fz._beams[0].facets.size() if fz._beams.size() else 0)
			print("center throw ", fx._beams[0].main.get("center"), " facets ", fx._beams[0].facets.size())
			quit()
