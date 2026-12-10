extends SceneTree
## Headless tests for the Rig model.
## godot --headless --path . --script res://tools/test_rig.gd

var _fails := 0
var _n := 0


func check(cond: bool, what: String) -> void:
	_n += 1
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func _initialize() -> void:
	var r := Rig.new()
	var a := r.add_fixture("/x/mh1.gdtf", "MH1", "17ch", 17, Vector3(0, 6, 0))
	var b := r.add_fixture("/x/mh1.gdtf", "MH1", "17ch", 17, Vector3(1, 6, 0))
	check(r.get_item(a).id == 101 and r.get_item(b).id == 102, "next free ids")
	check(r.get_item(a).address == 1 and r.get_item(b).address == 18, "next free address")
	check(r.conflicts().is_empty(), "no conflicts")
	r.update(b, {"address": 10})
	check(r.conflicts().has(a) and r.conflicts().has(b), "overlap detected")
	r.undo()
	check(r.get_item(b).address == 18, "undo address")
	r.redo()
	check(r.get_item(b).address == 10, "redo address")
	r.undo()
	var d := r.duplicate_items([a, b], Vector3(0, 0, 2))
	check(d.size() == 2, "dup count")
	check(r.get_item(d[0]).id == 103 and r.get_item(d[1]).id == 104, "dup ids %s %s" % [r.get_item(d[0]).id, r.get_item(d[1]).id])
	check(r.get_item(d[0]).address == 35 and r.get_item(d[1]).address == 52, "dup addresses %s %s" % [r.get_item(d[0]).address, r.get_item(d[1]).address])
	check(is_equal_approx(r.get_item(d[0]).pos[2], 2.0), "dup offset")
	check(r.get_item(d[0]).name == "MH1 103", "dup name bump: " + r.get_item(d[0]).name)
	var n_before := r.items.size()
	r.undo()
	check(r.items.size() == n_before - 2, "dup is one undo step")
	var arr := r.array_items([a], {"pattern": "line", "copies": 3, "step": Vector3(2, 0, 0)})
	check(arr.size() == 3, "array line count")
	check(is_equal_approx(r.get_item(arr[2]).pos[0], 6.0), "array line step")
	r.undo()
	arr = r.array_items([a], {"pattern": "grid", "cols": 3, "rows": 2, "step": Vector3(1, 0, 1)})
	check(arr.size() == 5, "grid count")
	r.undo()
	arr = r.array_items([a], {"pattern": "circle", "copies": 3, "radius": 2.0, "arc_deg": 360.0})
	check(arr.size() == 3, "circle count")
	var p: Array = r.get_item(arr[1]).pos
	check(is_equal_approx(p[2], -4.0) and absf(p[0]) < 0.001, "circle opposite point %s" % [p])
	r.undo()
	var h := r.add({"kind": "haze", "size": [10, 5, 8], "density": 2.0})
	check(r.get_item(h).density == 1.0, "haze density clamped")
	check(r.next_free_address(1, 600) == 0, "too big for a universe")
	# A full universe: new fixtures and copies go on in the next one.
	var rf := Rig.new()
	var big := rf.add_fixture("/x/a.gdtf", "A", "m", 500, Vector3.ZERO)
	var nxt := rf.add_fixture("/x/a.gdtf", "A", "m", 20, Vector3.ZERO)
	check(rf.get_item(nxt).universe == 2 and rf.get_item(nxt).address == 1, "add rolls over to universe 2")
	var cp: Array = rf.duplicate_items([big])
	check(rf.get_item(cp[0]).universe == 3 and rf.get_item(cp[0]).address == 1, "copy rolls over to the next universe with room (%d.%d)" % [rf.get_item(cp[0]).universe, rf.get_item(cp[0]).address])
	check(rf.conflicts().is_empty(), "no overlaps after roll-over")
	# Save / load round trip (GDTF files that don't exist are just not packed).
	var f := OS.get_cache_dir().path_join("pultvis_test.pultvis")
	check(r.save(f) == OK, "save")
	var r2 := Rig.new()
	check(r2.load_file(f) == OK, "load")
	check(r2.items.size() == r.items.size(), "round trip count")
	check(r2.fixtures()[1].address == 18, "round trip address")
	check(not r2.can_undo(), "load clears undo")
	# patch.json import
	var txt := '{"fixtures":[{"name":"A","gdtf":"mh1","mode":"nope","universe":2,"address":5}],"objects":[{"type":"plane","size":[4,4]}]}'
	var errs := r2.import_patch_json(txt, func(k): return {"path": "/x/mh1.gdtf", "type": "MH1", "modes": PackedStringArray(["17ch"]), "channels": func(_m): return 17} if k == "mh1" else {})
	check(errs.is_empty() and r2.items.size() == 2, "import")
	check(r2.fixtures()[0].mode == "17ch" and r2.fixtures()[0].universe == 2, "import fields")
	print("rig tests: %d checks, %d failed" % [_n, _fails])
	quit(1 if _fails > 0 else 0)
