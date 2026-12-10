class_name Stage
extends Node3D
## Venue + stage + truss rig + environment (haze, bloom, reflections) for the visualizer.
##
## Coordinates: stage deck x -6..+6, z -4 (back) .. +4 (front edge), deck top at y = DECK_Y.
## Audience is in +z. Default rig: front truss z = +2.5, back truss z = -2.5, bottom chord y = 7.0.
## Fixtures hang from `hang_lines` (bottom-chord centre lines, [Vector3 a, Vector3 b] pairs).

signal quality_changed(q: String)

const DECK_Y := 1.0
const DECK_HALF_W := 6.0
const DECK_HALF_D := 4.0
const HALL_HALF_W := 18.0
const TRUSS_SIZE := 0.3          # box truss outer size (chord centre to chord centre ~ 0.25)
const TRUSS_BOTTOM_Y := 7.0
const QUALITIES: PackedStringArray = ["low", "medium", "high"]

## Fog density at haze = 0.5. Density scales ~ quadratically with the haze amount.
const HAZE_DENSITY_TYPICAL := 0.022

static var _quality: String = "medium"
static var _beam_material: ShaderMaterial
static var _beam_mesh: ArrayMesh

const BEAM_SHADER := """
shader_type spatial;
render_mode blend_add, depth_draw_never, depth_test_default, cull_disabled, unshaded, shadows_disabled, fog_disabled;

uniform float haze = 0.5;            // set by Stage.set_haze()
uniform float intensity = 0.12;       // global beam brightness
uniform float edge_softness = 0.35;  // 0 = razor edge, 1 = very soft
uniform float soft_distance = 0.6;   // metres; fade where the cone meets geometry
uniform float noise_amount = 0.6;
uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;

instance uniform vec4 beam_color : source_color = vec4(1.0);
instance uniform float beam_intensity = 1.0;   // 0..n (dimmer * lumen factor)
instance uniform float beam_length = 20.0;     // metres (matches the node's z scale)
instance uniform float beam_lens_radius = 0.07; // metres; the beam starts with the lens diameter

varying float v_t;

void vertex() {
	v_t = clamp(-VERTEX.z, 0.0, 1.0);   // 0 at apex (lens), 1 at the cone end
	float sxy = max(length(MODEL_MATRIX[0].xyz), 0.0001);
	VERTEX.xy += NORMAL.xy * (beam_lens_radius / sxy);
}

void fragment() {
	float ndv = abs(dot(normalize(NORMAL), normalize(VIEW)));
	// Path length through a cone ~ ndv: bright core, fading edge.
	float core = smoothstep(0.0, max(edge_softness, 0.001), ndv) * (0.35 + 0.65 * ndv);
	float d = v_t * beam_length;
	// Brighter near the source (1/r^2 illuminance * r path length -> ~1/r), fades at the end.
	float falloff = 1.0 / (1.0 + 0.35 * d) * (1.0 - smoothstep(0.75, 1.0, v_t));
	falloff *= smoothstep(0.0, 0.12, d);
	// Soft intersection with the scene (floor, drapes, truss).
	float scene_depth = texture(depth_tex, SCREEN_UV).r;
	vec4 sp = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, scene_depth, 1.0);
	float scene_z = -sp.z / sp.w;
	float frag_z = -VERTEX.z;
	float soft = clamp((scene_z - frag_z) / soft_distance, 0.0, 1.0);
	soft *= clamp((frag_z - 0.3) / 1.5, 0.0, 1.0);   // fade when the camera is inside / very near
	// Slowly drifting haze texture so beams are not perfectly uniform.
	vec3 wp = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float n1 = texture(noise_tex, wp.xz * 0.11 + vec2(wp.y * 0.07, TIME * 0.015)).r;
	float n2 = texture(noise_tex, wp.zy * 0.23 - vec2(TIME * 0.02, wp.x * 0.05)).r;
	float var_n = mix(1.0, 0.55 + 0.9 * n1 * n2 * 1.6, noise_amount);
	float h = haze * 2.0 * var_n;
	ALBEDO = beam_color.rgb * (beam_intensity * intensity * h * core * falloff * soft);
}
"""

## Array of [Vector3 a, Vector3 b]: bottom-chord centre lines of horizontal trusses.
var hang_lines: Array = []
var quality: String = "medium"
var haze: float = 0.5
## false: environment only (haze, bloom, quality); no venue, deck, drapes or trusses.
var venue := true
## Run Godot's volumetric fog. Default: on for medium/high, where it is fed by
## HazeBox volumes (lit by the spot lights with their shadows); off on low.
## null = by quality.
var froxel_haze = null
## Haze scatter pass (ScatterFX, compute): null = by quality (medium/high on,
## low uses the cheaper cone shader), true/false forces it.
var scatter = null
var scatter_rig: ScatterRig
## Volumetric fog settings per quality: [width, depth, length m, beam core gain].
const FOG_QUALITY := {"low": [64, 48, 30.0, 1.0], "medium": [128, 96, 28.0, 0.8], "high": [192, 128, 28.0, 0.8]}

var environment: Environment
var world_environment: WorldEnvironment

var _truss_material: StandardMaterial3D
var _trusses: Array[MeshInstance3D] = []


## True when spot lights should cast shadows at the current quality.
static func light_shadows() -> bool:
	return _quality != "low"


static func current_quality() -> String:
	return _quality


func _ready() -> void:
	_build_environment()
	scatter_rig = ScatterRig.new(self)
	add_child(scatter_rig)
	if not venue:
		# Nothing around the scene: black void, faint fill so fixture bodies read.
		environment.background_mode = Environment.BG_COLOR
		environment.background_color = Color(0.008, 0.008, 0.01)
		environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		environment.ambient_light_color = Color(0.32, 0.33, 0.36)
		environment.ambient_light_energy = 0.4
	if venue:
		_build_venue()
		_build_stage()
		_build_drapes()
		_build_default_rig()
	set_haze(haze)
	set_quality(quality)


# ---------------------------------------------------------------- environment

func _build_environment() -> void:
	environment = Environment.new()
	var env := environment
	# Very dark "venue" sky: only seen in metal reflections / ambient, gives the truss a faint read.
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.2, 0.21, 0.25)
	sky_mat.sky_horizon_color = Color(0.3, 0.3, 0.32)
	sky_mat.ground_horizon_color = Color(0.26, 0.26, 0.28)
	sky_mat.ground_bottom_color = Color(0.2, 0.2, 0.22)
	sky_mat.sun_angle_max = 0.0
	sky_mat.sky_energy_multiplier = 1.0
	sky_mat.ground_energy_multiplier = 1.0
	var sky := Sky.new()
	sky.sky_material = sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_64
	sky.process_mode = Sky.PROCESS_MODE_QUALITY
	env.sky = sky
	env.background_mode = Environment.BG_SKY
	env.background_energy_multiplier = 1.0
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 1.0
	env.ambient_light_energy = 0.5
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY

	# ACES keeps saturated beam colours (AgX/Filmic wash reds and blues towards pink/white).
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.0
	env.tonemap_white = 12.0

	env.glow_enabled = true
	env.glow_normalized = false
	env.glow_intensity = 0.45
	env.glow_strength = 1.0
	env.glow_bloom = 0.015
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SCREEN
	env.glow_hdr_threshold = 1.2
	env.glow_hdr_scale = 2.0
	env.glow_hdr_luminance_cap = 16.0
	env.set_glow_level(0, 0.0)
	env.set_glow_level(1, 1.0)
	env.set_glow_level(2, 0.6)
	env.set_glow_level(3, 0.3)
	env.set_glow_level(4, 0.2)
	env.set_glow_level(5, 0.25)
	env.set_glow_level(6, 0.0)

	env.ssao_radius = 1.2
	env.ssao_intensity = 1.6
	env.ssao_power = 1.5
	env.ssao_light_affect = 0.0

	env.ssr_max_steps = 64
	env.ssr_fade_in = 0.15
	env.ssr_fade_out = 2.0
	env.ssr_depth_tolerance = 0.3

	# Haze: thin, even, white, no ambient/sky contribution so only lights make it glow.
	env.volumetric_fog_enabled = true
	env.volumetric_fog_density = HAZE_DENSITY_TYPICAL
	env.volumetric_fog_albedo = Color(0.92, 0.92, 0.92)
	env.volumetric_fog_emission = Color.BLACK
	env.volumetric_fog_anisotropy = 0.45
	env.volumetric_fog_length = 40.0
	env.volumetric_fog_detail_spread = 1.6
	env.volumetric_fog_gi_inject = 0.0
	env.volumetric_fog_ambient_inject = 0.0
	env.volumetric_fog_sky_affect = 1.0  # fog must cover the background too (beams against the void)
	env.volumetric_fog_temporal_reprojection_enabled = true
	env.volumetric_fog_temporal_reprojection_amount = 0.85

	world_environment = WorldEnvironment.new()
	world_environment.name = "WorldEnvironment"
	world_environment.environment = env
	add_child(world_environment)


# ---------------------------------------------------------------- materials

func _noise_tex(freq: float, size: int, normal: bool, seed_: int, bump: float = 1.0) -> NoiseTexture2D:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = freq
	n.fractal_octaves = 4
	n.seed = seed_
	var t := NoiseTexture2D.new()
	t.width = size
	t.height = size
	t.seamless = true
	t.noise = n
	t.generate_mipmaps = true
	if normal:
		t.as_normal_map = true
		t.bump_strength = bump
	return t


func _stage_floor_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.11, 0.11, 0.115)
	m.metallic = 0.0
	m.metallic_specular = 0.6
	m.roughness = 0.42
	# Roughness texture: values ~0.3..0.7 -> effective roughness ~0.12..0.3 (scuffed marley look).
	m.roughness_texture = _noise_tex(0.012, 512, false, 7)
	m.roughness_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_RED
	m.normal_enabled = true
	m.normal_texture = _noise_tex(0.05, 512, true, 11, 1.2)
	m.normal_scale = 0.08
	m.uv1_scale = Vector3(3.0, 2.0, 1.0)
	return m


func _venue_floor_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.16, 0.16, 0.165)
	m.roughness = 0.75
	m.normal_enabled = true
	m.normal_texture = _noise_tex(0.3, 256, true, 5, 1.0)
	m.normal_scale = 0.05
	m.uv1_scale = Vector3(12.0, 12.0, 1.0)
	return m


func _cloth_material(shade: float = 0.12) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(shade, shade, shade * 1.05)
	m.roughness = 1.0
	m.metallic_specular = 0.15
	# Rim gives the soft velvet/molton sheen at grazing angles.
	m.rim_enabled = true
	m.rim = 0.35
	m.rim_tint = 0.6
	m.normal_enabled = true
	m.normal_texture = _noise_tex(0.15, 256, true, 21, 3.0)
	m.normal_scale = 0.3
	m.uv1_scale = Vector3(4.0, 4.0, 1.0)
	return m


func _matte_black(shade: float = 0.1, rough: float = 0.8) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(shade, shade, shade)
	m.roughness = rough
	return m


func _truss_mat() -> StandardMaterial3D:
	if _truss_material == null:
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.9, 0.91, 0.92)
		m.metallic = 1.0
		m.roughness = 0.38
		_truss_material = m
	return _truss_material


# ---------------------------------------------------------------- geometry

func _box(size: Vector3, pos: Vector3, mat: Material, shadows: bool = false) -> MeshInstance3D:
	var mesh := BoxMesh.new()
	mesh.size = size
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	return mi


func _quad(size: Vector2, pos: Vector3, rot: Vector3, mat: Material) -> MeshInstance3D:
	var q := QuadMesh.new()   # faces +Z
	q.size = size
	var mi := MeshInstance3D.new()
	mi.mesh = q
	mi.material_override = mat
	mi.position = pos
	mi.rotation = rot
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	return mi


func _build_venue() -> void:
	# Venue floor (audience area and around), slightly below everything to avoid z-fighting.
	var plane := PlaneMesh.new()
	plane.size = Vector2(HALL_HALF_W * 2.0, 44.0)
	var floor_mi := MeshInstance3D.new()
	floor_mi.name = "VenueFloor"
	floor_mi.mesh = plane
	floor_mi.material_override = _venue_floor_material()
	floor_mi.position = Vector3(0.0, 0.0, 10.0)
	floor_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(floor_mi)
	# Hall walls + ceiling as inward-facing quads (invisible from outside when orbiting far away).
	var wall := _matte_black(0.12, 0.92)
	_quad(Vector2(44.0, 14.0), Vector3(-HALL_HALF_W, 7.0, 10.0), Vector3(0.0, PI * 0.5, 0.0), wall)
	_quad(Vector2(44.0, 14.0), Vector3(HALL_HALF_W, 7.0, 10.0), Vector3(0.0, -PI * 0.5, 0.0), wall)
	_quad(Vector2(HALL_HALF_W * 2.0, 14.0), Vector3(0.0, 7.0, 32.0), Vector3(0.0, PI, 0.0), wall)
	_quad(Vector2(HALL_HALF_W * 2.0, 14.0), Vector3(0.0, 7.0, -12.0), Vector3.ZERO, wall)
	_quad(Vector2(HALL_HALF_W * 2.0, 44.0), Vector3(0.0, 14.0, 10.0), Vector3(PI * 0.5, 0.0, 0.0), wall)
	# Front-of-house desk silhouette.
	_box(Vector3(3.0, 1.1, 1.2), Vector3(0.0, 0.55, 17.0), _matte_black(0.12, 0.6))


func _build_stage() -> void:
	var deck_mat := _stage_floor_material()
	# Deck top surface: thin box so the top gets the glossy material, sides get matte black skirt.
	var top := _box(Vector3(DECK_HALF_W * 2.0, 0.04, DECK_HALF_D * 2.0), Vector3(0.0, DECK_Y - 0.02, 0.0), deck_mat, true)
	top.name = "StageDeck"
	var skirt := _cloth_material(0.06)
	var body := _box(Vector3(DECK_HALF_W * 2.0 - 0.02, DECK_Y - 0.04, DECK_HALF_D * 2.0 - 0.02), Vector3(0.0, (DECK_Y - 0.04) * 0.5, 0.0), skirt)
	body.name = "StageSkirt"
	# Thin nosing strip on the front edge (catches light, reads the edge).
	_box(Vector3(DECK_HALF_W * 2.0, 0.05, 0.04), Vector3(0.0, DECK_Y - 0.025, DECK_HALF_D + 0.02), _matte_black(0.2, 0.4))


## Pleated drape: sinusoidal folds along x, from (x0..x1) at depth z, bottom y0 to top y1.
func _drape(x0: float, x1: float, z: float, y0: float, y1: float, fold: float = 0.35, depth: float = 0.08, along_z: bool = false) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var length := x1 - x0
	var segs := int(ceil(length / fold * 6.0))
	var rows := 2
	for i in segs + 1:
		var u := float(i) / segs
		var x := x0 + length * u
		var phase := TAU * x / fold
		var off := sin(phase) * depth
		var d_off := cos(phase) * depth * TAU / fold
		var n2 := Vector2(-d_off, 1.0).normalized()
		for j in rows:
			var v := float(j) / (rows - 1)
			var y := lerpf(y0, y1, v)
			var p: Vector3
			var n: Vector3
			if along_z:
				p = Vector3(z + off, y, x)
				n = Vector3(n2.y * signf(-z), 0.0, n2.x)
			else:
				p = Vector3(x, y, z + off)
				n = Vector3(n2.x, 0.0, n2.y)
			st.set_normal(n)
			st.set_uv(Vector2(u * length / 2.0, v * (y1 - y0) / 2.0))
			st.add_vertex(p)
	for i in segs:
		var a := i * rows
		var b := (i + 1) * rows
		st.add_index(a)
		st.add_index(b)
		st.add_index(a + 1)
		st.add_index(b)
		st.add_index(b + 1)
		st.add_index(a + 1)
	st.generate_tangents()
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _cloth_material()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)


func _build_drapes() -> void:
	# Upstage black drape (molton), full height, slightly wider than the stage.
	_drape(-9.0, 9.0, -4.6, 0.0, 11.0, 0.42, 0.09)


# ---------------------------------------------------------------- truss

func _add_tube(st: SurfaceTool, a: Vector3, b: Vector3, r: float, sides: int) -> void:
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
		var p00 := a + n0 * r
		var p01 := a + n1 * r
		var p10 := b + n0 * r
		var p11 := b + n1 * r
		st.set_normal(n0); st.add_vertex(p00)
		st.set_normal(n0); st.add_vertex(p10)
		st.set_normal(n1); st.add_vertex(p01)
		st.set_normal(n1); st.add_vertex(p01)
		st.set_normal(n0); st.add_vertex(p10)
		st.set_normal(n1); st.add_vertex(p11)


## Adds a procedural 30 cm silver box truss whose central axis runs from a to b.
## Horizontal trusses also register their bottom-chord centre line (axis - 0.15 m in y) in `hang_lines`.
## Returns the MeshInstance3D (one draw call per truss segment).
func add_truss(a: Vector3, b: Vector3) -> MeshInstance3D:
	var axis := b - a
	var len := axis.length()
	if len < 0.01:
		return null
	var d := axis / len
	var side: Vector3
	var up: Vector3
	if absf(d.y) > 0.9:
		side = Vector3.RIGHT
		up = Vector3.BACK
	else:
		side = d.cross(Vector3.UP).normalized()
		up = side.cross(d).normalized()
	var h := TRUSS_SIZE * 0.5 - 0.025   # chord centre offset from axis
	var corners: Array[Vector3] = [side * h + up * h, -side * h + up * h, -side * h - up * h, side * h - up * h]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var chord_r := 0.024
	var brace_r := 0.009
	for c in corners:
		_add_tube(st, a + c, b + c, chord_r, 8)
	var bays := maxi(1, int(round(len / 0.5)))
	var bay := len / bays
	for i in bays:
		var s0 := a + d * (bay * i)
		var s1 := a + d * (bay * (i + 1))
		for f in 4:
			var c0 := corners[f]
			var c1 := corners[(f + 1) % 4]
			# zigzag diagonal on each face
			if (i + f) % 2 == 0:
				_add_tube(st, s0 + c0, s1 + c1, brace_r, 5)
			else:
				_add_tube(st, s0 + c1, s1 + c0, brace_r, 5)
	# end frames (ladder rungs) at both ends
	for s in [a, b]:
		for f in 4:
			_add_tube(st, s + corners[f], s + corners[(f + 1) % 4], brace_r * 1.4, 5)
	var mi := MeshInstance3D.new()
	mi.name = "Truss%d" % _trusses.size()
	mi.mesh = st.commit()
	mi.material_override = _truss_mat()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	_trusses.append(mi)
	if absf(d.y) < 0.1:
		hang_lines.append([a - Vector3(0.0, TRUSS_SIZE * 0.5, 0.0), b - Vector3(0.0, TRUSS_SIZE * 0.5, 0.0)])
	return mi


func _build_default_rig() -> void:
	var cy := TRUSS_BOTTOM_Y + TRUSS_SIZE * 0.5
	var tx := DECK_HALF_W + TRUSS_SIZE * 0.5 + 0.02
	add_truss(Vector3(-DECK_HALF_W, cy, 2.5), Vector3(DECK_HALF_W, cy, 2.5))
	add_truss(Vector3(-DECK_HALF_W, cy, -2.5), Vector3(DECK_HALF_W, cy, -2.5))
	# Ground-support towers at the four corners, standing on the deck.
	var base_mat := _matte_black(0.15, 0.5)
	for x in [-tx, tx]:
		for z in [2.5, -2.5]:
			add_truss(Vector3(x, DECK_Y, z), Vector3(x, cy + TRUSS_SIZE * 0.5, z))
			_box(Vector3(0.7, 0.02, 0.7), Vector3(x, DECK_Y + 0.01, z), base_mat)
			# top sleeve block
			_box(Vector3(0.36, 0.4, 0.36), Vector3(x, cy, z), _truss_mat())


# ---------------------------------------------------------------- beam cones

## Shared additive beam material (one material for all beam cones -> batches well).
static func beam_material() -> ShaderMaterial:
	if _beam_material == null:
		var sh := Shader.new()
		sh.code = BEAM_SHADER
		_beam_material = ShaderMaterial.new()
		_beam_material.shader = sh
		_beam_material.set_shader_parameter("haze", 0.5)
		var n := FastNoiseLite.new()
		n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		n.frequency = 0.02
		n.fractal_octaves = 3
		var t := NoiseTexture2D.new()
		t.width = 256
		t.height = 256
		t.seamless = true
		t.noise = n
		t.generate_mipmaps = true
		_beam_material.set_shader_parameter("noise_tex", t)
	return _beam_material


static func _unit_cone() -> ArrayMesh:
	if _beam_mesh == null:
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var sides := 32
		var rings := 8
		for r in rings:
			var z0 := float(r) / rings
			var z1 := float(r + 1) / rings
			for i in sides:
				var a0 := TAU * float(i) / sides
				var a1 := TAU * float(i + 1) / sides
				var c0 := Vector3(cos(a0), sin(a0), 0.0)
				var c1 := Vector3(cos(a1), sin(a1), 0.0)
				var p00 := Vector3(c0.x * z0, c0.y * z0, -z0)
				var p01 := Vector3(c1.x * z0, c1.y * z0, -z0)
				var p10 := Vector3(c0.x * z1, c0.y * z1, -z1)
				var p11 := Vector3(c1.x * z1, c1.y * z1, -z1)
				# Normals of the cone wall are radial; the shader only needs them for N.V.
				for pv in [[p00, c0], [p10, c0], [p01, c1], [p01, c1], [p10, c0], [p11, c1]]:
					st.set_normal(pv[1])
					st.add_vertex(pv[0])
		_beam_mesh = st.commit()
	return _beam_mesh


## Additive "volumetric" beam cone, apex at the node origin, pointing along -Z (same as SpotLight3D).
## Crisper than froxel fog; use it together with the SpotLight3D. Color/intensity per instance:
##   cone.set_instance_shader_parameter("beam_color", Color)
##   cone.set_instance_shader_parameter("beam_intensity", float)   # e.g. dimmer * lumens / 7000
static func make_beam_cone(beam_angle_deg: float, length: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = "BeamCone"
	mi.mesh = _unit_cone()
	mi.material_override = beam_material()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	update_beam_cone(mi, beam_angle_deg, length)
	return mi


## Re-shape a beam cone (zoom or new throw distance). beam_angle_deg is the full beam angle.
static func update_beam_cone(cone: MeshInstance3D, beam_angle_deg: float, length: float) -> void:
	var r := tan(deg_to_rad(clampf(beam_angle_deg, 0.5, 120.0) * 0.5)) * length
	cone.scale = Vector3(maxf(r, 0.001), maxf(r, 0.001), maxf(length, 0.01))
	cone.set_instance_shader_parameter("beam_length", length)


# ---------------------------------------------------------------- haze / quality

## Haze amount 0..1 (0 = off, 0.5 = typical show haze, 1 = thick).
func set_haze(amount: float) -> void:
	haze = clampf(amount, 0.0, 1.0)
	if environment == null:
		return
	beam_material().set_shader_parameter("haze", haze)
	BeamFX.set_haze(haze)
	# Godot's froxel fog bands visibly (slice lines across beams) and costs a lot;
	# the beam shader carries the haze look. Opt in with froxel_haze.
	# Godot's froxel fog ignores spot light shadows (checked in 4.7.2), so beams
	# in it can't be cut by objects; the beam shader (occlusion map + spread)
	# carries the look. Froxel fog is opt-in for extra ambient glow.
	var froxel: bool = froxel_haze if froxel_haze != null else false
	BeamFX.set_core_gain(FOG_QUALITY[_quality][3] if froxel else 1.0)
	if haze <= 0.001 or not froxel:
		environment.volumetric_fog_enabled = false
		return
	environment.volumetric_fog_enabled = true
	# Clean air: only HazeBox volumes add density. Without any haze box the
	# whole scene gets the global haze (old behaviour).
	var k := haze / 0.5
	environment.volumetric_fog_density = 0.0 if HazeBox.boxes.size() > 0 else HAZE_DENSITY_TYPICAL * pow(k, 1.6)


func _fog_quality(q: String) -> void:
	var f: Array = FOG_QUALITY[q]
	RenderingServer.environment_set_volumetric_fog_volume_size(f[0], f[1])
	RenderingServer.environment_set_volumetric_fog_filter_active(true)
	var env := environment
	env.volumetric_fog_length = f[2]
	# Spread the froxel slices evenly-ish over the stage instead of piling them at the camera.
	env.volumetric_fog_detail_spread = 1.2
	env.volumetric_fog_temporal_reprojection_enabled = true
	env.volumetric_fog_temporal_reprojection_amount = 0.9
	env.volumetric_fog_anisotropy = 0.6
	env.volumetric_fog_albedo = Color(1, 1, 1)


## "low" | "medium" | "high". Low is aimed at an Intel N100 iGPU.
func set_quality(q: String) -> void:
	if not q in QUALITIES:
		push_warning("Stage.set_quality: unknown quality '%s'" % q)
		return
	quality = q
	_quality = q
	var vp := get_viewport()
	var env := environment
	BeamFX.set_steps({"low": 6, "medium": 12, "high": 20}[q])
	match q:
		"low":
			_fog_quality("low")
			env.ssr_enabled = false
			env.ssao_enabled = false
			if vp:
				vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR
				vp.scaling_3d_scale = 0.75
				vp.msaa_3d = Viewport.MSAA_DISABLED
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
				vp.use_taa = false
				vp.positional_shadow_atlas_size = 1024
		"medium":
			_fog_quality("medium")
			env.ssr_enabled = true
			env.ssr_max_steps = 32
			env.ssao_enabled = false
			if vp:
				vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
				vp.scaling_3d_scale = 1.0
				vp.msaa_3d = Viewport.MSAA_DISABLED
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
				vp.use_taa = false
				vp.positional_shadow_atlas_size = 2048
		"high":
			_fog_quality("high")
			env.ssr_enabled = true
			env.ssr_max_steps = 96
			env.ssao_enabled = true
			if vp:
				vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
				vp.scaling_3d_scale = 1.0
				# No MSAA: the beam shader reads the depth texture, which MSAA breaks.
				vp.msaa_3d = Viewport.MSAA_DISABLED
				vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_SMAA
				vp.use_taa = false
				vp.positional_shadow_atlas_size = 4096
	if vp:
		vp.positional_shadow_atlas_quad_0 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_4
		vp.positional_shadow_atlas_quad_1 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_16
		vp.positional_shadow_atlas_quad_2 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_16
		vp.positional_shadow_atlas_quad_3 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_64
	if scatter_rig:
		scatter_rig.set_quality(q)
		scatter_rig.set_active(scatter if scatter != null else q != "low")
	set_haze(haze)  # low turns the froxel fog off (beam shader only)
	quality_changed.emit(q)
