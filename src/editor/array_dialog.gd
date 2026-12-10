class_name ArrayDialog
extends PanelContainer
## Array pop-up: copies of the selection in a line, grid or circle, with the
## next free IDs and addresses. The copies show live in every view while the
## pop-up is open (Cancel removes them).

var ed
var _uids: Array = []
var _pattern := "line"
var _vals := {"copies": 2, "sx": 2.0, "sy": 0.0, "sz": 0.0, "rot": 0.0, "cols": 3, "rows": 2, "radius": 3.0, "arc": 360.0}
var _preview: Array = []
var _undo_mark := -1
var _fields: VBoxContainer
var _title: Label
var _info: Label
var _ok: Button


func _init(editor) -> void:
	ed = editor


func _ready() -> void:
	var st := UI.box(UI.BAR, UI.EDGE, 10, 18)
	st.content_margin_top = 18
	st.content_margin_bottom = 18
	st.shadow_color = Color(0, 0, 0, 0.6)
	st.shadow_size = 24
	add_theme_stylebox_override("panel", st)
	custom_minimum_size = Vector2(500, 0)
	var v := UI.vbox(12)
	add_child(v)
	var top := UI.hbox()
	_title = UI.label("Array", Color.WHITE, 15)
	top.add_child(_title)
	top.add_child(UI.spacer())
	top.add_child(UI.button("×", cancel, false, 40))
	v.add_child(top)
	v.add_child(UI.segmented([["line", "Line"], ["grid", "Grid"], ["circle", "Circle / arc"]], _pattern, func(p):
		_pattern = p
		_build_fields()
		_update()))
	_fields = UI.vbox(8)
	v.add_child(_fields)
	_info = UI.label("", UI.DIM, 12)
	_info.autowrap_mode = TextServer.AUTOWRAP_WORD
	v.add_child(_info)
	var hint := UI.label("Ctrl/⌘+D = one copy in place with the next free IDs and addresses. Alt-drag a selection = copy while moving.", UI.DIM, 12)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD
	v.add_child(hint)
	var bottom := UI.hbox(8)
	bottom.add_child(UI.spacer())
	bottom.add_child(UI.button("Cancel", cancel, false, 90))
	_ok = UI.button("Create", _create, false, 110)
	_ok.add_theme_stylebox_override("normal", UI.box(UI.YELLOW))
	_ok.add_theme_stylebox_override("hover", UI.box(UI.YELLOW.lightened(0.1)))
	_ok.add_theme_color_override("font_color", Color("#111"))
	_ok.add_theme_color_override("font_hover_color", Color("#111"))
	bottom.add_child(_ok)
	v.add_child(bottom)
	hide()


func open(uids: Array) -> void:
	if uids.is_empty():
		return
	_uids = uids.duplicate()
	_preview.clear()
	var ids: Array = []
	for u in _uids:
		var it: Dictionary = ed.rig.get_item(u)
		if it.kind == "fixture":
			ids.append(int(it.id))
	_title.text = "Array · %d selected%s" % [_uids.size(), (" (%d–%d)" % [ids.min(), ids.max()]) if ids.size() > 0 else ""]
	_build_fields()
	show()
	_update()


func _field(label: String, key: String, is_int := false) -> Control:
	var h := UI.hbox(10)
	var l := UI.label(label, UI.DIM)
	l.custom_minimum_size = Vector2(130, 0)
	h.add_child(l)
	var sb := SpinBox.new()
	sb.min_value = 1 if is_int else -100
	sb.max_value = 200 if is_int else 360
	sb.step = 1 if is_int else 0.1
	sb.value = _vals[key]
	sb.custom_minimum_size = Vector2(0, 36)
	sb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sb.value_changed.connect(func(x):
		_vals[key] = x
		_update())
	h.add_child(sb)
	return h


func _build_fields() -> void:
	for c in _fields.get_children():
		c.queue_free()
	match _pattern:
		"line":
			_fields.add_child(_field("Copies", "copies", true))
			_fields.add_child(_field("Step X (m)", "sx"))
			_fields.add_child(_field("Step Y (m)", "sy"))
			_fields.add_child(_field("Step Z (m)", "sz"))
			_fields.add_child(_field("Rotation step (°)", "rot"))
		"grid":
			_fields.add_child(_field("Columns (X)", "cols", true))
			_fields.add_child(_field("Rows (Z)", "rows", true))
			_fields.add_child(_field("Step X (m)", "sx"))
			_fields.add_child(_field("Step Z (m)", "sz"))
		"circle":
			_fields.add_child(_field("Copies", "copies", true))
			_fields.add_child(_field("Radius (m)", "radius"))
			_fields.add_child(_field("Arc (°)", "arc"))


func _undo_preview() -> void:
	if _preview.is_empty():
		return
	# Undo only when the preview is still the newest step; after another edit
	# (or the user's own Ctrl+Z) an undo would take back the wrong thing.
	var alive: Array = _preview.filter(func(u): return not ed.rig.get_item(u).is_empty())
	if alive.size() == _preview.size() and ed.rig._undo.size() == _undo_mark:
		ed.rig.undo()
		ed.rig._redo.clear()
	elif not alive.is_empty():
		ed.rig.remove(alive)
	_preview.clear()


func _update() -> void:
	if not visible:
		return
	_undo_preview()
	var opts := {"pattern": _pattern, "copies": int(_vals.copies), "step": Vector3(_vals.sx, _vals.sy, _vals.sz),
		"rot_step": Vector3(0, _vals.rot, 0), "cols": int(_vals.cols), "rows": int(_vals.rows),
		"radius": _vals.radius, "arc_deg": _vals.arc}
	_uids = _uids.filter(func(u): return not ed.rig.get_item(u).is_empty())
	if _uids.is_empty():
		hide()
		return
	_preview = ed.rig.array_items(_uids, opts)
	_undo_mark = ed.rig._undo.size()
	var fx: Array = _preview.filter(func(u): return ed.rig.get_item(u).kind == "fixture")
	var txt := "Makes %d copies." % _preview.size()
	if fx.size() > 0:
		var a: Dictionary = ed.rig.get_item(fx[0])
		var b: Dictionary = ed.rig.get_item(fx[-1])
		txt = "Makes %d copies: IDs %d–%d, addresses %d.%03d … %d.%03d (next free)." % [_preview.size(), a.id, b.id, a.universe, a.address, b.universe, b.address]
	var bad: int = _preview.filter(func(u): return ed.rig.conflicts().has(u)).size()
	if bad > 0:
		txt += "  %d don't fit in their universe." % bad
	_info.text = txt
	_ok.text = "Create %d" % _preview.size()


func cancel() -> void:
	_undo_preview()
	hide()


func _create() -> void:
	var made := _preview.duplicate()
	_preview.clear()
	hide()
	ed.select(_uids + made)
