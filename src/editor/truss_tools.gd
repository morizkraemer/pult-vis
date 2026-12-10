class_name TrussTools
extends RefCounted
## Editor glue for truss objects: placement defaults, the inspector section
## (style, piece, length) and the Hang on truss action.

const HANG_HEIGHT := 6.0   # bottom chord height when a truss is dropped on the floor


## Rig item for a truss dropped at `at` in `view`. `sn` = the editor's snap callable.
static func placed(d: Dictionary, at: Vector3, view: String, sn: Callable) -> Dictionary:
	var it := {"kind": "truss", "style": d.get("style", "F34"), "piece": d.get("piece", "straight"),
		"length": float(d.get("length", 3.0)), "rot": [0.0, 0.0, 0.0]}
	var y := at.y
	if it.piece == "tower":
		y = 0.0 if at.y < 2.0 else at.y
	elif view in ["Perspective", "Top"] and at.y < 2.0:
		# dropped on the floor: fly it so its bottom chord is at HANG_HEIGHT
		y = HANG_HEIGHT + float(Truss.STYLES[it.style].w) * 0.5
	it.pos = [sn.call(at.x), y, sn.call(at.z)]
	return it


static func inspector(ed, items: Array, fx: Array, objs: Array) -> void:
	var rig: Rig = ed.rig
	var box: VBoxContainer = ed._sel_box
	var tr: Array = objs.filter(func(it): return it.kind == "truss")
	if tr.size() == 1 and objs.size() == 1:
		var t: Dictionary = tr[0]
		box.add_child(UI.caps("Truss"))
		box.add_child(UI.segmented([["F34", "F34"], ["F44", "F44"], ["F33", "F33"], ["F32", "F32"]], t.style,
			func(v): rig.update(t.uid, {"style": v})))
		box.add_child(UI.segmented([["straight", "Straight"], ["corner", "Corner"], ["tower", "Tower"]], t.piece,
			func(v): rig.update(t.uid, {"piece": v})))
		if t.piece != "corner":
			var row := UI.hbox(6)
			row.add_child(UI.num_field("Length" if t.piece == "straight" else "Height", float(t.length),
				func(v): rig.update(t.uid, {"length": v})))
			for l in [1.0, 2.0, 3.0, 4.0]:
				row.add_child(UI.button("%d" % l, func(): rig.update(t.uid, {"length": l}), false, 36))
			box.add_child(row)
		var info := UI.label(String(Truss.STYLES[t.style].label), UI.DIM, 11)
		box.add_child(info)
	if fx.size() > 0 and not rig.trusses().is_empty():
		var onto: int = tr[0].uid if tr.size() == 1 else 0
		var text := "Hang %d on this truss (even spread)" % fx.size() if onto != 0 else ("Hang on nearest truss" if fx.size() == 1 else "Hang %d on nearest truss" % fx.size())
		var b := UI.button(text, func(): hang(ed, onto))
		b.tooltip_text = "Moves the fixtures under the bottom chord, hanging. Select a truss too to spread them evenly along it."
		box.add_child(b)


static func hang(ed, onto := 0) -> void:
	var rig: Rig = ed.rig
	var fx_uids: Array = ed.selection.filter(func(u): return rig.get_item(u).get("kind") == "fixture")
	var tops: Dictionary = ed.scene.clamp_offsets(fx_uids)
	var n := rig.hang_on_truss(fx_uids, onto, tops)
	if ed.has_method("toast"):
		ed.toast("Hung %d fixture%s" % [n, "" if n == 1 else "s"] if n > 0 else "No horizontal truss to hang on")
