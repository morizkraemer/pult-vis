extends SceneTree
## Truss demo: towers + corner blocks + front F34, back F33, side ladders, fixtures
## hung with Rig.hang_on_truss, DMX injected. Writes truss-edit.png and truss-live.png.
## xvfb-run -a -s "-screen 0 1600x1000x24" godot --path . --resolution 1600x1000 --script res://tools/truss_shot.gd -- <out dir>
var ed
var n := 0
var out := "/tmp/truss"
var front := 0
var back := 0


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() > 0:
		out = a[0]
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
	var items: Array = [
		{"kind": "plane", "size": [40.0, 40.0], "pos": [0, 0, 0], "name": "Floor"},
		{"kind": "box", "size": [10.0, 1.0, 5.0], "pos": [0, 0.5, -1.5], "name": "Stage"},
		{"kind": "haze", "size": [16.0, 8.0, 12.0], "pos": [0, 4.0, -1.0], "density": 0.55, "variation": 0.7},
	]
	var w := 0.29
	var top := 6.5   # truss axis height
	for x in [-5.0, 5.0]:
		for z in [0.0, -4.0]:
			items.append({"kind": "truss", "style": "F34", "piece": "tower", "length": top - w * 0.5, "pos": [x, 0, z]})
			items.append({"kind": "truss", "style": "F34", "piece": "corner", "pos": [x, top, z]})
		items.append({"kind": "truss", "style": "F34", "length": 4.0 - w, "pos": [x, top, -2.0], "rot": [0, 90, 0]})
	items.append({"kind": "truss", "style": "F34", "length": 10.0 - w, "pos": [0, top, 0], "name": "Front truss"})
	items.append({"kind": "truss", "style": "F34", "length": 10.0 - w, "pos": [0, top, -4.0], "name": "Back truss"})
	items.append({"kind": "truss", "style": "F32", "length": 3.0, "pos": [-7.5, 1.5, 1.5], "rot": [0, 0, 90], "name": "Ladder L"})
	items.append({"kind": "truss", "style": "F32", "length": 3.0, "pos": [7.5, 1.5, 1.5], "rot": [0, 0, 90], "name": "Ladder R"})
	items.append({"kind": "truss", "style": "F33", "length": 6.0, "pos": [0, 8.2, -6.0], "name": "Upstage F33"})
	r.reset(items)
	for it in r.trusses():
		if it.name == "Front truss":
			front = it.uid
		elif it.name == "Back truss":
			back = it.uid
	var par := "res://fixtures/Cameo@LED_Mini_Quad_PAR_Can_8W.gdtf"
	var mh := "res://fixtures/Martin@Rush_MH_1_Profile_Plus.gdtf"
	var tp := RigScene.gdtf_type(par)
	var tm := RigScene.gdtf_type(mh)
	var pm: String = "7 CH" if "7 CH" in tp.mode_names() else tp.mode_names()[0]
	var mm: String = "Standard 17ch" if "Standard 17ch" in tm.mode_names() else tm.mode_names()[0]
	r.begin()
	for i in 6:
		r.add_fixture(par, tp.name, pm, tp.channel_count(pm), Vector3(-3 + i, 1, 0.5), {"id": 101 + i, "address": 1 + i * 7})
	for i in 4:
		r.add_fixture(mh, tm.name, mm, tm.channel_count(mm), Vector3(-3 + i * 2, 1, -3.5), {"id": 201 + i, "address": 101 + i * 17})
	r.end()


func _hang() -> void:
	var r: Rig = ed.rig
	var pars: Array = r.fixtures().filter(func(it): return it.id < 200).map(func(it): return it.uid)
	var mhs: Array = r.fixtures().filter(func(it): return it.id >= 200).map(func(it): return it.uid)
	print("hung pars ", r.hang_on_truss(pars, front, ed.scene.clamp_offsets(pars)))
	print("hung heads ", r.hang_on_truss(mhs, back, ed.scene.clamp_offsets(mhs)))
	var p: Array = r.get_item(pars[0]).pos
	print("par 101 at ", p, " clamp offset ", ed.scene.clamp_offsets([pars[0]]))


func _dmx() -> void:
	var u := PackedByteArray()
	u.resize(512)
	var cols := [[255, 0, 160], [255, 60, 0], [0, 80, 255], [0, 80, 255], [255, 60, 0], [255, 0, 160]]
	for i in 6:
		var a := i * 7
		u[a] = 255; u[a + 1] = 0; u[a + 2] = cols[i][0]; u[a + 3] = cols[i][1]; u[a + 4] = cols[i][2]; u[a + 5] = 0; u[a + 6] = 0
	for i in 4:
		var a := 100 + i * 17
		var pan := 32768 + (-1 if i < 2 else 1) * 3000
		var tilt := 32768 + (6000 if i % 2 == 0 else -6000)
		u[a] = pan >> 8; u[a + 1] = pan & 255; u[a + 2] = tilt >> 8; u[a + 3] = tilt & 255
		u[a + 5] = 255; u[a + 6] = 10; u[a + 7] = 0
	ed.dmx._universes[1] = u


func _frame() -> void:
	n += 1
	match n:
		20:
			_build()
		26:
			_hang()
			_dmx()
			ed.select([front])
			var o: OrbitCamera = ed.panes[1].orbit
			o._set_from_position(Vector3(9.5, 4.0, 12.0), Vector3(0, 4.2, -2.0), true)
		80:
			shot("truss-edit")
			ed.set_live(true)
		90:
			var o: OrbitCamera = ed.panes[1].orbit
			o._set_from_position(Vector3(6.0, 2.4, 13.0), Vector3(0, 4.6, -1.5), true)
		160:
			shot("truss-live")
			var o: OrbitCamera = ed.panes[1].orbit
			o._set_from_position(Vector3(-2.0, 5.2, 2.6), Vector3(0.5, 6.3, 0), true)
		200:
			shot("truss-closeup")
			ed.set_live(false)
			ed.toggle_library()
			ed._library._tab = "objects"
			ed._library._rebuild()
		215:
			shot("truss-library")
			var lib = ed._library
			ed.pending_add = lib._pending({"kind": "truss", "style": "F33", "piece": "straight", "length": 2.0})
			var before: int = ed.rig.trusses().size()
			ed.place_pending(Vector3(0, 0, 4), ed.panes[0])
			var t: Dictionary = ed.rig.get_item(ed.selection[0])
			print("placed truss: ", before, " -> ", ed.rig.trusses().size(), " ", t.style, " ", t.length, " y ", t.pos[1])
			ed.toggle_library()
		225:
			quit()
