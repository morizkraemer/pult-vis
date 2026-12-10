class_name BeamFX
extends RefCounted
## Volumetric light beams (v2).
##
## Each beam is a closed cone mesh drawn with its back faces only and no depth
## test. Per pixel the shader intersects the view ray with the beam's cone
## analytically, clips the segment at the scene depth (so beams stop where
## they hit the floor or a box), and ray-marches the in-scattered light:
##   - irradiance from the source falls off with distance (~1/d^p),
##   - Henyey-Greenstein phase: brighter when you look into the beam,
##   - soft beam edge between the GDTF beam angle (50 %) and field angle,
##   - drifting 3D haze noise,
##   - optional gobo: each sample is projected back onto the gobo plane, so
##     the beam shows the gobo's shafts.
## The lens gets a billboard halo that flares when the camera is inside the beam.
##
## Instance uniforms carry everything per beam except the gobo texture; a beam
## with a gobo uses its own copy of the material (see material_for()).

const BEAM_SHADER := """
shader_type spatial;
render_mode blend_add, depth_draw_never, depth_test_disabled, cull_front, unshaded, shadows_disabled, fog_disabled;

uniform float haze = 0.5;            // 0..1, Stage.set_haze()
uniform float intensity = 6.0;       // global beam brightness
uniform int steps = 12;              // ray-march samples (quality)
uniform float phase_g = 0.6;         // forward scattering of haze
uniform float falloff_power = 1.5;   // 2 = physical inverse square; lower reads better on screen
uniform float noise_amount = 0.65;
uniform float noise_scale = 0.22;    // 1/m
uniform sampler3D noise_tex : filter_linear, repeat_enable;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform sampler2D gobo_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform bool has_gobo = false;
// Haze boxes (HazeBox): world -> box local, (half size, density), (variation, edge).
uniform int hb_count = 0;
uniform mat4 hb_inv[4];
uniform vec4 hb_par[4];
uniform vec4 hb_var[4];
uniform float core_gain = 1.0;       // < 1 when the froxel fog carries the spread
// Spread: haze scatters light out of the beam (multiple scattering). A soft
// skirt around the beam out to halo_extent x the field radius.
uniform float halo_amount = 0.22;
uniform float halo_extent = 2.2;
uniform float halo_falloff = 2.6;
// Occlusion map (CPU ray casts, see BeamFX.write_occlusion): per beam one row of
// OCC_N x OCC_N axial hit distances (m) over the field cone.
uniform sampler2D occ_tex : filter_nearest;
instance uniform float beam_row = -1.0;
uniform float gobo_rotation = 0.0;

instance uniform vec4 beam_color : source_color = vec4(1.0);
instance uniform float beam_intensity = 1.0;    // dimmer * lumen factor
instance uniform float beam_length = 20.0;      // m, to the first hit
instance uniform float beam_lens_radius = 0.07; // m
instance uniform float beam_tan = 0.15;         // tan(beam angle / 2)
instance uniform float beam_field = 1.25;       // cone extent / beam radius (where the profile is ~2 %)
// Beam profile exponent: I(r) = 0.5 ^ (r / r_beam) ^ beam_exp, so 50 % at the
// GDTF beam angle and 10 % at the field angle (a soft wash ~2.5, a hard spot ~7).
instance uniform float beam_exp = 4.0;


// The mesh is a unit cone (z 0..-1, rim radius 1, lens cap radius 0); shape it here.
void vertex() {
	float z = -VERTEX.z;
	float r = (beam_lens_radius * 3.0 + beam_tan * beam_length * z) * beam_field * halo_extent * 1.05;
	vec2 dir = VERTEX.xy;   // unit direction on the rims, 0 at cap centres
	VERTEX = vec3(dir * r, -z * beam_length);
}

// Haze density at a world point: sum of the haze boxes (soft edges), or the
// global haze everywhere when the scene has no haze box. Also returns the
// variation to use for the noise in .y.
vec2 haze_at(vec3 wp) {
	if (hb_count == 0) return vec2(1.0, noise_amount);
	float dens = 0.0;
	float vari = 0.0;
	for (int b = 0; b < 4; b++) {
		if (b >= hb_count) break;
		vec3 lp = (hb_inv[b] * vec4(wp, 1.0)).xyz;
		vec3 d = hb_par[b].xyz - abs(lp);
		vec3 f = smoothstep(vec3(0.0), vec3(hb_var[b].y), d);
		float k = f.x * f.y * f.z * hb_par[b].w * 2.0;   // density 0.5 = 1.0
		dens += k;
		vari = max(vari, hb_var[b].x * step(0.001, k));
	}
	return vec2(dens, vari);
}

const int OCC_N = 12;

float occ_fetch(int row, int ix, int iy) {
	ix = clamp(ix, 0, OCC_N - 1);
	iy = clamp(iy, 0, OCC_N - 1);
	return texelFetch(occ_tex, ivec2(iy * OCC_N + ix, row), 0).r;
}

// Axial distance from the lens to the first object, bilinear over the grid.
float occ_depth(vec2 q) {
	int row = int(beam_row + 0.5);
	vec2 g = clamp(q * 0.5 + 0.5, 0.0, 1.0) * float(OCC_N - 1);
	ivec2 i0 = ivec2(floor(g));
	vec2 f = g - vec2(i0);
	float a = occ_fetch(row, i0.x, i0.y);
	float b = occ_fetch(row, i0.x + 1, i0.y);
	float c = occ_fetch(row, i0.x, i0.y + 1);
	float d = occ_fetch(row, i0.x + 1, i0.y + 1);
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float hg(float c, float g) {
	float g2 = g * g;
	return (1.0 - g2) / (4.0 * PI * pow(max(1.0 + g2 - 2.0 * g * c, 1e-4), 1.5));
}

// Interleaved gradient noise: per-pixel jitter of the march start.
float ign(vec2 p) {
	return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));
}

// Intersects ray o + t d (beam space) with the solid cone
//   x^2 + y^2 <= (k w)^2, w = s0 - z, w in [s0, s0 + L]
// and returns the inside interval (t0, t1); t1 <= t0 means a miss.
vec2 cone_hit(vec3 o, vec3 d, float k, float s0, float L) {
	float ow = s0 - o.z;
	float dw = -d.z;
	float k2 = k * k;
	float A = d.x * d.x + d.y * d.y - k2 * dw * dw;
	float B = 2.0 * (o.x * d.x + o.y * d.y - k2 * ow * dw);
	float C = o.x * o.x + o.y * o.y - k2 * ow * ow;
	// Slab w in [s0, s0 + L].
	float ta, tb;
	if (abs(dw) < 1e-6) {
		if (ow < s0 || ow > s0 + L) return vec2(1.0, 0.0);
		ta = -1e9; tb = 1e9;
	} else {
		float t_a = (s0 - ow) / dw;
		float t_b = (s0 + L - ow) / dw;
		ta = min(t_a, t_b); tb = max(t_a, t_b);
	}
	float disc = B * B - 4.0 * A * C;
	float c0 = -1e9, c1 = 1e9;
	if (abs(A) < 1e-7) {
		// Ray parallel to the cone surface: one root.
		if (abs(B) < 1e-7) {
			if (C > 0.0) return vec2(1.0, 0.0);
		} else {
			float r = -C / B;
			if (B > 0.0) c1 = r; else c0 = r;
		}
	} else if (disc < 0.0) {
		if (A > 0.0) return vec2(1.0, 0.0);   // never inside
		// A < 0 and no roots: always inside the double cone
	} else {
		float sq = sqrt(disc);
		float r0 = (-B - sq) / (2.0 * A);
		float r1 = (-B + sq) / (2.0 * A);
		float lo = min(r0, r1), hi = max(r0, r1);
		if (A > 0.0) {
			c0 = lo; c1 = hi;
		} else {
			// Inside the double cone on (-inf, lo] and [hi, inf), one part per
			// nappe. The slab (w in [s0, s0 + L]) only admits the w > 0 nappe, so
			// take whichever part survives it.
			vec2 i1 = vec2(ta, min(lo, tb));
			vec2 i2 = vec2(max(hi, ta), tb);
			return (i1.y - i1.x) >= (i2.y - i2.x) ? i1 : i2;
		}
	}
	return vec2(max(c0, ta), min(c1, tb));
}

void fragment() {
	vec3 cam_w = INV_VIEW_MATRIX[3].xyz;
	vec3 frag_w = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 rd_w = normalize(frag_w - cam_w);

	// Distance to the scene along this ray.
	float zd = texture(depth_tex, SCREEN_UV).r;
	vec4 sv = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, zd, 1.0);
	float t_scene = length(sv.xyz / sv.w);

	// Beam space: apex region at the origin, beam along -Z.
	mat3 R = mat3(normalize(MODEL_MATRIX[0].xyz), normalize(MODEL_MATRIX[1].xyz), normalize(MODEL_MATRIX[2].xyz));
	vec3 o = (cam_w - MODEL_MATRIX[3].xyz) * R;
	vec3 d = rd_w * R;
	float tn = max(beam_tan, 1e-3);
	float s0 = max(beam_lens_radius, 0.005) / tn;      // virtual apex behind the lens
	float k = tn * beam_field * halo_extent;
	vec2 seg = cone_hit(o, d, k, s0, beam_length);
	float t0 = max(seg.x, 0.0);
	float t1 = min(seg.y, t_scene);
	if (t1 <= t0) discard;

	float n_steps = float(steps);
	float dt = (t1 - t0) / n_steps;
	float j = ign(FRAGCOORD.xy + vec2(TIME * 37.0, 0.0));
	float field_r = pow(3.3219, 1.0 / max(beam_exp, 0.5));   // field radius / beam radius
	float ca = cos(gobo_rotation), sa = sin(gobo_rotation);
	vec3 acc = vec3(0.0);
	for (int i = 0; i < steps; i++) {
		float t = t0 + (float(i) + j) * dt;
		vec3 p = o + d * t;
		float w = max(s0 - p.z, s0);
		float rad = tn * w;                         // beam-angle (50 %) radius here
		vec2 xy = p.xy / rad;
		float rn = length(xy);
		float core = exp(-0.6931 * pow(rn, beam_exp));
		float halo = halo_amount * exp(-max(rn - 1.0, 0.0) * halo_falloff) * (1.0 - smoothstep(beam_field * halo_extent * 0.8, beam_field * halo_extent, rn));
		float prof = core + halo * (1.0 - core);
		if (prof <= 0.0005) continue;
		if (beam_row >= 0.0) {
			float od = occ_depth(xy / beam_field);
			prof *= 1.0 - smoothstep(od - 0.05, od + 0.12, w - s0);
			if (prof <= 0.0) continue;
		}
		// Irradiance relative to the lens, falls off with distance from the virtual apex.
		float e = pow(s0 / w, falloff_power);
		vec3 L = normalize(vec3(p.xy, -w));         // light direction at p
		float c = dot(L, -d);
		float ph = 0.75 * hg(c, phase_g) + 0.25 * hg(c, -0.15);
		vec3 wp = cam_w + rd_w * t;
		vec2 hb = haze_at(wp);
		if (hb.x <= 0.0005) continue;
		float nz = texture(noise_tex, wp * noise_scale + vec3(TIME * 0.02, TIME * 0.008, -TIME * 0.013)).r;
		float n2 = texture(noise_tex, wp * noise_scale * 2.7 - vec3(TIME * 0.03, 0.0, TIME * 0.02)).r;
		float hz = hb.x * mix(1.0, clamp(0.25 + 1.6 * nz * (0.6 + 0.8 * n2), 0.0, 2.5), hb.y);
		vec3 g = vec3(1.0);
		if (has_gobo) {
			vec2 q = xy / field_r;
			q = vec2(ca * q.x - sa * q.y, sa * q.x + ca * q.y);
			g = texture(gobo_tex, q * 0.5 + 0.5).rgb;
		}
		acc += g * (e * prof * ph * hz);
	}
	// Normalise so a beam's brightness doesn't depend on its lens size (s0 ~ r_lens / tan).
	float norm = dt * (beam_lens_radius / s0) * 40.0;
	vec3 col = beam_color.rgb * acc * norm * beam_intensity * intensity * haze * 2.0 * core_gain;
	// Never let a bad sample (NaN/inf) through: additive blending would black
	// out every beam behind this pixel.
	if (any(isnan(col)) || any(isinf(col))) col = vec3(0.0);
	ALBEDO = max(col, vec3(0.0));
}
"""

## Billboard glare on the lens: small hot core from the side, big flare when
## the camera looks into the beam.
const HALO_SHADER := """
shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled, fog_disabled;

uniform float intensity = 1.0;
instance uniform vec4 beam_color : source_color = vec4(1.0);
instance uniform float beam_intensity = 1.0;
instance uniform float beam_lens_radius = 0.07;
instance uniform float beam_tan = 0.15;
instance uniform float beam_field = 1.25;

varying float v_on;

void vertex() {
	vec3 pos = MODEL_MATRIX[3].xyz;
	vec3 axis = -normalize(MODEL_MATRIX[2].xyz);
	vec3 cam = INV_VIEW_MATRIX[3].xyz;
	vec3 to_cam = normalize(cam - pos);
	float c = dot(axis, to_cam);
	float half_field = atan(beam_tan * beam_field);
	// 1 inside the beam, fades out over a bit more than the field angle.
	float into = smoothstep(cos(min(half_field * 1.6 + 0.05, 1.5)), cos(half_field * 0.5), c);
	v_on = into;
	float facing = max(c, 0.0);
	float size = beam_lens_radius * (1.6 + 10.0 * into) * (0.35 + 0.65 * facing);
	// Billboard, nudged towards the camera so the head doesn't swallow it.
	vec3 right = INV_VIEW_MATRIX[0].xyz;
	vec3 up = INV_VIEW_MATRIX[1].xyz;
	vec3 wv = pos + to_cam * 0.03 + (right * VERTEX.x + up * VERTEX.y) * size * 2.0;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(wv, 1.0);
	COLOR.a = facing;
}

void fragment() {
	vec2 uv = UV * 2.0 - 1.0;
	float r = length(uv);
	float core = exp(-r * r * 18.0);
	float glow = exp(-r * 3.5) * (1.0 - smoothstep(0.8, 1.0, r));
	float streak = exp(-abs(uv.y) * 40.0) * exp(-abs(uv.x) * 2.5) * v_on;
	float facing = COLOR.a;
	float b = beam_intensity * intensity * (core * (0.6 + 3.0 * v_on) * facing + glow * (0.08 + 0.9 * v_on) + streak * 0.5);
	vec3 hot = mix(beam_color.rgb, vec3(1.0), 0.35 * core * v_on);
	ALBEDO = hot * b;
}
"""

static var _beam_shader: Shader
## Stand-in when ScatterFX draws the haze: same instance uniforms, no pixels.
static var _off_shader: Shader
static var _scatter_mode := false
## Group of every beam volume (ScatterRig reads beams from it).
const GROUP := &"pultvis_beam"
static var _halo_shader: Shader
static var _shared: ShaderMaterial
static var _halo_mat: ShaderMaterial
static var _cone_mesh: ArrayMesh
static var _quad: QuadMesh
static var _noise: NoiseTexture3D
## Every beam material in use (shared + per-gobo copies) so globals reach all.
static var _materials: Array[ShaderMaterial] = []
static var _haze := 0.5
static var _steps := 12
static var _core_gain := 1.0
const OCC_N := 12
const OCC_ROWS := 512
static var _occ_img: Image
static var _occ_tex: ImageTexture
static var _occ_free: Array[int] = []
static var _occ_next := 0
static var _occ_dirty := false
static var _hb := {"count": 0, "inv": [], "par": [], "var": []}


static func _noise_tex() -> NoiseTexture3D:
	if _noise == null:
		var n := FastNoiseLite.new()
		n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		n.frequency = 0.06
		n.fractal_octaves = 3
		_noise = NoiseTexture3D.new()
		_noise.width = 64
		_noise.height = 64
		_noise.depth = 64
		_noise.seamless = true
		_noise.noise = n
	return _noise


static func shared_material() -> ShaderMaterial:
	if _shared == null:
		_beam_shader = Shader.new()
		_beam_shader.code = BEAM_SHADER
		_shared = _new_material()
	return _shared


static func _new_material() -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = _off_shader_get() if _scatter_mode else _beam_shader
	m.set_shader_parameter("noise_tex", _noise_tex())
	m.set_shader_parameter("haze", _haze)
	m.set_shader_parameter("steps", _steps)
	m.set_shader_parameter("core_gain", _core_gain)
	_apply_hb(m)
	m.set_shader_parameter("occ_tex", _occ_texture())
	_materials.append(m)
	return m


## Material for a beam: the shared one, or a private copy carrying a gobo.
static func material_for(gobo: Texture2D, current: ShaderMaterial) -> ShaderMaterial:
	shared_material()
	if gobo == null:
		if current != null and current != _shared:
			_materials.erase(current)
		return _shared
	var m := current if current != null and current != _shared else _new_material()
	m.set_shader_parameter("gobo_tex", gobo)
	m.set_shader_parameter("has_gobo", true)
	return m


static func halo_material() -> ShaderMaterial:
	if _halo_mat == null:
		_halo_shader = Shader.new()
		_halo_shader.code = HALO_SHADER
		_halo_mat = ShaderMaterial.new()
		_halo_mat.shader = _halo_shader
	return _halo_mat


static func _mesh() -> ArrayMesh:
	if _cone_mesh == null:
		# Closed unit cone: lens cap at z = 0 (radius placeholder 0 -> shaped in the
		# vertex shader via xy = direction), wall, far cap at z = -1.
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var sides := 32
		var rings := 1  # the wall is linear in z: one ring is exact
		for r in rings:
			var z0 := float(r) / rings
			var z1 := float(r + 1) / rings
			for i in sides:
				var c0 := Vector2(cos(TAU * i / sides), sin(TAU * i / sides))
				var c1 := Vector2(cos(TAU * (i + 1) / sides), sin(TAU * (i + 1) / sides))
				var p00 := Vector3(c0.x, c0.y, -z0)
				var p01 := Vector3(c1.x, c1.y, -z0)
				var p10 := Vector3(c0.x, c0.y, -z1)
				var p11 := Vector3(c1.x, c1.y, -z1)
				for v in [p00, p01, p10, p01, p11, p10]:
					st.add_vertex(v)
		for i in sides:
			var c0 := Vector2(cos(TAU * i / sides), sin(TAU * i / sides))
			var c1 := Vector2(cos(TAU * (i + 1) / sides), sin(TAU * (i + 1) / sides))
			# Caps, wound to face out like the wall: the shader draws back faces only,
			# so a cap facing in leaves a hole wherever it is the far side.
			for v in [Vector3(0, 0, 0), Vector3(c1.x, c1.y, 0), Vector3(c0.x, c0.y, 0)]:
				st.add_vertex(v)
			for v in [Vector3(0, 0, -1), Vector3(c0.x, c0.y, -1), Vector3(c1.x, c1.y, -1)]:
				st.add_vertex(v)
		st.generate_normals()
		_cone_mesh = st.commit()
	return _cone_mesh


## A beam volume, apex at the node origin, beam along -Z (like SpotLight3D).
static func make_beam(beam_angle_deg: float, field_angle_deg: float, lens_radius: float) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = "BeamVolume"
	mi.mesh = _mesh()
	mi.material_override = shared_material()
	mi.add_to_group(GROUP)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	mi.set_instance_shader_parameter("beam_lens_radius", lens_radius)
	shape(mi, beam_angle_deg, field_angle_deg, 10.0)
	return mi


## Profile exponent for a field/beam tan ratio: 50 % at the beam angle, 10 %
## at the field angle (GDTF definitions).
static func profile_exp(ratio: float) -> float:
	return clampf(log(log(10.0) / log(2.0)) / log(maxf(ratio, 1.02)), 1.2, 24.0)


## Where the profile falls to ~2 %, in beam radii: how far the cone reaches.
static func extent_ratio(n: float) -> float:
	return clampf(pow(log(50.0) / log(2.0), 1.0 / n), 1.05, 3.5)


## New zoom / throw. Angles are full angles in degrees.
static func shape(mi: MeshInstance3D, beam_angle_deg: float, field_angle_deg: float, length: float) -> void:
	var tb := tan(deg_to_rad(clampf(beam_angle_deg, 0.5, 120.0) * 0.5))
	var tf := tan(deg_to_rad(clampf(maxf(field_angle_deg, beam_angle_deg), 0.5, 140.0) * 0.5))
	var ratio := clampf(tf / tb, 1.05, 3.0)
	var n := profile_exp(ratio)
	var field := extent_ratio(n)
	var lens: float = mi.get_instance_shader_parameter("beam_lens_radius") if mi.get_instance_shader_parameter("beam_lens_radius") != null else 0.07
	mi.set_instance_shader_parameter("beam_tan", tb)
	mi.set_instance_shader_parameter("beam_field", field)
	mi.set_instance_shader_parameter("beam_exp", n)
	mi.set_instance_shader_parameter("beam_length", length)
	var r := (lens * 3.0 + tb * length) * field * 2.4
	mi.custom_aabb = AABB(Vector3(-r, -r, -length - 0.1), Vector3(2.0 * r, 2.0 * r, length + 0.2))


static func make_halo(lens_radius: float) -> MeshInstance3D:
	if _quad == null:
		_quad = QuadMesh.new()
		_quad.size = Vector2(1, 1)
	var mi := MeshInstance3D.new()
	mi.name = "LensHalo"
	mi.mesh = _quad
	mi.material_override = halo_material()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	mi.custom_aabb = AABB(Vector3(-1, -1, -1), Vector3(2, 2, 2))
	mi.set_instance_shader_parameter("beam_lens_radius", lens_radius)
	return mi


const OFF_SHADER := """
shader_type spatial;
render_mode unshaded, shadows_disabled, depth_draw_never, cull_disabled;
uniform sampler2D gobo_tex : source_color;
uniform bool has_gobo = false;
uniform float gobo_rotation = 0.0;
instance uniform float beam_row = -1.0;
instance uniform vec4 beam_color : source_color = vec4(1.0);
instance uniform float beam_intensity = 1.0;
instance uniform float beam_length = 20.0;
instance uniform float beam_lens_radius = 0.07;
instance uniform float beam_tan = 0.15;
instance uniform float beam_field = 1.25;
instance uniform float beam_exp = 4.0;
void vertex() {
	// Degenerate: every vertex at one point outside the clip volume.
	POSITION = vec4(0.0, 0.0, -2.0, 1.0) + 0.0 * vec4(beam_row + beam_color.r + beam_intensity + beam_length + beam_lens_radius + beam_tan + beam_field + beam_exp);
}
void fragment() {
	ALBEDO = vec3(0.0);
}
"""


static func _off_shader_get() -> Shader:
	if _off_shader == null:
		_off_shader = Shader.new()
		_off_shader.code = OFF_SHADER
	return _off_shader


## true: ScatterFX (compute) draws the haze scatter, beam volumes draw nothing
## (they still carry the per-beam data). Lens halos stay.
static func set_scatter_mode(on: bool) -> void:
	_scatter_mode = on
	shared_material()
	for m in _materials:
		m.shader = _off_shader_get() if on else _beam_shader


static func scatter_mode() -> bool:
	return _scatter_mode


static func set_haze(amount: float) -> void:
	_haze = amount
	for m in _materials:
		m.set_shader_parameter("haze", amount)


static func set_steps(n: int) -> void:
	_steps = n
	for m in _materials:
		m.set_shader_parameter("steps", n)


## Beam core brightness (lower when the volumetric fog draws the spread).
static func set_core_gain(g: float) -> void:
	_core_gain = g
	for m in _materials:
		m.set_shader_parameter("core_gain", g)


## Haze boxes for the beam shader (first 4 are used).
static func set_haze_boxes(list: Array) -> void:
	var inv: Array[Projection] = []
	var par: PackedVector4Array = []
	var vr: PackedVector4Array = []
	for b in list:
		if inv.size() >= 4:
			break
		if not is_instance_valid(b) or not b.is_inside_tree():
			continue
		var xf: Transform3D = b.global_transform
		inv.append(Projection(xf.affine_inverse()))
		var hs: Vector3 = b.size * 0.5
		par.append(Vector4(hs.x, hs.y, hs.z, b.density))
		vr.append(Vector4(b.variation, b.edge, 0, 0))
	while inv.size() < 4:
		inv.append(Projection.IDENTITY)
		par.append(Vector4.ZERO)
		vr.append(Vector4.ZERO)
	var n := 0
	for b in list:
		if is_instance_valid(b) and b.is_inside_tree():
			n += 1
	n = mini(n, 4)
	_hb = {"count": n, "inv": inv, "par": par, "var": vr}
	for m in _materials:
		_apply_hb(m)


static func _apply_hb(m: ShaderMaterial) -> void:
	m.set_shader_parameter("hb_count", _hb.count)
	if _hb.count > 0:
		m.set_shader_parameter("hb_inv", _hb.inv)
		m.set_shader_parameter("hb_par", _hb.par)
		m.set_shader_parameter("hb_var", _hb["var"])


static func _occ_texture() -> ImageTexture:
	if _occ_tex == null:
		_occ_img = Image.create_empty(OCC_N * OCC_N, OCC_ROWS, false, Image.FORMAT_RF)
		_occ_img.fill(Color(1000, 0, 0))
		_occ_tex = ImageTexture.create_from_image(_occ_img)
		RenderingServer.frame_pre_draw.connect(_occ_flush)
	return _occ_tex


static func _occ_flush() -> void:
	if _occ_dirty:
		_occ_dirty = false
		_occ_tex.update(_occ_img)


## A row in the occlusion map for one beam (-1 when full).
static func alloc_occlusion_row() -> int:
	_occ_texture()
	if not _occ_free.is_empty():
		return _occ_free.pop_back()
	if _occ_next >= OCC_ROWS:
		return -1
	_occ_next += 1
	return _occ_next - 1


static func free_occlusion_row(row: int) -> void:
	if row < 0:
		return
	for i in OCC_N * OCC_N:
		_occ_img.set_pixel(i, row, Color(1000, 0, 0))
	_occ_dirty = true
	_occ_free.append(row)


## Axial hit distances (m from the lens) for the OCC_N x OCC_N grid of
## directions over the beam's field cone, row-major (y then x).
static func write_occlusion(row: int, depths: PackedFloat32Array) -> void:
	if row < 0:
		return
	for i in mini(depths.size(), OCC_N * OCC_N):
		_occ_img.set_pixel(i, row, Color(depths[i], 0, 0))
	_occ_dirty = true
