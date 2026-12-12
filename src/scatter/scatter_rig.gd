class_name ScatterRig
extends Node
## Main-thread side of ScatterFX: owns the Compositor on the Stage's
## WorldEnvironment and feeds the effect every frame with the visible beams
## (read from BeamFX volumes), the haze boxes, the occlusion map, the gobo
## atlas and the quality settings.

const GOBO_GRID := 4
const GOBO_PX := 256

## Settings per quality: [steps per beam, glow steps, temporal blend, target
## scatter pixels]. Low keeps the old cone shader (BeamFX), this pass is off.
const QUALITY := {"medium": [14, 6, 0.25, 600000], "high": [24, 10, 0.2, 1000000]}

## Scattering coefficient at haze density 1 (box density 0.5, Stage haze 0.5), 1/m.
@export var sigma := 0.06
## Overall brightness of the scatter.
@export var gain := 25.0
## Haze lit by light scattered out of beams and by their pools on the floor.
@export var glow_gain := 4.0
## Beam fall-off with distance: 2 = inverse square (physical); lower keeps
## long throws readable, like the eye adapting to a bright stage.
@export var falloff := 1.3

var effect: ScatterFX
var compositor: Compositor
var active := false

var _stage: Node
var _gobo_img: Image
var _gobo_tex: ImageTexture
var _gobo_slots := {}     # Texture2D -> slot
var _gobo_next := 0


func _init(stage: Node = null) -> void:
	_stage = stage
	name = "ScatterRig"


func _ready() -> void:
	# Look tuning without a rebuild: PULTVIS_SCATTER="gain=25,glow=1,sigma=0.045,falloff=1.6"
	for kv in OS.get_environment("PULTVIS_SCATTER").split(",", false):
		var p := kv.split("=")
		if p.size() == 2:
			match p[0].strip_edges():
				"gain": gain = float(p[1])
				"glow": glow_gain = float(p[1])
				"sigma": sigma = float(p[1])
				"falloff": falloff = float(p[1])
	effect = ScatterFX.new()
	compositor = Compositor.new()
	compositor.compositor_effects = [effect]
	_gobo_img = Image.create_empty(GOBO_GRID * GOBO_PX, GOBO_GRID * GOBO_PX, false, Image.FORMAT_RGBA8)
	_gobo_img.fill(Color.WHITE)
	_gobo_tex = ImageTexture.create_from_image(_gobo_img)
	if _stage == null:
		_stage = get_parent()
	if _stage and _stage.world_environment:
		_stage.world_environment.compositor = compositor
		effect.stage_env = _stage.environment.get_rid()
	set_active(active)


## On/off (medium/high). Off: the cone shader draws the beams instead.
func set_active(on: bool) -> void:
	active = on
	if effect:
		effect.enabled = on
	BeamFX.set_scatter_mode(on)


func set_quality(q: String) -> void:
	var s: Array = QUALITY.get(q, QUALITY.medium)
	if effect:
		effect.steps = s[0]
		effect.glow_steps = s[1]
		effect.temporal_blend = s[2]
		effect.target_pixels = s[3]


func _gobo_slot(tex: Texture2D) -> int:
	if tex == null:
		return -1
	if _gobo_slots.has(tex):
		return _gobo_slots[tex]
	var img := tex.get_image()
	if img == null:
		return -1
	img = img.duplicate()
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	img.resize(GOBO_PX, GOBO_PX, Image.INTERPOLATE_BILINEAR)
	var slot := _gobo_next % (GOBO_GRID * GOBO_GRID)
	_gobo_next += 1
	for t in _gobo_slots.keys():
		if _gobo_slots[t] == slot:
			_gobo_slots.erase(t)
	_gobo_slots[tex] = slot
	_gobo_img.blit_rect(img, Rect2i(0, 0, GOBO_PX, GOBO_PX), Vector2i(slot % GOBO_GRID, slot / GOBO_GRID) * GOBO_PX)
	_gobo_tex.update(_gobo_img)
	return slot


func _process(_delta: float) -> void:
	if not active or effect == null:
		return
	var haze: float = _stage.haze if _stage else 0.5
	effect.haze_scale = haze * 2.0
	effect.sigma = sigma
	effect.gain = gain
	effect.glow_gain = glow_gain
	effect.falloff = falloff
	effect.time_s = Time.get_ticks_msec() / 1000.0
	effect.noise_tex = RenderingServer.texture_get_rd_texture(HazeBox.noise_texture().get_rid())
	effect.occ_tex = RenderingServer.texture_get_rd_texture(BeamFX._occ_texture().get_rid())
	# Beams. Cells of one multi-cell fixture group (pixel bars, tubes; see
	# VisFixture._merge_lights) become one scatter beam each: the per-pixel
	# cost grows with the number of beams.
	var entries: Array = []
	var groups := {}
	for cone in get_tree().get_nodes_in_group(BeamFX.GROUP):
		var mi := cone as MeshInstance3D
		if mi == null or not mi.is_visible_in_tree():
			continue
		var c = mi.get_instance_shader_parameter("beam_color")
		var inten = mi.get_instance_shader_parameter("beam_intensity")
		if c == null or inten == null or float(inten) <= 0.0005:
			continue
		var col: Color = (c as Color).srgb_to_linear() * float(inten)
		var gk = mi.get_meta("scatter_group") if mi.has_meta("scatter_group") else null
		if gk != null and groups.has(gk):
			var g: Dictionary = entries[groups[gk]]
			g.col += col
			g.pos += mi.global_position
			g.n += 1
			continue
		if entries.size() >= ScatterFX.MAX_LIGHTS:
			continue
		if gk != null:
			groups[gk] = entries.size()
		entries.append({"mi": mi, "col": col, "pos": mi.global_position, "n": 1})
	var buf := PackedByteArray()
	var n := 0
	for en in entries:
		var mi: MeshInstance3D = en.mi
		var col: Color = en.col
		var xf := mi.global_transform
		var origin: Vector3 = en.pos / float(en.n)
		var bx := xf.basis.x.normalized()
		var by := xf.basis.y.normalized()
		var bz := xf.basis.z.normalized()
		var row = mi.get_instance_shader_parameter("beam_row")
		var slot := -1
		var m := mi.material_override as ShaderMaterial
		if m != null and m.get_shader_parameter("has_gobo"):
			slot = _gobo_slot(m.get_shader_parameter("gobo_tex"))
		var rot = m.get_shader_parameter("gobo_rotation") if m else 0.0
		var off := buf.size()
		buf.resize(off + ScatterFX.LIGHT_BYTES)
		var vals := [
			origin.x, origin.y, origin.z, _f(mi, "beam_lens_radius", 0.07),
			bx.x, bx.y, bx.z, _f(mi, "beam_tan", 0.15),
			by.x, by.y, by.z, _f(mi, "beam_field", 1.25),
			bz.x, bz.y, bz.z, _f(mi, "beam_exp", 4.0),
			col.r, col.g, col.b, _f(mi, "beam_length", 20.0),
			float(row) if row != null and en.n == 1 else -1.0, float(slot), float(rot) if rot != null else 0.0, 0.0]
		for i in vals.size():
			buf.encode_float(off + i * 4, vals[i])
		n += 1
	effect.light_bytes = buf
	effect.light_count = n
	effect.gobo_tex = RenderingServer.texture_get_rd_texture(_gobo_tex.get_rid())
	# Haze boxes
	var list: Array = []
	for hb in HazeBox.boxes:
		if list.size() >= ScatterFX.MAX_BOXES:
			break
		if not is_instance_valid(hb) or not hb.is_inside_tree() or not hb.is_visible_in_tree():
			continue
		var inv: Transform3D = hb.global_transform.affine_inverse()
		var rows := []
		for r in 3:
			rows.append(Vector4(inv.basis.x[r], inv.basis.y[r], inv.basis.z[r], inv.origin[r]))
		var hs: Vector3 = hb.size * 0.5
		list.append({"rows": rows, "par": Vector4(hs.x, hs.y, hs.z, hb.density), "vr": Vector4(hb.variation, hb.edge, 0, 0)})
	effect.boxes = list


static func _f(mi: MeshInstance3D, key: String, def: float) -> float:
	var v = mi.get_instance_shader_parameter(key)
	return float(v) if v != null else def
