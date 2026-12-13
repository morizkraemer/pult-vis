class_name VisFixture
extends Node3D
## One patched fixture: builds the GDTF geometry tree (models or primitives,
## axes, beams) and applies DMX to it every frame.
##
## Place it like a hanging fixture: the node's origin is the GDTF origin
## (usually the top of the base / the clamp point), beam down (-Y in Godot).
## For a floor-standing fixture rotate it 180° about X or Z.

const StageScript := preload("res://src/stage.gd")

const BEAM_ENERGY_PER_LM := 100.0 / 7000.0
## Godot's froxel fog only adds a soft glow around the crisp shader beam.
const BEAM_FOG_ENERGY := 3.0
const BEAM_RANGE := 30.0
const BEAM_ATTENUATION := 1.0
const BEAM_ANGLE_ATTENUATION := 0.6
const MAX_THROW := 30.0
## Pan/tilt follow DMX with this time constant (s): smooths 30-44 Hz steps.
const MOVE_SMOOTH := 0.04

## Additive colour channels: attribute suffix -> emitter colour (linear-ish).
const EMITTERS := {
	"R": Color(1, 0, 0), "G": Color(0, 1, 0), "B": Color(0, 0, 1), "W": Color(1, 1, 1),
	"WW": Color(1, 0.78, 0.55), "CW": Color(0.85, 0.92, 1), "A": Color(1, 0.55, 0), "UV": Color(0.3, 0, 1),
	"C": Color(0, 1, 1), "M": Color(1, 0, 1), "Y": Color(1, 1, 0), "RY": Color(1, 0.45, 0),
	"GY": Color(0.6, 1, 0), "GC": Color(0, 1, 0.55), "BC": Color(0, 0.55, 1), "BM": Color(0.55, 0, 1),
	"RM": Color(1, 0, 0.55), "L": Color(0.75, 1, 0), "Lime": Color(0.75, 1, 0),
}

## Render layer of beam cones and halos (editor Solid/ortho views hide it).
const BEAM_LAYER := 2
## Physics layer beams stop at (scenery). Editor pick boxes use other layers.
const SCENERY_MASK := 1

var fixture_type: GdtfType
var mode_name := ""
## Floor height used for the beam length when nothing is hit.
var floor_y := 0.0
var selected := false:
	set(v):
		selected = v
		_update_highlight()

var _mode := {}
var _root: Node3D
## geometry name -> Node3D (references and unique names; first wins)
var _nodes := {}
## Beams: Array of {node, light, cone, lens_mat, angle, lumens, radius}
var _beams: Array = []
## Axes: geometry name -> {node, rest: Basis, pan, tilt (current deg), tpan, ttilt (target deg)}
var _axes := {}
var _meshes: Array[MeshInstance3D] = []
var _highlight_mat: StandardMaterial3D
## Decoded values this frame: geometry name -> {attribute -> info}
var _values := {}
var _gobo_cache := {}


func _exit_tree() -> void:
	_free_occlusion()


func _free_occlusion() -> void:
	for b in _beams:
		_free_emitter_occ(b.main)
		for f in b.facets:
			_free_emitter_occ(f)


func _free_emitter_occ(e: Dictionary) -> void:
	if e.has("occ_row"):
		BeamFX.free_occlusion_row(e.occ_row)
		e.erase("occ_row")
		e.erase("occ_key")


func setup(t: GdtfType, mode: String) -> void:
	fixture_type = t
	_mode = t.get_mode(mode)
	mode_name = _mode.get("name", "")
	if _root:
		_root.queue_free()
	_nodes.clear()
	_chains.clear()
	_idle_key = []
	_free_occlusion()
	_beams.clear()
	_axes.clear()
	_meshes.clear()
	_root = Node3D.new()
	_root.name = "GDTF"
	# GDTF is Z-up; Godot is Y-up. GDTF (x, y, z) -> Godot (x, z, -y).
	_root.rotation.x = -PI / 2.0
	add_child(_root)
	var g: Dictionary = _mode.get("geometry", {})
	if not g.is_empty():
		_build(g, _root)
	_add_fallback_beams()
	_share_lumens()
	_fit_lenses()
	_update_highlight()


func channel_count() -> int:
	return fixture_type.channel_count(mode_name) if fixture_type else 0


## World-space bounds of the fixture's meshes.
func get_aabb() -> AABB:
	var box := AABB()
	var first := true
	for m in _meshes:
		if not is_instance_valid(m) or m.mesh == null:
			continue
		var b: AABB = m.global_transform * m.get_aabb()
		box = b if first else box.merge(b)
		first = false
	return box if not first else AABB(global_position - Vector3.ONE * 0.15, Vector3.ONE * 0.3)


# ---------------------------------------------------------------- building

func _build(g: Dictionary, parent: Node3D) -> void:
	var n := Node3D.new()
	n.name = String(g.name).validate_node_name() if g.name != "" else "Geometry"
	n.transform = g.transform
	parent.add_child(n)
	if not _nodes.has(g.name):
		_nodes[g.name] = n
	n.set_meta("gdtf_name", g.name)
	if g.type == "Axis":
		_axes[g.name] = {"node": n, "rest": n.basis, "pan": 0.0, "tilt": 0.0, "tpan": 0.0, "ttilt": 0.0, "has_pan": false, "has_tilt": false}
	if g.model != "" and fixture_type.models.has(g.model):
		_add_model(fixture_type.models[g.model], n, g.type == "Beam")
	if g.type == "Beam":
		_add_beam(n, g)
	for c in g.children:
		_build(c, n)


func _add_model(m: Dictionary, parent: Node3D, is_beam: bool) -> void:
	var dims := Vector3(m.length, m.width, m.height)
	var bytes := fixture_type.model_gltf(m.file)
	if bytes.size() > 0:
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		if doc.append_from_buffer(bytes, "", state) == OK:
			var scene := doc.generate_scene(state)
			if scene is Node3D:
				var wrap := Node3D.new()
				wrap.name = "Model"
				# glTF is Y-up: turn it into the GDTF Z-up frame.
				wrap.rotation.x = PI / 2.0
				parent.add_child(wrap)
				wrap.add_child(scene)
				var box := _scene_aabb(scene)
				# Scale to the model's dimensions (X = length, Z(GDTF) = height = glTF Y, Y(GDTF) = width = glTF -Z).
				if dims.x > 0.0 and box.size.x > 0.0001 and dims.y > 0.0 and dims.z > 0.0:
					scene.scale = Vector3(dims.x / box.size.x, dims.z / maxf(box.size.y, 0.0001), dims.y / maxf(box.size.z, 0.0001))
				_collect_meshes(scene)
				_restyle(scene)
				return
	if is_beam:
		return  # the lens disc stands in for a beam's model
	_add_primitive(m.primitive, dims, parent)


func _scene_aabb(n: Node) -> AABB:
	var box := AABB()
	var first := true
	for c in n.find_children("*", "MeshInstance3D", true, false):
		var mi := c as MeshInstance3D
		var t := Transform3D.IDENTITY
		var p: Node = mi
		while p != n and p is Node3D:
			t = (p as Node3D).transform * t
			p = p.get_parent()
		var b: AABB = t * mi.get_aabb()
		box = b if first else box.merge(b)
		first = false
	return box


## GDTF models are mostly untextured light grey: draw them as dark fixture
## bodies, keep textured materials.
func _restyle(n: Node) -> void:
	for c in n.find_children("*", "MeshInstance3D", true, false):
		var mi := c as MeshInstance3D
		if mi.mesh == null:
			continue
		for i in mi.mesh.get_surface_count():
			var m := mi.mesh.surface_get_material(i) as BaseMaterial3D
			if m == null or m.albedo_texture == null:
				mi.set_surface_override_material(i, body_material())


func _collect_meshes(n: Node) -> void:
	for c in n.find_children("*", "MeshInstance3D", true, false):
		_meshes.append(c)


static var _body_mat: StandardMaterial3D
static var _dark_mat: StandardMaterial3D


static func body_material() -> StandardMaterial3D:
	if _body_mat == null:
		_body_mat = StandardMaterial3D.new()
		_body_mat.albedo_color = Color(0.13, 0.13, 0.14)
		_body_mat.metallic = 0.55
		_body_mat.roughness = 0.42
		_dark_mat = StandardMaterial3D.new()
		_dark_mat.albedo_color = Color(0.05, 0.05, 0.055)
		_dark_mat.roughness = 0.3
		_dark_mat.metallic = 0.2
	return _body_mat


## Primitive in the GDTF frame, centred on the geometry origin.
func _add_primitive(kind: String, d: Vector3, parent: Node3D) -> void:
	var mat := body_material()
	if d.x <= 0.0 or d.y <= 0.0 or d.z <= 0.0:
		d = Vector3(0.2, 0.2, 0.2)
	match kind:
		"Yoke":
			var arm := 0.035
			_box(Vector3(d.x, d.y, arm), Vector3(0, 0, d.z / 2.0 - arm / 2.0), parent, mat)
			for s in [-1.0, 1.0]:
				_box(Vector3(arm, d.y, d.z), Vector3(s * (d.x / 2.0 - arm / 2.0), 0, 0), parent, mat)
		"Head", "Conventional", "Conventional1_1", "Cylinder", "Scanner", "Scanner1_1":
			var r := minf(d.x, d.y) / 2.0
			var cm := CylinderMesh.new()
			cm.top_radius = r
			cm.bottom_radius = r * (0.92 if kind.begins_with("Head") else 1.0)
			cm.height = d.z
			cm.radial_segments = 28
			var mi := _mesh(cm, parent, mat)
			mi.rotation.x = PI / 2.0
			if kind == "Head":
				# A dark front ring so the lens reads as recessed.
				var ring := CylinderMesh.new()
				ring.top_radius = r * 0.97
				ring.bottom_radius = r * 0.97
				ring.height = 0.012
				ring.radial_segments = 28
				var rmi := _mesh(ring, parent, _dark_mat)
				rmi.rotation.x = PI / 2.0
				rmi.position.z = -d.z / 2.0 - 0.004
		"Sphere":
			var sm := SphereMesh.new()
			sm.radius = minf(d.x, minf(d.y, d.z)) / 2.0
			sm.height = sm.radius * 2.0
			_mesh(sm, parent, mat)
		"Pigtail":
			_box(Vector3(d.x, d.y, d.z) * 0.6, Vector3.ZERO, parent, _dark_mat)
		_:  # Base, Cube, Undefined, Base1_1 …
			_box(d, Vector3.ZERO, parent, mat)


func _box(size: Vector3, pos: Vector3, parent: Node3D, mat: Material) -> MeshInstance3D:
	var bm := BoxMesh.new()
	bm.size = size
	var mi := _mesh(bm, parent, mat)
	mi.position = pos
	return mi


func _mesh(m: Mesh, parent: Node3D, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = m
	mi.material_override = mat
	parent.add_child(mi)
	_meshes.append(mi)
	return mi


func _add_beam(n: Node3D, g: Dictionary) -> void:
	var angle: float = clampf(g.get("beam_angle", 25.0), 1.0, 120.0)
	var lumens: float = maxf(g.get("lumens", 10000.0), 100.0)
	var radius: float = clampf(g.get("beam_radius", 0.05), 0.01, 0.5)
	# Field angle (10 % point). Many GDTFs repeat the beam angle or list a
	# tight field for washes; real optics by type: LED pars and washes fall off
	# softly (field ~1.6-2x beam), profiles/spots are hard (~1.15x), beams ~1.05x.
	var btype := String(g.get("beam_type", "Wash"))
	var min_ratio: float = {"Wash": 1.6, "PC": 1.7, "Fresnel": 1.9, "Spot": 1.12, "Beam": 1.05, "Rectangle": 1.3, "None": 1.6}.get(btype, 1.4)
	var field: float = clampf(g.get("field_angle", angle), angle, 160.0)
	if field < angle * min_ratio:
		field = minf(angle * min_ratio, 160.0)
	var main := _make_emitter(n, angle, field, radius)
	# Emissive lens disc facing -Z (out of the fixture).
	var disc := CylinderMesh.new()
	disc.top_radius = radius
	disc.bottom_radius = radius
	disc.height = 0.004
	disc.radial_segments = 28
	var lens_mat := StandardMaterial3D.new()
	lens_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	lens_mat.albedo_color = Color(0.02, 0.02, 0.025)
	var lens := MeshInstance3D.new()
	lens.mesh = disc
	lens.material_override = lens_mat
	lens.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	lens.rotation.x = PI / 2.0
	lens.position.z = -0.003
	# Line sources (LED tubes, battens): a long, thin beam model glows along
	# its whole length instead of a round lens.
	var m: Dictionary = fixture_type.models.get(String(g.get("model", "")), {})
	var dims := Vector3(float(m.get("length", 0.0)), float(m.get("width", 0.0)), float(m.get("height", 0.0)))
	if dims.x > 0.0 and dims.y > 0.0 and dims.z > 0.0 and maxf(dims.x, dims.y) >= 4.0 * maxf(minf(dims.x, dims.y), dims.z):
		var bm := BoxMesh.new()
		bm.size = dims * 1.01
		lens.mesh = bm
		lens.rotation = Vector3.ZERO
		lens.position = Vector3.ZERO
		lens.set_meta("line", true)
	n.add_child(lens)
	_beams.append({"node": n, "main": main, "light": main.light, "cone": main.cone, "halo": main.halo,
		"facets": [], "prism_key": "", "holder": null, "lens_mat": lens_mat,
		"base_angle": angle, "field_ratio": field / angle, "gdtf_angle": angle, "gdtf_ratio": field / angle,
		"lumens": lumens, "radius": radius, "rot": {}, "wheel_pos": {}, "line": lens.has_meta("line")})


## Light + cone + halo under one pivot (beam along the pivot's -Z). Turning
## the pivot about Z turns the gobo; the prism gives every facet its own.
func _make_emitter(parent: Node3D, angle: float, field: float, radius: float) -> Dictionary:
	var pivot := Node3D.new()
	pivot.name = "Emitter"
	parent.add_child(pivot)
	var light := SpotLight3D.new()
	light.name = "Light"
	light.light_volumetric_fog_energy = BEAM_FOG_ENERGY
	# Low: Godot lights are points, so on a glossy floor the lamp's specular
	# highlight stretches into a bright streak that reads as a second beam
	# going down through the floor (Moriz, 10 Dec). 0.1 keeps a faint sheen.
	light.light_specular = 0.1
	light.spot_range = BEAM_RANGE
	light.spot_attenuation = BEAM_ATTENUATION
	light.spot_angle = angle * 0.5
	light.spot_angle_attenuation = BEAM_ANGLE_ATTENUATION
	light.shadow_enabled = StageScript.light_shadows()
	light.shadow_bias = 0.03
	light.shadow_normal_bias = 1.0
	light.visible = false
	pivot.add_child(light)
	var cone: MeshInstance3D = BeamFX.make_beam(angle, field, radius)
	cone.visible = false
	cone.layers = BEAM_LAYER
	pivot.add_child(cone)
	var halo: MeshInstance3D = BeamFX.make_halo(radius)
	halo.visible = false
	halo.layers = BEAM_LAYER
	pivot.add_child(halo)
	return {"pivot": pivot, "light": light, "cone": cone, "halo": halo, "gobo": null}


## Beam/field angle override (degrees, 0 = from the GDTF). Some GDTFs are
## wrong: the Alpha Beam 700 one says 25° wash, the real fixture is 6.6°.
func set_optics(beam_deg: float, field_deg: float) -> void:
	_idle_key = []
	for b in _beams:
		var ang: float = clampf(beam_deg, 0.5, 120.0) if beam_deg > 0.0 else float(b.gdtf_angle)
		b.base_angle = ang
		if field_deg > 0.0:
			b.field_ratio = maxf(field_deg / ang, 1.0)
		elif beam_deg > 0.0:
			b.field_ratio = 1.05 if ang < 10.0 else float(b.gdtf_ratio)
		else:
			b.field_ratio = b.gdtf_ratio


## A mode without Beam geometries (badly made GDTFs, LED bars): every
## geometry that carries colour or dimmer channels gets a wash beam.
func _add_fallback_beams() -> void:
	if not _beams.is_empty():
		return
	var done := {}
	for ch in _mode.get("channels", []):
		var a: String = ch.attribute
		if not (a.begins_with("ColorAdd") or a.begins_with("ColorRGB") or a == "Dimmer"):
			continue
		var gname: String = ch.geometry
		if done.has(gname) or not _nodes.has(gname):
			continue
		done[gname] = true
		_add_beam(_nodes[gname], {"beam_angle": 30.0, "lumens": 2000.0, "beam_radius": 0.03})


## Brightness of a fixture follows sqrt(total lumens) (see _set_emitter), and
## its beams split that by their share of the lumens. Without this a pixel bar
## (16 x 100 lm) came out as bright as 16 small fixtures, far over one 1600 lm
## wash. One-beam fixtures are unchanged.
func _share_lumens() -> void:
	var total := 0.0
	for b in _beams:
		total += float(b.lumens)
	if total <= 0.0:
		return
	var whole := sqrt(total / 7000.0)
	for b in _beams:
		b["lm_share"] = whole * float(b.lumens) / total


## GDTF beams often sit inside their head's model: move the lens (and the
## light/cone start) to the model's front face so it is visible.
func _fit_lenses() -> void:
	for b in _beams:
		var n: Node3D = b.node
		var parent := n.get_parent() as Node3D
		if parent == null:
			continue
		var inv := n.global_transform.affine_inverse() if n.is_inside_tree() else _local_to(n, parent).affine_inverse()
		var front := 0.0
		for m in _meshes:
			if not is_instance_valid(m) or m.mesh == null or not parent.is_ancestor_of(m) or n.is_ancestor_of(m):
				continue
			var t: Transform3D = inv * (m.global_transform if m.is_inside_tree() else _local_to(m, parent))
			var box: AABB = t * m.get_aabb()
			# Only models the beam's axis passes through.
			if box.position.x <= 0.0 and box.end.x >= 0.0 and box.position.y <= 0.0 and box.end.y >= 0.0 and box.position.z <= 0.0:
				front = minf(front, box.position.z)
		if front < 0.0:
			for c in n.get_children():
				if c is Node3D:
					(c as Node3D).position.z += front - 0.002


## Transform of `n` relative to `ancestor`'s parent space (before entering the tree).
func _local_to(n: Node3D, ancestor: Node3D) -> Transform3D:
	var t := Transform3D.IDENTITY
	var p: Node = n
	while p != null and p is Node3D:
		t = (p as Node3D).transform * t
		if p == ancestor:
			break
		p = p.get_parent()
	return t


func _update_highlight() -> void:
	if _highlight_mat == null:
		_highlight_mat = StandardMaterial3D.new()
		_highlight_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_highlight_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_highlight_mat.albedo_color = Color(1.0, 0.85, 0.1, 0.35)
		_highlight_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	for m in _meshes:
		if is_instance_valid(m):
			m.material_overlay = _highlight_mat if selected else null


# ---------------------------------------------------------------- DMX

## Reads this fixture's channels from `dmx` (patched at universe/address,
## address 1-based) and moves/lights it.
func apply_dmx(dmx: DmxInput, universe: int, address: int, delta: float, test: Dictionary = {}) -> void:
	if fixture_type == null:
		return
	var data := dmx.get_universe(universe)
	# Idle skip: same DMX, same test light, not moved and nothing animating
	# (strobe, spinning wheel, rotating gobo, pan/tilt still easing) = the
	# frame would come out identical. Most of a static look costs nothing then.
	var a0 := maxi(0, address - 1)
	var key := [data.slice(a0, a0 + channel_count()), test.hash(), global_transform, StageScript.current_quality()]
	if not _animating and key == _idle_key:
		return
	_idle_key = key
	_animating = false
	if not test.is_empty():
		data = TestLight.apply(data, address, _mode, TestLight.override(_mode, test, fixture_type.wheels))
	_decode(data, address)
	_apply_axes(delta)
	_apply_beams(delta)


## Forces the next apply_dmx to recompute (optics, setup changed).
func invalidate() -> void:
	_idle_key = []


func _decode(data: PackedByteArray, address: int) -> void:
	_values.clear()
	var base := address - 1
	for ch in _mode.get("channels", []):
		var offs: PackedInt32Array = ch.offsets
		var v := 0
		var ok := true
		for o in offs:
			var i := base + o - 1
			if i < 0 or i >= data.size():
				ok = false
				break
			v = (v << 8) | data[i]
		if not ok:
			continue
		var fns: Array = ch.functions
		if fns.is_empty():
			continue
		var f: Dictionary = fns[0]
		for fn in fns:
			if fn.dmx_from <= v:
				f = fn
			else:
				break
		var span: int = maxi(1, f.dmx_to - f.dmx_from)
		var frac := clampf(float(v - f.dmx_from) / float(span), 0.0, 1.0)
		var phys: float = lerpf(f.physical_from, f.physical_to, frac)
		var slot := 0
		var set_name := ""
		var set_frac := frac
		for s in f.sets:
			if s.dmx_from <= v and v <= s.dmx_to:
				if s.slot > 0:
					slot = s.slot
				set_name = String(s.get("name", ""))
				set_frac = clampf(float(v - s.dmx_from) / float(maxi(1, s.dmx_to - s.dmx_from)), 0.0, 1.0)
		var info := {"attr": f.attribute, "name": f.name, "phys": phys, "frac": frac, "wheel": f.wheel, "slot": slot, "chan": ch.attribute, "set": set_name, "set_frac": set_frac}
		var g: String = ch.geometry
		if not _values.has(g):
			_values[g] = {}
		# Keyed by the logical channel's attribute (Shutter1 holds its strobe function too).
		_values[g][ch.attribute] = info


func _apply_axes(delta: float) -> void:
	var k := 1.0 - exp(-delta / MOVE_SMOOTH) if delta > 0.0 else 1.0
	for gname in _axes:
		var ax: Dictionary = _axes[gname]
		var vals: Dictionary = _values.get(gname, {})
		if vals.has("Pan"):
			ax.tpan = vals.Pan.phys
		if vals.has("Tilt"):
			ax.ttilt = vals.Tilt.phys
		ax.pan = lerpf(ax.pan, ax.tpan, k)
		ax.tilt = lerpf(ax.tilt, ax.ttilt, k)
		if absf(ax.pan - ax.tpan) > 0.01 or absf(ax.tilt - ax.ttilt) > 0.01:
			_animating = true
		else:
			ax.pan = ax.tpan
			ax.tilt = ax.ttilt
		var b: Basis = ax.rest
		# GDTF: pan turns about the axis' Z, tilt about its X.
		b = b * Basis(Vector3(0, 0, 1), deg_to_rad(ax.pan)) * Basis(Vector3(1, 0, 0), deg_to_rad(ax.tilt))
		(ax.node as Node3D).basis = b


## Nearest value for `attr` on the beam's geometry or one of its parents.
## Geometry names from `n` up to the fixture root (nearest first), cached:
## the tree walk was a big part of the per-frame CPU cost.
var _chains := {}
var _idle_key: Array = []
var _animating := false

func _chain(n: Node) -> PackedStringArray:
	var c = _chains.get(n)
	if c != null:
		return c
	var out := PackedStringArray()
	var p := n
	while p != null and p != self:
		if p.has_meta("gdtf_name"):
			out.append(String(p.get_meta("gdtf_name")))
		p = p.get_parent()
	_chains[n] = out
	return out


func _lookup(n: Node, attr: String) -> Variant:
	for g in _chain(n):
		var vals = _values.get(g)
		if vals != null and (vals as Dictionary).has(attr):
			return vals[attr]
	return null


func _collect(n: Node, prefix: String) -> Dictionary:
	# All attributes starting with prefix, nearest geometry wins.
	var out := {}
	for g in _chain(n):
		var vals = _values.get(g)
		if vals == null:
			continue
		for a in vals:
			if String(a).begins_with(prefix) and not out.has(a):
				out[a] = vals[a]
	return out


func _apply_beams(delta: float = 0.0) -> void:
	var t := Time.get_ticks_msec() / 1000.0
	var dt := clampf(delta, 0.0, 0.1)
	for b in _beams:
		var n: Node3D = b.node
		var has_dimmer := false
		var level := 1.0
		var dim = _lookup(n, "Dimmer")
		if dim != null:
			has_dimmer = true
			level = dim.frac if dim.attr == "Dimmer" else 1.0
		# Shutter / strobe
		var sh = _lookup(n, "Shutter1")
		if sh != null:
			var a: String = sh.attr
			var nm: String = String(sh.name).to_lower()
			# The function's attribute says what it does (Shutter1, Shutter1Strobe,
			# Shutter1StrobePulse…); names like "No strobe" can't be trusted.
			var sn: String = String(sh.get("set", "")).to_lower()
			if a.contains("Strobe"):
				var hz: float = sh.phys if sh.phys > 0.2 and sh.phys < 60.0 else lerpf(1.0, 20.0, sh.frac)
				level *= _strobe(b, a, hz, dt)
			elif a == "Shutter1" and (sn.contains("strobe") or sn.contains("puls")) \
					and not sn.contains("open") and not sn.contains("no "):
				# One function with the strobe modes as channel sets (Remus):
				# speed from the position inside the set.
				var kind := "Shutter1StrobeRandom" if sn.contains("rnd") or sn.contains("random") else \
					("Shutter1StrobePulse" if sn.contains("puls") or sn.contains("impulse") else "Shutter1Strobe")
				level *= _strobe(b, kind, lerpf(1.0, 20.0, float(sh.get("set_frac", sh.frac))), dt)
			elif nm.contains("close") or (a == "Shutter1" and nm.contains("blackout")) \
					or (a == "Shutter1" and (sn.contains("off") or sn.contains("closed") or sn.contains("blackout"))):
				level = 0.0
		# Colour: additive emitters, else white; then CMY, CTO and wheels.
		var col := Color(0, 0, 0)
		var adds := _collect(n, "ColorAdd_")
		adds.merge(_collect(n, "ColorRGB_"))
		var color_level := 1.0
		if not adds.is_empty():
			for a in adds:
				var key := String(a).get_slice("_", 1)
				var e: Color = EMITTERS.get(key, Color(1, 1, 1))
				var f: float = adds[a].frac
				col += e * f
			var m := maxf(col.r, maxf(col.g, col.b))
			if m > 0.0001:
				col = col / m
				color_level = minf(m, 1.0)
			else:
				color_level = 0.0
		else:
			col = Color(1, 1, 1)
		var subs := _collect(n, "ColorSub_")
		for a in subs:
			var f: float = subs[a].frac
			match String(a).get_slice("_", 1):
				"C": col.r *= 1.0 - f
				"M": col.g *= 1.0 - f
				"Y": col.b *= 1.0 - f
				"R": col.g *= 1.0 - f; col.b *= 1.0 - f
				"G": col.r *= 1.0 - f; col.b *= 1.0 - f
				"B": col.r *= 1.0 - f; col.g *= 1.0 - f
		var cto = _lookup(n, "CTO")
		if cto != null:
			col = Color(col.r, col.g * lerpf(1.0, 0.72, cto.frac), col.b * lerpf(1.0, 0.42, cto.frac))
		for wa in ["Color1", "Color2", "Color3"]:
			var ws := _wheel_slot(b, n, wa, dt, t)
			if not ws.is_empty():
				var c := _slot_color(ws.wheel, ws.slot)
				if ws.next > 0.0:
					c = c.lerp(_slot_color(ws.wheel, ws.slot % maxi(1, ws.count) + 1), ws.next)
				col = Color(col.r * c.r, col.g * c.g, col.b * c.b)
		var intensity := level * color_level
		if not has_dimmer and adds.is_empty():
			intensity = level  # nothing to dim with: lamp on
		# Zoom, iris
		var angle: float = b.base_angle
		var fr: float = b.field_ratio
		var z = _lookup(n, "Zoom")
		if z != null and z.attr == "Zoom" and z.phys >= 1.0 and z.phys <= 120.0:
			angle = z.phys
		var iris = _lookup(n, "Iris")
		if iris != null and iris.attr == "Iris":
			angle *= lerpf(1.0, 0.25, iris.frac)
		# Frost: wider, much softer edge, gobo washed out.
		var frost := 0.0
		for fa in ["Frost1", "Frost2"]:
			var fv = _lookup(n, fa)
			if fv != null and String(fv.attr).begins_with("Frost"):
				frost = maxf(frost, fv.frac)
		angle *= 1.0 + 0.15 * frost
		fr = lerpf(fr, maxf(fr * 1.6, 2.4), frost)
		# Focus: the gobo is sharp at one throw distance. Focus 0..1 maps to
		# 1.5..45 m (log), so like the real thing it needs dialling in per throw.
		var blur := frost * 3.0
		var foc = _lookup(n, "Focus1")
		if foc != null and String(foc.attr).begins_with("Focus"):
			var d_f := 1.5 * pow(30.0, clampf(foc.frac, 0.0, 1.0))
			var src: Dictionary = b.main if (b.facets.is_empty() or b.main.has("center")) else b.facets[0]
			var throw_c: float = maxf(float(src.get("center", 8.0)), 0.5)
			blur += clampf(absf(log(throw_c / d_f)) * 1.4, 0.0, 3.0)
		blur = clampf(blur, 0.0, 4.0)
		fr *= 1.0 + 0.05 * blur   # out of focus: softer beam edge too
		# Gobos: both wheels at once (multiplied), turning, shaking, spinning.
		var g1 := _wheel_slot(b, n, "Gobo1", dt, t)
		var g2 := _wheel_slot(b, n, "Gobo2", dt, t)
		var gobo := _gobo_texture(g1, g2, blur)
		var grot := 0.0
		if gobo != null:
			var idx := 2 if (not g2.is_empty() and _gobo_image(g2.wheel, g2.slot) != null) else 1
			grot = _wheel_rotation(b, n, "Gobo", idx, dt)
			if is_nan(grot):
				grot = _wheel_rotation(b, n, "Gobo", 3 - idx, dt)
			if is_nan(grot):
				grot = 0.0
			grot += float(g1.get("wobble", 0.0)) + float(g2.get("wobble", 0.0))
		# Prism
		var facets := _prism_facets(n)
		if facets.is_empty():
			_hide_facets(b)
			(b.main.pivot as Node3D).rotation.z = deg_to_rad(grot)
			_set_emitter(b, b.main, col, intensity, angle, fr, gobo)
		else:
			_set_emitter(b, b.main, col, 0.0, angle, fr, gobo)
			_ensure_facets(b, facets, angle)
			var prot := _wheel_rotation(b, n, "Prism", 1, dt)
			(b.holder as Node3D).rotation.z = deg_to_rad(0.0 if is_nan(prot) else prot)
			var k := intensity * 1.3 / sqrt(float(b.facets.size()))
			for f in b.facets:
				(f.pivot as Node3D).basis = (f.dir as Basis) * Basis(Vector3(0, 0, 1), deg_to_rad(grot + float(f.spin)))
				var fc: Color = f.color
				_set_emitter(b, f, Color(col.r * fc.r, col.g * fc.g, col.b * fc.b), k, angle, fr, gobo)
		# Hot lens: over 1.0 so it blooms.
		var lm: float = sqrt(b.lumens / 7000.0)
		var lc := col.linear_to_srgb() if intensity > 0.002 else Color(0.02, 0.02, 0.025)
		# A long tube is a big glowing area: much less over-bright, or bloom turns any colour white.
		var hot := (1.0 + (1.2 if b.line else 7.0) * intensity * clampf(lm, 0.3, 2.0)) if intensity > 0.002 else 1.0
		(b.lens_mat as StandardMaterial3D).albedo_color = lc * hot
	_merge_lights()


## Strobe level for this frame (0..1). The flash phase is accumulated per
## beam, and every flash gets at least one drawn frame: sampling "is the 25 %
## on-time now?" at 20-60 fps missed most flashes of a fast strobe or beat
## into a slow wobble (Moriz, 13 Dec). Above half the frame rate the visible
## rate is capped there, so it alternates on/off instead of freezing.
func _strobe(b: Dictionary, attr: String, hz: float, dt: float) -> float:
	_animating = true
	if dt <= 0.0:
		return 1.0
	var shown := minf(hz, 0.5 / dt)
	var step := shown * dt
	if attr.contains("Random"):
		step *= randf_range(0.3, 1.7)
	var ph: float = float(b.get("strobe_ph", 0.0))
	var nph := ph + step
	b.strobe_ph = fmod(nph, 1000.0)
	var f := nph - floorf(nph)
	if attr.contains("PulseOpen"):
		return f                       # snaps off, ramps up
	if attr.contains("Pulse"):
		return 1.0 - f                 # snaps on, fades out (PulseClose, Pulse)
	# A new flash started inside this frame (fast strobes: one frame per
	# flash), or, when frames are short enough, the 25 % on-time.
	return 1.0 if floorf(nph + 1e-6) > floorf(ph + 1e-6) or (step < 0.25 and f < 0.25) else 0.0


## Pixel bars, tube pairs and other multi-cell fixtures: more than 4 beams
## share at most 4 lights (and 4 haze-scatter beams, see ScatterRig), each at
## the middle of its group with the summed energy. 16 spotlights per bar were
## the main frame-rate cost (Moriz, 12 Dec). Lenses stay per cell.
const MAX_LIGHTS_PER_FIXTURE := 4
## Low quality: field angles above this get no haze cone (see _set_emitter).
const LOW_MAX_CONE_DEG := 60.0

func _merge_lights() -> void:
	var nb := _beams.size()
	if nb <= MAX_LIGHTS_PER_FIXTURE:
		# Tube pairs and other line sources: one haze-scatter beam per fixture
		# (they sit centimetres apart; wide scatter beams are the costly ones).
		for b in _beams:
			if b.line:
				(b.main.cone as Node).set_meta("scatter_group", "%d:line" % get_instance_id())
		return
	var per := ceili(float(nb) / MAX_LIGHTS_PER_FIXTURE)
	# Low quality draws beams with one cone mesh each (no scatter pass), so
	# merge those too: the group's first cone carries the summed brightness
	# from the group's middle. Otherwise Low drew 16 cones per pixel bar and
	# ran slower than Medium (Moriz, 12 Dec).
	var merge_cones := not BeamFX.scatter_mode()
	for s0 in range(0, nb, per):
		var lead: Dictionary = _beams[s0].main
		var lead_cone: MeshInstance3D = lead.cone
		var cone_sum := 0.0
		var cone_col := Color(0, 0, 0)
		var energy := 0.0
		var col := Color(0, 0, 0)
		var pos := Vector3.ZERO
		var cnt := 0
		for k in range(s0, mini(s0 + per, nb)):
			var e: Dictionary = _beams[k].main
			var l: SpotLight3D = e.light
			(e.cone as Node).set_meta("scatter_group", "%d:%d" % [get_instance_id(), s0])
			pos += (e.pivot as Node3D).global_position
			cnt += 1
			if l.visible:
				energy += l.light_energy
				var c := l.light_color.srgb_to_linear()
				col += c * l.light_energy
			if merge_cones:
				var cn: MeshInstance3D = e.cone
				if cn.visible and (e.light as SpotLight3D).visible:
					var ci = cn.get_instance_shader_parameter("beam_intensity")
					var cc = cn.get_instance_shader_parameter("beam_color")
					if ci != null and cc != null:
						cone_sum += float(ci)
						cone_col += (cc as Color).srgb_to_linear() * float(ci)
				if k != s0:
					cn.visible = false
			if k != s0:
				l.visible = false
		var ll: SpotLight3D = lead.light
		ll.visible = energy > 0.0001
		if ll.visible:
			ll.light_energy = energy
			ll.light_color = (col / energy).linear_to_srgb()
			ll.global_position = pos / cnt
		if merge_cones and cone_sum > 0.0001:
			lead_cone.visible = true
			lead_cone.set_instance_shader_parameter("beam_intensity", cone_sum)
			lead_cone.set_instance_shader_parameter("beam_color", (cone_col / cone_sum).linear_to_srgb())
			lead_cone.global_position = pos / cnt


## Wheel slot under channel `key` (Color1, Gobo2 …): {wheel, slot (1-based),
## count, next (0..1 towards the next slot while the wheel spins), wobble (deg)}.
## {} when the channel is missing or the slot is "open".
func _wheel_slot(b: Dictionary, n: Node, key: String, dt: float, t: float) -> Dictionary:
	var w = _lookup(n, key)
	if w == null:
		return {}
	var wheel := String(w.wheel)
	var slots: Array = fixture_type.wheels.get(wheel, [])
	var count := slots.size()
	if count == 0:
		return {}
	var a := String(w.attr)
	var out := {"wheel": wheel, "slot": int(w.slot), "count": count, "next": 0.0, "wobble": 0.0}
	if a.contains("WheelSpin") or a.contains("WheelAudio") or a.contains("WheelRandom"):
		# Spinning wheel: phys is the wheel's speed (deg/s), slots pass by.
		var spd := clampf(float(w.phys) / 360.0 * count, -12.0, 12.0)
		if spd != 0.0:
			_animating = true
		var pos: float = fposmod(float(b.wheel_pos.get(key, 0.0)) + spd * dt, float(count))
		b.wheel_pos[key] = pos
		out.slot = int(pos) + 1
		out.next = pos - floorf(pos)
	elif a.contains("Shake"):
		var hz := clampf(float(w.phys), 0.3, 10.0)
		_animating = true
		out.wobble = sin(t * TAU * hz) * 12.0
		b.wheel_pos[key] = float(int(w.slot) - 1)
	else:
		if int(w.slot) < 1:
			return {}
		b.wheel_pos[key] = float(int(w.slot) - 1)
	if out.slot < 1 or out.slot > count:
		return {}
	return out


## Gobo/prism rotation in degrees from the channel `<Family><idx>Pos…`
## (index = angle, rotate = speed in deg/s, accumulated). NAN without one.
func _wheel_rotation(b: Dictionary, n: Node, family: String, idx: int, dt: float) -> float:
	var pre := "%s%dPos" % [family, idx]
	var vals := _collect(n, pre)
	if vals.is_empty():
		return NAN
	var v: Dictionary = vals.values()[0]
	var a := String(v.attr)
	var acc: float = b.rot.get(pre, 0.0)
	if a.contains("Rotate") or a.contains("Spin"):
		acc = fmod(acc + clampf(float(v.phys), -720.0, 720.0) * dt, 360.0)
		if float(v.phys) != 0.0:
			_animating = true
	else:
		acc = float(v.phys)
	b.rot[pre] = acc
	return acc


func _slot_color(wheel: String, slot: int) -> Color:
	var slots: Array = fixture_type.wheels.get(wheel, [])
	if slot >= 1 and slot <= slots.size():
		return (slots[slot - 1].color as Color).srgb_to_linear()
	return Color(1, 1, 1)


## Gobo picture of a wheel slot (null = open). Slots that name a gobo but
## ship no picture get a stand-in pattern (MH1: Martin doesn't publish them).
func _gobo_image(wheel: String, slot: int) -> Image:
	var slots: Array = fixture_type.wheels.get(wheel, [])
	if slot < 1 or slot > slots.size():
		return null
	var key := "img|%s/%d" % [wheel, slot]
	if _gobo_cache.has(key):
		return _gobo_cache[key]
	var img: Image = slots[slot - 1].image
	var out: Image = null
	if img != null:
		out = img.duplicate() as Image
		if out.is_compressed():
			out.decompress()
		out.convert(Image.FORMAT_RGBA8)
		out.resize(256, 256, Image.INTERPOLATE_BILINEAR)
	else:
		var nm := String(slots[slot - 1].get("name", "")).to_lower()
		if not ("open" in nm) and nm != "":
			out = placeholder_gobo(hash("%s/%d" % [wheel, slot]))
			out.resize(256, 256, Image.INTERPOLATE_BILINEAR)
	_gobo_cache[key] = out
	return out


## Projected gobo for both wheels (multiplied) at a blur level (0 sharp .. 4).
func _gobo_texture(g1: Dictionary, g2: Dictionary, blur: float) -> Texture2D:
	var i1: Image = _gobo_image(g1.wheel, g1.slot) if not g1.is_empty() else null
	var i2: Image = _gobo_image(g2.wheel, g2.slot) if not g2.is_empty() else null
	if i1 == null and i2 == null:
		return null
	var lv := roundf(blur * 2.0) / 2.0
	var key := "tex|%s|%s|%.1f" % [
		"%s/%d" % [g1.wheel, g1.slot] if i1 else "-", "%s/%d" % [g2.wheel, g2.slot] if i2 else "-", lv]
	if _gobo_cache.has(key):
		return _gobo_cache[key]
	var img: Image
	if i1 != null and i2 != null:
		img = i1.duplicate() as Image
		for y in img.get_height():
			for x in img.get_width():
				var c1 := img.get_pixel(x, y)
				var c2 := i2.get_pixel(x, y)
				img.set_pixel(x, y, Color(c1.r * c2.r, c1.g * c2.g, c1.b * c2.b, c1.a * c2.a))
	else:
		img = (i1 if i1 != null else i2).duplicate() as Image
	if lv > 0.0:
		# Cheap blur: shrink, then scale back up smoothly.
		var s := maxi(4, int(256.0 / pow(2.0, lv * 1.4 + 0.6)))
		img.resize(s, s, Image.INTERPOLATE_BILINEAR)
		# Back up in doublings: each bilinear step smooths, no blocky steps.
		while s < 256:
			s = mini(s * 2, 256)
			img.resize(s, s, Image.INTERPOLATE_BILINEAR)
	var tex := ImageTexture.create_from_image(img)
	_gobo_cache[key] = tex
	return tex


## Facets of the prism slot in use: [{dir: Basis, spin: deg, color: Color}]
## ([] = no prism). GDTF facet matrices are written in different ways (offset
## in the third column or the third row); offsets that would mean more than
## 20° off axis are scaled to a believable prism spread.
func _prism_facets(n: Node) -> Array:
	var p = _lookup(n, "Prism1")
	if p == null or int(p.slot) < 1:
		return []
	var slots: Array = fixture_type.wheels.get(String(p.wheel), [])
	if int(p.slot) > slots.size():
		return []
	var slot: Dictionary = slots[int(p.slot) - 1]
	var defs: Array = (slot.get("facets", []) as Array).duplicate()
	if defs.is_empty():
		# A prism slot without facets: n facets in a ring from its name ("3-facet").
		var nm := String(slot.get("name", "")).to_lower()
		if nm.contains("open") or nm == "":
			return []
		var cnt := 3
		var rx := RegEx.create_from_string("(\\d+)")
		var m := rx.search(nm)
		if m:
			cnt = clampi(int(m.get_string(1)), 2, 16)
		for i in cnt:
			var ang := TAU * i / cnt
			defs.append({"color": Color(1, 1, 1), "rows": [Vector3(1, 0, cos(ang) * 0.2), Vector3(0, 1, sin(ang) * 0.2), Vector3(0, 0, 1)]})
	var key := "%s/%d" % [p.wheel, p.slot]
	return [key, defs]


func _ensure_facets(b: Dictionary, pf: Array, angle: float) -> void:
	var key := "%s|%.1f" % [pf[0], b.base_angle]
	if b.prism_key == key:
		return
	_hide_facets(b, true)
	var defs: Array = pf[1]
	var offs: Array = []
	var maxlen := 0.0
	for d in defs:
		var r: Array = d.rows
		var o := Vector2(r[0].z + r[2].x, r[1].z + r[2].y)
		offs.append(o)
		maxlen = maxf(maxlen, o.length())
	var scale := 1.0
	if maxlen > 0.0001 and rad_to_deg(atan(maxlen)) > 20.0:
		scale = tan(deg_to_rad(clampf(float(b.base_angle) * 1.3, 4.0, 15.0))) / maxlen
	var holder := Node3D.new()
	holder.name = "Prism"
	(b.node as Node3D).add_child(holder)
	holder.position = (b.main.pivot as Node3D).position
	b.holder = holder
	var field: float = b.base_angle * b.field_ratio
	for i in defs.size():
		var o: Vector2 = offs[i] * scale
		var dir := Vector3(o.x, o.y, -1.0).normalized()
		var basis := Basis(Quaternion(Vector3(0, 0, -1), dir)) if o.length() > 0.0001 else Basis.IDENTITY
		var r: Array = defs[i].rows
		var e := _make_emitter(holder, b.base_angle, field, b.radius)
		e.dir = basis
		e.spin = rad_to_deg(atan2(r[0].y, r[0].x))
		e.color = (defs[i].color as Color).srgb_to_linear() if defs[i].has("color") else Color(1, 1, 1)
		b.facets.append(e)
	b.prism_key = key


func _hide_facets(b: Dictionary, free := false) -> void:
	if b.facets.is_empty():
		return
	if not free:
		for f in b.facets:
			_set_emitter(b, f, Color.BLACK, 0.0, 1.0, 1.0, null)
		return
	for f in b.facets:
		_free_emitter_occ(f)
	if b.holder != null and is_instance_valid(b.holder):
		(b.holder as Node).queue_free()
	b.facets = []
	b.holder = null
	b.prism_key = ""


func _set_emitter(b: Dictionary, e: Dictionary, col_lin: Color, intensity: float, angle: float, field_ratio: float, gobo: Texture2D) -> void:
	var light: SpotLight3D = e.light
	var cone: MeshInstance3D = e.cone
	var halo: MeshInstance3D = e.halo
	var on := intensity > 0.002
	var col := col_lin.linear_to_srgb() if col_lin.r + col_lin.g + col_lin.b > 0.0 else Color(0, 0, 0)
	light.visible = on
	# Low has no scatter pass: every cone is ray-marched at full resolution, and
	# a wide wash covers most of the screen, so 20 of them overlap everywhere.
	# Low leaves wash cones out (their haze is faint anyway); the light still
	# lights the floor and the lens still glows.
	cone.visible = on and (BeamFX.scatter_mode() or angle * field_ratio <= LOW_MAX_CONE_DEG)
	halo.visible = on
	if not on:
		return
	# Brightness grows with sqrt(lumens): a 23k lm beam is brighter than a
	# 7k one but must not flood the whole haze (tonemapping can't take 3x).
	var lm: float = b.get("lm_share", sqrt(b.lumens / 7000.0))
	light.light_color = col
	light.light_energy = 7000.0 * BEAM_ENERGY_PER_LM * lm * intensity
	# Floor pool follows the same profile: the light reaches to the cone's
	# extent and its edge is soft for washes, hard for spots.
	var field_deg: float = angle * field_ratio
	var tb := tan(deg_to_rad(clampf(angle, 0.5, 120.0) * 0.5))
	var n := BeamFX.profile_exp(tan(deg_to_rad(clampf(field_deg, 0.5, 160.0) * 0.5)) / tb)
	var reach := rad_to_deg(atan(tb * BeamFX.extent_ratio(n)))
	light.spot_angle = clampf(reach, 0.5, 89.0)
	light.spot_angle_attenuation = clampf(n * 0.45, 0.6, 6.0)
	light.light_projector = gobo
	# Shadows cost a shadow-map render per light. Only real beams get them
	# (spots, profiles, beams up to 45°); washes, tubes, pixels, prism facets
	# and multi-cell fixtures don't (their soft light hides it anyway).
	light.shadow_enabled = StageScript.light_shadows() and angle <= 45.0 and not b.get("line", false) \
		and _beams.size() <= 4 and not e.has("dir")
	var throw := _throw(e.pivot, reach, e)
	BeamFX.shape(cone, angle, field_deg, throw)
	if gobo != e.gobo:
		cone.material_override = BeamFX.material_for(gobo, cone.material_override as ShaderMaterial)
		e.gobo = gobo
	cone.set_instance_shader_parameter("beam_color", col)
	cone.set_instance_shader_parameter("beam_intensity", intensity * lm)
	for k in ["beam_tan", "beam_field"]:
		halo.set_instance_shader_parameter(k, cone.get_instance_shader_parameter(k))
	halo.set_instance_shader_parameter("beam_color", col)
	halo.set_instance_shader_parameter("beam_intensity", intensity * clampf(lm, 0.5, 2.0))


## A stand-in gobo: white pattern on black, inside a round aperture.
static func placeholder_gobo(seed_: int) -> Image:
	const N := 128
	var img := Image.create(N, N, false, Image.FORMAT_RGBA8)
	var kind := absi(seed_) % 6
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_
	var k := rng.randi_range(3, 8)
	var noise := FastNoiseLite.new()
	noise.seed = seed_
	noise.frequency = 0.06
	for y in N:
		for x in N:
			var p := Vector2(x, y) / (N - 1) * 2.0 - Vector2.ONE
			var r := p.length()
			var a := atan2(p.y, p.x)
			var on := false
			match kind:
				0: on = sin(a * k) > 0.2                                # spokes
				1: on = fmod(r * k * 1.5, 1.0) < 0.45                   # rings
				2:                                                     # dot ring
					for j in k:
						var c := Vector2(cos(TAU * j / k), sin(TAU * j / k)) * 0.55
						on = on or p.distance_to(c) < 0.18
				3: on = noise.get_noise_2d(x, y) > 0.05                 # breakup
				4: on = absf(fmod(p.x * k + 10.0, 2.0) - 1.0) < 0.45    # bars
				5: on = r < 0.35 or (r > 0.55 and r < 0.75 and sin(a * k) > 0.0)
			var edge := clampf((0.97 - r) * 30.0, 0.0, 1.0)
			var v := (1.0 if on else 0.0) * edge
			img.set_pixel(x, y, Color(v, v, v, 1.0))
	return img


## How far the beam volume reaches (along the beam axis). Rays go out along
## the axis and around the beam edge; the longest hit (physics, else the
## floor plane), plus a margin for corners between the rays (where a wall
## meets the floor), sets the length. The shader cuts the volume at the scene
## depth, so this only has to be long enough without running far through walls.
const _THROW_DIRS: Array[Vector2] = [Vector2(0, 0),
	Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1),
	Vector2(0.7071, 0.7071), Vector2(-0.7071, 0.7071), Vector2(0.7071, -0.7071), Vector2(-0.7071, -0.7071),
	Vector2(0.5, 0), Vector2(-0.5, 0), Vector2(0, 0.5), Vector2(0, -0.5)]

func _throw(n: Node3D, half_angle_deg: float = 0.0, b: Dictionary = {}) -> float:
	# Ray casts over an OCC_N x OCC_N grid of the field cone: the longest hit sets
	# the beam length, and every hit goes to the beam shader's occlusion map so
	# objects cut the beam (Capture's "beam shadows"). Only redone when the beam
	# moved or zoomed.
	var key := [n.global_transform, half_angle_deg]
	if not b.is_empty() and b.get("occ_key") == key:
		return b.throw
	# Moving or turning (gobo/prism rotation): at most ~25 updates a second.
	var now := Time.get_ticks_msec()
	if not b.is_empty() and b.has("throw") and now - int(b.get("occ_t", 0)) < 40:
		_animating = true  # come back for the update that was skipped
		return b.throw
	var from := n.global_position
	var basis := n.global_basis.orthonormalized()
	var axis := -basis.z
	var space := get_world_3d().direct_space_state if is_inside_tree() else null
	var tn := tan(deg_to_rad(clampf(half_angle_deg, 0.0, 70.0)))
	var reach := 0.0
	var N: int = BeamFX.OCC_N
	var depths := PackedFloat32Array()
	depths.resize(N * N)
	for iy in N:
		for ix in N:
			var off := Vector2(float(ix) / (N - 1) * 2.0 - 1.0, float(iy) / (N - 1) * 2.0 - 1.0)
			var dir := (axis + (basis.x * off.x + basis.y * off.y) * tn).normalized()
			var d := MAX_THROW
			if dir.y < -0.001:
				d = minf(d, (from.y - floor_y) / -dir.y)
			if space != null:
				var q := PhysicsRayQueryParameters3D.create(from + dir * 0.05, from + dir * d)
				q.collision_mask = SCENERY_MASK  # not the editor's pick boxes
				var hit := space.intersect_ray(q)
				if not hit.is_empty():
					d = from.distance_to(hit.position)
			var axial := d * dir.dot(axis)
			depths[iy * N + ix] = axial
			# Corners too: the grid misses the far rim of a tilted beam, and the
			# occlusion map ends the beam exactly anyway.
			reach = maxf(reach, axial)
	var throw := minf(reach * 1.05 + 0.3, MAX_THROW * 1.5)
	if not b.is_empty():
		if not b.has("occ_row"):
			b.occ_row = BeamFX.alloc_occlusion_row()
			b.cone.set_instance_shader_parameter("beam_row", float(b.occ_row))
		BeamFX.write_occlusion(b.occ_row, depths)
		b.occ_key = key
		b.occ_t = now
		b.throw = throw
		var c := N / 2
		b.center = (depths[c * N + c] + depths[(c - 1) * N + c - 1] + depths[c * N + c - 1] + depths[(c - 1) * N + c]) * 0.25
	return throw
