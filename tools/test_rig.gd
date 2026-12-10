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
	_arrange_tests()
	print("rig tests: %d checks, %d failed" % [_n, _fails])
	quit(1 if _fails > 0 else 0)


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
