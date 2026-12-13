class_name RigScene
extends Node3D
## Builds and updates the 3D nodes for a Rig: fixtures (VisFixture + a pick
## box), planes/boxes (scenery colliders), haze boxes (HazeBox + pick area +
## outline). Drives fixtures from DMX every frame.

## Physics layers: 1 scenery (beams stop there), 2 fixture pick boxes, 3 haze pick areas.
const PICK_MASK := 1 | 2 | 4
## Render layer 3: editor-only helpers (haze box outlines), hidden in Live mode.
const EDITOR_LAYER := 4
const SEL_COLOR := Color(0.91, 0.77, 0.28)

static var _types := {}   # path -> GdtfType (null when it failed)

var rig: Rig
var dmx: DmxInput
var stage: Stage
var selection: Array = []:
	set(v):
		selection = v
		_update_selection()

## Hides the selection highlight (Live mode) without dropping the selection.
var show_selection := true:
	set(v):
		show_selection = v
		_update_selection()

var _nodes := {}          # uid -> Node3D
## Test light per fixture uid (TestLight params), set by the editor.
var test_light := {}
var _keys := {}           # uid -> String (rebuild key)
var _sel_mat: StandardMaterial3D


static func gdtf_type(path: String) -> GdtfType:
	if not _types.has(path):
		_types[path] = GdtfType.load_file(path) if FileAccess.file_exists(path) else null
	return _types[path]


func _init(r: Rig, d: DmxInput) -> void:
	rig = r
	dmx = d


func _ready() -> void:
	stage = Stage.new()
	stage.venue = false
	add_child(stage)
	_sel_mat = StandardMaterial3D.new()
	_sel_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_sel_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_sel_mat.albedo_color = Color(SEL_COLOR, 0.28)
	rig.changed.connect(sync)
	sync()


func node_for(uid: int) -> Node3D:
	return _nodes.get(uid)


func sync() -> void:
	var seen := {}
	var universes := {}
	for it in rig.items:
		seen[it.uid] = true
		var key := _key(it)
		if _keys.get(it.uid, "") != key:
			if _nodes.has(it.uid):
				_nodes[it.uid].queue_free()
			_nodes[it.uid] = _build(it)
			_keys[it.uid] = key
		_place(_nodes[it.uid], it)
		if it.kind == "fixture":
			universes[int(it.universe)] = true
	for uid in _nodes.keys():
		if not seen.has(uid):
			_nodes[uid].queue_free()
			_nodes.erase(uid)
			_keys.erase(uid)
	dmx.set_wanted_universes(universes.keys())
	_update_selection()


func _key(it: Dictionary) -> String:
	match it.kind:
		"fixture":
			return "f|%s|%s" % [it.gdtf, it.mode]
		"truss":
			return "t|%s|%s|%.2f" % [it.style, it.piece, it.length]
		_:
			return it.kind


func _build(it: Dictionary) -> Node3D:
	var n: Node3D
	match it.kind:
		"fixture":
			n = _build_fixture(it)
		"haze":
			n = _build_haze()
		"truss":
			n = _build_truss(it)
		_:
			n = _build_solid(it.kind)
	n.set_meta("uid", it.uid)
	return n


func _build_fixture(it: Dictionary) -> Node3D:
	var t := gdtf_type(it.gdtf)
	var fx := VisFixture.new()
	add_child(fx)
	if t == null:
		# Missing GDTF: a small red box so it can still be selected and fixed.
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(0.3, 0.3, 0.3)
		mi.mesh = bm
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.6, 0.1, 0.1)
		mi.material_override = m
		fx.add_child(mi)
		fx._meshes.append(mi)   # so it shows the selection highlight and bounds
		_pick_box(fx, AABB(Vector3(-0.15, -0.15, -0.15), Vector3(0.3, 0.3, 0.3)))
		return fx
	fx.setup(t, it.mode)
	var box := fx.get_aabb()   # at the origin, so this is the local box
	_pick_box(fx, box.grow(0.03))
	return fx


func _pick_box(parent: Node3D, box: AABB) -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 2
	body.collision_mask = 0
	var cs := CollisionShape3D.new()
	var sh := BoxShape3D.new()
	sh.size = box.size.max(Vector3(0.1, 0.1, 0.1))
	cs.shape = sh
	cs.position = box.get_center()
	body.add_child(cs)
	body.name = "Pick"
	parent.add_child(body)


func _build_solid(kind: String) -> Node3D:
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	add_child(body)
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	var mat := StandardMaterial3D.new()
	if kind == "plane":
		mi.mesh = PlaneMesh.new()
		mat.albedo_color = Color(0.09, 0.09, 0.095)
		mat.roughness = 0.2
		mat.metallic_specular = 0.7
		# Both sides: a plane used as a ceiling, wall or screen must not turn
		# see-through when viewed from below or behind (Moriz, 13 Dec).
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	else:
		mi.mesh = BoxMesh.new()
		mat.albedo_color = Color(0.14, 0.14, 0.15)
		mat.roughness = 0.6
	mi.material_override = mat
	body.add_child(mi)
	var cs := CollisionShape3D.new()
	cs.name = "Shape"
	cs.shape = BoxShape3D.new()
	body.add_child(cs)
	return body


## Truss piece: shared cached mesh + one box collider (layer 1, so it can be
## picked and beams stop at it).
func _build_truss(it: Dictionary) -> Node3D:
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	add_child(body)
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = Truss.mesh_for(it)
	mi.material_override = Truss.material()
	body.add_child(mi)
	var box := Truss.local_aabb(it)
	var cs := CollisionShape3D.new()
	cs.name = "Shape"
	var sh := BoxShape3D.new()
	sh.size = box.size.max(Vector3(0.05, 0.05, 0.05))
	cs.shape = sh
	cs.position = box.get_center()
	body.add_child(cs)
	return body


## Distance from each fixture's origin up to the top of its body (its clamp
## point when hanging), from the built nodes. uid -> metres.
func clamp_offsets(uids: Array) -> Dictionary:
	var out := {}
	for uid in uids:
		var n = _nodes.get(uid)
		if n is VisFixture:
			# in the fixture's own frame (rot 0 = hanging), so it is right even
			# for a fixture that currently stands or sits on a wall
			var fx := n as VisFixture
			var inv := fx.global_transform.affine_inverse()
			var top := -INF
			for m in fx._meshes:
				if is_instance_valid(m) and m.mesh != null:
					top = maxf(top, (inv * m.global_transform * m.get_aabb()).end.y)
			out[uid] = top if top > -INF else 0.15
	return out


func _build_haze() -> Node3D:
	var hb := HazeBox.new()
	add_child(hb)
	var area := Area3D.new()
	area.collision_layer = 4
	area.collision_mask = 0
	area.monitoring = false
	var cs := CollisionShape3D.new()
	cs.name = "Shape"
	cs.shape = BoxShape3D.new()
	area.add_child(cs)
	area.name = "Pick"
	hb.add_child(area)
	var outline := MeshInstance3D.new()
	outline.name = "Outline"
	outline.layers = EDITOR_LAYER
	outline.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	hb.add_child(outline)
	return hb


func _place(n: Node3D, it: Dictionary) -> void:
	var p: Array = it.pos
	var r: Array = it.rot
	n.position = Vector3(p[0], p[1], p[2])
	n.rotation_degrees = Vector3(r[0], r[1], r[2])
	match it.kind:
		"fixture":
			if n is VisFixture:
				(n as VisFixture).set_optics(float(it.get("beam_angle", 0.0)), float(it.get("field_angle", 0.0)))
		"plane", "box":
			var s: Array = it.size
			var size := Vector3(s[0], 0.02, s[1]) if it.kind == "plane" else Vector3(s[0], s[1], s[2])
			var mi: MeshInstance3D = n.get_node("Mesh")
			if it.kind == "plane":
				(mi.mesh as PlaneMesh).size = Vector2(s[0], s[1])
			else:
				(mi.mesh as BoxMesh).size = size
			((n.get_node("Shape") as CollisionShape3D).shape as BoxShape3D).size = size
		"haze":
			var hb := n as HazeBox
			var s: Array = it.size
			var size := Vector3(s[0], s[1], s[2])
			if hb.size != size:
				hb.size = size
				((hb.get_node("Pick/Shape") as CollisionShape3D).shape as BoxShape3D).size = size
				_outline(hb.get_node("Outline"), size, it.uid in selection)
			if hb.density != float(it.density):
				hb.density = it.density
			if hb.variation != float(it.variation):
				hb.variation = it.variation


func _outline(mi: MeshInstance3D, size: Vector3, sel: bool) -> void:
	var im := ImmediateMesh.new()
	var h := size * 0.5
	var c := [Vector3(-h.x, -h.y, -h.z), Vector3(h.x, -h.y, -h.z), Vector3(h.x, -h.y, h.z), Vector3(-h.x, -h.y, h.z),
		Vector3(-h.x, h.y, -h.z), Vector3(h.x, h.y, -h.z), Vector3(h.x, h.y, h.z), Vector3(-h.x, h.y, h.z)]
	var e := [[0, 1], [1, 2], [2, 3], [3, 0], [4, 5], [5, 6], [6, 7], [7, 4], [0, 4], [1, 5], [2, 6], [3, 7]]
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = SEL_COLOR if sel else Color(0.36, 0.5, 0.68)
	im.surface_begin(Mesh.PRIMITIVE_LINES, m)
	for pair in e:
		im.surface_add_vertex(c[pair[0]])
		im.surface_add_vertex(c[pair[1]])
	im.surface_end()
	mi.mesh = im


func _update_selection() -> void:
	for uid in _nodes:
		var n: Node3D = _nodes[uid]
		var sel: bool = show_selection and uid in selection
		if n is VisFixture:
			if (n as VisFixture).selected != sel:
				(n as VisFixture).selected = sel
		elif n is HazeBox:
			_outline(n.get_node("Outline"), (n as HazeBox).size, sel)
		else:
			var mi: MeshInstance3D = n.get_node_or_null("Mesh")
			if mi:
				mi.material_overlay = _sel_mat if sel else null


## World-space centre and bounds of items.
func bounds(uids: Array) -> AABB:
	var box := AABB()
	var first := true
	for uid in uids:
		var n: Node3D = _nodes.get(uid)
		if n == null:
			continue
		var b: AABB
		if n is VisFixture:
			b = (n as VisFixture).get_aabb()
		else:
			b = AABB(n.global_position, Vector3.ZERO)
		box = b if first else box.merge(b)
		first = false
	return box


func _process(delta: float) -> void:
	for it in rig.items:
		if it.kind != "fixture":
			continue
		var n = _nodes.get(it.uid)
		if n is VisFixture and (n as VisFixture).fixture_type != null:
			(n as VisFixture).apply_dmx(dmx, int(it.universe), int(it.address), delta, test_light.get(it.uid, {}))


## Live readout for the selection panel: attribute -> short text.
func live_values(uid: int) -> String:
	var n = _nodes.get(uid)
	if not (n is VisFixture):
		return ""
	var fx := n as VisFixture
	var parts: PackedStringArray = []
	var seen := {}
	for geo in fx._values:
		var vals: Dictionary = fx._values[geo]
		for a in ["Dimmer", "Pan", "Tilt", "Zoom", "Shutter1", "Color1", "Gobo1", "ColorAdd_R", "ColorAdd_G", "ColorAdd_B"]:
			if not vals.has(a) or seen.has(a):
				continue
			seen[a] = true
			var v: Dictionary = vals[a]
			match a:
				"Dimmer": parts.append("Dim %.0f %%" % (v.frac * 100.0))
				"Pan", "Tilt": parts.append("%s %.0f°" % [a, v.phys])
				"Zoom": parts.append("Zoom %.0f°" % v.phys)
				"ColorAdd_R", "ColorAdd_G", "ColorAdd_B": parts.append("%s %.0f %%" % [a.right(1), v.frac * 100.0])
				_: parts.append(String(v.name))
	return " · ".join(parts)
