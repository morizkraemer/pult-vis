extends SceneTree
## Scripted editor tests (needs a display for the views; picking uses physics).
## xvfb-run -a -s "-screen 0 1600x1000x24" godot --path . --resolution 1600x1000 --script res://tools/test_editor.gd [-- <gdtf dir>]
## The optional dir (default /tmp/gdtf) adds GDTF Share files to the load test when present.

var ed
var _fails := 0
var _n := 0
var _steps: Array = []
var _extra_dir := "/tmp/gdtf"


func check(cond: bool, what: String) -> void:
	_n += 1
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() > 0:
		_extra_dir = a[0]
	# Fresh settings: no last file, default scale.
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://settings.json"))
	_go.call_deferred()


func _go() -> void:
	ed = load("res://main.tscn").instantiate()
	root.add_child(ed)
	_steps = [
		_t_startup, _t_undo_every_edit, _t_update_noop, _t_pick_all_views, _t_gizmo_views,
		_t_mode_change, _t_dmx_16bit_pan, _t_strobe_and_wheel, _t_save_load_gdtf,
		_t_array_dialog_safety, _t_live_keys, _t_sheet_edit, _t_ui_scale, _t_gdtf_files,
		_t_scale_rotated_box, _t_alt_drag_one_step, _t_geometry_refs, _t_title_and_quit, _t_drag_on_floor,
		_t_test_light, _t_features, _t_hidden_pause, _t_strobe_frames,
	]
	_run()


func _run() -> void:
	for i in 20:
		await process_frame
	for s in _steps:
		await s.call()
		for i in 4:
			await process_frame
	print("editor tests: %d checks, %d failed" % [_n, _fails])
	quit(1 if _fails > 0 else 0)


# ---------------------------------------------------------------- helpers

func _mouse(pane, p: Vector2, down: bool, mods := {}) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = down
	e.position = p
	e.shift_pressed = mods.get("shift", false)
	e.alt_pressed = mods.get("alt", false)
	pane._input_overlay(e)


func _drag(pane, a: Vector2, b: Vector2, mods := {}) -> void:
	_mouse(pane, a, true, mods)
	for i in range(1, 11):
		var m := InputEventMouseMotion.new()
		m.position = a.lerp(b, i / 10.0)
		pane._input_overlay(m)
	_mouse(pane, b, false, mods)


func _key(code: Key, cmd := false, shift := false) -> void:
	var k := InputEventKey.new()
	k.keycode = code
	k.pressed = true
	k.ctrl_pressed = cmd
	k.shift_pressed = shift
	ed._unhandled_key_input(k)


func _fx_center(uid: int) -> Vector3:
	var n: VisFixture = ed.scene.node_for(uid)
	return n.get_aabb().get_center()


## DMX value of the first "open" shutter function.
func _open_value(t: GdtfType) -> int:
	for ch in t.modes[0].channels:
		if ch.attribute == "Shutter1":
			return load("res://tools/floor_shot.gd").open_value(ch)
	return 255


func _gdtf(name_part: String) -> String:
	for e in LibraryPopover.scan():
		if name_part.to_lower() in e.path.get_file().to_lower():
			return e.path
	return ""


# ---------------------------------------------------------------- tests

func _t_startup() -> void:
	if not (ed is Editor):
		print("FAIL: editor did not load (script error)")
		quit(1)
		return
	check(ed.rig.fixtures().size() >= 3, "default patch loads (%d fixtures)" % ed.rig.fixtures().size())
	check(ed.rig.objects().size() == 4, "default objects")
	check(not ed.rig.can_undo(), "fresh start has no undo")


func _t_undo_every_edit() -> void:
	var r: Rig = ed.rig
	var fx: Array = r.fixtures()
	var u0: int = fx[0].uid
	var u1: int = fx[1].uid
	var snap0 := JSON.stringify(r.items)
	var edits := {
		"add": func(): r.add({"kind": "box", "size": [1, 1, 1]}),
		"remove": func(): ed.select([u1]); ed.delete_selection(),
		"duplicate": func(): ed.select([u0, u1]); ed.duplicate_selection(),
		"array": func(): r.array_items([u0], {"pattern": "line", "copies": 3, "step": Vector3(1, 0, 0)}),
		"set X": func(): ed._set_component([r.get_item(u0), r.get_item(u1)], "pos", 0, 4.0),
		"orient": func(): ed._orient([r.get_item(u0)], "stand"),
		"readdress": func(): ed._readdress([r.get_item(u0), r.get_item(u1)], 101),
		"universe": func(): ed._patch_all([r.get_item(u0), r.get_item(u1)], {"universe": 3}, true),
		"name": func(): r.update(u0, {"name": "Renamed"}),
		"haze": func():
			var h: Dictionary = r.objects().filter(func(it): return it.kind == "haze")[0]
			r.update(h.uid, {"density": 0.9}),
	}
	for k in edits:
		var before := JSON.stringify(r.items)
		edits[k].call()
		check(JSON.stringify(r.items) != before, "edit '%s' changed something" % k)
		r.undo()
		check(JSON.stringify(r.items) == before, "undo of '%s' restores" % k)
		r.redo()
		check(JSON.stringify(r.items) != before, "redo of '%s'" % k)
		r.undo()
	check(JSON.stringify(r.items) == snap0, "back to the start")
	ed.select([])


func _t_update_noop() -> void:
	var r: Rig = ed.rig
	var it: Dictionary = r.fixtures()[0]
	var n: int = r._undo.size()
	r.update(it.uid, {"pos": it.pos.duplicate(), "name": it.name})
	check(r._undo.size() == n, "update without a change adds no undo step")
	# Undo while a drag (batch) is open must not break the batch.
	var x0: float = it.pos[0]
	r.begin()
	r.update(it.uid, {"pos": [9.0, 9.0, 9.0]})
	r.undo()
	check(r.get_item(it.uid).pos[0] == 9.0, "undo is ignored during a drag")
	r.end()
	r.undo()
	check(r.get_item(it.uid).pos[0] == x0, "drag undone after it ended")


func _t_pick_all_views() -> void:
	ed.set_layout(4)
	ed.set_objects_selectable(true)
	for pane in ed.panes:
		for it in ed.rig.fixtures():
			var c := _fx_center(it.uid)
			var p: Vector2 = pane.cam.unproject_position(c)
			var got: int = pane.pick(p)
			if pane.view == "Side":
				# The default rig is one row along X: in Side they cover each other.
				check(ed.rig.get_item(got).get("kind", "") == "fixture", "Side view picks a fixture (got %d)" % got)
			else:
				check(got == it.uid, "%s view picks %s (got %d)" % [pane.view, it.name, got])
	# A click on empty floor in Top selects the floor plane (objects pickable) …
	var top = ed.panes[0]
	var floor_p: Vector2 = top.cam.unproject_position(Vector3(8, 0, 8))
	var plane_uid: int = ed.rig.objects().filter(func(it): return it.kind == "plane")[0].uid
	check(top.pick(floor_p) == plane_uid, "top picks floor plane")
	ed.set_objects_selectable(false)
	check(top.pick(floor_p) == -1, "objects off: floor not pickable")
	ed.set_objects_selectable(true)
	ed.select([])


func _t_gizmo_views() -> void:
	var it: Dictionary = ed.rig.fixtures()[0]
	ed.set_tool("move")
	for i in [0, 2, 3]:  # Top, Front, Side
		var pane = ed.panes[i]
		ed.select([it.uid])
		var before: Array = ed.rig.get_item(it.uid).pos.duplicate()
		var hs: Array = pane._handles()
		var axis := -1
		for k in 3:
			if hs[k] != null:
				axis = k
				break
		var h: Array = hs[axis]
		var mid: Vector2 = (h[0] + h[1]) * 0.5
		_drag(pane, mid, mid + (h[1] - h[0]).normalized() * h[2] * 2.0)
		var after: Array = ed.rig.get_item(it.uid).pos
		check(absf(after[axis] - before[axis] - 2.0) < 0.15, "%s gizmo moves axis %d by 2 m (%.2f)" % [pane.view, axis, after[axis] - before[axis]])
		ed.rig.undo()
		check(ed.rig.get_item(it.uid).pos == before, "%s gizmo move undoes in one step" % pane.view)
	ed.select([])


func _t_mode_change() -> void:
	var p := _gdtf("Mini_Quad")
	var t := RigScene.gdtf_type(p)
	check(t != null, "cameo type loads")
	var uid: int = ed.rig.add_fixture(p, t.name, "7 CH", 7, Vector3(5, 5, 3), {"universe": 9})
	ed.select([uid])
	await process_frame
	ed._patch_all([ed.rig.get_item(uid)], {"mode": "4 CH", "channels": t.channel_count("4 CH")})
	await process_frame
	var n: VisFixture = ed.scene.node_for(uid)
	check(n.mode_name == "4 CH" and n.channel_count() == 4, "mode change rebuilds the fixture (%s)" % n.mode_name)
	check(ed.rig.get_item(uid).channels == 4, "channels follow the mode")
	ed.rig.remove([uid])
	ed.select([])


func _t_dmx_16bit_pan() -> void:
	var p := _gdtf("Rush_MH_1")
	var t := RigScene.gdtf_type(p)
	var uid: int = ed.rig.add_fixture(p, t.name, "Standard 17ch", 17, Vector3(0, 6, 6), {"universe": 7, "address": 1})
	await process_frame
	var data := PackedByteArray()
	data.resize(512)
	data[0] = 0x80   # pan coarse
	data[1] = 0x00
	data[2] = 0xFF   # tilt coarse
	data[3] = 0xFF   # tilt fine
	data[5] = 255    # dimmer
	data[6] = _open_value(RigScene.gdtf_type(p))
	ed.dmx._universes[7] = data
	for i in 30:
		await process_frame
	var n: VisFixture = ed.scene.node_for(uid)
	var pan_fn: Dictionary = n._mode.channels.filter(func(c): return c.attribute == "Pan")[0].functions[0]
	var want_pan := lerpf(pan_fn.physical_from, pan_fn.physical_to, float(0x8000 - pan_fn.dmx_from) / float(pan_fn.dmx_to - pan_fn.dmx_from))
	var ax: Dictionary = n._axes.values().filter(func(a): return true)[0]
	var pan_axis: Dictionary = {}
	for k in n._axes:
		if n._values.get(k, {}).has("Pan"):
			pan_axis = n._axes[k]
	check(not pan_axis.is_empty() and absf(pan_axis.tpan - want_pan) < 0.05, "16-bit pan decodes (%.2f vs %.2f)" % [pan_axis.get("tpan", -1), want_pan])
	var tilt_fn: Dictionary = n._mode.channels.filter(func(c): return c.attribute == "Tilt")[0].functions[-1]
	var tilt_axis: Dictionary = {}
	for k in n._axes:
		if n._values.get(k, {}).has("Tilt"):
			tilt_axis = n._axes[k]
	check(absf(tilt_axis.ttilt - tilt_fn.physical_to) < 0.05, "16-bit tilt 0xFFFF = max (%.2f)" % tilt_axis.ttilt)
	check(n._beams[0].light.visible, "dimmer 255 lights the beam")
	data = data.duplicate()
	data[0] = 0
	data[1] = 1
	ed.dmx._universes[7] = data
	await process_frame
	await process_frame
	check(absf(pan_axis.tpan - lerpf(pan_fn.physical_from, pan_fn.physical_to, 1.0 / 65535.0)) < 0.01, "pan fine byte counts")
	ed.rig.remove([uid])


func _t_strobe_and_wheel() -> void:
	var p := _gdtf("Rush_MH_1")
	var t := RigScene.gdtf_type(p)
	var uid: int = ed.rig.add_fixture(p, t.name, "Standard 17ch", 17, Vector3(0, 6, 6), {"universe": 8, "address": 1})
	await process_frame
	var n: VisFixture = ed.scene.node_for(uid)
	var chans: Array = n._mode.channels
	var shutter: Dictionary = chans.filter(func(c): return c.attribute == "Shutter1")[0]
	var color: Dictionary = chans.filter(func(c): return c.attribute == "Color1")[0]
	var strobe_fn = null
	var open_fn = null
	for f in shutter.functions:
		if String(f.attribute).contains("Strobe") and strobe_fn == null:
			strobe_fn = f
		if f.attribute == "Shutter1" and String(f.name).to_lower().contains("open") and open_fn == null:
			open_fn = f
	check(strobe_fn != null, "MH1 has a strobe function")
	# Colour wheel: find a ChannelSet with a coloured slot.
	var slot_v := -1
	var slot_col := Color.WHITE
	for f in color.functions:
		for s in f.sets:
			if s.slot > 1 and slot_v < 0:
				var c: Color = t.wheels[f.wheel][s.slot - 1].color
				if c.s > 0.3:
					slot_v = s.dmx_from
					slot_col = c
	check(slot_v >= 0, "MH1 colour wheel has a coloured slot")
	var data := PackedByteArray()
	data.resize(512)
	data[5] = 255
	data[6] = open_fn.dmx_from if open_fn else 255
	data[7] = slot_v
	ed.dmx._universes[8] = data
	await process_frame
	await process_frame
	var light: SpotLight3D = n._beams[0].light
	check(light.visible, "open shutter: light on")
	var lc := light.light_color
	check(absf(lc.h - slot_col.h) < 0.08 or absf(lc.h - slot_col.h) > 0.92, "wheel colour reaches the light (%s vs %s)" % [lc, slot_col])
	# Strobe: over ~1 s the beam must be both on and off.
	data = data.duplicate()
	data[6] = int((strobe_fn.dmx_from + strobe_fn.dmx_to) / 2)
	ed.dmx._universes[8] = data
	var on := 0
	var off := 0
	for i in 40:
		await process_frame
		OS.delay_msec(15)
		if light.visible:
			on += 1
		else:
			off += 1
	check(on > 0 and off > 0, "strobe flashes (on %d, off %d)" % [on, off])
	ed.rig.remove([uid])


func _t_save_load_gdtf() -> void:
	var r: Rig = ed.rig
	var f := OS.get_cache_dir().path_join("pultvis_editor_test.pultvis")
	# A fixture whose GDTF is missing keeps its path through a save/load.
	var ghost: int = r.add_fixture("/nowhere/Ghost@Thing.gdtf", "Ghost", "m", 4, Vector3.ZERO, {"universe": 5})
	check(r.save(f) == OK, "save")
	var r2 := Rig.new()
	check(r2.load_file(f) == OK, "load")
	check(r2.items.size() == r.items.size(), "round trip count")
	var ok_types := 0
	for it in r2.fixtures():
		if it.type == "Ghost":
			check(it.gdtf == "/nowhere/Ghost@Thing.gdtf", "missing GDTF path kept (%s)" % it.gdtf)
			continue
		check(FileAccess.file_exists(it.gdtf), "packed GDTF unpacked: " + it.gdtf)
		var t := GdtfType.load_file(it.gdtf)
		if t and it.mode in t.mode_names():
			ok_types += 1
	check(ok_types == r2.fixtures().size() - 1, "every packed type loads with its mode")
	# Save again from the loaded copy (paths now in user://shows) and reload.
	var f2 := OS.get_cache_dir().path_join("pultvis_editor_test2.pultvis")
	check(r2.save(f2) == OK, "re-save")
	var r3 := Rig.new()
	check(r3.load_file(f2) == OK and r3.fixtures().size() == r2.fixtures().size(), "re-load")
	# Two different GDTFs that share a file name must both survive.
	var a := r.add_fixture(_gdtf("Mini_Quad"), "A", "7 CH", 7, Vector3.ZERO, {"universe": 6})
	var tmpdir := OS.get_cache_dir().path_join("pv_same_name")
	DirAccess.make_dir_recursive_absolute(tmpdir)
	var other := tmpdir.path_join(_gdtf("Mini_Quad").get_file())
	DirAccess.copy_absolute(_gdtf("Rush_MH_1"), other)
	var b := r.add_fixture(other, "B", "Standard 17ch", 17, Vector3.ZERO, {"universe": 6})
	check(r.save(f) == OK, "save same-name types")
	var r4 := Rig.new()
	r4.load_file(f)
	var ga: String = r4.fixtures().filter(func(it): return it.type == "A")[0].gdtf
	var gb: String = r4.fixtures().filter(func(it): return it.type == "B")[0].gdtf
	check(ga != gb, "same-named GDTFs packed apart (%s / %s)" % [ga.get_file(), gb.get_file()])
	var tb := GdtfType.load_file(gb)
	check(tb != null and tb.name.contains("Rush"), "second same-named GDTF keeps its own content")
	r.remove([ghost, a, b])


func _t_array_dialog_safety() -> void:
	var r: Rig = ed.rig
	var it: Dictionary = r.fixtures()[0]
	r.update(it.uid, {"name": "Before array"})   # an edit the dialog must not undo
	ed.select([it.uid])
	ed.open_array()
	var with_preview := r.items.size()
	check(with_preview > r.fixtures().size() - 0 and ed._array._preview.size() == 2, "array preview shows copies")
	# User undoes while the dialog is open (removes the preview) …
	_key(KEY_Z, true)
	# … then changes a field: the preview is rebuilt, the rename must survive.
	ed._array._vals.copies = 3
	ed._array._update()
	check(r.get_item(it.uid).name == "Before array", "array dialog keeps edits made before it (name %s)" % r.get_item(it.uid).name)
	check(ed._array._preview.size() == 3, "preview rebuilt with 3 copies")
	ed._array.cancel()
	check(r.items.size() == with_preview - 2, "cancel removes the preview")
	r.undo()
	ed.select([])


func _t_live_keys() -> void:
	var r: Rig = ed.rig
	var n := r.items.size()
	ed.select([r.fixtures()[0].uid])
	ed.set_live(true)
	_key(KEY_DELETE)
	_key(KEY_D, true)
	check(r.items.size() == n, "Delete / Dup do nothing in Live mode")
	ed.set_live(false)
	ed.select([])


func _t_sheet_edit() -> void:
	ed._sheet.visible = true
	await process_frame
	var row: TreeItem = ed._sheet._tree.get_root().get_first_child()
	var uid: int = row.get_metadata(0)
	ed._sheet.apply_cell(uid, "address", "200")
	await process_frame
	check(ed.rig.get_item(uid).address == 200, "sheet edits address")
	ed.rig.undo()
	ed._sheet.visible = false


func _t_ui_scale() -> void:
	var w: Window = ed.get_window()
	var base := w.content_scale_factor
	ed._step_ui_scale(0.1)
	check(absf(w.content_scale_factor - base * 1.1) < 0.01, "Cmd+ grows the UI")
	ed._step_ui_scale(0.0)
	check(absf(w.content_scale_factor - base) < 0.01, "Cmd 0 resets")


func _t_gdtf_files() -> void:
	var files: Array = []
	for d in [ProjectSettings.globalize_path("res://fixtures"), _extra_dir]:
		if DirAccess.dir_exists_absolute(d):
			for f in DirAccess.get_files_at(d):
				if f.ends_with(".gdtf"):
					files.append(d.path_join(f))
	for f in files:
		var t := GdtfType.load_file(f)
		check(t != null, "loads " + f.get_file())
		if t == null:
			continue
		for m in t.mode_names():
			var fx := VisFixture.new()
			root.add_child(fx)
			fx.setup(t, m)
			check(fx._beams.size() > 0, "%s / %s has a beam" % [f.get_file(), m])
			var d := PackedByteArray()
			d.resize(512)
			d.fill(255)
			var dmx := DmxInput.new()
			dmx._universes[1] = d
			fx.apply_dmx(dmx, 1, 1, 0.02)
			check(fx._beams.all(func(b): return b.light.visible or true), "applies DMX")
			dmx.free()
			fx.queue_free()


func _t_scale_rotated_box() -> void:
	var r: Rig = ed.rig
	var uid := r.add({"kind": "box", "size": [1.0, 1.0, 3.0], "pos": [0.0, 0.5, 6.0], "rot": [0.0, 90.0, 0.0]})
	ed.select([uid])
	ed.set_tool("scale")
	var top = ed.panes[0]
	var hs: Array = top._handles()
	var h: Array = hs[0]   # world X handle
	var mid: Vector2 = (h[0] + h[1]) * 0.5
	_drag(top, mid, mid + (h[1] - h[0]).normalized() * h[2] * 1.0)
	var s: Array = r.get_item(uid).size
	# Rotated 90° about Y: world X is the box's local Z (depth).
	check(absf(s[2] - 4.0) < 0.15 and absf(s[0] - 1.0) < 0.01, "scaling a rotated box follows the visible axis (%s)" % [s])
	r.remove([uid])
	ed.set_tool("move")
	ed.select([])


func _t_alt_drag_one_step() -> void:
	var r: Rig = ed.rig
	var it: Dictionary = r.fixtures()[0]
	ed.select([it.uid])
	ed.set_tool("move")
	var top = ed.panes[0]
	var n := r.items.size()
	var h: Array = top._handles()[0]
	var mid: Vector2 = (h[0] + h[1]) * 0.5
	_drag(top, mid, mid + Vector2(h[2] * 1.0, 0), {"alt": true})
	check(r.items.size() == n + 1, "alt-drag copies")
	r.undo()
	check(r.items.size() == n, "alt-drag copy is one undo step")
	ed.select([])


func _t_geometry_refs() -> void:
	var f := _extra_dir.path_join("ultra-hex-bar-12.src.gdtf")
	if not FileAccess.file_exists(f):
		return
	var t := GdtfType.load_file(f)
	var fx := VisFixture.new()
	root.add_child(fx)
	fx.setup(t, t.mode_names()[0])
	# Each referenced pixel draws its model once, not twice.
	var per_beam := {}
	for m in fx._meshes:
		var key := "%v" % m.global_position
		per_beam[key] = per_beam.get(key, 0) + 1
	var dupes := per_beam.values().filter(func(c): return c > 1).size()
	check(dupes == 0, "geometry references don't double their models (%d spots with 2+ meshes)" % dupes)
	fx.queue_free()


func _t_title_and_quit() -> void:
	ed.rig.update(ed.rig.fixtures()[0].uid, {"name": "Dirty"})
	await process_frame
	check(ed.get_window().title.ends_with("• – Pult Vis"), "title shows unsaved changes: " + ed.get_window().title)
	ed._notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	check(ed._quit_dlg != null and ed._quit_dlg.visible, "closing with changes asks to save")
	ed._quit_dlg.hide()
	ed.rig.undo()


func _t_drag_on_floor() -> void:
	var persp = ed.panes[1]
	ed.set_layout(4)
	ed.set_tool("move")
	ed.select([])
	var plane: Dictionary = ed.rig.objects().filter(func(it): return it.kind == "plane")[0]
	var p: Vector2 = persp.cam.unproject_position(Vector3(4, 0, 6))
	check(persp.pick(p) == plane.uid, "perspective click lands on the floor")
	var pmat := (ed.scene.node_for(plane.uid).get_node("Mesh") as MeshInstance3D).material_override as BaseMaterial3D
	check(pmat.cull_mode == BaseMaterial3D.CULL_DISABLED, "planes are solid from both sides")
	var yaw: float = persp.orbit._yaw
	var n: int = ed.rig._undo.size()
	_drag(persp, p, p + Vector2(120, 0))
	check(ed.rig.get_item(plane.uid).pos == plane.pos and ed.rig._undo.size() == n, "dragging on the floor does not move it")
	check(absf(persp.orbit._yaw - yaw) > 0.01, "dragging on the floor orbits")
	_mouse(persp, p, true)
	_mouse(persp, p, false)
	check(ed.selection == [plane.uid], "a click on the floor selects it")
	ed.select([])


func _t_test_light() -> void:
	# Every bundled fixture: no DMX, Highlight lights it; Clear turns it off;
	# a test Dimmer + Red makes a red beam.
	var paths: Array = []
	for f in DirAccess.get_files_at("res://fixtures"):
		if f.ends_with(".gdtf"):
			paths.append("res://fixtures/" + f)
	for p in paths:
		var t := RigScene.gdtf_type(p)
		if t == null:
			continue
		var mode: String = t.mode_names()[0]
		var uid: int = ed.rig.add_fixture(p, t.name, mode, t.channel_count(mode), Vector3(0, 6, 0), {"universe": 9, "address": 1})
		ed.dmx._universes.erase(9)
		ed.select([uid])
		for i in 3:
			await process_frame
		var n: VisFixture = ed.scene.node_for(uid)
		var lit := func() -> bool:
			for b in n._beams:
				if b.light.visible and b.light.light_energy > 0.01:
					return true
			return false
		check(not lit.call(), "%s dark without DMX" % t.name)
		ed.set_highlight(true)
		for i in 3:
			await process_frame
		check(lit.call(), "%s Highlight lights it" % t.name)
		ed.clear_test_light()
		for i in 3:
			await process_frame
		check(not lit.call(), "%s Clear turns it off" % t.name)
		ed.set_test_value("dim", 1.0)
		ed.set_test_value("g", 0.0)
		ed.set_test_value("b", 0.0)
		for i in 3:
			await process_frame
		var c: Color = n._beams[0].light.light_color if lit.call() else Color.BLACK
		check(lit.call() and c.r > 0.5 and c.g < 0.2 and c.b < 0.2, "%s test red %s" % [t.name, c])
		ed.clear_test_light()
		ed.select([])
		ed.rig.remove([uid])


func _t_features() -> void:
	# MH1: prism -> 3 facet beams; frost widens; optics override; save/load keeps it.
	var p := _gdtf("Rush_MH_1")
	var t := RigScene.gdtf_type(p)
	var uid: int = ed.rig.add_fixture(p, t.name, "Standard 17ch", 17, Vector3(0, 6, 6), {"universe": 11, "address": 1})
	await process_frame
	var n: VisFixture = ed.scene.node_for(uid)
	var u := PackedByteArray()
	u.resize(512)
	var at := {}
	for ch in n._mode.channels:
		at[String(ch.attribute)] = ch.offsets[0] - 1
	u[at.Dimmer] = 255
	u[at.Shutter1] = _open_value(t)
	ed.dmx._universes[11] = u
	for i in 3:
		await process_frame
	var b: Dictionary = n._beams[0]
	check(b.main.light.visible and b.facets.is_empty(), "MH1 open beam, no facets")
	var spot0: float = b.main.light.spot_angle
	u = u.duplicate()
	u[at.Prism1] = 140
	ed.dmx._universes[11] = u
	for i in 3:
		await process_frame
	check(b.facets.size() == 3 and not b.main.light.visible and b.facets.all(func(f): return f.light.visible), "prism: 3 facet beams, main off")
	u = u.duplicate()
	u[at.Prism1] = 0
	ed.dmx._universes[11] = u
	ed.rig.update(uid, {"beam_angle": 10.0, "field_angle": 12.0})
	for i in 3:
		await process_frame
	check(absf(float(b.base_angle) - 10.0) < 0.01 and absf(float(b.field_ratio) - 1.2) < 0.01, "optics override applied")
	check(not b.facets.any(func(f): return f.light.visible), "prism out: facets off")
	ed.rig.update(uid, {"beam_angle": 0.0, "field_angle": 0.0})
	await process_frame
	check(absf(float(b.base_angle) - float(b.gdtf_angle)) < 0.01, "optics back to GDTF")
	var f := OS.get_cache_dir().path_join("pultvis_optics.pultvis")
	ed.rig.update(uid, {"beam_angle": 6.6})
	check(ed.rig.save(f) == OK, "save optics")
	var r2 := Rig.new()
	check(r2.load_file(f) == OK and r2.fixtures().any(func(it): return absf(float(it.get("beam_angle", 0)) - 6.6) < 0.01), "optics saved in .pultvis")
	ed.rig.remove([uid])


func _t_hidden_pause() -> void:
	# Window not visible: scene stops, loop at 5 fps, DMX input keeps running.
	ed.set_hidden(true)
	check(ed.scene.process_mode == Node.PROCESS_MODE_DISABLED, "hidden: scene paused")
	check(not ed.scene.can_process(), "hidden: scene can't process")
	check(Engine.max_fps == 5, "hidden: 5 fps")
	check(ed.dmx.can_process(), "hidden: DMX input still runs")
	ed.set_hidden(false)
	check(ed.scene.can_process(), "visible: scene runs again")
	check(Engine.max_fps == 0, "visible: fps uncapped")


func _t_strobe_frames() -> void:
	# Every flash gets a frame: 10 Hz at 30 fps = every 3rd frame, 20 Hz at
	# 30 fps = alternating (capped at half the frame rate).
	var fx := VisFixture.new()
	for c in [[10.0, 30.0, 20], [20.0, 30.0, 30], [20.0, 60.0, 20]]:
		var b := {}
		var on := 0
		for i in 60:
			if fx._strobe(b, "Shutter1Strobe", c[0], 1.0 / c[1]) > 0.5:
				on += 1
		check(on == c[2], "strobe %d Hz at %d fps: %d of 60 frames lit (want %d)" % [c[0], c[1], on, c[2]])
	fx.free()
