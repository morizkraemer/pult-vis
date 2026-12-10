class_name ArrangeDialog
extends PanelContainer
## Arrange pop-up for the current selection (fixtures and objects):
## Align, Distribute (range or width), Spacing, Circle / arc, Mirror (also as a
## copy) and Snap (hang under / stand on the object above / below).
## Like Array, the result shows live in every view while it is open; Apply
## keeps it as one undo step, Cancel / Esc puts everything back.

var ed
var _uids: Array = []
var _orig := {}          # uid -> {pos: Vector3, rot: Vector3, box: AABB}
var _items: Array = []   # rig dictionaries as they were at open
var _mode := "distribute"
var _axis := 0
var _by := "id"
var _reverse := false
var _v := {"align": "center", "value": 0.0, "from": 0.0, "to": 0.0, "step": 1.0, "anchor": "center",
	"radius": 3.0, "arc": 360.0, "start": 0.0, "face": true, "about": "center", "copy": false, "snap": "hang"}
var _applied := false
var _made: Array = []    # uids created by a mirror copy
var _fields_box: VBoxContainer
var _edits := {}         # key -> LineEdit (to refresh linked values)
var _title: Label
var _info: Label
var _axis_row: Control
var _mode_row: Control
var _order_row: Control
var _ok: Button

const AXES := ["X", "Y", "Z"]
const AXIS_HINT := ["X · left / right", "Y · height", "Z · depth"]


func _init(editor) -> void:
	ed = editor


func _ready() -> void:
	var st := UI.box(UI.BAR, UI.EDGE, 10, 18)
	st.content_margin_top = 18
	st.content_margin_bottom = 18
	st.shadow_color = Color(0, 0, 0, 0.6)
	st.shadow_size = 24
	add_theme_stylebox_override("panel", st)
	custom_minimum_size = Vector2(540, 0)
	var v := UI.vbox(10)
	add_child(v)
	var top := UI.hbox()
	_title = UI.label("Arrange", Color.WHITE, 15)
	top.add_child(_title)
	top.add_child(UI.spacer())
	top.add_child(UI.button("×", cancel, false, 40))
	v.add_child(top)
	_mode_row = _mode_seg()
	v.add_child(_mode_row)
	_axis_row = _row("Axis", UI.segmented([[0, AXIS_HINT[0]], [1, AXIS_HINT[1]], [2, AXIS_HINT[2]]], _axis, func(a):
		_axis = a
		_reset_range()
		_build_fields()
		_update()))
	v.add_child(_axis_row)
	var order := UI.hbox(6)
	order.add_child(UI.segmented([["id", "ID order"], ["pos", "Position"], ["pick", "Pick order"]], _by, func(b):
		_by = b
		_update()))
	var rev := UI.button("Reverse ⇄", Callable(), true, 110)
	rev.toggled.connect(func(on):
		_reverse = on
		_update())
	order.add_child(rev)
	_order_row = _row("Order", order)
	v.add_child(_order_row)
	v.add_child(HSeparator.new())
	_fields_box = UI.vbox(8)
	v.add_child(_fields_box)
	_info = UI.label("", UI.DIM, 12)
	_info.autowrap_mode = TextServer.AUTOWRAP_WORD
	v.add_child(_info)
	var bottom := UI.hbox(8)
	var hint := UI.label("Fields take +0.5, *2 or -5..5 too.", UI.DIM, 12)
	bottom.add_child(hint)
	bottom.add_child(UI.spacer())
	bottom.add_child(UI.button("Cancel", cancel, false, 90))
	_ok = UI.button("Apply", _apply, false, 110)
	_ok.add_theme_stylebox_override("normal", UI.box(UI.YELLOW))
	_ok.add_theme_stylebox_override("hover", UI.box(UI.YELLOW.lightened(0.1)))
	_ok.add_theme_color_override("font_color", Color("#111"))
	_ok.add_theme_color_override("font_hover_color", Color("#111"))
	bottom.add_child(_ok)
	v.add_child(bottom)
	hide()


func _mode_seg() -> HBoxContainer:
	return UI.segmented([["align", "Align"], ["distribute", "Distribute"], ["spacing", "Spacing"],
		["circle", "Circle"], ["mirror", "Mirror"], ["snap", "Snap"]], _mode, func(m):
		_mode = m
		_build_fields()
		_update())


func _row(label: String, c: Control) -> HBoxContainer:
	var h := UI.hbox(10)
	var l := UI.label(label, UI.DIM)
	l.custom_minimum_size = Vector2(70, 0)
	h.add_child(l)
	c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(c)
	return h


## mode: open on a given tab ("" = keep the last one).
func open(uids: Array, mode := "") -> void:
	if uids.is_empty():
		return
	if visible:
		cancel()
	_uids = uids.duplicate()
	_orig.clear()
	_items.clear()
	_applied = false
	_made.clear()
	if mode != "":
		_mode = mode
	var all_fx := true
	for u in _uids:
		var it: Dictionary = ed.rig.get_item(u)
		if it.is_empty():
			continue
		_items.append(it.duplicate(true))
		var p := Vector3(it.pos[0], it.pos[1], it.pos[2])
		var box: AABB
		if it.kind == "fixture":
			box = ed.scene.bounds([u])
		else:
			box = Arrange.object_aabb(it) if it.kind != "haze" else AABB(p - Vector3(it.size[0], it.size[1], it.size[2]) * 0.5, Vector3(it.size[0], it.size[1], it.size[2]))
		_orig[u] = {"pos": p, "rot": Vector3(it.rot[0], it.rot[1], it.rot[2]), "box": box}
		all_fx = all_fx and it.kind == "fixture"
	_by = "id" if all_fx else "pos"
	# Rows of fixtures are usually along X; pick the axis they already spread on.
	var pts: Array = _orig.values().map(func(o): return o.pos)
	var sx := Arrange.span(pts, 0)
	var sz := Arrange.span(pts, 2)
	_axis = 2 if sz.y - sz.x > sx.y - sx.x + 0.01 else 0
	_reset_range()
	var ids: Array = _items.filter(func(it): return it.kind == "fixture").map(func(it): return int(it.id))
	_title.text = "Arrange · %d selected%s" % [_items.size(), (" (%d–%d)" % [ids.min(), ids.max()]) if ids.size() > 1 else ""]
	_rebuild_header()
	_build_fields()
	show()
	_update()


func _rebuild_header() -> void:
	# Segmented buttons don't follow programmatic changes; rebuild the axis/order rows.
	var parent := _axis_row.get_parent()
	var i := _axis_row.get_index()
	parent.remove_child(_axis_row)
	_axis_row.queue_free()
	_axis_row = _row("Axis", UI.segmented([[0, AXIS_HINT[0]], [1, AXIS_HINT[1]], [2, AXIS_HINT[2]]], _axis, func(a):
		_axis = a
		_reset_range()
		_build_fields()
		_update()))
	parent.add_child(_axis_row)
	parent.move_child(_axis_row, i)
	var mi := _mode_row.get_index()
	parent.remove_child(_mode_row)
	_mode_row.queue_free()
	_mode_row = _mode_seg()
	parent.add_child(_mode_row)
	parent.move_child(_mode_row, mi)
	var seg: HBoxContainer = _order_row.get_child(1).get_child(0)
	for b in seg.get_children():
		b.set_pressed_no_signal(false)
	seg.get_child(["id", "pos", "pick"].find(_by)).set_pressed_no_signal(true)
	var rev: Button = _order_row.get_child(1).get_child(1)
	rev.set_pressed_no_signal(_reverse)


func _reset_range() -> void:
	var s := Arrange.span(_orig.values().map(func(o): return o.pos), _axis)
	_v.from = s.x
	_v.to = s.y
	_v.value = (s.x + s.y) * 0.5
	var n := _orig.size()
	if n > 1 and s.y - s.x > 0.001:
		_v.step = snappedf((s.y - s.x) / (n - 1), 0.01)
	if _v.from == _v.to and n > 1:
		# Stacked on one spot (e.g. just added): offer 1 m per fixture around it.
		_v.from = s.x - (n - 1) * 0.5
		_v.to = s.x + (n - 1) * 0.5
	_v.radius = maxf(snappedf((s.y - s.x) * 0.5, 0.1), 2.0)


func _center() -> Vector3:
	if _orig.is_empty():
		return Vector3.INF
	var lo := Vector3.INF
	var hi := -Vector3.INF
	for o in _orig.values():
		lo = lo.min(o.pos)
		hi = hi.max(o.pos)
	return (lo + hi) * 0.5


# ---------------------------------------------------------------- fields

func _num(label: String, key: String, fmt := "%.2f", label_w := 130) -> HBoxContainer:
	var h := UI.hbox(10)
	h.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var l := UI.label(label, UI.DIM)
	l.custom_minimum_size = Vector2(label_w, 0)
	h.add_child(l)
	var e := LineEdit.new()
	e.text = fmt % float(_v[key])
	e.select_all_on_focus = true
	e.custom_minimum_size = Vector2(0, 36)
	e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	e.add_theme_stylebox_override("normal", UI.box(UI.FIELD, UI.EDGE, 5))
	var apply := func(_t = null):
		var x = Arrange.eval_expr(e.text, float(_v[key]), 0, 1)
		if x == null:
			e.text = fmt % float(_v[key])
			return
		if absf(float(x) - float(_v[key])) < 0.00001:
			return
		_set_val(key, float(x))
	e.text_submitted.connect(apply)
	e.focus_exited.connect(apply)
	h.add_child(e)
	_edits[key] = [e, fmt]
	return h


func _set_val(key: String, x: float) -> void:
	_v[key] = x
	match key:
		"width":
			var c := (float(_v.from) + float(_v.to)) * 0.5
			var sgn := 1.0 if _v.to >= _v.from else -1.0
			_v.from = c - x * 0.5 * sgn
			_v.to = c + x * 0.5 * sgn
		"mid":
			var w := float(_v.to) - float(_v.from)
			_v.from = x - w * 0.5
			_v.to = x + w * 0.5
	_v.width = absf(float(_v.to) - float(_v.from))
	_v.mid = (float(_v.from) + float(_v.to)) * 0.5
	for k in _edits:
		var e: LineEdit = _edits[k][0]
		if is_instance_valid(e) and not e.has_focus() and _v.has(k):
			e.text = _edits[k][1] % float(_v[k])
	_update()


func _seg(label: String, key: String, options: Array) -> HBoxContainer:
	return _row(label, UI.segmented(options, _v[key], func(x):
		_v[key] = x
		_build_fields()
		_update()))


func _toggle(label: String, key: String) -> CheckBox:
	var c := CheckBox.new()
	c.text = label
	c.button_pressed = _v[key]
	c.focus_mode = Control.FOCUS_NONE
	c.toggled.connect(func(on):
		_v[key] = on
		_update())
	return c


func _build_fields() -> void:
	if _fields_box == null:
		return
	for c in _fields_box.get_children():
		_fields_box.remove_child(c)
		c.queue_free()
	_edits.clear()
	_v.width = absf(float(_v.to) - float(_v.from))
	_v.mid = (float(_v.from) + float(_v.to)) * 0.5
	var ax: String = AXES[_axis]
	_axis_row.visible = _mode != "circle" and _mode != "snap"
	_order_row.visible = _mode in ["distribute", "spacing", "circle"]
	match _mode:
		"align":
			_fields_box.add_child(_seg("To", "align", [["min", "Lowest " + ax], ["center", "Centre"], ["max", "Highest " + ax], ["value", "Value"]]))
			if _v.align == "value":
				_fields_box.add_child(_num(ax + " (m)", "value"))
		"distribute":
			var r := UI.hbox(8)
			r.add_child(_num("From " + ax, "from"))
			r.add_child(_num("to", "to", "%.2f", 70))
			_fields_box.add_child(r)
			var r2 := UI.hbox(8)
			r2.add_child(_num("or width", "width"))
			r2.add_child(_num("centred at", "mid", "%.2f", 70))
			_fields_box.add_child(r2)
		"spacing":
			_fields_box.add_child(_num("Step " + ax + " (m)", "step"))
			_fields_box.add_child(_seg("Keep", "anchor", [["first", "First in place"], ["center", "Centre"], ["last", "Last in place"]]))
		"circle":
			var r := UI.hbox(8)
			r.add_child(_num("Radius (m)", "radius"))
			r.add_child(_num("Arc (°)", "arc", "%.0f", 70))
			_fields_box.add_child(r)
			_fields_box.add_child(_num("Start (°)", "start", "%.0f"))
			_fields_box.add_child(_toggle("Turn to face the centre (Y rotation)", "face"))
		"mirror":
			_fields_box.add_child(_seg("Across", "about", [["center", "Selection centre"], ["zero", ax + " = 0"]]))
			_fields_box.add_child(_toggle("As a copy (next free IDs and addresses)", "copy"))
		"snap":
			_fields_box.add_child(_seg("Put", "snap", [["hang", "Hang under the box above"], ["stand", "Stand on the surface below"]]))
	_shrink.call_deferred()


func _shrink() -> void:
	size = Vector2.ZERO
	reset_size()
	if ed and ed.has_method("_place_overlays"):
		position.x = ed.size.x - size.x - 24


# ---------------------------------------------------------------- preview

func _undo_preview() -> void:
	if _applied:
		ed.rig.undo()
		_applied = false
	_made.clear()


func _ordered() -> Array:
	return Arrange.order(_items, _axis, _by, _reverse)


func _compute() -> Dictionary:
	# uid -> {pos: Vector3, rot: Vector3}
	var out := {}
	var its := _ordered()
	var pos: Array = its.map(func(it): return _orig[it.uid].pos)
	var res: Array = []
	match _mode:
		"align":
			res = Arrange.align(pos, _axis, _v.align, _v.value)
		"distribute":
			res = Arrange.distribute(pos, _axis, _v.from, _v.to)
		"spacing":
			res = Arrange.spacing(pos, _axis, _v.step, _v.anchor)
		"circle":
			var c := _center()
			var r := Arrange.circle(pos, c, _v.radius, _v.arc, _v.start)
			res = r[0]
			for i in its.size():
				var rot: Vector3 = _orig[its[i].uid].rot
				if _v.face:
					rot.y = r[1][i]
				out[its[i].uid] = {"pos": res[i], "rot": rot}
			return out
		"mirror":
			var about := 0.0
			if _v.about == "center":
				var s := Arrange.span(pos, _axis)
				about = (s.x + s.y) * 0.5
			for it in its:
				var p: Vector3 = _orig[it.uid].pos
				p[_axis] = Arrange.mirror_value(p[_axis], about)
				out[it.uid] = {"pos": p, "rot": Arrange.mirror_rot(_orig[it.uid].rot, _axis)}
			return out
		"snap":
			var surfaces: Array = []
			for it in ed.rig.items:
				if it.kind in ["plane", "box"] and not (it.uid in _uids):
					surfaces.append(Arrange.object_aabb(it))
			for it in its:
				var o: Dictionary = _orig[it.uid]
				var y = Arrange.snap_y(o.box, o.pos.y, surfaces, _v.snap)
				if y != null:
					out[it.uid] = {"pos": Vector3(o.pos.x, y, o.pos.z), "rot": o.rot}
			return out
	for i in its.size():
		out[its[i].uid] = {"pos": res[i], "rot": _orig[its[i].uid].rot}
	return out


func _update() -> void:
	if not visible:
		return
	_undo_preview()
	var res := _compute()
	ed.rig.begin()
	var targets := _uids
	if _mode == "mirror" and _v.copy:
		_made = ed.rig.duplicate_items(_uids)
		targets = _made
	for i in _uids.size():
		var u: int = _uids[i]
		if not res.has(u):
			continue
		var p: Vector3 = res[u].pos
		var r: Vector3 = res[u].rot
		var t: int = targets[i] if i < targets.size() else u
		ed.rig.update(t, {"pos": [p.x, p.y, p.z], "rot": [r.x, r.y, r.z]})
	ed.rig.end()
	_applied = true
	_info.text = _describe(res)


func _describe(res: Dictionary) -> String:
	var its := _ordered()
	var names: Array = its.map(func(it): return str(it.id) if it.kind == "fixture" else String(it.name))
	var seq := ""
	if names.size() <= 6:
		seq = " → ".join(names)
	else:
		seq = "%s → %s → … → %s" % [names[0], names[1], names[-1]]
	match _mode:
		"align":
			return "All %d to %s %s." % [its.size(), AXES[_axis], "%.2f m" % float(res.values()[0].pos[_axis]) if not res.is_empty() else ""]
		"distribute":
			var gap := 0.0 if its.size() < 2 else (float(_v.to) - float(_v.from)) / (its.size() - 1)
			return "%s from %s %.2f to %.2f m, %.2f m apart.\nOrder: %s" % [its.size(), AXES[_axis], _v.from, _v.to, absf(gap), seq]
		"spacing":
			var tot := absf(float(_v.step)) * (its.size() - 1)
			return "%.2f m apart, %.2f m from first to last.\nOrder: %s" % [absf(_v.step), tot, seq]
		"circle":
			return "Radius %.2f m around the selection centre.\nOrder: %s" % [_v.radius, seq]
		"mirror":
			return ("Mirrored copies of %d items." if _v.copy else "Mirrors %d items.") % its.size()
		"snap":
			var miss := its.size() - res.size()
			var t := "%d of %d moved." % [res.size(), its.size()]
			if miss > 0:
				t += "  %d have no %s above/below their centre." % [miss, "box or plane"]
			return t
	return ""


func cancel() -> void:
	_undo_preview()
	hide()


func _apply() -> void:
	var made := _made.duplicate()
	_applied = false
	_made.clear()
	hide()
	if not made.is_empty():
		ed.select(_uids + made)


## Placement number field that also takes expressions ("+0.5", "*2",
## "-5..5", "0..+1.5"); `on_text(String)` gets what was typed. Looks like
## UI.num_field.
static func expr_field(prefix: String, value, on_text: Callable, color := UI.DIM, fmt := "%.2f") -> LineEdit:
	var e := UI.num_field(prefix, value, func(_v): pass, color, fmt)
	# Replace num_field's float-only apply with one that passes the text on.
	for c in e.text_submitted.get_connections():
		e.text_submitted.disconnect(c.callable)
	for c in e.focus_exited.get_connections():
		e.focus_exited.disconnect(c.callable)
	e.placeholder_text = "mixed"
	e.tooltip_text = "%s: a value, +0.5 / +-0.5 to add, *2 to scale, -5..5 to spread across the selection (ID order), 0..+1 for a step" % prefix
	var orig := e.text
	var apply := func(_t = null):
		var t := e.text.strip_edges()
		if t != orig and t != "":
			orig = t
			on_text.call(t)
	e.text_submitted.connect(apply)
	e.focus_exited.connect(apply)
	return e
