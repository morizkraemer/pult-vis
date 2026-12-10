class_name Arrange
extends RefCounted
## Pure maths for arranging a selection: align, distribute over a range,
## fixed spacing, circle/arc, mirror, snap onto/under objects, and the
## expressions the Placement fields accept. No nodes, so it is tested headless
## (tools/test_rig.gd). Positions are Vector3, axis 0 = X, 1 = Y, 2 = Z.


## Items (rig dictionaries) in the order an arrangement walks them.
## by: "id" (fixture ID, objects after by uid), "pos" (current value on `axis`,
## ties by ID), "pick" (as given, i.e. selection order).
static func order(items: Array, axis: int, by: String, reverse := false) -> Array:
	var out := items.duplicate()
	match by:
		"id":
			out.sort_custom(func(a, b): return _id_key(a) < _id_key(b))
		"pos":
			out.sort_custom(func(a, b):
				var pa := float(a.pos[axis])
				var pb := float(b.pos[axis])
				if absf(pa - pb) > 0.0005:
					return pa < pb
				return _id_key(a) < _id_key(b))
	if reverse:
		out.reverse()
	return out


static func _id_key(it: Dictionary) -> float:
	if it.get("kind", "") == "fixture":
		return float(it.id)
	return 1.0e7 + float(it.get("uid", 0))


static func span(pos: Array, axis: int) -> Vector2:
	if pos.is_empty():
		return Vector2.ZERO
	var lo := INF
	var hi := -INF
	for p in pos:
		lo = minf(lo, p[axis])
		hi = maxf(hi, p[axis])
	return Vector2(lo, hi)


static func _with(p: Vector3, axis: int, v: float) -> Vector3:
	var q := p
	q[axis] = v
	return q


## Everyone to the lowest / centre / highest value on the axis, or to `value`.
static func align(pos: Array, axis: int, how: String, value := 0.0) -> Array:
	var s := span(pos, axis)
	var v := value
	match how:
		"min": v = s.x
		"max": v = s.y
		"center": v = (s.x + s.y) * 0.5
	return pos.map(func(p): return _with(p, axis, v))


## Evenly from `from` to `to` in the given order (one item goes to the middle).
static func distribute(pos: Array, axis: int, from: float, to: float) -> Array:
	var n := pos.size()
	var out: Array = []
	for i in n:
		var t := 0.5 if n == 1 else float(i) / float(n - 1)
		out.append(_with(pos[i], axis, lerpf(from, to, t)))
	return out


## Fixed `step` between neighbours. anchor "first" keeps the first item where
## it is, "last" the last one, "center" keeps the middle of the current span.
static func spacing(pos: Array, axis: int, step: float, anchor := "center") -> Array:
	var n := pos.size()
	if n == 0:
		return []
	var total := step * (n - 1)
	var start: float = pos[0][axis]
	match anchor:
		"last": start = float(pos[n - 1][axis]) - total
		"center":
			var s := span(pos, axis)
			start = (s.x + s.y) * 0.5 - total * 0.5
	var out: Array = []
	for i in n:
		out.append(_with(pos[i], axis, start + step * i))
	return out


## Positions on a horizontal circle/arc around `center` (Y kept). Arc 360 =
## full circle, equal gaps; otherwise first and last sit at the arc ends.
## start_deg 0 = in front of the centre (+Z), counting towards +X.
## Returns [positions, yaw_deg] where yaw turns a wall-mounted fixture
## (beam +Z) towards the centre.
static func circle(pos: Array, center: Vector3, radius: float, arc_deg := 360.0, start_deg := 0.0) -> Array:
	var n := pos.size()
	var out: Array = []
	var yaw: Array = []
	var full := absf(absf(arc_deg) - 360.0) < 0.01
	for i in n:
		var t := 0.0
		if n > 1:
			t = float(i) / float(n) if full else float(i) / float(n - 1)
		var a := deg_to_rad(start_deg + arc_deg * t)
		var p := Vector3(center.x + radius * sin(a), float(pos[i].y), center.z + radius * cos(a))
		out.append(p)
		var d := center - p
		yaw.append(rad_to_deg(atan2(d.x, d.z)) if Vector2(d.x, d.z).length() > 0.0001 else 0.0)
	return [out, yaw]


static func mirror_value(v: float, about: float) -> float:
	return 2.0 * about - v


## Rotation of something mirrored across a plane normal to `axis`.
static func mirror_rot(r: Vector3, axis: int) -> Vector3:
	match axis:
		0: return Vector3(r.x, -r.y, -r.z)
		1: return Vector3(-r.x, r.y, -r.z)
		_: return Vector3(-r.x, -r.y, r.z)


## World box of a plane/box object from its rig data (yaw only; good enough
## for snapping, objects are rarely tilted).
static func object_aabb(it: Dictionary) -> AABB:
	var s: Array = it.get("size", [1, 1, 1])
	var size := Vector3(s[0], 0.02, s[1]) if it.kind == "plane" else Vector3(s[0], s[1], s[2])
	var yaw := deg_to_rad(float(it.rot[1]))
	var c := absf(cos(yaw))
	var sn := absf(sin(yaw))
	var ext := Vector3(size.x * c + size.z * sn, size.y, size.x * sn + size.z * c)
	var p := Vector3(it.pos[0], it.pos[1], it.pos[2])
	return AABB(p - ext * 0.5, ext)


## New pivot Y so the item's box touches a surface: "hang" = top of the item
## under the bottom of the nearest object above its centre, "stand" = bottom of
## the item on the top of the nearest surface below (footprints must overlap). `box` is the item's world
## box now, `surfaces` world boxes. null when nothing is above / below.
static func snap_y(box: AABB, pivot_y: float, surfaces: Array, how: String):
	var c := box.get_center()
	var best = null
	for s in surfaces:
		var a := s as AABB
		# Footprints (X/Z) must overlap; a 0.3 m truss doesn't have to sit
		# exactly over the fixture's centre.
		if box.end.x < a.position.x - 0.001 or box.position.x > a.end.x + 0.001 or box.end.z < a.position.z - 0.001 or box.position.z > a.end.z + 0.001:
			continue
		if how == "hang":
			var bottom := a.position.y
			if bottom >= c.y - 0.001 and (best == null or bottom < best):
				best = bottom
		else:
			var top := a.end.y
			if top <= c.y + 0.001 and (best == null or top > best):
				best = top
	if best == null:
		return null
	if how == "hang":
		return pivot_y + (float(best) - box.end.y)
	return pivot_y + (float(best) - box.position.y)


## Value typed into a Placement field for item i of n (in ID order):
##   "3"     everyone to 3        "+0.5" / "+-0.5"  add to each
##   "*2"    scale each           "-5..5" spread evenly from -5 to 5
##   "5..+1" start at 5, +1 per item (step)
## null when it doesn't parse.
static func eval_expr(text: String, cur: float, i: int, n: int):
	var t := text.strip_edges().replace(" ", "").replace(",", ".")
	if t == "":
		return null
	var dots := t.find("..")
	if dots > 0:
		var a := t.substr(0, dots)
		var b := t.substr(dots + 2)
		if not a.is_valid_float():
			return null
		if b.begins_with("+") and b.substr(1).is_valid_float():
			return float(a) + float(b.substr(1)) * i
		if not b.is_valid_float():
			return null
		return lerpf(float(a), float(b), 0.5 if n <= 1 else float(i) / float(n - 1))
	if t.begins_with("+=") or t.begins_with("-="):
		var d := t.substr(2)
		return (cur + float(d) * (1.0 if t[0] == "+" else -1.0)) if d.is_valid_float() else null
	if t.begins_with("+"):
		var d := t.substr(1)
		return cur + float(d) if d.is_valid_float() else null
	if t.begins_with("*"):
		var d := t.substr(1)
		return cur * float(d) if d.is_valid_float() else null
	if t.begins_with("/"):
		var d := t.substr(1)
		return cur / float(d) if d.is_valid_float() and absf(float(d)) > 0.000001 else null
	return float(t) if t.is_valid_float() else null
