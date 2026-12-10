class_name Truss
extends RefCounted
## Procedural aluminium truss pieces (merged meshes, cached and shared by all
## pieces with the same style/piece/length, so a rig of 40 segments is 40 cheap
## draw calls of a handful of meshes).
##
## Rig item fields (kind "truss"):
##   style: "F34" (4 chord box), "F44" (4 chord 40 cm), "F33" (triangle), "F32" (ladder)
##   piece: "straight" | "corner" | "tower"
##   length: metres (straight: along local +X centred on pos; tower: height up from pos;
##           corner: ignored, a cube the size of the section)
##
## Local frame of a straight: axis along X, centred on the item position. Bottom
## chord(s) at y = -half section. Tower: base plate on the floor at the item position,
## truss going up along +Y.

const STYLES := {
	# outer width (chord outside to outside), chord radius, brace radius, bay length
	"F34": {"w": 0.29, "chords": 4, "cr": 0.025, "br": 0.008, "bay": 0.5, "label": "F34 box (29 cm, 4 chord)"},
	"F44": {"w": 0.40, "chords": 4, "cr": 0.025, "br": 0.0095, "bay": 0.7, "label": "F44 box (40 cm, 4 chord)"},
	"F33": {"w": 0.29, "chords": 3, "cr": 0.025, "br": 0.008, "bay": 0.5, "label": "F33 triangle (29 cm, 3 chord)"},
	"F32": {"w": 0.29, "chords": 2, "cr": 0.025, "br": 0.008, "bay": 0.5, "label": "F32 ladder (29 cm, 2 chord)"},
}
const PIECES := ["straight", "corner", "tower"]
const BASE_PLATE := 0.8       # tower base plate edge (m)
const CHORD_SIDES := 10
const BRACE_SIDES := 6

static var _meshes := {}      # key -> ArrayMesh
static var _material: StandardMaterial3D


static func material() -> StandardMaterial3D:
	if _material == null:
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.78, 0.8, 0.82)
		m.metallic = 0.75   # some diffuse, so beams and spill light it in a dark room
		m.roughness = 0.35
		m.anisotropy_enabled = true   # brushed aluminium streaks along the tubes
		m.anisotropy = 0.45
		m.cull_mode = BaseMaterial3D.CULL_DISABLED   # cheap insurance against flipped caps
		_material = m
	return _material


static func style_of(it: Dictionary) -> Dictionary:
	return STYLES.get(String(it.get("style", "F34")), STYLES.F34)


## Chord centre-to-centre spacing.
static func spacing(style: Dictionary) -> float:
	return float(style.w) - 2.0 * float(style.cr)


## Chord centres in the section plane (y up, z depth), relative to the axis.
static func section(style: Dictionary) -> Array:
	var s := spacing(style)
	var h := s * 0.5
	match int(style.chords):
		2:
			return [Vector2(h, 0.0), Vector2(-h, 0.0)]            # ladder standing up: top, bottom
		3:
			var th := s * 0.8660254
			# apex up, two bottom chords; centred on the bounding box
			return [Vector2(th * 0.5, 0.0), Vector2(-th * 0.5, -h), Vector2(-th * 0.5, h)]
		_:
			return [Vector2(h, -h), Vector2(h, h), Vector2(-h, h), Vector2(-h, -h)]


## Size of the piece's local bounding box (for the pick/collision shape) and its centre.
static func local_aabb(it: Dictionary) -> AABB:
	var st := style_of(it)
	var w := float(st.w)
	var length := maxf(float(it.get("length", 3.0)), 0.1)
	match String(it.get("piece", "straight")):
		"corner":
			return AABB(Vector3(-w, -w, -w) * 0.5, Vector3(w, w, w))
		"tower":
			var bp := maxf(BASE_PLATE, w)
			return AABB(Vector3(-bp * 0.5, 0.0, -bp * 0.5), Vector3(bp, length, bp))
		_:
			var depth := w if int(st.chords) != 2 else float(st.cr) * 2.0
			return AABB(Vector3(-length * 0.5, -w * 0.5, -depth * 0.5), Vector3(length, w, depth))


static func mesh_for(it: Dictionary) -> ArrayMesh:
	var style := String(it.get("style", "F34"))
	var piece := String(it.get("piece", "straight"))
	var length := snappedf(maxf(float(it.get("length", 3.0)), 0.1), 0.01)
	var key := "%s|%s|%.2f" % [style, piece, length if piece != "corner" else 0.0]
	if not _meshes.has(key):
		_meshes[key] = _build(STYLES.get(style, STYLES.F34), piece, length)
	return _meshes[key]


static func _build(st: Dictionary, piece: String, length: float) -> ArrayMesh:
	var s := SurfaceTool.new()
	s.begin(Mesh.PRIMITIVE_TRIANGLES)
	match piece:
		"corner":
			_corner(s, st)
		"tower":
			var basis := Basis(Vector3.UP, Vector3.LEFT, Vector3.BACK)   # axis X -> world Y
			var w := float(st.w)
			var plate_t := 0.012
			_straight(s, st, length - 2.0 * plate_t, Transform3D(basis, Vector3(0, length * 0.5, 0)))
			var bp := maxf(BASE_PLATE, w)
			_box(s, Vector3(0, plate_t * 0.5, 0), Vector3(bp, plate_t, bp))
			_box(s, Vector3(0, length - plate_t * 0.5, 0), Vector3(w + 0.04, plate_t, w + 0.04))
		_:
			_straight(s, st, length, Transform3D.IDENTITY)
	s.generate_tangents()
	return s.commit()


static func _p(t: Transform3D, x: float, c: Vector2) -> Vector3:
	return t * Vector3(x, c.x, c.y)


## Straight segment along local X, centred, transformed by t.
static func _straight(s: SurfaceTool, st: Dictionary, length: float, t: Transform3D) -> void:
	var cs := section(st)
	var cr := float(st.cr)
	var br := float(st.br)
	var x0 := -length * 0.5
	var x1 := length * 0.5
	var coupler := 0.06   # conical coupler / end plate zone
	for c in cs:
		_tube(s, _p(t, x0, c), _p(t, x1, c), cr, CHORD_SIDES)
		# coupler sleeves at both ends: a bit thicker
		_tube(s, _p(t, x0, c), _p(t, x0 + coupler, c), cr * 1.25, CHORD_SIDES)
		_tube(s, _p(t, x1 - coupler, c), _p(t, x1, c), cr * 1.25, CHORD_SIDES)
	var inner := length - 2.0 * coupler
	var bays := maxi(1, int(round(inner / float(st.bay))))
	var bay := inner / bays
	var n := cs.size()
	var faces := n if n > 2 else 1
	for i in bays:
		var a := x0 + coupler + bay * i
		var b := a + bay
		for f in faces:
			var c0: Vector2 = cs[f]
			var c1: Vector2 = cs[(f + 1) % n]
			# diagonals meet the chord surface, not its centre
			var e0 := c0 + (c1 - c0).normalized() * cr * 0.8
			var e1 := c1 + (c0 - c1).normalized() * cr * 0.8
			if (i + f) % 2 == 0:
				_tube(s, _p(t, a, e0), _p(t, b, e1), br, BRACE_SIDES)
			else:
				_tube(s, _p(t, a, e1), _p(t, b, e0), br, BRACE_SIDES)
	# end frames (horizontals) at both ends of the braced zone
	for x in [x0 + coupler, x1 - coupler]:
		for f in faces:
			var c0: Vector2 = cs[f]
			var c1: Vector2 = cs[(f + 1) % n]
			_tube(s, _p(t, x, c0), _p(t, x, c1), br * 1.3, BRACE_SIDES)


## Box corner block (works as corner, T or cross): 12 chord edges + a diagonal per face.
static func _corner(s: SurfaceTool, st: Dictionary) -> void:
	var cr := float(st.cr)
	var h := spacing(st) * 0.5
	var c := []
	for i in 8:
		c.append(Vector3(h if (i & 1) != 0 else -h, h if (i & 2) != 0 else -h, h if (i & 4) != 0 else -h))
	for i in 8:
		for bit in [1, 2, 4]:
			if (i & bit) == 0:
				_tube(s, c[i], c[i | bit], cr, CHORD_SIDES)
	# face diagonals
	var faces := [[0, 3], [4, 7], [0, 5], [2, 7], [0, 6], [1, 7]]
	for f in faces:
		_tube(s, c[f[0]], c[f[1]], float(st.br) * 1.2, BRACE_SIDES)
	# corner nodes
	for p in c:
		_box(s, p, Vector3.ONE * cr * 2.6)


static func _tube(s: SurfaceTool, a: Vector3, b: Vector3, r: float, sides: int) -> void:
	var axis := b - a
	var len := axis.length()
	if len < 0.0001:
		return
	var d := axis / len
	var ref := Vector3.UP if absf(d.y) < 0.9 else Vector3.RIGHT
	var u := d.cross(ref).normalized()
	var v := d.cross(u).normalized()
	for i in sides:
		var a0 := TAU * float(i) / sides
		var a1 := TAU * float(i + 1) / sides
		var n0 := u * cos(a0) + v * sin(a0)
		var n1 := u * cos(a1) + v * sin(a1)
		var uv0 := float(i) / sides
		var uv1 := float(i + 1) / sides
		s.set_normal(n0); s.set_uv(Vector2(uv0, 0)); s.add_vertex(a + n0 * r)
		s.set_normal(n0); s.set_uv(Vector2(uv0, len)); s.add_vertex(b + n0 * r)
		s.set_normal(n1); s.set_uv(Vector2(uv1, 0)); s.add_vertex(a + n1 * r)
		s.set_normal(n1); s.set_uv(Vector2(uv1, 0)); s.add_vertex(a + n1 * r)
		s.set_normal(n0); s.set_uv(Vector2(uv0, len)); s.add_vertex(b + n0 * r)
		s.set_normal(n1); s.set_uv(Vector2(uv1, len)); s.add_vertex(b + n1 * r)


static func _box(s: SurfaceTool, centre: Vector3, size: Vector3) -> void:
	var h := size * 0.5
	var axes := [Vector3.RIGHT, Vector3.UP, Vector3.BACK]
	for ax in 3:
		for sgn in [-1.0, 1.0]:
			var n: Vector3 = axes[ax] * sgn
			var u: Vector3 = axes[(ax + 1) % 3]
			var v: Vector3 = axes[(ax + 2) % 3]
			if sgn < 0:
				var tmp := u
				u = v
				v = tmp
			var c := centre + n * h[ax]
			var pu := u * h[(ax + 1) % 3]
			var pv := v * h[(ax + 2) % 3]
			var q := [c - pu - pv, c + pu - pv, c + pu + pv, c - pu + pv]
			for k in [0, 2, 1, 0, 3, 2]:
				s.set_normal(n)
				s.set_uv(Vector2(0, 0))
				s.add_vertex(q[k])


# ---------------------------------------------------------------- hanging

## World-space lines a fixture can hang under: [[a, b], ...] (the underside of each
## bottom chord of a horizontal straight; towers and corners have none).
static func hang_lines(it: Dictionary) -> Array:
	if String(it.get("piece", "straight")) != "straight":
		return []
	var st := style_of(it)
	var length := maxf(float(it.get("length", 3.0)), 0.1)
	var p: Array = it.get("pos", [0, 0, 0])
	var r: Array = it.get("rot", [0, 0, 0])
	var t := Transform3D(Basis.from_euler(Vector3(deg_to_rad(r[0]), deg_to_rad(r[1]), deg_to_rad(r[2]))), Vector3(p[0], p[1], p[2]))
	var cs := section(st)
	var lowest := INF
	for c in cs:
		lowest = minf(lowest, c.x)
	var out: Array = []
	for c in cs:
		if c.x > lowest + 0.001:
			continue
		var a := t * Vector3(-length * 0.5, c.x, c.y)
		var b := t * Vector3(length * 0.5, c.x, c.y)
		if absf(a.y - b.y) > 0.25 * length:
			continue   # steep / vertical: not a hang line
		# underside of the chord: one chord radius below its centre, in world down
		var down := Vector3(0, -float(st.cr), 0)
		out.append([a + down, b + down])
	return out


## Closest point on any hang line of `trusses` to world point p: {point, dist, line}. Empty if none.
static func nearest_hang_point(trusses: Array, p: Vector3) -> Dictionary:
	var best := {}
	for it in trusses:
		for line in hang_lines(it):
			var q := Geometry3D.get_closest_point_to_segment(p, line[0], line[1])
			var d := q.distance_to(p)
			if best.is_empty() or d < best.dist:
				best = {"point": q, "dist": d, "line": line}
	return best
