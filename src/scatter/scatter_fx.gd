class_name ScatterFX
extends CompositorEffect
## Haze scatter pass (Compositor, compute). Per pixel at half resolution the
## view ray is clipped to the haze boxes and the scene depth, then:
##   1. single scattering from every beam, ray-marched inside its cone with
##      the GDTF beam profile (BeamFX.profile_exp), occlusion map and gobo,
##      Henyey-Greenstein phase, 1/d^2 from the virtual apex, extinction;
##   2. "glow": haze lit by light scattered out of each beam (line source)
##      and by each beam's pool on the floor/walls (disc source), so wide
##      PARs and washes fill the haze around them, not just a cone;
## then a temporal resolve (reprojected history, neighbourhood clamp) and a
## depth-aware upsample that composites over the HDR colour buffer
## (colour * transmittance + scatter) before tonemapping and glow.
##
## Data comes from ScatterRig (main thread) through the set_* fields below.

const MAX_LIGHTS := 256
const MAX_BOXES := 8
const LIGHT_BYTES := 96
const PARAM_BYTES := 128 + 16 * 7 + MAX_BOXES * 80
const CTX := &"pultvis_scatter"

# ---- inputs (written on the main thread by ScatterRig)
var light_bytes := PackedByteArray()
var light_count := 0
var boxes: Array = []           # [{rows: [Vector4 x3], par: Vector4, vr: Vector4}]
var haze_scale := 1.0
var sigma := 0.06
var gain := 1.0
var steps := 16
var glow_steps := 8
var glow_gain := 1.0
var phase_g := 0.6
var floor_albedo := 0.25
var reach_mult := 1.15
var noise_scale := 0.22
var temporal_blend := 0.25
var max_dist := 60.0
var falloff := 1.6
## Scatter is computed at full size / div, div >= 2 chosen so it stays near
## this many pixels (Retina views would otherwise cost 4x).
var target_pixels := 800000
var time_s := 0.0
var stage_env := RID()
var noise_tex := RID()     # RD texture rids (may be invalid -> fallbacks)
var occ_tex := RID()
var gobo_tex := RID()

var rd: RenderingDevice
var _ok := false
var _sh := {}       # name -> shader RID
var _pipe := {}     # name -> pipeline RID
var _light_buf := RID()
var _param_buf := RID()
var _s_near := RID()
var _s_lin := RID()
var _s_rep := RID()
var _fb_2d := RID()
var _fb_3d := RID()
var _fb_occ := RID()
var _frame := 0
## Capture RD timestamps around the passes (tools/scatter_shot.gd reads them).
var profile := false
var _views := {}    # render target RID -> {prev: Projection, parity: int, frame: int}


func _init() -> void:
	effect_callback_type = EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	access_resolved_depth = true
	RenderingServer.call_on_render_thread(_setup)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and rd != null:
		for r in _pipe.values():
			if r.is_valid(): rd.free_rid(r)
		for r in _sh.values():
			if r.is_valid(): rd.free_rid(r)
		for r in [_light_buf, _param_buf, _s_near, _s_lin, _s_rep, _fb_2d, _fb_3d, _fb_occ]:
			if r.is_valid(): rd.free_rid(r)


func _compile(name: String, body: String) -> bool:
	var src := RDShaderSource.new()
	src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	src.source_compute = ScatterShaders.COMMON + body
	var spirv := rd.shader_compile_spirv_from_source(src)
	if spirv.compile_error_compute != "":
		push_error("ScatterFX %s: %s" % [name, spirv.compile_error_compute])
		return false
	var sh := rd.shader_create_from_spirv(spirv, "pultvis_" + name)
	if not sh.is_valid():
		return false
	_sh[name] = sh
	_pipe[name] = rd.compute_pipeline_create(sh)
	return true


func _setup() -> void:
	rd = RenderingServer.get_rendering_device()
	if rd == null:
		return
	if not (_compile("scatter", ScatterShaders.SCATTER) and _compile("resolve", ScatterShaders.RESOLVE) and _compile("composite", ScatterShaders.COMPOSITE)):
		return
	var lb := PackedByteArray()
	lb.resize(MAX_LIGHTS * LIGHT_BYTES)
	_light_buf = rd.storage_buffer_create(lb.size(), lb)
	var pb := PackedByteArray()
	pb.resize(PARAM_BYTES)
	_param_buf = rd.storage_buffer_create(pb.size(), pb)
	var ss := RDSamplerState.new()
	_s_near = rd.sampler_create(ss)
	ss.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	ss.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	_s_lin = rd.sampler_create(ss)
	ss.repeat_u = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	ss.repeat_v = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	ss.repeat_w = RenderingDevice.SAMPLER_REPEAT_MODE_REPEAT
	_s_rep = rd.sampler_create(ss)
	# Fallback textures until the real ones exist.
	_fb_2d = _tex(RenderingDevice.TEXTURE_TYPE_2D, RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM, PackedByteArray([255, 255, 255, 255]))
	_fb_3d = _tex(RenderingDevice.TEXTURE_TYPE_3D, RenderingDevice.DATA_FORMAT_R8_UNORM, PackedByteArray([128]))
	var far := PackedByteArray()
	far.resize(4)
	far.encode_float(0, 1000.0)
	_fb_occ = _tex(RenderingDevice.TEXTURE_TYPE_2D, RenderingDevice.DATA_FORMAT_R32_SFLOAT, far)
	_ok = true


func _tex(type: int, fmt: int, data: PackedByteArray) -> RID:
	var tf := RDTextureFormat.new()
	tf.texture_type = type
	tf.format = fmt
	tf.width = 1
	tf.height = 1
	tf.depth = 1
	tf.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT
	return rd.texture_create(tf, RDTextureView.new(), [data])


static func _u_img(binding: int, tex: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	u.binding = binding
	u.add_id(tex)
	return u


static func _u_tex(binding: int, sampler: RID, tex: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	u.binding = binding
	u.add_id(sampler)
	u.add_id(tex)
	return u


static func _u_buf(binding: int, buf: RID) -> RDUniform:
	var u := RDUniform.new()
	u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u.binding = binding
	u.add_id(buf)
	return u


func _valid(r: RID, fb: RID) -> RID:
	return r if r.is_valid() and rd.texture_is_valid(r) else fb


static func _put_proj(b: PackedByteArray, off: int, p: Projection) -> void:
	var cols := [p.x, p.y, p.z, p.w]
	for c in 4:
		var v: Vector4 = cols[c]
		b.encode_float(off + c * 16, v.x)
		b.encode_float(off + c * 16 + 4, v.y)
		b.encode_float(off + c * 16 + 8, v.z)
		b.encode_float(off + c * 16 + 12, v.w)


static func _put_v4(b: PackedByteArray, off: int, x: float, y: float, z: float, w: float) -> void:
	b.encode_float(off, x)
	b.encode_float(off + 4, y)
	b.encode_float(off + 8, z)
	b.encode_float(off + 12, w)


func _dispatch(name: String, uniforms: Array, w: int, h: int) -> void:
	var set := UniformSetCacheRD.get_cache(_sh[name], 0, uniforms)
	var cl := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(cl, _pipe[name])
	rd.compute_list_bind_uniform_set(cl, set, 0)
	rd.compute_list_dispatch(cl, (w + 7) / 8, (h + 7) / 8, 1)
	rd.compute_list_end()


func _render_callback(_type: int, render_data: RenderData) -> void:
	if not _ok:
		return
	# Only views that render with the Stage environment (the editor's Solid
	# views use their own), only perspective cameras.
	if stage_env.is_valid() and render_data.get_environment() != stage_env:
		return
	var sb := render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	var sd := render_data.get_render_scene_data()
	if sb == null or sd == null:
		return
	var size := sb.get_internal_size()
	if size.x < 2 or size.y < 2:
		return
	var proj := sd.get_cam_projection()
	if proj.w.w > 0.5:
		return  # orthogonal
	var cam_xf := sd.get_cam_transform()
	# The scene data projection is already the RD one (reverse Z, flipped Y).
	var vp := proj * Projection(cam_xf.affine_inverse())
	var div := maxi(2, ceili(sqrt(float(size.x * size.y) / float(maxi(target_pixels, 50000)))))
	var half := Vector2i((size.x + div - 1) / div, (size.y + div - 1) / div)

	var usage := RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
	for n in [&"scatter", &"hist0", &"hist1"]:
		if not sb.has_texture(CTX, n):
			sb.create_texture(CTX, n, RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT, usage, RenderingDevice.TEXTURE_SAMPLES_1, half, 1, 1, true, false)
	var fresh := false
	if not sb.has_texture(CTX, &"sdepth"):
		sb.create_texture(CTX, &"sdepth", RenderingDevice.DATA_FORMAT_R32_SFLOAT, usage, RenderingDevice.TEXTURE_SAMPLES_1, half, 1, 1, true, false)
		fresh = true
	var key := sb.get_render_target()
	var st: Dictionary = _views.get(key, {})
	if fresh or st.is_empty() or st.get("size") != half:
		st = {"prev": vp, "parity": 0, "size": half, "hist": false}
		_views[key] = st
	_frame += 1

	# Params
	var b := PackedByteArray()
	b.resize(PARAM_BYTES)
	_put_proj(b, 0, vp.inverse())
	_put_proj(b, 64, st.prev)
	_put_v4(b, 128, cam_xf.origin.x, cam_xf.origin.y, cam_xf.origin.z, time_s)
	_put_v4(b, 144, size.x, size.y, half.x, half.y)
	var nb := mini(boxes.size(), MAX_BOXES)
	b.encode_s32(160, mini(light_count, MAX_LIGHTS))
	b.encode_s32(164, nb)
	b.encode_s32(168, steps)
	b.encode_s32(172, glow_steps)
	_put_v4(b, 176, haze_scale, sigma, gain, noise_scale)
	_put_v4(b, 192, phase_g, float(_frame % 64), max_dist, glow_gain)
	_put_v4(b, 208, temporal_blend, floor_albedo, reach_mult, 1.0 if st.hist else 0.0)
	_put_v4(b, 224, falloff, float(div), 0.0, 0.0)
	for i in nb:
		var bx: Dictionary = boxes[i]
		var off := 240 + i * 80
		var rows: Array = bx.rows
		for r in 3:
			var v: Vector4 = rows[r]
			_put_v4(b, off + r * 16, v.x, v.y, v.z, v.w)
		var par: Vector4 = bx.par
		var vr: Vector4 = bx.vr
		_put_v4(b, off + 48, par.x, par.y, par.z, par.w)
		_put_v4(b, off + 64, vr.x, vr.y, vr.z, vr.w)
	rd.buffer_update(_param_buf, 0, b.size(), b)
	var lb := light_bytes
	if lb.size() > 0:
		rd.buffer_update(_light_buf, 0, mini(lb.size(), MAX_LIGHTS * LIGHT_BYTES), lb)

	var depth := sb.get_depth_layer(0)
	var color := sb.get_color_layer(0)
	var scat := sb.get_texture(CTX, &"scatter")
	var sdepth := sb.get_texture(CTX, &"sdepth")
	var h_prev := sb.get_texture(CTX, &"hist0" if st.parity == 0 else &"hist1")
	var h_cur := sb.get_texture(CTX, &"hist1" if st.parity == 0 else &"hist0")

	if profile: rd.capture_timestamp("scatter_start")
	_dispatch("scatter", [
		_u_tex(0, _s_near, depth), _u_img(1, scat), _u_img(2, sdepth), _u_buf(3, _light_buf), _u_buf(4, _param_buf),
		_u_tex(5, _s_rep, _valid(noise_tex, _fb_3d)), _u_tex(6, _s_near, _valid(occ_tex, _fb_occ)),
		_u_tex(7, _s_lin, _valid(gobo_tex, _fb_2d))], half.x, half.y)
	_dispatch("resolve", [
		_u_tex(0, _s_near, scat), _u_tex(1, _s_near, sdepth), _u_tex(2, _s_lin, h_prev), _u_img(3, h_cur), _u_buf(4, _param_buf)],
		half.x, half.y)
	_dispatch("composite", [
		_u_img(0, color), _u_tex(1, _s_near, depth), _u_tex(2, _s_near, h_cur), _u_tex(3, _s_near, sdepth), _u_buf(4, _param_buf)],
		size.x, size.y)
	if profile: rd.capture_timestamp("scatter_end")

	st.prev = vp
	st.parity = 1 - st.parity
	st.hist = true
