class_name OrbitCamera
extends Camera3D
## Orbit / pan / zoom camera for mouse, touchscreen and trackpad.
##
## Mouse: left drag = orbit, right/middle drag or shift+left = pan, wheel = zoom.
## Touch: one finger = orbit, two fingers = pan + pinch zoom.
## Trackpad (macOS): pan gesture = orbit, magnify gesture = zoom.
## Only reacts to events the GUI did not consume (_unhandled_input).

@export var target: Vector3 = Vector3(0.0, 3.0, 0.0)
@export var min_distance: float = 1.5
@export var max_distance: float = 60.0
@export var min_height: float = 0.25          ## camera never goes below this y (venue floor is y = 0)
@export var orbit_speed: float = 0.005        ## rad per pixel
@export var touch_orbit_speed: float = 0.006
@export var pan_speed: float = 0.0012         ## fraction of distance per pixel
@export var zoom_step: float = 1.12
@export var damping: float = 12.0             ## higher = snappier
@export var bounds_min: Vector3 = Vector3(-25.0, 0.0, -20.0)
@export var bounds_max: Vector3 = Vector3(25.0, 14.0, 30.0)

const MIN_PITCH := -0.2                       ## rad; slightly below target is allowed (floor clamp still applies)
const MAX_PITCH := 1.55

# desired state
var _yaw: float = 0.0
var _pitch: float = 0.1
var _dist: float = 14.0
var _target: Vector3
# smoothed state
var _s_yaw: float = 0.0
var _s_pitch: float = 0.1
var _s_dist: float = 14.0
var _s_target: Vector3

var _touches: Dictionary = {}                 # index -> Vector2
var _pinch_dist: float = 0.0
var _pinch_center: Vector2 = Vector2.ZERO
var _mouse_mode: int = 0                      # 0 none, 1 orbit, 2 pan


func _ready() -> void:
	fov = 50.0
	near = 0.05
	far = 200.0
	reset_view(true)


## Front-of-house view.
func reset_view(instant: bool = false) -> void:
	_set_from_position(Vector3(0.0, 3.6, 14.0), Vector3(0.0, 3.2, 0.0), instant)


## "front" | "top" | "side" | "foh" (alias of front)
func set_view(view_name: String, instant: bool = false) -> void:
	match view_name:
		"front", "foh":
			reset_view(instant)
		"top":
			_target = Vector3(0.0, 1.0, 0.0)
			_yaw = 0.0
			_pitch = MAX_PITCH
			_dist = 20.0
		"side":
			_target = Vector3(0.0, 3.0, 0.0)
			_yaw = PI * 0.5
			_pitch = 0.12
			_dist = 15.0
		_:
			push_warning("OrbitCamera.set_view: unknown view '%s'" % view_name)
			return
	if instant:
		_snap()


func _set_from_position(pos: Vector3, look_at_point: Vector3, instant: bool) -> void:
	var off := pos - look_at_point
	_target = look_at_point
	_dist = clampf(off.length(), min_distance, max_distance)
	_yaw = atan2(off.x, off.z)
	_pitch = asin(clampf(off.y / off.length(), -1.0, 1.0))
	if instant:
		_snap()


func _snap() -> void:
	_s_yaw = _yaw
	_s_pitch = _pitch
	_s_dist = _dist
	_s_target = _target
	_apply()


# ---------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	# Touch -> handled natively below; ignore mouse events emulated from touch.
	if event is InputEventMouse and event.device == InputEvent.DEVICE_ID_EMULATION:
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		match mb.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				if mb.pressed:
					_zoom(1.0 / _wheel_factor(mb))
			MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					_zoom(_wheel_factor(mb))
			MOUSE_BUTTON_LEFT:
				_mouse_mode = (2 if mb.shift_pressed else 1) if mb.pressed else 0
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE:
				_mouse_mode = 2 if mb.pressed else 0
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _mouse_mode == 1 and mm.button_mask & MOUSE_BUTTON_MASK_LEFT:
			_orbit(mm.relative * orbit_speed)
		elif _mouse_mode == 2 and mm.button_mask != 0:
			_pan(mm.relative)
		elif mm.button_mask == 0:
			_mouse_mode = 0
	elif event is InputEventScreenTouch:
		var t := event as InputEventScreenTouch
		if t.pressed:
			_touches[t.index] = t.position
		else:
			_touches.erase(t.index)
		_reset_pinch()
	elif event is InputEventScreenDrag:
		var d := event as InputEventScreenDrag
		if not _touches.has(d.index):
			return   # touch started on the GUI (press consumed there): not ours
		_touches[d.index] = d.position
		if _touches.size() == 1:
			_orbit(d.relative * touch_orbit_speed)
		elif _touches.size() >= 2:
			_handle_two_finger()
	elif event is InputEventMagnifyGesture:
		var mg := event as InputEventMagnifyGesture
		if mg.factor > 0.0:
			_zoom(1.0 / mg.factor)
	elif event is InputEventPanGesture:
		var pg := event as InputEventPanGesture
		_orbit(pg.delta * 0.03)
	else:
		return
	get_viewport().set_input_as_handled()


func _wheel_factor(mb: InputEventMouseButton) -> float:
	var f := mb.factor if mb.factor > 0.0 else 1.0
	return pow(zoom_step, f)


func _reset_pinch() -> void:
	if _touches.size() >= 2:
		var p := _two_points()
		_pinch_dist = p[0].distance_to(p[1])
		_pinch_center = (p[0] + p[1]) * 0.5
	else:
		_pinch_dist = 0.0


func _two_points() -> Array:
	var keys := _touches.keys()
	keys.sort()
	return [_touches[keys[0]], _touches[keys[1]]]


func _handle_two_finger() -> void:
	var p := _two_points()
	var dist: float = p[0].distance_to(p[1])
	var center: Vector2 = (p[0] + p[1]) * 0.5
	if _pinch_dist > 1.0 and dist > 1.0:
		_zoom(_pinch_dist / dist)
	_pan(center - _pinch_center)
	_pinch_dist = dist
	_pinch_center = center


func _orbit(delta: Vector2) -> void:
	_yaw -= delta.x
	_pitch = clampf(_pitch + delta.y, MIN_PITCH, MAX_PITCH)


func _pan(delta_px: Vector2) -> void:
	var b := global_transform.basis
	var k := _dist * pan_speed
	_target += (-b.x * delta_px.x + b.y * delta_px.y) * k
	_target = _target.clamp(bounds_min, bounds_max)


func _zoom(factor: float) -> void:
	_dist = clampf(_dist * factor, min_distance, max_distance)


# ---------------------------------------------------------------- update

func _process(delta: float) -> void:
	var a := 1.0 - exp(-damping * delta)
	_s_yaw = lerpf(_s_yaw, _yaw, a)
	_s_pitch = lerpf(_s_pitch, _pitch, a)
	_s_dist = lerpf(_s_dist, _dist, a)
	_s_target = _s_target.lerp(_target, a)
	_apply()


func _apply() -> void:
	var pitch := _s_pitch
	# keep the camera above the floor: target.y + dist * sin(pitch) >= min_height
	var need := (min_height - _s_target.y) / maxf(_s_dist, 0.001)
	if need > -1.0:
		pitch = maxf(pitch, asin(clampf(need, -1.0, 1.0)))
	var cp := cos(pitch)
	var off := Vector3(sin(_s_yaw) * cp, sin(pitch), cos(_s_yaw) * cp) * _s_dist
	var pos := _s_target + off
	var up := Vector3.UP if absf(pitch) < 1.5 else Vector3(-sin(_s_yaw), 0.0, -cos(_s_yaw))
	global_transform = Transform3D(Basis.looking_at(_s_target - pos, up), pos)
