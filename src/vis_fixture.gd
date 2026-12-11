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
		if b.has("occ_row"):
			BeamFX.free_occlusion_row(b.occ_row)
			b.erase("occ_row")
			b.erase("occ_key")


func setup(t: GdtfType, mode: String) -> void:
	fixture_type = t
	_mode = t.get_mode(mode)
	mode_name = _mode.get("name", "")
	if _root:
		_root.queue_free()
	_nodes.clear()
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
	n.add_child(light)
	# Field angle (10 % point). Many GDTFs repeat the beam angle or list a
	# tight field for washes; real optics by type: LED pars and washes fall off
	# softly (field ~1.6-2x beam), profiles/spots are hard (~1.15x), beams ~1.05x.
	var btype := String(g.get("beam_type", "Wash"))
	var min_ratio: float = {"Wash": 1.6, "PC": 1.7, "Fresnel": 1.9, "Spot": 1.12, "Beam": 1.05, "Rectangle": 1.3, "None": 1.6}.get(btype, 1.4)
	var field: float = clampf(g.get("field_angle", angle), angle, 160.0)
	if field < angle * min_ratio:
		field = minf(angle * min_ratio, 160.0)
	var cone: MeshInstance3D = BeamFX.make_beam(angle, field, radius)
	cone.visible = false
	cone.layers = BEAM_LAYER
	n.add_child(cone)
	var halo: MeshInstance3D = BeamFX.make_halo(radius)
	halo.visible = false
	halo.layers = BEAM_LAYER
	n.add_child(halo)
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
	n.add_child(lens)
	_beams.append({"node": n, "light": light, "cone": cone, "halo": halo, "lens_mat": lens_mat,
		"angle": angle, "base_angle": angle, "field_ratio": field / angle, "lumens": lumens, "radius": radius, "gobo": null})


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
				if c is SpotLight3D or c is MeshInstance3D or c is GeometryInstance3D:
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
	if not test.is_empty():
		data = TestLight.apply(data, address, _mode, TestLight.override(_mode, test, fixture_type.wheels))
	_decode(data, address)
	_apply_axes(delta)
	_apply_beams()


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
		for s in f.sets:
			if s.dmx_from <= v and v <= s.dmx_to and s.slot > 0:
				slot = s.slot
		var info := {"attr": f.attribute, "name": f.name, "phys": phys, "frac": frac, "wheel": f.wheel, "slot": slot, "chan": ch.attribute}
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
		var b: Basis = ax.rest
		# GDTF: pan turns about the axis' Z, tilt about its X.
		b = b * Basis(Vector3(0, 0, 1), deg_to_rad(ax.pan)) * Basis(Vector3(1, 0, 0), deg_to_rad(ax.tilt))
		(ax.node as Node3D).basis = b


## Nearest value for `attr` on the beam's geometry or one of its parents.
func _lookup(n: Node, attr: String) -> Variant:
	var p := n
	while p != null and p != self:
		if p.has_meta("gdtf_name"):
			var vals: Dictionary = _values.get(p.get_meta("gdtf_name"), {})
			if vals.has(attr):
				return vals[attr]
		p = p.get_parent()
	return null


func _collect(n: Node, prefix: String) -> Dictionary:
	# All attributes starting with prefix, nearest geometry wins.
	var out := {}
	var p := n
	while p != null and p != self:
		if p.has_meta("gdtf_name"):
			var vals: Dictionary = _values.get(p.get_meta("gdtf_name"), {})
			for a in vals:
				if String(a).begins_with(prefix) and not out.has(a):
					out[a] = vals[a]
		p = p.get_parent()
	return out


func _apply_beams() -> void:
	var t := Time.get_ticks_msec() / 1000.0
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
			if a.contains("Strobe"):
				var hz: float = sh.phys if sh.phys > 0.2 and sh.phys < 60.0 else lerpf(1.0, 20.0, sh.frac)
				level *= 1.0 if fmod(t * hz, 1.0) < 0.25 else 0.0
			elif nm.contains("close") or (a == "Shutter1" and nm.contains("blackout")):
				level = 0.0
		# Colour: additive emitters, else white; then CMY and wheels.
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
		for wa in ["Color1", "Color2", "Color3"]:
			var w = _lookup(n, wa)
			if w != null:
				var c := _slot_color(w)
				col = Color(col.r * c.r, col.g * c.g, col.b * c.b)
		var intensity := level * color_level
		if not has_dimmer and adds.is_empty():
			intensity = level  # nothing to dim with: lamp on
		# Zoom
		var angle: float = b.base_angle
		var z = _lookup(n, "Zoom")
		if z != null and z.attr == "Zoom" and z.phys >= 1.0 and z.phys <= 120.0:
			angle = z.phys
		var iris = _lookup(n, "Iris")
		if iris != null and iris.attr == "Iris":
			angle *= lerpf(1.0, 0.25, iris.frac)
		# Gobo
		var gobo: Texture2D = null
		for ga in ["Gobo1", "Gobo2"]:
			var g = _lookup(n, ga)
			if g != null:
				var tex := _slot_gobo(g)
				if tex != null:
					gobo = tex
		_set_beam(b, col, intensity, angle, gobo)


func _slot_index(w: Dictionary) -> int:
	if w.slot > 0:
		return w.slot
	return 0


func _slot_color(w: Dictionary) -> Color:
	var slots: Array = fixture_type.wheels.get(w.wheel, [])
	var i := _slot_index(w)
	if i >= 1 and i <= slots.size():
		return (slots[i - 1].color as Color).srgb_to_linear()
	return Color(1, 1, 1)


func _slot_gobo(w: Dictionary) -> Texture2D:
	var slots: Array = fixture_type.wheels.get(w.wheel, [])
	var i := _slot_index(w)
	if i < 1 or i > slots.size():
		return null
	var key := "%s/%d" % [w.wheel, i]
	if _gobo_cache.has(key):
		return _gobo_cache[key]
	var img: Image = slots[i - 1].image
	var tex: Texture2D = null
	if img != null:
		var im := img.duplicate() as Image
		im.convert(Image.FORMAT_RGBA8)
		# Many gobo images are black on transparent/white: use luminance x alpha.
		tex = ImageTexture.create_from_image(im)
	else:
		var nm := String(slots[i - 1].get("name", "")).to_lower()
		if not ("open" in nm) and nm != "":
			# The GDTF names a gobo but ships no picture (MH1: Martin doesn't
			# publish them). Draw a stand-in pattern per slot so slots differ.
			tex = ImageTexture.create_from_image(placeholder_gobo(hash(key)))
	_gobo_cache[key] = tex
	return tex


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


func _set_beam(b: Dictionary, col_lin: Color, intensity: float, angle: float, gobo: Texture2D) -> void:
	var light: SpotLight3D = b.light
	var cone: MeshInstance3D = b.cone
	var halo: MeshInstance3D = b.halo
	var lens_mat: StandardMaterial3D = b.lens_mat
	var on := intensity > 0.002
	var col := col_lin.linear_to_srgb() if col_lin.r + col_lin.g + col_lin.b > 0.0 else Color(0, 0, 0)
	light.visible = on
	cone.visible = on
	halo.visible = on
	if not on:
		lens_mat.albedo_color = Color(0.02, 0.02, 0.025)
		return
	# Brightness grows with sqrt(lumens): a 23k lm beam is brighter than a
	# 7k one but must not flood the whole haze (tonemapping can't take 3x).
	var lm: float = sqrt(b.lumens / 7000.0)
	light.light_color = col
	light.light_energy = 7000.0 * BEAM_ENERGY_PER_LM * lm * intensity
	# Floor pool follows the same profile: the light reaches to the cone's
	# extent and its edge is soft for washes, hard for spots.
	var field_deg: float = angle * float(b.field_ratio)
	var tb := tan(deg_to_rad(clampf(angle, 0.5, 120.0) * 0.5))
	var n := BeamFX.profile_exp(tan(deg_to_rad(clampf(field_deg, 0.5, 160.0) * 0.5)) / tb)
	var reach := rad_to_deg(atan(tb * BeamFX.extent_ratio(n)))
	light.spot_angle = clampf(reach, 0.5, 89.0)
	light.spot_angle_attenuation = clampf(n * 0.45, 0.6, 6.0)
	light.light_projector = gobo
	light.shadow_enabled = StageScript.light_shadows()
	var throw := _throw(b.node, reach, b)
	BeamFX.shape(cone, angle, field_deg, throw)
	if gobo != b.gobo:
		cone.material_override = BeamFX.material_for(gobo, cone.material_override as ShaderMaterial)
		b.gobo = gobo
	cone.set_instance_shader_parameter("beam_color", col)
	cone.set_instance_shader_parameter("beam_intensity", intensity * lm)
	for k in ["beam_tan", "beam_field"]:
		halo.set_instance_shader_parameter(k, cone.get_instance_shader_parameter(k))
	halo.set_instance_shader_parameter("beam_color", col)
	halo.set_instance_shader_parameter("beam_intensity", intensity * clampf(lm, 0.5, 2.0))
	# Hot lens: over 1.0 so it blooms.
	lens_mat.albedo_color = Color(col.r, col.g, col.b) * (1.0 + 7.0 * intensity * clampf(lm, 0.3, 2.0))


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
		b.throw = throw
	return throw
