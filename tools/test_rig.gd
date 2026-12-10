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
	_truss_tests()
	_arrange_tests()
	print("rig tests: %d checks, %d failed" % [_n, _fails])
	quit(1 if _fails > 0 else 0)


func _truss_tests() -> void:
	var r := Rig.new()
	var t := r.add({"kind": "truss", "style": "nope", "length": 4.0, "pos": [0, 6.145, 0]})
	check(r.get_item(t).style == "F34" and r.get_item(t).piece == "straight", "truss defaults")
	check(not r.get_item(t).has("size"), "truss has no size")
	var tw := r.add({"kind": "truss", "style": "F33", "piece": "tower", "length": 3.5, "pos": [5, 0, 0]})
	var c := r.add({"kind": "truss", "style": "F44", "piece": "corner", "pos": [3, 6, 0]})
	check(Truss.hang_lines(r.get_item(tw)).is_empty() and Truss.hang_lines(r.get_item(c)).is_empty(), "towers/corners: no hang lines")
	var lines := Truss.hang_lines(r.get_item(t))
	check(lines.size() == 2, "F34 has two bottom chords: %d" % lines.size())
	# bottom chord underside: 6.145 - 0.145 = 6.0
	check(absf(lines[0][0].y - 6.0) < 0.002, "F34 hang height %.3f" % lines[0][0].y)
	var ladder := r.add({"kind": "truss", "style": "F32", "length": 2.0, "pos": [0, 8, 3]})
	check(Truss.hang_lines(r.get_item(ladder)).size() == 1, "ladder has one bottom chord")
	r.update(ladder, {"rot": [0, 0, 90]})
	check(Truss.hang_lines(r.get_item(ladder)).is_empty(), "vertical truss: no hang line")
	# meshes build and are cached per style/piece/length
	for it in r.trusses():
		var m := Truss.mesh_for(it)
		check(m != null and m.get_surface_count() == 1, "truss mesh %s %s" % [it.style, it.piece])
	check(Truss.mesh_for(r.get_item(t)) == Truss.mesh_for(r.get_item(t).duplicate()), "truss mesh cached")
	# hang: nearest chord, and onto a truss with even spread
	var f1 := r.add_fixture("/x/a.gdtf", "A", "m", 10, Vector3(-1.2, 2, 0.4))
	var f2 := r.add_fixture("/x/a.gdtf", "A", "m", 10, Vector3(1.0, 3, 0.3))
	var f3 := r.add_fixture("/x/a.gdtf", "A", "m", 10, Vector3(0.1, 1, 0.5))
	var moved := r.hang_on_truss([f1, f2, f3, t], 0, {f1: 0.2})
	check(moved == 3, "hang nearest moved %d" % moved)
	var p1: Array = r.get_item(f1).pos
	check(absf(p1[1] - 5.8) < 0.002 and absf(p1[0] + 1.2) < 0.002 and p1[2] > 0.0, "hang nearest keeps x, front chord, clamp offset %s" % [p1])
	var undo_ok := r.can_undo()
	r.undo()
	check(undo_ok and is_equal_approx(r.get_item(f1).pos[1], 2.0), "hang is one undo step")
	r.hang_on_truss([f1, f2, f3], t)
	var xs: Array = [r.get_item(f1).pos[0], r.get_item(f3).pos[0], r.get_item(f2).pos[0]]
	check(absf(xs[0] + 4.0 / 3.0) < 0.01 and absf(xs[1]) < 0.01 and absf(xs[2] - 4.0 / 3.0) < 0.01, "even spread in order %s" % [xs])
	# save / load keeps truss fields
	var f := OS.get_cache_dir().path_join("pultvis_truss.pultvis")
	check(r.save(f) == OK, "truss save")
	var r2 := Rig.new()
	check(r2.load_file(f) == OK, "truss load")
	var tr2: Array = r2.trusses()
	check(tr2.size() == 4, "truss round trip count")
	var tower2: Dictionary = tr2.filter(func(x): return x.piece == "tower")[0]
	check(tower2.style == "F33" and is_equal_approx(tower2.length, 3.5), "truss round trip fields")
	# patch.json objects can be trusses
	r2.import_patch_json('{"objects":[{"type":"truss","style":"F32","length":2.5,"pos":[0,5,0]}]}', func(_k): return {})
	check(r2.trusses().size() == 1 and r2.trusses()[0].style == "F32" and r2.trusses()[0].length == 2.5, "patch.json truss")

func _near(a: float, b: float) -> bool:
	return absf(a - b) < 0.001


func _arrange_tests() -> void:
	var pos := [Vector3(3, 6, 1), Vector3(0, 5, 0), Vector3(1, 7, 2)]
	var d := Arrange.distribute(pos, 0, -5, 5)
	check(_near(d[0].x, -5) and _near(d[1].x, 0) and _near(d[2].x, 5), "distribute range")
	check(_near(d[0].y, 6) and _near(d[2].z, 2), "distribute keeps other axes")
	check(_near(Arrange.distribute([Vector3.ZERO], 0, 2, 4)[0].x, 3), "distribute single -> middle")
	var al := Arrange.align(pos, 1, "min")
	check(al.all(func(p): return _near(p.y, 5)), "align min")
	al = Arrange.align(pos, 1, "center")
	check(al.all(func(p): return _near(p.y, 6)), "align centre")
	al = Arrange.align(pos, 2, "value", 4.0)
	check(al.all(func(p): return _near(p.z, 4)), "align value")
	var sp := Arrange.spacing(pos, 0, 2.0, "first")
	check(_near(sp[0].x, 3) and _near(sp[2].x, 7), "spacing first")
	sp = Arrange.spacing(pos, 0, 2.0, "center")
	check(_near(sp[0].x, -0.5) and _near(sp[2].x, 3.5), "spacing centre (span 0..3)")
	sp = Arrange.spacing(pos, 0, 1.0, "last")
	check(_near(sp[2].x, 1) and _near(sp[0].x, -1), "spacing last")
	# order
	var items := [{"kind": "fixture", "id": 12, "uid": 1, "pos": [5, 0, 0]}, {"kind": "fixture", "id": 3, "uid": 2, "pos": [9, 0, 0]},
		{"kind": "box", "uid": 3, "pos": [-1, 0, 0]}]
	check(Arrange.order(items, 0, "id").map(func(i): return i.uid) == [2, 1, 3], "order by id, objects last")
	check(Arrange.order(items, 0, "pos").map(func(i): return i.uid) == [3, 1, 2], "order by position")
	check(Arrange.order(items, 0, "pick", true).map(func(i): return i.uid) == [3, 2, 1], "pick order reversed")
	# circle
	var c := Arrange.circle([Vector3(0, 4, 0), Vector3(0, 4, 0), Vector3(0, 4, 0), Vector3(0, 4, 0)], Vector3(1, 0, 1), 2.0, 360.0)
	check(_near(c[0][0].z, 3) and _near(c[0][0].x, 1) and _near(c[0][0].y, 4), "circle start at +Z")
	check(_near(c[0][2].z, -1), "circle opposite")
	check(_near(absf(c[1][0]), 180.0), "circle faces centre %s" % c[1][0])
	var arc := Arrange.circle([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO], Vector3.ZERO, 1.0, 90.0)
	check(_near(arc[0][2].x, 1) and _near(arc[0][2].z, 0), "arc ends at 90")
	# mirror
	check(_near(Arrange.mirror_value(3, 1), -1), "mirror value")
	check(Arrange.mirror_rot(Vector3(10, 30, 5), 0) == Vector3(10, -30, -5), "mirror rotation X")
	# snap: a 2 m box whose bottom is at 6 m, fixture box 0.5 m tall hanging from its pivot
	var truss := Arrange.object_aabb({"kind": "box", "pos": [0, 7, 0], "rot": [0, 0, 0], "size": [4, 2, 0.4]})
	check(_near(truss.position.y, 6) and _near(truss.size.x, 4), "object aabb")
	var rot := Arrange.object_aabb({"kind": "box", "pos": [0, 7, 0], "rot": [0, 90, 0], "size": [4, 2, 0.4]})
	check(_near(rot.size.x, 0.4) and _near(rot.size.z, 4), "object aabb rotated")
	var floor := Arrange.object_aabb({"kind": "plane", "pos": [0, 0, 0], "rot": [0, 0, 0], "size": [20, 20]})
	var fxbox := AABB(Vector3(-0.2, 4.5, -0.2), Vector3(0.4, 0.5, 0.4))  # pivot y 5 = its top
	check(_near(Arrange.snap_y(fxbox, 5.0, [truss, floor], "hang"), 6.0), "hang under the box")
	check(_near(Arrange.snap_y(fxbox, 5.0, [truss, floor], "stand"), 5.0 + 0.01 - 4.5), "stand on the floor")
	check(Arrange.snap_y(AABB(Vector3(9, 1, 9), Vector3.ONE * 0.2), 1.0, [truss], "hang") == null, "nothing above")
	# expressions
	check(_near(Arrange.eval_expr("2.5", 9, 0, 3), 2.5), "expr value")
	check(_near(Arrange.eval_expr("+0.5", 1, 0, 3), 1.5), "expr add")
	check(_near(Arrange.eval_expr("+-0.5", 1, 0, 3), 0.5), "expr add negative")
	check(_near(Arrange.eval_expr("-=2", 1, 0, 3), -1), "expr -=")
	check(_near(Arrange.eval_expr("-5", 1, 0, 3), -5), "expr negative value")
	check(_near(Arrange.eval_expr("*2", 1.5, 0, 3), 3), "expr scale")
	check(_near(Arrange.eval_expr("-5..5", 0, 1, 3), 0) and _near(Arrange.eval_expr("-5..5", 0, 2, 3), 5), "expr range")
	check(_near(Arrange.eval_expr("0..+1.5", 0, 2, 3), 3), "expr step")
	check(Arrange.eval_expr("abc", 0, 0, 1) == null, "expr junk")
