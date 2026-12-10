extends SceneTree
## Haze scatter look test: the default patch.json scene with fixed DMX looks,
## no network. Renders a screenshot and prints the mean frame time.
##
## xvfb-run -a -s "-screen 0 1600x900x24" godot --path . --resolution 1600x900 \
##   --script res://tools/scatter_shot.gd -- <low|medium|high> <out.png> [cross|wash|gobo|block] [scatter auto|on|off] [view foh|side|into]

const TryIt := preload("res://src/try_it.gd")

var _q := "medium"
var _out := "/tmp/scatter.png"
var _look := "cross"
var _scatter := "auto"
var _view := "foh"
var _frames := 0
var _t0 := 0
var _try: Node3D
var _dmx: DmxInput


func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() > 0: _q = a[0]
	if a.size() > 1: _out = a[1]
	if a.size() > 2: _look = a[2]
	if a.size() > 3: _scatter = a[3]
	if a.size() > 4: _view = a[4]
	_build.call_deferred()


func _build() -> void:
	_try = TryIt.new()
	root.add_child(_try)
	# Replace the live input by a silent one.
	var old: Node = _try._dmx
	old.artnet_enabled = false
	old.sacn_enabled = false
	_dmx = DmxInput.new()
	_dmx.artnet_enabled = false
	_dmx.sacn_enabled = false
	_try.add_child(_dmx)
	_try._dmx = _dmx
	old.queue_free()
	_try._hud.visible = false
	var stage: Stage = _try._stage
	if _scatter != "auto":
		stage.scatter = _scatter == "on"
	stage.set_quality(_q)
	stage.scatter_rig.effect.profile = true
	var cam: OrbitCamera = _try._cam
	match _view:
		"side":
			cam.set_view("side", true)
		"into":
			cam._set_from_position(Vector3(2.5, 1.2, 5.0), Vector3(0.5, 5.0, 0.5), true)
	if _look == "rig":
		# 24 more PARs (same DMX as the Mini PAR) and 8 more MH1s: cost check.
		var par := GdtfType.load_file("res://fixtures/Cameo@LED_Mini_Quad_PAR_Can_8W.gdtf")
		var mh := GdtfType.load_file("res://fixtures/Martin@Rush_MH_1_Profile_Plus.gdtf")
		for i in 32:
			var f := VisFixture.new()
			var is_par := i < 24
			f.setup(par if is_par else mh, "7 CH" if is_par else "Standard 17ch")
			_try._scene_root.add_child(f)
			if is_par:
				f.position = Vector3(-5.5 + (i % 12) * 1.0, 6.5, -1.5 if i < 12 else 3.0)
			else:
				f.position = Vector3(-5.25 + (i - 24) * 1.5, 7.0, 2.0)
			_try._fixtures.append([f, 1, 42 if is_par else 1, "x%d" % i])
	if _look == "block":
		# A small platform halfway down the Remus and PAR beams: beam shadows.
		_try._add_object({"type": "box", "size": [3.6, 0.15, 1.2], "pos": [2.0, 3.0, 1.0]})
	_dmx._universes[1] = _frame_data()


func _frame_data() -> PackedByteArray:
	var d := PackedByteArray()
	d.resize(512)
	var s := func(ch: int, v: int) -> void: d[ch - 1] = clampi(v, 0, 255)
	var s16 := func(ch: int, v: int, fine: int = -1) -> void:
		v = clampi(v, 0, 65535)
		d[ch - 1] = v >> 8
		d[(fine if fine > 0 else ch + 1) - 1] = v & 255
	match _look:
		"cross", "gobo", "move", "rig":
			# MH1 @1: across, blue (wheel); gobo look adds gobo 4
			s16.call(1, 32768 + 5500); s16.call(3, 32768 + 9000)
			s.call(6, 255); s.call(7, 10); s.call(8, 140)
			if _look == "gobo":
				s.call(8, 0); s.call(10, 50)
			# Involight @18: crossing the other way, red
			s16.call(18, 32768 - 4000, 30); s16.call(19, 32768 + 9000, 31)
			for c in [[21, 255], [22, 255], [23, 0], [24, 25], [25, 0], [26, 90], [27, 0]]:
				s.call(c[0], c[1])
			# Remus @32: open white, narrow
			for c in [[32, 255], [33, 0], [34, 255], [35, 255], [36, 255], [37, 255], [41, 255]]:
				s.call(c[0], c[1])
			# Cameo PAR @42: magenta
			for c in [[42, 255], [43, 0], [44, 255], [45, 0], [46, 200], [47, 0]]:
				s.call(c[0], c[1])
		"wash", "block":
			# Everything straight down, wide: amber wash, PAR deep blue, Remus wide cyan, MH1 open white
			s16.call(1, 32768); s16.call(3, 32768); s.call(6, 255); s.call(7, 10); s.call(8, 0)
			s16.call(18, 32768, 30); s16.call(19, 32768, 31)
			for c in [[21, 255], [22, 255], [23, 120], [24, 0], [25, 40], [26, 0], [27, 0]]:
				s.call(c[0], c[1])
			for c in [[32, 255], [33, 0], [34, 0], [35, 200], [36, 255], [37, 0], [41, 0]]:
				s.call(c[0], c[1])
			for c in [[42, 255], [43, 0], [44, 0], [45, 0], [46, 255], [47, 0]]:
				s.call(c[0], c[1])
	return d


func _process(_delta: float) -> bool:
	_frames += 1
	if _look == "move":
		# Fast pan sweep + camera orbit: temporal smearing check.
		var d := _dmx._universes[1] as PackedByteArray
		var v := int(32768 + 12000 * sin(_frames * 0.35))
		d[0] = v >> 8
		d[1] = v & 255
		_dmx._universes[1] = d
		_try._cam._yaw += 0.02
		_try._cam._s_yaw = _try._cam._yaw
	if _frames == 30:
		_t0 = Time.get_ticks_usec()
	if _frames == 60:
		var ms := (Time.get_ticks_usec() - _t0) / 30000.0
		print("SCATTER_SHOT q=%s look=%s scatter=%s frame_ms=%.1f" % [_q, _look, str(_try._stage.scatter_rig.active), ms])
		var rd := RenderingServer.get_rendering_device()
		var t := {}
		for i in rd.get_captured_timestamps_count():
			t[rd.get_captured_timestamp_name(i)] = rd.get_captured_timestamp_gpu_time(i)
		if t.has("scatter_start") and t.has("scatter_end"):
			print("SCATTER_GPU_MS %.2f" % ((t.scatter_end - t.scatter_start) / 1e6))
		var img := root.get_viewport().get_texture().get_image()
		img.save_png(_out)
		quit()
	return false
