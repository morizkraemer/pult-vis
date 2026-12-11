class_name LibraryPopover
extends PanelContainer
## "+ Add" pop-over: Fixtures (GDTF files from the bundled folder, Pult's
## library, imported files, or GDTF Share) and Objects (plane, box, haze box).
## Drag an entry into a view, or tap it and then tap a spot. A GDTF Share entry
## downloads on the first tap and then behaves like a local one.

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
var _source := "local"     # "local" | "share"
var _src_bar: Control
var _share: GdtfShare
var _share_box: VBoxContainer  # login form / account line
var _status: Label
var _credit: Control


func _init(editor) -> void:
	ed = editor


static func search_dirs() -> Array:
	var home := OS.get_environment("HOME")
	if home == "":
		home = OS.get_environment("USERPROFILE")
	return [
		["res://fixtures", "Pult Vis"],
		[ProjectSettings.globalize_path("user://library/gdtf-share"), "GDTF Share"],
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
	# GDTF Share downloads: Manufacturer@Fixture@r<rid>.gdtf
	var re := RegEx.create_from_string("@r\\d+$")
	f = re.sub(f, "")
	return f.replace("@", " ").replace("_", " ")


func _ready() -> void:
	var st := UI.box(Color("#1f2329"), Color("#4a505a"), 10, 10)
	st.content_margin_top = 10
	st.content_margin_bottom = 10
	st.shadow_color = Color(0, 0, 0, 0.6)
	st.shadow_size = 18
	add_theme_stylebox_override("panel", st)
	custom_minimum_size = Vector2(380, 0)
	_body = UI.vbox(8)
	add_child(_body)
	_share = GdtfShare.new()
	add_child(_share)
	_share.list_changed.connect(func(): if visible and _source == "share": _rebuild())
	_share.downloaded.connect(_on_downloaded)
	var top := UI.hbox(6)
	top.add_child(UI.segmented([["fixtures", "Fixtures"], ["objects", "Objects"]], _tab, func(v):
		_tab = v
		_rebuild()))
	top.get_child(0).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(UI.button("×", func(): hide(), false, 40))
	_body.add_child(top)
	_src_bar = UI.segmented([["local", "On this computer"], ["share", "GDTF Share"]], _source, func(v):
		_source = v
		if v == "share":
			_share.refresh()
		_rebuild())
	_body.add_child(_src_bar)
	_share_box = UI.vbox(6)
	_body.add_child(_share_box)
	_search = LineEdit.new()
	_search.placeholder_text = "Search fixtures"
	_search.custom_minimum_size = Vector2(0, 36)
	_search.text_changed.connect(func(_t): _rebuild_list())
	_body.add_child(_search)
	var sc := ScrollContainer.new()
	sc.custom_minimum_size = Vector2(0, 320)
	sc.name = "Scroll"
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
	_mode_btn.clip_text = true
	_mode_btn.fit_to_longest_item = false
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
	# Place the chosen fixture type (Moriz: a second tap on the list was not obvious).
	var acts := UI.hbox(6)
	acts.name = "PlaceActs"
	var place := UI.button("Place in view…", func(): _place_chosen(false))
	place.add_theme_stylebox_override("normal", UI.box(UI.YELLOW))
	place.add_theme_stylebox_override("hover", UI.box(UI.YELLOW.lightened(0.1)))
	place.add_theme_color_override("font_color", Color("#111"))
	place.add_theme_color_override("font_hover_color", Color("#111"))
	place.tooltip_text = "Then tap a spot in any view (or drag the entry into a view)"
	place.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	acts.add_child(place)
	var now := UI.button("Add at centre", func(): _place_chosen(true))
	now.tooltip_text = "Adds them in a row at 6 m above the centre, selected, ready for Arrange (A)"
	now.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	acts.add_child(now)
	_body.add_child(acts)
	var imp := UI.button("Import .gdtf file…", _open_import)
	imp.name = "Import"
	_body.add_child(imp)
	_status = UI.label("", UI.DIM, 12)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD
	_body.add_child(_status)
	var foot := UI.hbox(6)
	var hint := UI.label("Drag into a view, or choose an entry, set mode and qty, then Place.", UI.DIM, 12)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	foot.add_child(hint)
	_credit = UI.label("Powered by GDTF", UI.DIM, 11)
	_credit.tooltip_text = "Fixture types from gdtf-share.com"
	foot.add_child(_credit)
	_body.add_child(foot)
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
	var fx := _tab == "fixtures"
	var share := fx and _source == "share"
	_src_bar.visible = fx
	_search.visible = fx and (not share or _share.has_account())
	_search.placeholder_text = "Search GDTF Share (manufacturer, name)" if share else "Search fixtures"
	_body.get_node("FixtureOpts").visible = fx and (not share or _chosen != "")
	_body.get_node("PlaceActs").visible = fx and _chosen != ""
	_body.get_node("Import").visible = fx and not share
	_credit.visible = share
	_body.get_node("Scroll").visible = not share or _share.has_account()
	_rebuild_share_box(share)
	_rebuild_status(share)
	_rebuild_list()
	_shrink.call_deferred()


## Fit the pop-over to its content again (a PanelContainer only ever grows).
func _shrink() -> void:
	await get_tree().process_frame  # freed rows are gone by now
	reset_size()


func _rebuild_share_box(share: bool) -> void:
	for c in _share_box.get_children():
		c.queue_free()
	_share_box.visible = share
	if not share:
		return
	if not _share.has_account():
		var t := UI.label("Log in with your own GDTF Share account (free at gdtf-share.com). It is stored on this computer only.", UI.DIM, 12)
		t.autowrap_mode = TextServer.AUTOWRAP_WORD
		_share_box.add_child(t)
		var u := LineEdit.new()
		u.placeholder_text = "User name"
		u.custom_minimum_size = Vector2(0, 36)
		u.name = "User"
		_share_box.add_child(u)
		var p := LineEdit.new()
		p.placeholder_text = "Password"
		p.secret = true
		p.custom_minimum_size = Vector2(0, 36)
		p.name = "Password"
		_share_box.add_child(p)
		var go := func(_x = null):
			if u.text.strip_edges() != "" and p.text != "":
				_share.sign_in(u.text, p.text)
		p.text_submitted.connect(go)
		var row := UI.hbox(6)
		var b := UI.button("Log in" if _share.busy != "login" else "Logging in…", go)
		b.disabled = _share.busy != ""
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(b)
		row.add_child(UI.button("Create account", func(): OS.shell_open("https://gdtf-share.com/"), false, 0))
		_share_box.add_child(row)
		return
	var row := UI.hbox(6)
	var who := UI.label(_share.user, UI.TEXT, 12)
	who.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	who.clip_text = true
	row.add_child(who)
	var rb := UI.button("Refresh", func(): _share.refresh(true), false, 0)
	rb.custom_minimum_size.y = 32
	rb.disabled = _share.busy != ""
	row.add_child(rb)
	var lo := UI.button("Log out", func(): _share.log_out(), false, 0)
	lo.custom_minimum_size.y = 32
	row.add_child(lo)
	_share_box.add_child(row)


func _rebuild_status(share: bool) -> void:
	var t := ""
	var col := UI.DIM
	if share:
		match _share.busy:
			"login": t = "Logging in…"
			"list": t = "Loading the fixture list…"
			"download": t = "Downloading…"
		if t == "" and _share.error != "":
			t = _share.error
			col = UI.RED
		elif t == "" and _share.has_account():
			var n := _share.usable_items().size()
			if _share.fetched_at > 0 and n > 0:
				var age := int((GdtfShare.now() - _share.fetched_at) / 60.0)
				t = "%d fixture types · list %s" % [n, "just loaded" if age < 1 else ("%d min old" % age if age < 120 else "%d h old" % (age / 60))]
	_status.text = t
	_status.add_theme_color_override("font_color", col)
	_status.visible = t != ""


func _row(text: String, sub: String, data: Dictionary, chosen: bool, thumb: Texture2D = null, chip := "", chip_col := UI.DIM, show_thumb := false) -> Control:
	var b := Button.new()
	b.custom_minimum_size = Vector2(0, 46 if show_thumb else 38)
	b.focus_mode = Control.FOCUS_NONE
	b.clip_contents = true
	b.add_theme_stylebox_override("normal", UI.box(Color("#2a2e35"), UI.YELLOW if chosen else Color(0, 0, 0, 0)))
	var h := UI.hbox(8)
	h.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	h.offset_left = 6
	h.offset_right = -8
	h.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(h)
	if show_thumb:
		var tf := UI.panel(Color("#16191d"), Color(0, 0, 0, 0), 4)
		tf.custom_minimum_size = Vector2(36, 36)
		tf.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		tf.mouse_filter = Control.MOUSE_FILTER_IGNORE
		if thumb:
			var tr := TextureRect.new()
			tr.texture = thumb
			tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			tr.custom_minimum_size = Vector2(36, 36)
			tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
			tf.add_child(tr)
		h.add_child(tf)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 0)
	v.alignment = BoxContainer.ALIGNMENT_CENTER
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var t := UI.label(text, UI.TEXT, 13)
	t.clip_text = true
	t.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v.add_child(t)
	if sub != "":
		var sl := UI.label(sub, UI.DIM, 11)
		sl.clip_text = true
		sl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		sl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		v.add_child(sl)
	h.add_child(v)
	if chip != "":
		var c := UI.panel(Color(chip_col, 0.18), Color(chip_col, 0.6), 4, 4)
		c.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		c.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var cl := UI.label(chip, chip_col, 10)
		cl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		c.add_child(cl)
		h.add_child(c)
	b.set_drag_forwarding(func(_p):
		if data.kind == "share":
			return null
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
	if _source == "share":
		_rebuild_share_list()
		return
	if q == "" and not used.is_empty():
		_list.add_child(UI.caps("In this rig"))
		for e in _entries:
			if used.has(e.path.get_file()):
				_list.add_child(_row(e.name, "×%d in rig · %s" % [used[e.path.get_file()], e.source], {"kind": "fixture", "path": e.path, "name": e.name}, e.path == _chosen, GdtfShare.thumbnail(e.path), "", UI.DIM, true))
		_list.add_child(UI.caps("All"))
	for e in _entries:
		if q != "" and not (q in e.name.to_lower().replace(" ", "")):
			continue
		_list.add_child(_row(e.name, e.source, {"kind": "fixture", "path": e.path, "name": e.name}, e.path == _chosen, GdtfShare.thumbnail(e.path), "", UI.DIM, true))


const SHARE_ROWS := 150

func _rebuild_share_list() -> void:
	if not _share.has_account():
		return
	var all := _share.usable_items()
	if all.is_empty():
		if _share.busy == "":
			var l := UI.label("No list yet. Tap Refresh." if _share.error == "" else "", UI.DIM, 12)
			_list.add_child(l)
		return
	var q := _search.text.strip_edges()
	var hits := GdtfShare.search(all, q, 0)
	if hits.is_empty():
		_list.add_child(UI.label("Nothing found for \"%s\"." % q, UI.DIM, 12))
		return
	for it in hits.slice(0, SHARE_ROWS):
		var path := GdtfShare.local_path(it)
		var modes: Array = it.modes
		var sub := ""
		if modes.size() == 1:
			sub = "%s (%d ch)" % [modes[0].name, modes[0].channels]
		elif modes.size() > 1:
			var chs: Array = []
			for m in modes:
				if not chs.has(m.channels):
					chs.append(m.channels)
			chs.sort()
			sub = "%d modes · %s ch" % [modes.size(), "/".join(chs.map(func(c): return str(c)))]
		if it.revision != "":
			sub += " · " + it.revision
		if _share.downloading == it.rid:
			sub = "Downloading…"
		elif path != "":
			sub = "✓ downloaded · " + sub
		var chip := "Manuf." if it.by_manufacturer else "User"
		var col := UI.GREEN if it.by_manufacturer else UI.DIM
		var data := {"kind": "share", "item": it, "path": path, "name": "%s %s" % [it.manufacturer, it.fixture]}
		_list.add_child(_row("%s  %s" % [it.manufacturer, it.fixture], sub, data, path != "" and path == _chosen,
			GdtfShare.thumbnail(path) if path != "" else null, chip, col, true))
	if hits.size() > SHARE_ROWS:
		_list.add_child(UI.label("%d more. Type to narrow the search." % (hits.size() - SHARE_ROWS), UI.DIM, 12))


func _pick(data: Dictionary) -> void:
	if data.kind == "share":
		if data.path == "":
			_share.download(data.item)
			return
		data = {"kind": "fixture", "path": data.path, "name": data.name}
	if data.kind == "fixture" and _chosen != data.path:
		_chosen = data.path
		var t := RigScene.gdtf_type(data.path)
		_mode_btn.clear()
		if t:
			for m in t.mode_names():
				_mode_btn.add_item("%s (%d ch)" % [m, t.channel_count(m)])
				_mode_btn.set_item_metadata(_mode_btn.item_count - 1, m)
		_rebuild()
		return  # first tap chooses (mode, qty); second tap arms placement
	ed.pending_add = _pending(data)
	hide()


func _place_chosen(now: bool) -> void:
	if _chosen == "":
		return
	var d := _pending({"kind": "fixture", "path": _chosen, "name": display_name(_chosen)})
	ed.pending_add = d
	hide()
	if now:
		var n := int(d.get("qty", 1))
		ed.place_pending(Vector3(-(n - 1) * 0.5, 6.0, 0.0), ed.panes[0])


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
	elif t and t.modes.size() > 0:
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


func _on_downloaded(path: String, err: String) -> void:
	if err != "" or path == "":
		_rebuild()
		return
	_entries = scan()
	_chosen = ""
	_pick({"kind": "fixture", "path": path, "name": display_name(path)})
