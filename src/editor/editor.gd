class_name Editor
extends Control
## Pult Vis editor (mockup v2): top bar, one side panel (rig list + selection),
## 1/2/4 views, + Add library pop-over, Array pop-up, patch sheet, Live mode.

const SETTINGS := "user://settings.json"

var world := World3D.new()
var solid_env: Environment
var rig := Rig.new()
var dmx: DmxInput
var scene: RigScene

var selection: Array = []
var tool := "move"           # select | move | rotate | scale
var snap := true
var live := false
var pending_add = null       # Dictionary from the library, or null
var layout := 4

var panes: Array = []
var _maxed: ViewPane = null
var _top: PanelContainer
var _side: PanelContainer
var _views: GridContainer
var _tree: Tree
var _sel_box: VBoxContainer
var _live_lbl: Label
var _count_lbl: Label
var _filter: LineEdit
var _dmx_lbl: Label
var _haze: HSlider
var _quality: OptionButton
var _tool_btns := {}
var _layout_btns := {}
var _library: LibraryPopover
var _array: ArrayDialog
var _arrange: ArrangeDialog
var _sheet: PatchSheet
var _live_bar: Control
var _live_hud: Label
var _file_dlg: FileDialog
var _toast: Label
var _sel_dirty := true
var _list_dirty := true
var _tick := 0.0
var _syncing_tree := false
var _cams := {}   # live camera presets
var highlight := false   # H: selected fixtures full open white (MA3 Highlight)
var test_vals := {}      # uid -> TestLight params set from the panel (not saved)


func _ready() -> void:
	theme = UI.make_theme()
	# Click a field = its whole text is selected, so typing replaces it
	# (Moriz, 11 Dec). Every LineEdit, also inside SpinBoxes and dialogs.
	get_viewport().gui_focus_changed.connect(_on_gui_focus)
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.color = UI.BG
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)
	_make_solid_env()
	# All 3D lives in one World3D; the views are SubViewports onto it.
	var holder := SubViewport.new()
	holder.world_3d = world
	holder.size = Vector2i(4, 4)
	holder.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(holder)
	dmx = DmxInput.new()
	add_child(dmx)
	scene = RigScene.new(rig, dmx)
	holder.add_child(scene)
	rig.changed.connect(_on_rig_changed)
	_load_settings()
	_apply_ui_scale()

	var root := UI.vbox(0)
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(root)
	_top = _build_top_bar()
	root.add_child(_top)
	var body := UI.hbox(0)
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(body)
	_side = _build_side()
	body.add_child(_side)
	_views = GridContainer.new()
	_views.columns = 2
	_views.add_theme_constant_override("h_separation", 2)
	_views.add_theme_constant_override("v_separation", 2)
	_views.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_views.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_child(_views)
	for v in [["Top", false], ["Perspective", true], ["Front", false], ["Side", false]]:
		var p := ViewPane.new(self, v[0], v[1])
		p.maximise_requested.connect(_toggle_max)
		_views.add_child(p)
		panes.append(p)

	_library = LibraryPopover.new(self)
	_library.visible = false
	add_child(_library)
	_array = ArrayDialog.new(self)
	add_child(_array)
	_arrange = ArrangeDialog.new(self)
	add_child(_arrange)
	_sheet = PatchSheet.new(self)
	add_child(_sheet)
	_build_live_overlay()
	_toast = UI.label("", UI.YELLOW)
	_toast.visible = false
	add_child(_toast)
	_file_dlg = FileDialog.new()
	_file_dlg.access = FileDialog.ACCESS_FILESYSTEM
	_file_dlg.filters = PackedStringArray(["*.pultvis ; Pult Vis rig"])
	_file_dlg.use_native_dialog = true
	_file_dlg.canceled.connect(func(): _quit_after_save = false)
	add_child(_file_dlg)
	_open_default()
	get_tree().auto_accept_quit = false
	var lay := int(_settings.get("layout", layout))
	set_layout(lay if lay in [1, 2, 4] else layout)
	set_tool(tool)
	var q := String(_settings.get("quality", scene.stage.quality))
	set_quality(q if q in ["low", "medium", "high"] else scene.stage.quality)
	if _settings.has("haze"):
		_haze.value = clampf(float(_settings.haze), 0.0, 1.0)


func _make_solid_env() -> void:
	solid_env = Environment.new()
	solid_env.background_mode = Environment.BG_COLOR
	solid_env.background_color = Color("#0d0f12")
	solid_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	solid_env.ambient_light_color = Color(0.85, 0.87, 0.92)
	solid_env.ambient_light_energy = 1.2
	solid_env.tonemap_mode = Environment.TONE_MAPPER_LINEAR


# ---------------------------------------------------------------- top bar

func _build_top_bar() -> PanelContainer:
	var p := UI.panel(UI.BAR, Color(0, 0, 0, 0), 0, 4)
	var h := UI.hbox(8)
	p.add_child(h)
	var title := UI.label("Pult Vis", Color.WHITE, 15)
	title.custom_minimum_size = Vector2(70, 0)
	h.add_child(title)
	h.add_child(_edit_live_switch())
	h.add_child(VSeparator.new())
	for t in [["select", "Select Q"], ["move", "Move W"], ["rotate", "Rotate E"], ["scale", "Scale R"]]:
		var b := UI.button(t[1], Callable(), true, 84)
		var name: String = t[0]
		b.pressed.connect(func(): set_tool(name))
		_tool_btns[name] = b
		h.add_child(b)
	var sb := UI.button("Snap 0.1 m · 15°", Callable(), true, 0)
	sb.button_pressed = snap
	sb.toggled.connect(func(on): snap = on)
	h.add_child(sb)
	h.add_child(VSeparator.new())
	h.add_child(UI.label("Views", UI.DIM))
	for n in [1, 2, 4]:
		var b := UI.button(str(n), Callable(), true, 40)
		b.pressed.connect(func(): set_layout(n))
		_layout_btns[n] = b
		h.add_child(b)
	h.add_child(UI.spacer())
	_dmx_lbl = UI.label("", Color("#aab2bd"))
	h.add_child(_dmx_lbl)
	h.add_child(UI.label("Haze", Color("#aab2bd")))
	_haze = HSlider.new()
	_haze.min_value = 0.0
	_haze.max_value = 1.0
	_haze.step = 0.01
	_haze.value = scene.stage.haze
	_haze.custom_minimum_size = Vector2(100, 30)
	_haze.focus_mode = Control.FOCUS_NONE
	_haze.value_changed.connect(func(v):
		scene.stage.set_haze(v)
		_settings.haze = v)
	_haze.drag_ended.connect(func(_c): _save_settings())
	h.add_child(_haze)
	_quality = OptionButton.new()
	for q in ["Low", "Medium", "High"]:
		_quality.add_item(q)
	_quality.focus_mode = Control.FOCUS_NONE
	_quality.custom_minimum_size = Vector2(100, UI.TOUCH)
	_quality.item_selected.connect(func(i): set_quality(["low", "medium", "high"][i]))
	h.add_child(_quality)
	h.add_child(UI.button("Open", open_dialog, false, 64))
	h.add_child(UI.button("Save", save, false, 64))
	return p


var _live_switches: Array = []

func _edit_live_switch() -> HBoxContainer:
	var sw := UI.segmented([[false, "Edit"], [true, "Live"]], live, func(v): set_live(v))
	_live_switches.append(sw)
	return sw


# ---------------------------------------------------------------- side panel

func _build_side() -> PanelContainer:
	var p := UI.panel(UI.PANEL, Color(0, 0, 0, 0), 0, 0)
	p.custom_minimum_size = Vector2(360, 0)
	var v := UI.vbox(0)
	p.add_child(v)
	var head := UI.panel(UI.PANEL, Color(0, 0, 0, 0), 0, 10)
	var hh := UI.hbox(8)
	head.add_child(hh)
	hh.add_child(UI.label("Rig", Color.WHITE, 14))
	_count_lbl = UI.label("", UI.DIM)
	_count_lbl.clip_text = true
	_count_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hh.add_child(_count_lbl)
	hh.add_child(UI.button("⤢ Sheet", func(): _sheet.visible = not _sheet.visible; _place_overlays(), false, 0))
	var add := UI.button("+ Add", toggle_library, false, 70)
	add.add_theme_stylebox_override("normal", UI.box(UI.YELLOW))
	add.add_theme_stylebox_override("hover", UI.box(UI.YELLOW.lightened(0.1)))
	add.add_theme_color_override("font_color", Color("#111"))
	add.add_theme_color_override("font_hover_color", Color("#111"))
	hh.add_child(add)
	v.add_child(head)
	var fpad := MarginContainer.new()
	for side in ["left", "right", "bottom"]:
		fpad.add_theme_constant_override("margin_" + side, 10)
	_filter = LineEdit.new()
	_filter.placeholder_text = "Filter: name, ID, type, universe"
	_filter.custom_minimum_size = Vector2(0, 36)
	_filter.text_changed.connect(func(_t): _list_dirty = true)
	fpad.add_child(_filter)
	v.add_child(fpad)
	_tree = Tree.new()
	_tree.columns = 3
	_tree.hide_root = true
	_tree.column_titles_visible = true
	_tree.set_column_title(0, "ID")
	_tree.set_column_title(1, "Name")
	_tree.set_column_title(2, "U.Addr")
	_tree.set_column_expand(0, false)
	_tree.set_column_custom_minimum_width(0, 92)
	_tree.set_column_expand(2, false)
	_tree.set_column_custom_minimum_width(2, 70)
	_tree.select_mode = Tree.SELECT_MULTI
	_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tree.multi_selected.connect(func(_i, _c, _s): _tree_selection_changed.call_deferred())
	_tree.item_edited.connect(_on_tree_edited)
	v.add_child(_tree)
	var sel_panel := UI.panel(UI.PANEL, Color(0, 0, 0, 0), 0, 12)
	var line := StyleBoxFlat.new()
	line.bg_color = UI.PANEL
	line.border_color = UI.LINE
	line.border_width_top = 2
	line.content_margin_left = 12
	line.content_margin_right = 12
	line.content_margin_top = 12
	line.content_margin_bottom = 12
	sel_panel.add_theme_stylebox_override("panel", line)
	_sel_box = UI.vbox(8)
	sel_panel.add_child(_sel_box)
	v.add_child(sel_panel)
	return p


func _rebuild_list() -> void:
	_list_dirty = false
	_syncing_tree = true
	_tree.clear()
	var root := _tree.create_item()
	var q := _filter.text.strip_edges().to_lower()
	var conflicts := rig.conflicts()
	var groups := {}
	var order: Array = []
	var fx := rig.fixtures()
	fx.sort_custom(func(a, b): return a.id < b.id)
	for it in fx:
		var hay := ("%s %s %s %d %d.%03d" % [it.id, it.name, it.type, it.universe, it.universe, it.address]).to_lower()
		if q != "" and not (q in hay):
			continue
		if not groups.has(it.type):
			groups[it.type] = []
			order.append(it.type)
		groups[it.type].append(it)
	var objs := rig.objects().filter(func(it): return q == "" or q in String(it.name).to_lower())
	for t in order:
		var g := _tree.create_item(root)
		g.set_text(0, "%s  ×%d" % [t, groups[t].size()])
		g.set_custom_color(0, Color("#aab2bd"))
		g.set_selectable(0, false)
		g.set_selectable(1, false)
		g.set_selectable(2, false)
		g.set_expand_right(0, true)
		for it in groups[t]:
			var row := _tree.create_item(g)
			row.set_metadata(0, it.uid)
			row.set_text(0, str(it.id))
			row.set_text(1, it.name)
			row.set_text(2, "%d.%03d%s" % [it.universe, it.address, " ⚠" if conflicts.has(it.uid) else ""])
			row.set_custom_color(2, UI.RED if conflicts.has(it.uid) else UI.DIM)
			if conflicts.has(it.uid):
				row.set_tooltip_text(2, conflicts[it.uid])
	if not objs.is_empty():
		var g := _tree.create_item(root)
		g.set_text(0, "Objects  ×%d" % objs.size())
		g.set_custom_color(0, Color("#aab2bd"))
		for c in 3:
			g.set_selectable(c, false)
		g.set_expand_right(0, true)
		# Off: planes, boxes and haze boxes can't be clicked in the views (so
		# fixtures inside them are easy to pick); the list still selects them.
		g.set_expand_right(0, false)
		g.set_cell_mode(2, TreeItem.CELL_MODE_CHECK)
		g.set_checked(2, objects_selectable)
		g.set_text(2, "Pick")
		g.set_editable(2, true)
		g.set_tooltip_text(2, "Objects selectable in the views")
		g.set_metadata(2, "objects_pick")
		for it in objs:
			var row := _tree.create_item(g)
			row.set_metadata(0, it.uid)
			row.set_text(0, it.name)
			row.set_expand_right(0, true)
			var s: Array = it.get("size", [])
			var desc := ""
			if it.kind == "truss":
				desc = LibraryPopover.truss_label(it)
			elif it.kind == "plane":
				desc = "plane %.0f × %.0f m" % [s[0], s[1]]
			else:
				desc = "%s %.1f × %.1f × %.1f m" % ["haze box" if it.kind == "haze" else "box", s[0], s[1], s[2]]
			if it.kind == "haze":
				desc += " · %.0f %%" % (it.density * 100.0)
			row.set_text(1, desc)
			row.set_custom_color(1, UI.DIM)
	_sync_tree_selection()
	_syncing_tree = false
	var n_conf := conflicts.size()
	_count_lbl.text = "%d fixtures · %d objects%s" % [rig.fixtures().size(), rig.objects().size(), ("  ·  %d conflicts" % n_conf) if n_conf > 0 else ""]
	_count_lbl.add_theme_color_override("font_color", UI.RED if n_conf > 0 else UI.DIM)


var objects_selectable := true


func _on_tree_edited() -> void:
	var it := _tree.get_edited()
	if it and it.get_metadata(2) == "objects_pick":
		set_objects_selectable(it.is_checked(2))


func set_objects_selectable(on: bool) -> void:
	objects_selectable = on
	_settings.objects_pick = on
	_save_settings()
	if not on:
		select(selection.filter(func(u): return rig.get_item(u).get("kind", "") == "fixture"))


## Physics layers a click in a view may hit.
func pick_mask() -> int:
	return RigScene.PICK_MASK if objects_selectable else 2


func _sync_tree_selection() -> void:
	_syncing_tree = true
	var it := _tree.get_root()
	var stack: Array = [it] if it else []
	while not stack.is_empty():
		var n: TreeItem = stack.pop_back()
		var md = n.get_metadata(0)
		if md != null:
			if md in selection:
				n.select(0)
			else:
				n.deselect(0)
		for c in n.get_children():
			stack.append(c)
	_syncing_tree = false


func _tree_selection_changed() -> void:
	if _syncing_tree:
		return
	var out: Array = []
	var n := _tree.get_next_selected(null)
	while n:
		var md = n.get_metadata(0)
		if md != null:
			out.append(md)
		n = _tree.get_next_selected(n)
	selection = out
	scene.selection = selection
	_sel_dirty = true


# ---------------------------------------------------------------- selection panel

func _rebuild_selection_panel() -> void:
	_sel_dirty = false
	for c in _sel_box.get_children():
		c.queue_free()
	_live_lbl = null
	var items: Array = selection.map(func(u): return rig.get_item(u)).filter(func(it): return not it.is_empty())
	if items.is_empty():
		_sel_box.add_child(UI.label("Nothing selected", Color.WHITE))
		var hint := UI.label("Tap a fixture or object in a view or the list. + Add puts new ones in. Ctrl+Z undoes.", UI.DIM, 12)
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD
		_sel_box.add_child(hint)
		return
	var fx: Array = items.filter(func(it): return it.kind == "fixture")
	var head := UI.hbox(8)
	head.add_child(UI.label("%d selected" % items.size(), Color.WHITE))
	var sub := ""
	if fx.size() == items.size():
		var types := {}
		for it in fx:
			types[it.type] = true
		var ids: Array = fx.map(func(it): return int(it.id))
		sub = "%s · %s" % [types.keys()[0] if types.size() == 1 else "%d types" % types.size(), str(ids[0]) if ids.size() == 1 else "%d–%d" % [ids.min(), ids.max()]]
	elif items.size() == 1:
		sub = items[0].name
	var sl := UI.label(sub, UI.DIM)
	sl.clip_text = true
	sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(sl)
	_sel_box.add_child(head)
	var acts := GridContainer.new()
	acts.columns = 4
	acts.add_theme_constant_override("h_separation", 6)
	for a in [["Dup ⌘D", duplicate_selection], ["Array…", func(): open_array()], ["Arrange…", func(): open_arrange()], ["Snap…", func(): open_arrange("snap")]]:
		var b := UI.button(a[0], a[1])
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		acts.add_child(b)
	_sel_box.add_child(acts)

	if fx.size() > 0 and fx.size() == items.size():
		_sel_box.add_child(UI.caps("Patch"))
		var row := UI.hbox(6)
		var same_type := fx.all(func(it): return it.gdtf == fx[0].gdtf)
		var mode_btn := OptionButton.new()
		mode_btn.custom_minimum_size = Vector2(0, 34)
		mode_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mode_btn.focus_mode = Control.FOCUS_NONE
		var t := RigScene.gdtf_type(fx[0].gdtf) if same_type else null
		if t:
			for m in t.mode_names():
				mode_btn.add_item(m)
				if m == fx[0].mode:
					mode_btn.selected = mode_btn.item_count - 1
			mode_btn.item_selected.connect(func(i):
				var m := mode_btn.get_item_text(i)
				_patch_all(fx, {"mode": m, "channels": t.channel_count(m)}))
		else:
			mode_btn.add_item("mixed")
			mode_btn.disabled = true
		row.add_child(mode_btn)
		var u0 := int(fx[0].universe)
		var same_u := fx.all(func(it): return int(it.universe) == u0)
		row.add_child(UI.num_field("U", u0 if same_u else null, func(v): _patch_all(fx, {"universe": int(v)}, true), UI.DIM, "%d"))
		row.add_child(UI.num_field("Addr", int(fx[0].address), func(v): _readdress(fx, int(v)), UI.DIM, "%d"))
		_sel_box.add_child(row)
		if fx.size() > 1:
			_sel_box.add_child(UI.label("Addr sets the first; the others follow (+channels).", UI.DIM, 11))
		_optics_row(fx)

	_sel_box.add_child(UI.caps("Placement"))
	var g := GridContainer.new()
	g.columns = 3
	g.add_theme_constant_override("h_separation", 6)
	g.add_theme_constant_override("v_separation", 6)
	var cols := [UI.RED, UI.GREEN, UI.BLUE]
	for i in 3:
		g.add_child(ArrangeDialog.expr_field("XYZ"[i], _common(items, "pos", i), func(t): _set_expr(items, "pos", i, t), cols[i]))
	for i in 3:
		g.add_child(ArrangeDialog.expr_field("R" + "xyz"[i], _common(items, "rot", i), func(t): _set_expr(items, "rot", i, t), UI.DIM, "%.0f"))
	_sel_box.add_child(g)
	if fx.size() > 0:
		var cur := ""
		var r: Array = fx[0].rot
		if absf(r[0]) < 1.0 and absf(r[2]) < 1.0:
			cur = "hang"
		elif absf(absf(r[0]) - 180.0) < 1.0:
			cur = "stand"
		elif absf(r[0] + 90.0) < 1.0:
			cur = "wall"
		_sel_box.add_child(UI.segmented([["hang", "Hanging"], ["stand", "Standing"], ["wall", "Wall"]], cur, func(v): _orient(fx, v)))

	var objs: Array = items.filter(func(it): return it.kind != "fixture")
	TrussTools.inspector(self, items, fx, objs)
	if objs.size() == 1 and objs[0].kind != "truss":
		var o: Dictionary = objs[0]
		_sel_box.add_child(UI.caps("Size" if o.kind != "haze" else "Haze box"))
		var sg := GridContainer.new()
		sg.columns = 3
		sg.add_theme_constant_override("h_separation", 6)
		var labels := ["W", "D"] if o.kind == "plane" else ["W", "H", "D"]
		for i in labels.size():
			sg.add_child(UI.num_field(labels[i], float(o.size[i]), func(v):
				var s: Array = rig.get_item(o.uid).size.duplicate()
				s[i] = v
				rig.update(o.uid, {"size": s})))
		_sel_box.add_child(sg)
		if o.kind == "haze":
			for k in [["density", "Density"], ["variation", "Variation"]]:
				var hr := UI.hbox(8)
				var l := UI.label(k[1], UI.DIM)
				l.custom_minimum_size = Vector2(80, 0)
				hr.add_child(l)
				var s := HSlider.new()
				s.min_value = 0
				s.max_value = 1
				s.step = 0.01
				s.value = o[k[0]]
				s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				s.custom_minimum_size = Vector2(0, 30)
				var key: String = k[0]
				s.drag_started.connect(func(): rig.begin())
				s.drag_ended.connect(func(_c): rig.end())
				s.value_changed.connect(func(v): rig.update(o.uid, {key: v}))
				hr.add_child(s)
				_sel_box.add_child(hr)
	if items.size() == 1 and items[0].kind != "fixture" or (items.size() == 1):
		var name_e := LineEdit.new()
		name_e.text = items[0].name
		name_e.placeholder_text = "Name"
		name_e.custom_minimum_size = Vector2(0, 34)
		var commit := func(_t = null):
			if name_e.text.strip_edges() != "" and rig.get_item(items[0].uid).get("name", "") != name_e.text:
				rig.update(items[0].uid, {"name": name_e.text.strip_edges()})
		name_e.text_submitted.connect(func(t):
			commit.call(t)
			name_e.release_focus())
		name_e.focus_exited.connect(commit)
		_sel_box.add_child(name_e)
	if fx.size() > 0:
		_test_light_section(fx)
		_live_lbl = UI.label("", Color("#aab2bd"), 12)
		_live_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD
		_sel_box.add_child(_live_lbl)
	var del := UI.button("Delete", delete_selection)
	_sel_box.add_child(del)


func _common(items: Array, key: String, i: int):
	var v = float(items[0][key][i])
	for it in items:
		if absf(float(it[key][i]) - v) > 0.0005:
			return null
	return v


func _set_component(items: Array, key: String, i: int, v: float) -> void:
	rig.begin()
	for it in items:
		var a: Array = rig.get_item(it.uid)[key].duplicate()
		a[i] = v
		rig.update(it.uid, {key: a})
	rig.end()


## Placement field text for a multi-selection: plain value, +d, *k or a..b
## (spread in ID order, see Arrange.eval_expr).
func _set_expr(items: Array, key: String, i: int, text: String) -> void:
	var its := Arrange.order(items, 0, "id")
	rig.begin()
	for k in its.size():
		var cur: Dictionary = rig.get_item(its[k].uid)
		var a: Array = cur[key].duplicate()
		var v = Arrange.eval_expr(text, float(a[i]), k, its.size())
		if v == null:
			continue
		a[i] = v
		rig.update(its[k].uid, {key: a})
	rig.end()
	_sel_dirty = true


func _patch_all(fx: Array, fields: Dictionary, readdress := false) -> void:
	rig.begin()
	for it in fx:
		rig.update(it.uid, fields)
	if readdress:
		_readdress(fx, int(fx[0].address), false)
	rig.end()


func _readdress(fx: Array, first: int, own_step := true) -> void:
	rig.begin()
	var sorted := fx.duplicate()
	sorted.sort_custom(func(a, b): return a.id < b.id)
	var a := first
	for it in sorted:
		var cur: Dictionary = rig.get_item(it.uid)
		rig.update(it.uid, {"address": a})
		a += int(cur.channels)
	rig.end()


func _orient(fx: Array, how: String) -> void:
	rig.begin()
	for it in fx:
		var ry := float(rig.get_item(it.uid).rot[1])
		var r := [0.0, ry, 0.0]
		if how == "stand":
			r = [180.0, ry, 0.0]
		elif how == "wall":
			r = [-90.0, ry, 0.0]
		rig.update(it.uid, {"rot": r})
	rig.end()


# ---------------------------------------------------------------- actions

func select(uids: Array) -> void:
	selection = uids.duplicate()
	scene.selection = selection
	_update_test_light()
	_sync_tree_selection()
	_sel_dirty = true
	for p in panes:
		p.overlay.queue_redraw()


func toggle_select(uid: int) -> void:
	var s := selection.duplicate()
	if uid in s:
		s.erase(uid)
	else:
		s.append(uid)
	select(s)


func set_tool(t: String) -> void:
	tool = t
	for k in _tool_btns:
		_tool_btns[k].button_pressed = k == t


func set_layout(n: int) -> void:
	layout = n
	_maxed = null
	if _settings.get("layout", 0) != n and is_node_ready():
		_settings.layout = n
		_save_settings()
	for k in _layout_btns:
		_layout_btns[k].button_pressed = k == n
	_views.columns = 1 if n == 1 else 2
	for i in panes.size():
		# 1 = perspective only, 2 = top + perspective, 4 = all.
		var on := (n == 4) or (n == 2 and i < 2) or (n == 1 and i == 1)
		panes[i].set_active(on)


func _toggle_max(p: ViewPane) -> void:
	if _maxed == p:
		set_layout(layout)
		return
	_maxed = p
	_views.columns = 1
	for q in panes:
		q.set_active(q == p)


func set_quality(q: String) -> void:
	scene.stage.set_quality(q)
	if _settings.get("quality", "") != q and is_node_ready():
		_settings.quality = q
		_save_settings()
	_quality.selected = ["low", "medium", "high"].find(q)
	for p in panes:
		p.refresh()


func _px_factor() -> float:
	return get_window().content_scale_factor if is_inside_tree() else 1.0


## UI size: the screen's own scale (2 on Retina) times the user's choice
## (Cmd/Ctrl + and -, Cmd/Ctrl 0 resets). Stored in the app settings.
var dpi_scale := 1.0

func _apply_ui_scale() -> void:
	var screen := DisplayServer.window_get_current_screen()
	dpi_scale = maxf(1.0, DisplayServer.screen_get_scale(screen))
	if OS.get_name() != "macOS":
		# Windows/Linux report 1; guess from DPI (a 14" 1080p touchscreen is ~160).
		dpi_scale = maxf(1.0, snappedf(DisplayServer.screen_get_dpi(screen) / 110.0, 0.25))
	if OS.get_environment("PULTVIS_DPI_SCALE") != "":
		dpi_scale = float(OS.get_environment("PULTVIS_DPI_SCALE"))
	var user := clampf(float(_settings.get("ui_scale", 1.0)), 0.5, 3.0)
	var w := get_window()
	w.content_scale_factor = dpi_scale * user
	for pane in find_children("*", "", true, false):
		if pane.has_method("refresh_quality"):
			pane.refresh_quality()


func _step_ui_scale(delta: float) -> void:
	var v := 1.0 if delta == 0.0 else clampf(float(_settings.get("ui_scale", 1.0)) + delta, 0.5, 3.0)
	_settings.ui_scale = snappedf(v, 0.05)
	_save_settings()
	_apply_ui_scale()


## Rendering settings of a view for the current quality. Solid/ortho views are
## always cheap: no shadows, native resolution, FXAA.
func apply_viewport_quality(sv: SubViewport, rendered: bool) -> void:
	var q := scene.stage.quality
	sv.msaa_3d = Viewport.MSAA_DISABLED
	sv.use_taa = false
	if not rendered:
		sv.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		sv.scaling_3d_scale = minf(2.0, _px_factor())
		sv.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
		sv.positional_shadow_atlas_size = 0
		return
	sv.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR if q == "low" else Viewport.SCALING_3D_MODE_BILINEAR
	# Rendered views: low 0.75 (FSR), medium native UI units, high real pixels.
	sv.scaling_3d_scale = {"low": 0.75, "medium": 1.0, "high": minf(2.0, _px_factor())}[q]
	sv.screen_space_aa = Viewport.SCREEN_SPACE_AA_SMAA if q == "high" else Viewport.SCREEN_SPACE_AA_FXAA
	sv.positional_shadow_atlas_size = {"low": 1024, "medium": 2048, "high": 4096}[q]
	sv.positional_shadow_atlas_quad_0 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_4
	sv.positional_shadow_atlas_quad_1 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_16
	sv.positional_shadow_atlas_quad_2 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_16
	sv.positional_shadow_atlas_quad_3 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_64


func toggle_library() -> void:
	_library.visible = not _library.visible
	_place_overlays()


func cancel_pending() -> void:
	pending_add = null
	for p in panes:
		p.overlay.queue_redraw()


func place_pending(at: Vector3, pane: ViewPane) -> void:
	var d: Dictionary = pending_add
	pending_add = null
	var made: Array = []
	rig.begin()
	match d.kind:
		"fixture":
			var y := at.y
			if pane.view in ["Perspective", "Top"] and y < 2.0:
				y = 6.0   # dropped on the floor: hang it at 6 m above that spot
			var id := int(d.get("first_id", rig.next_free_id()))
			for i in int(d.get("qty", 1)):
				var p := at + Vector3(i * 1.0, 0, 0)
				if rig.fixtures().any(func(it): return int(it.id) == id):
					id = rig.next_free_id(id)
				made.append(rig.add_fixture(d.gdtf, d.type, d.mode, int(d.channels), Vector3(_sn(p.x), _sn(y), _sn(p.z)), {"id": id}))
				id += 1
		"plane":
			made.append(rig.add({"kind": "plane", "size": [8.0, 6.0], "pos": [_sn(at.x), _sn(at.y), _sn(at.z)]}))
		"box":
			made.append(rig.add({"kind": "box", "size": [2.0, 1.0, 2.0], "pos": [_sn(at.x), _sn(at.y) + 0.5, _sn(at.z)]}))
		"haze":
			made.append(rig.add({"kind": "haze", "size": [12.0, 7.0, 10.0], "pos": [_sn(at.x), _sn(at.y) + 3.5, _sn(at.z)], "density": 0.5, "variation": 0.7}))
		"truss":
			made.append(rig.add(TrussTools.placed(d, at, pane.view, _sn)))
	rig.end()
	select(made)
	for p in panes:
		p.overlay.queue_redraw()


func _sn(v: float) -> float:
	return snappedf(v, 0.1) if snap else v


func duplicate_selection() -> void:
	if selection.is_empty():
		return
	select(rig.duplicate_items(selection))


func delete_selection() -> void:
	rig.remove(selection)
	select([])


func open_array() -> void:
	if _arrange.visible:
		_arrange.cancel()
	_array.open(selection)
	_place_overlays()


func open_arrange(mode := "") -> void:
	if selection.is_empty():
		return
	if _array.visible:
		_array.cancel()
	_arrange.open(selection, mode)
	_place_overlays()


## Kept for old callers: open Arrange on Align / Distribute.
func align_selection() -> void:
	open_arrange("align")


func spread_selection() -> void:
	open_arrange("distribute")


# ---------------------------------------------------------------- live mode

func set_live(on: bool) -> void:
	live = on
	# Both Edit/Live switches (top bar, live overlay) show the current mode,
	# also when it changed by key (L, Esc).
	for sw in _live_switches:
		(sw.get_child(0) as Button).set_pressed_no_signal(not on)
		(sw.get_child(1) as Button).set_pressed_no_signal(on)
	_side.visible = not on
	_top.visible = not on
	_live_bar.visible = on
	scene.show_selection = not on
	_library.visible = false
	_sheet.visible = false
	if on:
		_toggle_max(panes[1])
		panes[1].set_rendered(true)
	else:
		set_fullscreen(false)
		set_layout(layout)
	for p in panes:
		p.refresh()


## Fullscreen only in live mode (F or the button): leaving live mode puts the
## window back the way it was.
var _fs_button: Button

func is_fullscreen() -> bool:
	return get_window().mode in [Window.MODE_FULLSCREEN, Window.MODE_EXCLUSIVE_FULLSCREEN]


func set_fullscreen(on: bool) -> void:
	if on != is_fullscreen():
		get_window().mode = Window.MODE_FULLSCREEN if on else Window.MODE_WINDOWED
	if _fs_button:
		_fs_button.set_pressed_no_signal(on)


func _build_live_overlay() -> void:
	_live_bar = Control.new()
	_live_bar.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_live_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_live_bar.visible = false
	add_child(_live_bar)
	var h := UI.hbox(6)
	h.position = Vector2(10, 52)
	_live_bar.add_child(h)
	h.add_child(_edit_live_switch())
	for v in [["FOH", "front"], ["Top", "top"], ["Side", "side"]]:
		var view: String = v[1]
		h.add_child(UI.button(v[0], func(): panes[1].orbit.set_view(view), false, 56))
	for i in 4:
		var key := "cam%d" % (i + 1)
		var b := UI.button("Cam %d" % (i + 1), Callable(), false, 64)
		b.tooltip_text = "Tap: go there. Long-press: store the current view."
		var t0 := [0]
		b.button_down.connect(func(): t0[0] = Time.get_ticks_msec())
		b.button_up.connect(func():
			if Time.get_ticks_msec() - t0[0] > 600:
				_store_cam(key)
			else:
				_recall_cam(key))
		h.add_child(b)
	_fs_button = UI.button("Fullscreen", Callable(), true, 84)
	_fs_button.tooltip_text = "Fullscreen (F)"
	_fs_button.toggled.connect(func(v): set_fullscreen(v))
	h.add_child(_fs_button)
	_live_hud = UI.label("", Color("#d8dde5"))
	var hp := UI.panel(Color(0.1, 0.11, 0.13, 0.8), Color(0, 0, 0, 0), 6, 8)
	hp.add_child(_live_hud)
	hp.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	hp.position = Vector2(-10, 52)
	hp.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	hp.name = "Hud"
	_live_bar.add_child(hp)
	var hint := UI.panel(Color(0.1, 0.11, 0.13, 0.8), Color(0, 0, 0, 0), 6, 8)
	var hl := UI.label("Drag orbits, right-drag or two fingers pan, wheel or pinch zooms. Cam buttons: tap to recall, long-press to store. F: fullscreen.", Color("#aab2bd"), 12)
	hint.add_child(hl)
	hint.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	hint.position = Vector2(10, -46)
	hint.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_live_bar.add_child(hint)


func _store_cam(key: String) -> void:
	var o: OrbitCamera = panes[1].orbit
	_cams[key] = [o._yaw, o._pitch, o._dist, o._target.x, o._target.y, o._target.z]
	_save_settings()
	toast("Stored " + key.replace("cam", "Cam "))


func _recall_cam(key: String) -> void:
	if not _cams.has(key):
		toast("Long-press to store this camera first")
		return
	var c: Array = _cams[key]
	var o: OrbitCamera = panes[1].orbit
	o._yaw = c[0]
	o._pitch = c[1]
	o._dist = c[2]
	o._target = Vector3(c[3], c[4], c[5])


var _toast_n := 0

func toast(t: String) -> void:
	_toast.text = t
	_toast.visible = true
	_toast.position = Vector2(size.x * 0.5 - 150, size.y - 60)
	_toast_n += 1
	var n := _toast_n
	# Only the newest toast's timer hides it (an older one must not cut it short).
	get_tree().create_timer(2.0).timeout.connect(func(): if n == _toast_n: _toast.visible = false)


# ---------------------------------------------------------------- files

func _open_default() -> void:
	var last := String(_settings.get("last", ""))
	if last != "" and FileAccess.file_exists(last) and rig.load_file(last) == OK:
		return
	var p := "res://patch.json"
	if FileAccess.file_exists(p):
		var files := LibraryPopover.scan()
		var errs := rig.import_patch_json(FileAccess.get_file_as_string(p), func(key: String) -> Dictionary:
			var k := key.to_lower()
			for e in files:
				if k != "" and k in e.path.get_file().to_lower():
					var t := RigScene.gdtf_type(e.path)
					if t == null:
						return {}
					return {"path": e.path, "type": t.name, "modes": t.mode_names(), "channels": func(m): return t.channel_count(m)}
			return {})
		for e in errs:
			push_warning(e)


func save() -> void:
	if rig.path == "":
		save_as()
		return
	var err := rig.save(rig.path)
	if err == OK:
		_settings.last = rig.path
		_save_settings()
		toast("Saved " + rig.path.get_file())
		_update_title()
		if _quit_after_save:
			get_tree().quit()
	else:
		toast("Could not save %s (%s)" % [rig.path.get_file(), error_string(err)])
	_quit_after_save = false


func save_as() -> void:
	_file_dlg.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_reconnect(func(p: String):
		if not p.ends_with(".pultvis"):
			p += ".pultvis"
		rig.path = p
		save())
	_file_dlg.popup_centered_ratio(0.6)


func open_dialog() -> void:
	_file_dlg.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_reconnect(func(p: String):
		if rig.load_file(p) == OK:
			_settings.last = p
			_save_settings()
			select([])
			_update_title()
		else:
			toast("Could not open " + p.get_file()))
	_file_dlg.popup_centered_ratio(0.6)


func _reconnect(cb: Callable) -> void:
	for c in _file_dlg.file_selected.get_connections():
		_file_dlg.file_selected.disconnect(c.callable)
	_file_dlg.file_selected.connect(cb)


var _settings := {}

func _load_settings() -> void:
	if FileAccess.file_exists(SETTINGS):
		var d = JSON.parse_string(FileAccess.get_file_as_string(SETTINGS))
		if d is Dictionary:
			_settings = d
	_cams = _settings.get("cams", {})
	objects_selectable = bool(_settings.get("objects_pick", true))


func _save_settings() -> void:
	_settings.cams = _cams
	var f := FileAccess.open(SETTINGS, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(_settings))


# ---------------------------------------------------------------- loop

func _on_rig_changed() -> void:
	_update_title.call_deferred()
	_list_dirty = true
	_sel_dirty = true
	selection = selection.filter(func(u): return not rig.get_item(u).is_empty())
	scene.selection = selection


func _focus_in_panel() -> bool:
	var f := get_viewport().gui_get_focus_owner()
	return f != null and _sel_box.is_ancestor_of(f)


func _process(delta: float) -> void:
	_check_visibility()
	if _hidden:
		return
	_tick += delta
	if _list_dirty:
		_rebuild_list()
	if _sel_dirty and not _focus_in_panel() and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		_rebuild_selection_panel()
	if _tick > 0.25:
		_tick = 0.0
		_update_status()


func _update_status() -> void:
	var parts: PackedStringArray = []
	var st := dmx.stats()
	for u in st:
		var s: Dictionary = st[u]
		var ok: bool = s.age < 2.0
		parts.append("%s %s U%d %.0f fps" % ["●" if ok else "○", s.proto, u, s.fps])
	if parts.is_empty():
		parts.append("○ no DMX (Art-Net 6454 / sACN 5568)")
	var tl := _test_light_text()
	if tl != "":
		parts.append(tl)
	_dmx_lbl.text = "   ".join(parts)
	if _live_lbl and selection.size() > 0:
		_live_lbl.text = "Live: " + scene.live_values(selection[0])
	if live:
		_live_hud.text = "%s   %d fps   %s" % ["   ".join(parts), Engine.get_frames_per_second(), scene.stage.quality.capitalize()]


func _place_overlays() -> void:
	var side_w := 360.0
	var top_h := _top.size.y
	_library.position = Vector2(side_w - 30, top_h + 44)
	_library.size = Vector2(340, 0)
	_array.reset_size()
	_array.position = (size - _array.size) * 0.5
	if _arrange:
		_arrange.reset_size()
		_arrange.position = Vector2(size.x - _arrange.size.x - 24, _top.size.y + 24)
	_sheet.position = Vector2(0, top_h)
	_sheet.size = Vector2(size.x, size.y - top_h)


## Background pause (Moriz, 13 Dec): when the window can't be seen
## (minimized, fully covered by other windows, other Space) Godot already
## stops drawing on macOS (occlusion state), but the main loop kept running
## the scene, DMX decode and haze setup ~140 times a second. Now the loop
## drops to 5 fps and the scene stops updating until the window shows again.
## DMX is still read, so it is current the moment it comes back.
var _hidden := false

func _check_visibility() -> void:
	set_hidden(not DisplayServer.window_can_draw() or _mostly_off_screen())


## AeroSpace (tiling window manager) doesn't use Spaces: it parks windows of
## other workspaces in a screen corner with only a sliver showing, which macOS
## still reports as visible. Under 5 % of the window on any screen = hidden.
static func _mostly_off_screen() -> bool:
	var wr := Rect2i(DisplayServer.window_get_position(), DisplayServer.window_get_size())
	var area := wr.get_area()
	if area <= 0:
		return false
	var shown := 0
	for i in DisplayServer.get_screen_count():
		var sr := Rect2i(DisplayServer.screen_get_position(i), DisplayServer.screen_get_size(i))
		shown += wr.intersection(sr).get_area()
	return shown < area * 0.05


func set_hidden(h: bool) -> void:
	if h == _hidden:
		return
	_hidden = h
	Engine.max_fps = 5 if h else 0
	# The 3D scene (fixtures, haze, scatter setup) stops; DmxInput is not
	# inside it and keeps draining the sockets.
	scene.process_mode = Node.PROCESS_MODE_DISABLED if h else Node.PROCESS_MODE_INHERIT


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED and _top:
		_place_overlays()
	elif what == NOTIFICATION_WM_CLOSE_REQUEST:
		if rig.dirty and not rig.items.is_empty():
			_ask_save_on_quit()
		else:
			get_tree().quit()


var _quit_after_save := false
var _quit_dlg: ConfirmationDialog

## Closing with unsaved changes asks first (they were lost silently).
func _ask_save_on_quit() -> void:
	if _quit_dlg == null:
		_quit_dlg = ConfirmationDialog.new()
		_quit_dlg.title = "Unsaved changes"
		_quit_dlg.ok_button_text = "Save"
		_quit_dlg.cancel_button_text = "Cancel"
		_quit_dlg.add_button("Don't save", true, "discard")
		_quit_dlg.confirmed.connect(func():
			_quit_after_save = true
			save())
		_quit_dlg.custom_action.connect(func(a):
			if a == "discard":
				get_tree().quit())
		add_child(_quit_dlg)
	_quit_dlg.dialog_text = "Save the changes to %s before closing?" % (rig.path.get_file() if rig.path != "" else "this rig")
	_quit_dlg.popup_centered()


var _title_key := ""

## Window title: file name and a dot while there are unsaved changes.
func _update_title() -> void:
	var name := rig.path.get_file() if rig.path != "" else "Untitled"
	var key := "%s|%s" % [name, rig.dirty]
	if key == _title_key or not is_inside_tree():
		return
	_title_key = key
	get_window().title = "%s%s – Pult Vis" % [name, " •" if rig.dirty else ""]


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	var cmd := k.ctrl_pressed or k.meta_pressed
	if live and not (k.keycode in [KEY_L, KEY_H, KEY_ESCAPE, KEY_EQUAL, KEY_PLUS, KEY_KP_ADD, KEY_MINUS, KEY_KP_SUBTRACT, KEY_0, KEY_KP_0, KEY_S, KEY_F]):
		return  # Live mode shows the show: no edits behind the user's back
	if live and k.keycode == KEY_ESCAPE:
		set_live(false)
	elif live and k.keycode == KEY_F and not cmd:
		set_fullscreen(not is_fullscreen())
	elif cmd and k.keycode in [KEY_EQUAL, KEY_PLUS, KEY_KP_ADD]:
		_step_ui_scale(0.1)
	elif cmd and k.keycode in [KEY_MINUS, KEY_KP_SUBTRACT]:
		_step_ui_scale(-0.1)
	elif cmd and k.keycode in [KEY_0, KEY_KP_0]:
		_step_ui_scale(0.0)
	elif cmd and k.keycode == KEY_Z:
		rig.redo() if k.shift_pressed else rig.undo()
	elif cmd and k.keycode == KEY_Y:
		rig.redo()
	elif cmd and k.keycode == KEY_D:
		duplicate_selection()
	elif cmd and k.keycode == KEY_S:
		save_as() if k.shift_pressed else save()
	elif cmd and k.keycode == KEY_O:
		open_dialog()
	elif cmd and k.keycode == KEY_A:
		select(rig.items.map(func(it): return it.uid))
	elif k.keycode in [KEY_DELETE, KEY_BACKSPACE]:
		delete_selection()
	elif k.keycode == KEY_ESCAPE:
		if pending_add != null:
			cancel_pending()
		elif _array.visible:
			_array.cancel()
		elif _arrange.visible:
			_arrange.cancel()
		else:
			_library.visible = false
			select([])
	elif k.keycode == KEY_Q:
		set_tool("select")
	elif k.keycode == KEY_W:
		set_tool("move")
	elif k.keycode == KEY_E:
		set_tool("rotate")
	elif k.keycode == KEY_R:
		set_tool("scale")
	elif k.keycode == KEY_A and not cmd:
		open_arrange()
	elif k.keycode == KEY_L:
		set_live(not live)
	elif k.keycode == KEY_H and not cmd:
		set_highlight(not highlight)
	else:
		return
	get_viewport().set_input_as_handled()


# ---------------------------------------------------------------- test light
# Light fixtures from inside the app, on top of incoming DMX (not saved).

func set_highlight(on: bool) -> void:
	highlight = on
	_update_test_light()
	_sel_dirty = true
	_update_status()


func clear_test_light() -> void:
	highlight = false
	test_vals.clear()
	_update_test_light()
	_sel_dirty = true
	_update_status()


func set_test_value(key: String, v: float) -> void:
	for uid in selection:
		var it = rig.get_item(uid)
		if it == null or it.kind != "fixture":
			continue
		if not test_vals.has(uid):
			test_vals[uid] = {}
		test_vals[uid][key] = v
	_update_test_light()


func _update_test_light() -> void:
	var t := {}
	for uid in test_vals:
		t[uid] = test_vals[uid]
	if highlight:
		for uid in selection:
			t[uid] = {"highlight": true}
	scene.test_light = t


func _test_light_text() -> String:
	var parts: PackedStringArray = []
	if highlight:
		parts.append("HIGHLIGHT")
	if not test_vals.is_empty():
		parts.append("Test light on %d" % test_vals.size())
	return " · ".join(parts)


func _test_light_section(fx: Array) -> void:
	var head := UI.hbox(6)
	var cap := UI.caps("Test light")
	cap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(cap)
	var hb := UI.button("Highlight (H)", Callable(), true)
	hb.button_pressed = highlight
	hb.toggled.connect(func(on): set_highlight(on))
	head.add_child(hb)
	if highlight or not test_vals.is_empty():
		head.add_child(UI.button("Clear", clear_test_light))
	_sel_box.add_child(head)
	var first: Dictionary = test_vals.get(fx[0].uid, {})
	for k in [["dim", "Dimmer", 0.0], ["r", "Red", 1.0], ["g", "Green", 1.0], ["b", "Blue", 1.0],
			["pan", "Pan", 0.5], ["tilt", "Tilt", 0.5], ["zoom", "Zoom", 0.5]]:
		var key: String = k[0]
		var hr := UI.hbox(8)
		var l := UI.label(k[1], UI.DIM if not first.has(key) else UI.TEXT)
		l.custom_minimum_size = Vector2(64, 0)
		hr.add_child(l)
		var s := HSlider.new()
		s.min_value = 0
		s.max_value = 1
		s.step = 0.005
		s.value = first.get(key, k[2])
		s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		s.custom_minimum_size = Vector2(0, 26)
		s.value_changed.connect(func(v):
			l.add_theme_color_override("font_color", UI.TEXT)
			set_test_value(key, v)
			_update_status())
		hr.add_child(s)
		_sel_box.add_child(hr)


# ---------------------------------------------------------------- optics
## Beam/field angle per fixture (0 = the GDTF's). Fixes wrong GDTFs.
func _optics_row(fx: Array) -> void:
	var n = scene.node_for(fx[0].uid)
	if not (n is VisFixture) or (n as VisFixture)._beams.is_empty():
		return
	var b0: Dictionary = (n as VisFixture)._beams[0]
	var gdtf_beam: float = b0.gdtf_angle
	var gdtf_field: float = b0.gdtf_angle * b0.gdtf_ratio
	var overridden := fx.any(func(it): return float(it.get("beam_angle", 0)) > 0 or float(it.get("field_angle", 0)) > 0)
	var cap := UI.hbox(6)
	var l := UI.caps("Optics")
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cap.add_child(l)
	if overridden:
		cap.add_child(UI.button("Use GDTF", func(): _patch_all(fx, {"beam_angle": 0.0, "field_angle": 0.0})))
	_sel_box.add_child(cap)
	var row := UI.hbox(6)
	var bv = _common_num(fx, "beam_angle")
	var fv = _common_num(fx, "field_angle")
	row.add_child(UI.num_field("Beam°", (bv if bv > 0 else gdtf_beam) if bv != null else null,
		func(v): _patch_all(fx, {"beam_angle": clampf(v, 0.0, 120.0)}), UI.DIM, "%.1f"))
	row.add_child(UI.num_field("Field°", (fv if fv > 0 else gdtf_field) if fv != null else null,
		func(v): _patch_all(fx, {"field_angle": clampf(v, 0.0, 160.0)}), UI.DIM, "%.1f"))
	_sel_box.add_child(row)
	_sel_box.add_child(UI.label("GDTF: %.1f° beam, %.1f° field%s" % [gdtf_beam, gdtf_field, "  (overridden)" if overridden else ""], UI.DIM, 11))


func _common_num(items: Array, key: String):
	var v := float(items[0].get(key, 0.0))
	for it in items:
		if absf(float(it.get(key, 0.0)) - v) > 0.001:
			return null
	return v


# ---------------------------------------------------------------- fields
var _select_on_release: LineEdit = null


func _on_gui_focus(c: Control) -> void:
	var e := c as LineEdit
	if e == null or not e.editable:
		return
	e.select_all()
	# A click's release (or a little trackpad drag) can move the caret again:
	# select once more when the button comes up.
	_select_on_release = e


func _input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb and not mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT and _select_on_release != null:
		var e := _select_on_release
		_select_on_release = null
		if is_instance_valid(e) and e.has_focus():
			e.select_all.call_deferred()
	elif event is InputEventKey and _select_on_release != null:
		_select_on_release = null
