extends SceneTree
## Look-dev test: Stage + OrbitCamera + 8 fake moving-head beams, then a screenshot.
##
## xvfb-run -a -s "-screen 0 1600x900x24" godot --path . --script res://tools/look_test.gd -- <low|medium|high> <out.png> [haze] [view] [frames]
## Without an output path it keeps running (interactive look tuning).

const StageScript := preload("res://src/stage.gd")
const OrbitCameraScript := preload("res://src/orbit_camera.gd")

## Recommended beam light settings for a ~7000 lm moving-head beam (see make_beam()).
const DECK_Y := 1.0
const BEAM_ENERGY_PER_LM := 30.0 / 7000.0
const BEAM_FOG_ENERGY := 2.5
const BEAM_RANGE := 26.0
const BEAM_ATTENUATION := 0.6
const BEAM_ANGLE_ATTENUATION := 2.5

var _frames := 0
var _shot_at := 24
var _out := ""


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	var q := args[0] if args.size() > 0 else "medium"
	_out = args[1] if args.size() > 1 else ""
	var haze := float(args[2]) if args.size() > 2 else 0.5
	var view := args[3] if args.size() > 3 else "front"
	if args.size() > 4:
		_shot_at = int(args[4])
	# The tree is not running yet inside _initialize(): build once it is.
	_build.call_deferred(q, haze, view)


func _build(q: String, haze: float, view: String) -> void:
	var stage: Node3D = StageScript.new()
	stage.name = "Stage"
	stage.quality = q
	root.add_child(stage)
	stage.set_haze(haze)

	var cam: Camera3D = OrbitCameraScript.new()
	cam.name = "OrbitCamera"
	root.add_child(cam)
	cam.current = true
	cam.set_view(view, true)

	var colors: Array[Color] = [
		Color(0.2, 0.45, 1.0), Color(1.0, 0.25, 0.6), Color(1.0, 1.0, 1.0), Color(0.3, 1.0, 0.6),
		Color(1.0, 0.55, 0.15), Color(0.6, 0.3, 1.0), Color(1.0, 1.0, 1.0), Color(0.2, 0.8, 1.0),
	]
	var i := 0
	for line in stage.hang_lines:
		var a: Vector3 = line[0]
		var b: Vector3 = line[1]
		for k in 4:
			var t := (k + 0.5) / 4.0
			var hang := a.lerp(b, t)
			var front := hang.z > 0.0
			# aim: front truss fans down onto the stage, back truss crosses towards the audience
			var aim: Vector3
			if front:
				aim = Vector3(hang.x * 0.35 + (2.5 if k % 2 == 0 else -2.5), DECK_Y, -1.5)
			else:
				aim = Vector3(-hang.x * 1.2, DECK_Y, 3.8 - absf(hang.x) * 0.3)
			make_head(stage, hang, aim, colors[i % colors.size()], 7000.0, 15.0)
			i += 1

	# Each frame Godot needs to settle temporal fog reprojection.
	process_frame.connect(_on_frame)


## A minimal "moving head": dark body, emissive lens, SpotLight3D beam.
func make_head(parent: Node3D, hang: Vector3, aim: Vector3, color: Color, lumens: float, beam_deg: float) -> void:
	var head := Node3D.new()
	parent.add_child(head)
	var pos := hang - Vector3(0.0, 0.45, 0.0)
	var dir := (aim - pos).normalized()
	head.global_transform = Transform3D(Basis.looking_at(dir, Vector3.UP if absf(dir.y) < 0.99 else Vector3.BACK), pos)
	# Body (head shell)
	var body := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(0.32, 0.32, 0.4)
	body.mesh = bm
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.1, 0.1, 0.11)
	mat.roughness = 0.45
	body.material_override = mat
	body.position = Vector3(0, 0, 0.1)
	head.add_child(body)
	# Lens: emissive disc at the front (-Z is forward)
	var lens := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 0.09
	cm.bottom_radius = 0.09
	cm.height = 0.01
	cm.radial_segments = 24
	lens.mesh = cm
	lens.rotation = Vector3(PI * 0.5, 0, 0)
	lens.position = Vector3(0, 0, -0.105)
	var lm := StandardMaterial3D.new()
	lm.albedo_color = Color.BLACK
	lm.emission_enabled = true
	lm.emission = color
	lm.emission_energy_multiplier = 12.0
	lm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	lm.albedo_color = color * 6.0
	lens.material_override = lm
	lens.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	head.add_child(lens)
	var spot := make_beam(color, lumens, beam_deg)
	head.add_child(spot)
	# Crisp beam cone; length = throw distance to the floor (a raycast in the real fixture code).
	var throw := (aim - pos).length() + 0.3
	var cone := StageScript.make_beam_cone(beam_deg, throw)
	cone.position = spot.position
	cone.set_instance_shader_parameter("beam_color", color)
	cone.set_instance_shader_parameter("beam_intensity", lumens / 7000.0)
	head.add_child(cone)


static func make_beam(color: Color, lumens: float, beam_deg: float) -> SpotLight3D:
	var l := SpotLight3D.new()
	l.light_color = color
	l.light_energy = lumens * BEAM_ENERGY_PER_LM
	l.light_volumetric_fog_energy = BEAM_FOG_ENERGY
	l.light_specular = 0.6
	l.spot_range = BEAM_RANGE
	l.spot_attenuation = BEAM_ATTENUATION
	l.spot_angle = beam_deg * 0.5
	l.spot_angle_attenuation = BEAM_ANGLE_ATTENUATION
	l.shadow_enabled = StageScript.light_shadows()
	l.shadow_bias = 0.03
	l.shadow_normal_bias = 1.0
	l.position = Vector3(0, 0, -0.12)
	return l


func _on_frame() -> void:
	_frames += 1
	if _out != "" and _frames == _shot_at:
		var img := root.get_viewport().get_texture().get_image()
		DirAccess.make_dir_recursive_absolute(_out.get_base_dir())
		img.save_png(_out)
		print("saved ", _out, " ", img.get_size())
		quit()
