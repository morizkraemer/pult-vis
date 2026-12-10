class_name PatchSheet
extends PanelContainer
## ⤢ Sheet: the rig list full width with every column editable (bulk patch).

const COLS := [["ID", "id", 60], ["Name", "name", 170], ["Type", "type", 200], ["Mode", "mode", 110], ["Univ", "universe", 60],
	["Addr", "address", 60], ["Ch", "channels", 46], ["X", "x", 64], ["Y", "y", 64], ["Z", "z", 64], ["Rx", "rx", 56], ["Ry", "ry", 56], ["Rz", "rz", 56]]

var ed
var _tree: Tree
var _rebuilding := false


func _init(editor) -> void:
	ed = editor


func _ready() -> void:
	add_theme_stylebox_override("panel", UI.box(UI.PANEL, UI.LINE, 0, 10))
	var v := UI.vbox(8)
	add_child(v)
	var top := UI.hbox(8)
	top.add_child(UI.label("Patch sheet", Color.WHITE, 15))
	top.add_child(UI.label("Double-click a cell to edit. Mode and type are set in the Rig panel.", UI.DIM, 12))
	top.add_child(UI.spacer())
	top.add_child(UI.button("Close", func(): hide(), false, 90))
	v.add_child(top)
	_tree = Tree.new()
	_tree.columns = COLS.size()
	_tree.hide_root = true
	_tree.column_titles_visible = true
	_tree.select_mode = Tree.SELECT_ROW
	_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for i in COLS.size():
		_tree.set_column_title(i, COLS[i][0])
		_tree.set_column_custom_minimum_width(i, COLS[i][2])
		_tree.set_column_expand(i, i == 1 or i == 2)
	_tree.item_edited.connect(_edited)
	_tree.item_selected.connect(func():
		var it := _tree.get_selected()
		if it and not _rebuilding:
			ed.select([it.get_metadata(0)]))
	v.add_child(_tree)
	ed.rig.changed.connect(func(): if visible: rebuild())
	visibility_changed.connect(func(): if visible: rebuild())
	hide()


func rebuild() -> void:
	_rebuilding = true
	_tree.clear()
	var root := _tree.create_item()
	var conflicts: Dictionary = ed.rig.conflicts()
	var fx: Array = ed.rig.fixtures()
	fx.sort_custom(func(a, b): return a.id < b.id)
	for it in fx:
		var row := _tree.create_item(root)
		row.set_metadata(0, it.uid)
		var vals := {"id": it.id, "name": it.name, "type": it.type, "mode": it.mode, "universe": it.universe,
			"address": it.address, "channels": it.channels, "x": it.pos[0], "y": it.pos[1], "z": it.pos[2],
			"rx": it.rot[0], "ry": it.rot[1], "rz": it.rot[2]}
		for i in COLS.size():
			var k: String = COLS[i][1]
			var val = vals[k]
			row.set_text(i, ("%.2f" % val) if val is float and k in ["x", "y", "z"] else (("%.0f" % val) if val is float else str(val)))
			row.set_editable(i, not (k in ["type", "mode", "channels"]))
			if k in ["type", "mode", "channels"]:
				row.set_custom_color(i, UI.DIM)
		if conflicts.has(it.uid):
			row.set_custom_color(5, UI.RED)
			row.set_tooltip_text(5, conflicts[it.uid])
		if it.uid in ed.selection:
			row.select(0)
	_rebuilding = false


func _edited() -> void:
	var row := _tree.get_edited()
	if row == null:
		return
	var col := _tree.get_edited_column()
	# Apply after the Tree's own signal: the change rebuilds (clears) the tree.
	apply_cell.call_deferred(int(row.get_metadata(0)), String(COLS[col][1]), row.get_text(col).strip_edges())


func apply_cell(uid: int, k: String, t: String) -> void:
	var it: Dictionary = ed.rig.get_item(uid)
	if it.is_empty():
		return
	match k:
		"name":
			ed.rig.update(uid, {"name": t})
		"id", "universe", "address":
			if t.is_valid_int():
				ed.rig.update(uid, {k: int(t)})
		"x", "y", "z":
			if t.is_valid_float():
				var p: Array = it.pos.duplicate()
				p[["x", "y", "z"].find(k)] = float(t)
				ed.rig.update(uid, {"pos": p})
		"rx", "ry", "rz":
			if t.is_valid_float():
				var r: Array = it.rot.duplicate()
				r[["rx", "ry", "rz"].find(k)] = float(t)
				ed.rig.update(uid, {"rot": r})
	if visible:
		rebuild()
