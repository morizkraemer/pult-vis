class_name LibraryPopover
extends PanelContainer
## "+ Add" pop-over: Fixtures (GDTF files from the bundled folder, Pult's
## library, imported files) and Objects (plane, box, haze box). Drag an entry
## into a view, or tap it and then tap a spot.

var ed
var _tab := "fixtures"
var _search: LineEdit
var _list: VBoxContainer
var _mode_btn: OptionButton
var _qty: SpinBox
var _first_id: SpinBox
var _chosen := ""          # gdtf path
var _entries: Array = []   # {path, name, source}
var _import_dlg: FileDialog
var _body: VBoxContainer


func _init(editor) -> void:
	ed = editor


static func search_dirs() -> Array:
	var home := OS.get_environment("HOME")
	if home == "":
		home = OS.get_environment("USERPROFILE")
	return [
		["res://fixtures", "Pult Vis"],
		[ProjectSettings.globalize_path("user://library"), "Imported"],
		[home.path_join("Documents/CODE/pult/library/types"), "Pult library"],
		[home.path_join("Documents/CODE/pult/fixtures"), "Pult library"],
	]


static func scan() -> Array:
	var out: Array = []
	var seen := {}
	for d in search_dirs():
		var stack: Array = [d[0]]
		while not stack.is_empty():
			var dir: String = stack.pop_back()
			if not DirAccess.dir_exists_absolute(dir):
				continue
			for f in DirAccess.get_files_at(dir):
				if f.get_extension().to_lower() != "gdtf":
					continue
				var name := display_name(dir.path_join(f))
				if seen.has(name.to_lower()):
					continue
				seen[name.to_lower()] = true
				out.append({"path": dir.path_join(f), "name": name, "source": d[1]})
			for sub in DirAccess.get_directories_at(dir):
				stack.append(dir.path_join(sub))
	out.sort_custom(func(a, b): return a.name.naturalnocasecmp_to(b.name) < 0)
	return out


static func display_name(path: String) -> String:
	var f := path.get_file().get_basename()
	if f.ends_with(".src"):
		# Pult library: types/<manufacturer>/<name>.src.gdtf
		var man := path.get_base_dir().get_file().capitalize()
		return "%s %s" % [man, f.trim_suffix(".src").replace("-", " ").capitalize()]
	return f.replace("@", " ").replace("_", " ")


func _ready() -> void:
	var st := UI.box(Color("#1f2329"), Color("#4a505a"), 10, 10)
	st.content_margin_top = 10
	st.content_margin_bottom = 10
	st.shadow_color = Color(0, 0, 0, 0.6)
	st.shadow_size = 18
	add_theme_stylebox_override("panel", st)
	custom_minimum_size = Vector2(340, 0)
	_body = UI.vbox(8)
	add_child(_body)
	var top := UI.hbox(6)
	top.add_child(UI.segmented([["fixtures", "Fixtures"], ["objects", "Objects"]], _tab, func(v):
		_tab = v
		_rebuild()))
	top.get_child(0).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(UI.button("×", func(): hide(), false, 40))
	_body.add_child(top)
	_search = LineEdit.new()
	_search.placeholder_text = "Search fixtures"
	_search.custom_minimum_size = Vector2(0, 36)
	_search.text_changed.connect(func(_t): _rebuild_list())
	_body.add_child(_search)
	var sc := ScrollContainer.new()
	sc.custom_minimum_size = Vector2(0, 300)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_list = UI.vbox(4)
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.add_child(_list)
	_body.add_child(sc)
	var opts := UI.hbox(6)
	opts.add_child(UI.label("Mode", UI.DIM))
	_mode_btn = OptionButton.new()
	_mode_btn.custom_minimum_size = Vector2(110, 36)
	_mode_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mode_btn.focus_mode = Control.FOCUS_NONE
	opts.add_child(_mode_btn)
	opts.add_child(UI.label("Qty", UI.DIM))
	_qty = SpinBox.new()
	_qty.min_value = 1
	_qty.max_value = 64
	_qty.value = 1
	opts.add_child(_qty)
	opts.add_child(UI.label("ID", UI.DIM))
	_first_id = SpinBox.new()
	_first_id.min_value = 1
	_first_id.max_value = 99999
	opts.add_child(_first_id)
	opts.name = "FixtureOpts"
	_body.add_child(opts)
	var imp := UI.button("Import .gdtf file…", _open_import)
	imp.name = "Import"
	_body.add_child(imp)
	var hint := UI.label("Drag into a view, or tap an entry and then tap a spot.", UI.DIM, 12)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD
	_body.add_child(hint)
	_import_dlg = FileDialog.new()
	_import_dlg.access = FileDialog.ACCESS_FILESYSTEM
	_import_dlg.file_mode = FileDialog.FILE_MODE_OPEN_FILES
	_import_dlg.filters = PackedStringArray(["*.gdtf ; GDTF fixture types"])
	_import_dlg.use_native_dialog = true
	_import_dlg.files_selected.connect(_import_files)
	add_child(_import_dlg)
	visibility_changed.connect(func():
		if visible:
			_entries = scan()
			_first_id.value = ed.rig.next_free_id()
			_rebuild())


func _rebuild() -> void:
	_search.visible = _tab == "fixtures"
	_body.get_node("FixtureOpts").visible = _tab == "fixtures"
	_body.get_node("Import").visible = _tab == "fixtures"
	_rebuild_list()


func _row(text: String, sub: String, data: Dictionary, chosen: bool) -> Control:
	var b := Button.new()
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.text = text + ("   · " + sub if sub != "" else "")
	b.custom_minimum_size = Vector2(0, 38)
	b.focus_mode = Control.FOCUS_NONE
	b.clip_text = true
	b.add_theme_stylebox_override("normal", UI.box(Color("#2a2e35"), UI.YELLOW if chosen else Color(0, 0, 0, 0)))
	b.set_drag_forwarding(func(_p):
		var d := _pending(data)
		var prev := UI.label("  + " + d.label, UI.YELLOW)
		set_drag_preview(prev)
		return {"library": d}, Callable(), Callable())
	b.pressed.connect(func(): _pick(data))
	return b


func _rebuild_list() -> void:
	for c in _list.get_children():
		c.queue_free()
	if _tab == "objects":
		for o in [["plane", "Plane", "floor, wall or screen"], ["box", "Box", "riser, deck, set piece"], ["haze", "Haze box", "haze only inside it"]]:
			_list.add_child(_row(o[1], o[2], {"kind": o[0]}, false))
		_list.add_child(UI.caps("Truss"))
		for t in [["F34", "straight", 3.0], ["F34", "straight", 2.0], ["F34", "straight", 1.0], ["F34", "straight", 0.5],
				["F44", "straight", 3.0], ["F33", "straight", 3.0], ["F32", "straight", 3.0],
				["F34", "corner", 0.0], ["F44", "corner", 0.0], ["F34", "tower", 4.0]]:
			var d := {"kind": "truss", "style": t[0], "piece": t[1], "length": t[2]}
			_list.add_child(_row(truss_label(d), String(Truss.STYLES[t[0]].label).get_slice("(", 1).trim_suffix(")"), d, false))
		var later := UI.label("Decks and models later. Select fixtures + a truss, then Hang.", UI.DIM, 12)
		later.autowrap_mode = TextServer.AUTOWRAP_WORD
		_list.add_child(later)
		return
	var used := {}
	for it in ed.rig.fixtures():
		used[it.gdtf.get_file()] = used.get(it.gdtf.get_file(), 0) + 1
	var q := _search.text.strip_edges().to_lower().replace(" ", "")
	if q == "" and not used.is_empty():
		_list.add_child(UI.caps("In this rig"))
		for e in _entries:
			if used.has(e.path.get_file()):
				_list.add_child(_row(e.name, "×%d" % used[e.path.get_file()], {"kind": "fixture", "path": e.path, "name": e.name}, e.path == _chosen))
		_list.add_child(UI.caps("All"))
	for e in _entries:
		if q != "" and not (q in e.name.to_lower().replace(" ", "")):
			continue
		_list.add_child(_row(e.name, e.source, {"kind": "fixture", "path": e.path, "name": e.name}, e.path == _chosen))


func _pick(data: Dictionary) -> void:
	if data.kind == "fixture" and _chosen != data.path:
		_chosen = data.path
		var t := RigScene.gdtf_type(data.path)
		_mode_btn.clear()
		if t:
			for m in t.mode_names():
				_mode_btn.add_item("%s (%d ch)" % [m, t.channel_count(m)])
				_mode_btn.set_item_metadata(_mode_btn.item_count - 1, m)
		_rebuild_list()
		return  # first tap chooses (mode, qty); second tap arms placement
	ed.pending_add = _pending(data)
	hide()


func _pending(data: Dictionary) -> Dictionary:
	if data.kind == "truss":
		var d: Dictionary = data.duplicate()
		d.label = truss_label(data)
		return d
	if data.kind != "fixture":
		return {"kind": data.kind, "label": {"plane": "Plane", "box": "Box", "haze": "Haze box"}[data.kind]}
	var t := RigScene.gdtf_type(data.path)
	var mode := ""
	if data.path == _chosen and _mode_btn.selected >= 0:
		mode = _mode_btn.get_item_metadata(_mode_btn.selected)
	elif t:
		mode = t.mode_names()[0]
	var n := int(_qty.value) if data.path == _chosen else 1
	return {"kind": "fixture", "gdtf": data.path, "type": t.name if t else data.name, "mode": mode,
		"channels": t.channel_count(mode) if t else 1, "qty": n, "first_id": int(_first_id.value),
		"label": "%s%s" % [("%d × " % n) if n > 1 else "", data.name]}


static func truss_label(d: Dictionary) -> String:
	match String(d.get("piece", "straight")):
		"corner":
			return "%s corner block" % d.style
		"tower":
			return "%s tower %s m" % [d.style, _m(float(d.length))]
	return "%s truss %s m" % [d.style, _m(float(d.length))]


static func _m(v: float) -> String:
	return ("%.0f" % v) if is_equal_approx(v, roundf(v)) else ("%.2f" % v).rstrip("0")


func _open_import() -> void:
	_import_dlg.popup_centered_ratio(0.6)


func _import_files(paths: PackedStringArray) -> void:
	var dir := ProjectSettings.globalize_path("user://library")
	DirAccess.make_dir_recursive_absolute(dir)
	for p in paths:
		DirAccess.copy_absolute(p, dir.path_join(p.get_file()))
	_entries = scan()
	_rebuild_list()
