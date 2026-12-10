class_name HazeBox
extends Node3D
## A placeable volume of haze (like Capture's Atmosphere object): air outside
## every haze box is clean. Feeds two renderers:
##   - Godot's volumetric fog (medium/high): a FogVolume with a drifting noise
##     fog shader, lit by every SpotLight3D with its shadows, so beams spread,
##     glow where they cross and are cut by scenery;
##   - the beam cores (BeamFX): up to MAX_BOXES boxes are passed to the beam
##     shader so beams only show inside haze (all qualities, incl. low).

const MAX_BOXES := 4
## Fog density at density 1.0 (Godot fog units, 1/m).
const FOG_DENSITY_FULL := 0.09

const FOG_SHADER := """
shader_type fog;

uniform float density = 0.045;
uniform float variation = 0.5;
uniform float edge = 0.8;            // soft border width in m
uniform vec3 half_size = vec3(5.0);
uniform sampler3D noise_tex : repeat_enable, filter_linear;

void fog() {
	vec3 d = half_size - abs(UVW * 2.0 - 1.0) * half_size;  // distance to each face
	vec3 f = smoothstep(vec3(0.0), vec3(edge), d);
	float fade = f.x * f.y * f.z;
	vec3 p = WORLD_POSITION * 0.16;
	float n = texture(noise_tex, p + vec3(TIME * 0.018, TIME * 0.006, -TIME * 0.011)).r;
	float n2 = texture(noise_tex, p * 2.6 - vec3(TIME * 0.025, 0.0, TIME * 0.017)).r;
	float hz = clamp(0.2 + 1.7 * n * (0.55 + 0.9 * n2), 0.0, 2.6);
	DENSITY = density * fade * mix(1.0, hz, variation);
	ALBEDO = vec3(1.0);
}
"""

static var boxes: Array[HazeBox] = []
static var _fog_shader: Shader
static var _noise: NoiseTexture3D
static var _dirty := true

@export var size := Vector3(10, 6, 8):
	set(v):
		size = v.max(Vector3(0.1, 0.1, 0.1))
		_update()
@export_range(0.0, 1.0) var density := 0.5:
	set(v):
		density = clampf(v, 0.0, 1.0)
		_update()
@export_range(0.0, 1.0) var variation := 0.5:
	set(v):
		variation = clampf(v, 0.0, 1.0)
		_update()
## Soft edge width in metres.
@export var edge := 0.8:
	set(v):
		edge = maxf(v, 0.01)
		_update()

var _vol: FogVolume
var _mat: ShaderMaterial
var _last_xform := Transform3D()


func set_density(v: float) -> void:
	density = v


func set_variation(v: float) -> void:
	variation = v


static func noise_texture() -> NoiseTexture3D:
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


func _ready() -> void:
	if _fog_shader == null:
		_fog_shader = Shader.new()
		_fog_shader.code = FOG_SHADER
	_mat = ShaderMaterial.new()
	_mat.shader = _fog_shader
	_mat.set_shader_parameter("noise_tex", noise_texture())
	_vol = FogVolume.new()
	_vol.shape = RenderingServer.FOG_VOLUME_SHAPE_BOX
	_vol.material = _mat
	add_child(_vol)
	_update()


func _enter_tree() -> void:
	if not boxes.has(self):
		boxes.append(self)
	_dirty = true


func _exit_tree() -> void:
	boxes.erase(self)
	_dirty = true
	BeamFX.set_haze_boxes(boxes)


func _process(_delta: float) -> void:
	if global_transform != _last_xform:
		_last_xform = global_transform
		_dirty = true
	# One box pushes the shared beam uniforms per frame when anything changed.
	if _dirty and boxes.size() > 0 and boxes[0] == self:
		_dirty = false
		BeamFX.set_haze_boxes(boxes)


func _update() -> void:
	_dirty = true
	if _vol == null:
		return
	_vol.size = size
	_mat.set_shader_parameter("density", density * FOG_DENSITY_FULL)
	_mat.set_shader_parameter("variation", variation)
	_mat.set_shader_parameter("edge", edge)
	_mat.set_shader_parameter("half_size", size * 0.5)
