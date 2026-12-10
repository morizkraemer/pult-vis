extends SceneTree
## Screenshots the editor after scripted steps.
## xvfb-run -a -s "-screen 0 1600x1000x24" godot --path . --resolution 1600x1000 --script res://tools/editor_shot.gd -- <out dir> [steps]
var ed
var n := 0
var out := "/tmp/ed"
var steps: Array = []
var step_i := 0
var wait := 0

func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() > 0: out = a[0]
	if a.size() > 1: steps = a[1].split(",")
	_go.call_deferred()

func _go() -> void:
	DirAccess.make_dir_recursive_absolute(out)
	ed = load("res://main.tscn").instantiate()
	root.add_child(ed)
	process_frame.connect(_frame)

func shot(name: String) -> void:
	root.get_viewport().get_texture().get_image().save_png(out.path_join(name + ".png"))
	print("shot ", name)

func click(pane, world: Vector3, mods := {}) -> void:
	var p: Vector2 = pane.cam.unproject_position(world)
	_mouse(pane, p, true, mods)
	_mouse(pane, p, false, mods)

func _mouse(pane, p: Vector2, down: bool, mods := {}) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = down
	e.position = p
	e.shift_pressed = mods.get("shift", false)
	e.alt_pressed = mods.get("alt", false)
	pane._input_overlay(e)

func drag(pane, a: Vector2, b: Vector2, mods := {}) -> void:
	_mouse(pane, a, true, mods)
	for i in range(1, 11):
		var m := InputEventMouseMotion.new()
		m.position = a.lerp(b, i / 10.0)
		pane._input_overlay(m)
	_mouse(pane, b, false, mods)

func _frame() -> void:
	n += 1
	if wait > 0:
		wait -= 1
		return
	if n < 30:
		return
	if step_i >= steps.size():
		shot("final")
		quit()
		return
	var s: String = steps[step_i]
	step_i += 1
	wait = 12
	var top = ed.panes[0]
	var persp = ed.panes[1]
	match s:
		"shot4": shot("edit-4views")
		"selfx":
			ed.select(ed.rig.fixtures().slice(0, 3).map(func(it): return it.uid))
		"clickfx":
			var it = ed.rig.fixtures()[0]
			click(top, Vector3(it.pos[0], it.pos[1], it.pos[2]))
			print("selection after click: ", ed.selection)
		"movegizmo":
			var c: Vector3 = top._sel_center()
			var p0: Vector2 = top.cam.unproject_position(c)
			var h = top._handles()[0]
			var mid: Vector2 = (h[0] + h[1]) * 0.5
			drag(top, mid, mid + Vector2(h[2] * 1.0, 0))
			print("x after gizmo move: ", ed.rig.get_item(ed.selection[0]).pos)
		"undo":
			ed.rig.undo()
			print("x after undo: ", ed.rig.get_item(ed.selection[0]).pos)
		"dup":
			var before: int = ed.rig.items.size()
			ed.duplicate_selection()
			print("dup: ", before, " -> ", ed.rig.items.size())
		"library":
			ed.toggle_library()
			ed._library._search.text = "rush"
			ed._library._rebuild_list()
		"shotlib": shot("edit-add-popover")
		"addfx":
			var e = ed._library._entries.filter(func(x): return "Rush" in x.name)[0]
			ed._library._pick({"kind": "fixture", "path": e.path, "name": e.name})
			ed._library._qty.value = 2
			ed._library._pick({"kind": "fixture", "path": e.path, "name": e.name})
			click(top, Vector3(-2, 0, 3))
			print("added: ", ed.selection.map(func(u): return [ed.rig.get_item(u).id, ed.rig.get_item(u).address]))
		"addbox":
			ed.pending_add = {"kind": "box", "label": "Box"}
			click(top, Vector3(3, 0, 2))
		"array":
			ed.open_array()
		"shotarray": shot("edit-array")
		"arraycreate": ed._array._create()
		"sheet":
			ed._sheet.visible = true
			ed._place_overlays()
		"shotsheet": shot("sheet")
		"sheetoff": ed._sheet.visible = false
		"live":
			ed.set_live(true)
			wait = 40
		"shotlive": shot("live")
		"edit": ed.set_live(false)
		"save":
			var f := OS.get_cache_dir().path_join("editor_test.pultvis")
			print("save ", ed.rig.save(f), " items ", ed.rig.items.size())
			var r2 := Rig.new()
			print("load ", r2.load_file(f), " items ", r2.items.size())
		"wait": wait = 60
		"messy":
			# 8 MH1s dropped untidily plus a truss-like box to hang them under.
			var t = RigScene.gdtf_type("res://fixtures/Martin@Rush_MH_1_Profile_Plus.gdtf")
			var m: String = t.mode_names()[0]
			ed.rig.begin()
			var made: Array = []
			for i in 8:
				var p := Vector3(-3 + i * 0.7 + randf() * 0.6, 4.6 + randf() * 0.8, 1.6 + randf() * 0.8)
				made.append(ed.rig.add_fixture("res://fixtures/Martin@Rush_MH_1_Profile_Plus.gdtf", "MH1", m, t.channel_count(m), p, {"id": 201 + i}))
			ed.rig.add({"kind": "box", "name": "Truss", "pos": [0, 6.2, 2], "size": [12, 0.3, 0.3], "rot": [0, 0, 0]})
			ed.rig.end()
			ed.select(made)
		"arrdist":
			ed.open_arrange("distribute")
			ed._arrange._set_val("width", 10.0)
			ed._arrange._set_val("mid", 0.0)
		"arralignz":
			ed._arrange._apply()
			ed.open_arrange("align")
			ed._arrange._axis = 2
			ed._arrange._v.align = "value"
			ed._arrange._v.value = 2.0
			ed._arrange._build_fields()
			ed._arrange._update()
		"arrsnap":
			ed._arrange._apply()
			ed.open_arrange("snap")
		"arrapply":
			ed._arrange._apply()
			print("after arrange: ", ed.selection.map(func(u): var p = ed.rig.get_item(u).pos; return "%.2f,%.2f,%.2f" % [p[0], p[1], p[2]]))
		"arrcircle":
			ed.open_arrange("circle")
		"arrmirror":
			ed.open_arrange("mirror")
			ed._arrange._v.copy = true
			ed._arrange._update()
		"arrcancel": ed._arrange.cancel()
		"undo1": ed.rig.undo()
		"shotdist": shot("align-distribute")
		"shotsnap": shot("align-snap")
		"shotcircle": shot("align-circle")
		"shotmirror": shot("align-mirror-copy")
		"shotsel": shot("align-selection-panel")
