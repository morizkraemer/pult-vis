class_name ViewPane
extends VBoxContainer
## One editor view: header (camera, Solid/Rendered, maximise) over a
## SubViewport that shares the rig's World3D. Handles camera moves, picking,
## box select, the move/rotate/scale gizmo and placing new items.
##
## Mouse: left = select / drag gizmo / drag item (Alt = copy) / orbit on empty
## (perspective) or box select on empty (ortho); right or middle = pan;
## wheel = zoom; Shift+left on empty in perspective = box select.

signal maximise_requested(pane: ViewPane)

const VIEWS := ["Perspective", "Top", "Front", "Side"]
const HANDLE_PX := 90.0
const HIT_PX := 10.0

var ed            # Editor (untyped to avoid a cyclic class reference)
var view := "Perspective"
var rendered := true

var sv: SubViewport
var cam: Camera3D
var orbit: OrbitCamera
var ortho: Camera3D
var overlay: Control
var _view_btn: OptionButton
var _shade_btn: Button
var _title: Label

# ortho camera state
var _o_center := Vector3(0, 3, 0)
var _o_size := 22.0

# interaction
var _press_pos := Vector2.ZERO
var _last_pos := Vector2.ZERO
var _mode := ""          # "", orbit, pan, box, move_axis, rotate_axis, scale_axis, move_free, maybe_free
var _axis := -1
var _start := {}         # uid -> {pos: Vector3, rot: Vector3, size: Array}
var _start_center := Vector3.ZERO
var _start_hit := Vector3.ZERO
var _accum := 0.0
var _press_uid := -1


func _init(editor, initial_view: String, is_rendered: bool) -> void:
	ed = editor
	view = initial_view
	rendered = is_rendered


var header: PanelContainer


func _ready() -> void:
	add_theme_constant_override("separation", 0)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	clip_contents = true
	header = UI.panel(UI.BAR, Color(0, 0, 0, 0), 0, 3)
	var hb := UI.hbox(6)
	header.add_child(hb)
	_view_btn = OptionButton.new()
	for v in VIEWS:
		_view_btn.add_item(v)
	_view_btn.selected = VIEWS.find(view)
	_view_btn.custom_minimum_size = Vector2(130, 34)
	_view_btn.focus_mode = Control.FOCUS_NONE
	_view_btn.item_selected.connect(func(i): set_view(VIEWS[i]))
	hb.add_child(_view_btn)
	_shade_btn = UI.button("", func(): set_rendered(not rendered))
	_shade_btn.custom_minimum_size = Vector2(96, 34)
	hb.add_child(_shade_btn)
	_title = UI.label("", UI.DIM, 12)
	hb.add_child(_title)
	hb.add_child(UI.spacer())
	var maxb := UI.button("⤢", func(): maximise_requested.emit(self))
	maxb.tooltip_text = "Maximise / restore (double-click the header)"
	maxb.custom_minimum_size = Vector2(40, 34)
	hb.add_child(maxb)
	header.gui_input.connect(func(e):
		if e is InputEventMouseButton and e.double_click:
			maximise_requested.emit(self))
	add_child(header)

	var holder := Control.new()
	holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	holder.clip_contents = true
	add_child(holder)
	var svc := SubViewportContainer.new()
	svc.stretch = true
	svc.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	svc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(svc)
	sv = SubViewport.new()
	sv.world_3d = ed.world
	sv.physics_object_picking = false
	sv.audio_listener_enable_3d = false
	svc.add_child(sv)
	orbit = OrbitCamera.new()
	orbit.set_process_unhandled_input(false)
	sv.add_child(orbit)
	ortho = Camera3D.new()
	ortho.projection = Camera3D.PROJECTION_ORTHOGONAL
	ortho.near = 0.05
	ortho.far = 400.0
	sv.add_child(ortho)
	overlay = Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	overlay.focus_mode = Control.FOCUS_CLICK
	overlay.draw.connect(_draw_overlay)
	overlay.gui_input.connect(_input_overlay)
	overlay.set_drag_forwarding(Callable(), _can_drop, _drop)
	holder.add_child(overlay)
	set_view(view)
	set_rendered(rendered)


func set_view(v: String) -> void:
	view = v
	if _view_btn:
		_view_btn.selected = VIEWS.find(v)
	if not is_inside_tree():
		return
	if v == "Perspective":
		cam = orbit
		orbit.current = true
	else:
		cam = ortho
		ortho.current = true
		_o_size = 22.0 if v == "Top" else 16.0
		_o_center = Vector3(0, 0, 0) if v == "Top" else Vector3(0, 4, 0)
		_apply_ortho()
	set_rendered(rendered)


func set_rendered(on: bool) -> void:
	rendered = on
	if not is_inside_tree():
		return
	if _shade_btn:
		_shade_btn.text = "Rendered" if on else "Solid"
	var ortho_view := view != "Perspective"
	for c in [orbit, ortho]:
		c.environment = null if on else ed.solid_env
		# Beams only in rendered perspective; editor helpers only while editing.
		var mask := 1 | RigScene.EDITOR_LAYER
		if on and not ortho_view:
			mask |= VisFixture.BEAM_LAYER
		if ed.live:
			mask &= ~RigScene.EDITOR_LAYER
		c.cull_mask = mask
	ed.apply_viewport_quality(sv, on and not ortho_view)
	overlay.queue_redraw() if overlay else null


func refresh_quality() -> void:
	if is_inside_tree():
		ed.apply_viewport_quality(sv, rendered and view == "Perspective")


func refresh() -> void:
	header.visible = not ed.live
	set_rendered(rendered)
	overlay.queue_redraw()


func set_active(on: bool) -> void:
	visible = on
	if sv:
		sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS if on else SubViewport.UPDATE_DISABLED


func _apply_ortho() -> void:
	ortho.size = _o_size
	match view:
		"Top":
			ortho.global_transform = Transform3D(Basis.looking_at(Vector3.DOWN, Vector3.FORWARD), _o_center + Vector3(0, 100, 0))
		"Front":
			ortho.global_transform = Transform3D(Basis.looking_at(Vector3.FORWARD, Vector3.UP), _o_center + Vector3(0, 0, 100))
		"Side":
			ortho.global_transform = Transform3D(Basis.looking_at(Vector3.LEFT, Vector3.UP), _o_center + Vector3(100, 0, 0))
	if overlay:
		overlay.queue_redraw()


func _process(_d: float) -> void:
	if visible and overlay and (not ed.selection.is_empty() or view == "Perspective"):
		overlay.queue_redraw()


# ---------------------------------------------------------------- geometry

func _ray(p: Vector2) -> Array:
	return [cam.project_ray_origin(p), cam.project_ray_normal(p)]


func pick(p: Vector2) -> int:
	var r := _ray(p)
	var q := PhysicsRayQueryParameters3D.create(r[0], r[0] + r[1] * 400.0, ed.pick_mask())
	q.collide_with_areas = true
	var best := -1
	var space: PhysicsDirectSpaceState3D = ed.world.direct_space_state
	var exclude: Array[RID] = []
	# Prefer fixtures and solid objects over haze areas the ray starts inside.
	var haze_hit := -1
	for _i in 8:
		q.exclude = exclude
		var hit: Dictionary = space.intersect_ray(q)
		if hit.is_empty():
			break
		var n: Node = hit.collider
		while n and not n.has_meta("uid"):
			n = n.get_parent()
		if n == null:
			exclude.append(hit.rid)
			continue
		if n is HazeBox:
			if haze_hit < 0:
				haze_hit = n.get_meta("uid")
			exclude.append(hit.rid)
			continue
		best = n.get_meta("uid")
		break
	return best if best >= 0 else haze_hit


## Where a click lands for placing things: scenery hit, else the ground (top
## / perspective) or the view plane through the origin (front / side).
func ground_point(p: Vector2) -> Vector3:
	var r := _ray(p)
	var q := PhysicsRayQueryParameters3D.create(r[0], r[0] + r[1] * 400.0, 1)
	var hit: Dictionary = ed.world.direct_space_state.intersect_ray(q)
	if not hit.is_empty() and view in ["Perspective", "Top"]:
		return hit.position
	var plane := Plane(Vector3.UP, 0.0)
	if view == "Front":
		plane = Plane(Vector3.BACK, 0.0)
	elif view == "Side":
		plane = Plane(Vector3.RIGHT, 0.0)
	var x = plane.intersects_ray(r[0], r[1])
	return x if x != null else Vector3.ZERO


func _screen(w: Vector3) -> Vector2:
	return cam.unproject_position(w)


func _visible_pt(w: Vector3) -> bool:
	return not cam.is_position_behind(w)


## Screen direction and pixels per metre of a world axis at `at`.
func _axis_screen(at: Vector3, axis: Vector3) -> Array:
	var a := _screen(at)
	var b := _screen(at + axis)
	var d := b - a
	return [d.normalized(), d.length()]


func _sel_center() -> Vector3:
	var c := Vector3.ZERO
	var n := 0
	for uid in ed.selection:
		var it: Dictionary = ed.rig.get_item(uid)
		if it.is_empty():
			continue
		c += Vector3(it.pos[0], it.pos[1], it.pos[2])
		n += 1
	return c / n if n > 0 else Vector3.ZERO


const AXES := [Vector3.RIGHT, Vector3.UP, Vector3.BACK]
const AXIS_COL := [UI.RED, UI.GREEN, UI.BLUE]


## Handle geometry: per axis [screen_start, screen_end, ppm] or null if edge-on.
func _handles() -> Array:
	var out := []
	var c := _sel_center()
	for i in 3:
		var s := _axis_screen(c, AXES[i])
		if s[1] < 6.0 or not _visible_pt(c):
			out.append(null)
			continue
		var p0 := _screen(c)
		out.append([p0, p0 + s[0] * HANDLE_PX, s[1]])
	return out


## Rotate gizmo rings, one per axis (null = not shown). A ring is drawn in
## the plane its axis is normal to, so the axis that points at the camera
## (Y in Top) shows as a full circle and edge-on rings (a line) are hidden.
func _rot_rings() -> Array:
	var out := [null, null, null]
	var c := _sel_center()
	if not _visible_pt(c):
		return out
	var ppm := 0.0   # screen pixels per metre at the gizmo
	for i in 3:
		ppm = maxf(ppm, _axis_screen(c, AXES[i])[1])
	if ppm < 0.001:
		return out
	var to_cam: Vector3 = (cam.global_position - c).normalized() if view == "Perspective" else cam.global_basis.z
	for i in 3:
		if view != "Perspective" and absf((AXES[i] as Vector3).dot(to_cam)) < 0.2:
			continue  # ortho, seen edge-on: just a line over the move arrows
		out[i] = _ring(c, i, HANDLE_PX / ppm)
	return out


func _ring(c: Vector3, i: int, radius_m: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	var a: Vector3 = AXES[i]
	var u := a.cross(Vector3.UP if i != 1 else Vector3.RIGHT).normalized()
	var v := a.cross(u).normalized()
	for k in 49:
		var t := TAU * k / 48.0
		var w := c + (u * cos(t) + v * sin(t)) * radius_m
		pts.append(_screen(w))
	return pts


func _hit_handle(p: Vector2) -> int:
	if ed.selection.is_empty() or ed.tool == "select":
		return -1
	if ed.tool == "rotate":
		var rings := _rot_rings()
		for i in 3:
			var ring = rings[i]
			if ring == null:
				continue
			for k in (ring as PackedVector2Array).size() - 1:
				if Geometry2D.get_closest_point_to_segment(p, ring[k], ring[k + 1]).distance_to(p) < HIT_PX:
					return i
		return -1
	var hs := _handles()
	for i in 3:
		if hs[i] == null:
			continue
		else:
			if Geometry2D.get_closest_point_to_segment(p, hs[i][0], hs[i][1]).distance_to(p) < HIT_PX:
				return i
	return -1


# ---------------------------------------------------------------- drawing

func _draw_overlay() -> void:
	var o := overlay
	if view != "Perspective":
		_draw_grid()
	_title.text = "ortho" if view != "Perspective" else ""
	# Pending placement hint.
	if ed.pending_add != null:
		o.draw_string(get_theme_default_font(), Vector2(12, o.size.y - 14), "Tap a spot to place: " + String(ed.pending_add.label) + "   (Esc cancels)", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, UI.YELLOW)
	# Fixture symbols (outline of the body) and IDs in ortho views.
	if view != "Perspective":
		for it in ed.rig.fixtures():
			var sel: bool = it.uid in ed.selection
			var col := UI.YELLOW if sel else Color("#9aa3b0")
			var n: Node3D = ed.scene.node_for(it.uid)
			var r := Rect2()
			if n is VisFixture:
				var b: AABB = (n as VisFixture).get_aabb()
				r = Rect2(_screen(b.position), Vector2.ZERO)
				for k in 8:
					r = r.expand(_screen(b.get_endpoint(k)))
			else:
				r = Rect2(_screen(Vector3(it.pos[0], it.pos[1], it.pos[2])) - Vector2(5, 5), Vector2(10, 10))
			r = r.grow(2)
			o.draw_rect(r, Color(col, 0.18 if sel else 0.08))
			o.draw_rect(r, col, false, 2.0 if sel else 1.0)
			o.draw_string(get_theme_default_font(), r.position + Vector2(r.size.x + 4, 11), str(it.id), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, col)
	# Box select.
	if _mode == "box" or (_mode == "box_or_pick" and _last_pos.distance_to(_press_pos) >= 4.0):
		var r := Rect2(_press_pos, _last_pos - _press_pos).abs()
		o.draw_rect(r, Color(UI.YELLOW, 0.08))
		o.draw_rect(r, UI.YELLOW, false, 1.0)
	# Gizmo.
	if ed.selection.is_empty() or ed.live:
		return
	var c := _sel_center()
	if not _visible_pt(c):
		return
	var hs := _handles()
	var rings := _rot_rings() if ed.tool == "rotate" else []
	var p0 := _screen(c)
	for i in 3:
		if ed.tool == "rotate":
			if rings[i] == null:
				continue
		elif hs[i] == null:
			continue
		var col: Color = AXIS_COL[i]
		if _axis == i and _mode.ends_with("_axis"):
			col = UI.YELLOW
		match ed.tool:
			"move":
				o.draw_line(hs[i][0], hs[i][1], col, 3.0, true)
				var d: Vector2 = (hs[i][1] - hs[i][0]).normalized()
				var n := Vector2(-d.y, d.x)
				o.draw_colored_polygon(PackedVector2Array([hs[i][1] + d * 14, hs[i][1] + n * 7, hs[i][1] - n * 7]), col)
			"rotate":
				o.draw_polyline(rings[i], col, 2.5, true)
			"scale":
				o.draw_line(hs[i][0], hs[i][1], col, 3.0, true)
				o.draw_rect(Rect2(hs[i][1] - Vector2(6, 6), Vector2(12, 12)), col)
	o.draw_circle(p0, 4.0, Color.WHITE)


func _draw_grid() -> void:
	var o := overlay
	var span := _o_size * maxf(o.size.x / maxf(o.size.y, 1.0), 1.0)
	var step := 1.0
	if span > 60:
		step = 5.0
	var ax_u := Vector3.RIGHT
	var ax_v := Vector3.BACK if view == "Top" else Vector3.UP
	if view == "Side":
		ax_u = Vector3.FORWARD
	var c := _o_center
	var cu := c.dot(ax_u)
	var cv := c.dot(ax_v)
	var half := span * 0.6 + step
	var u0 := floorf((cu - half) / step) * step
	var v0 := floorf((cv - half) / step) * step
	var base := Vector3.ZERO
	var n := int(ceil(half * 2.0 / step)) + 1
	for k in n:
		var u := u0 + k * step
		var col := Color(1, 1, 1, 0.10 if is_zero_approx(fmod(u, 5.0)) else 0.045)
		if is_zero_approx(u):
			col = Color(UI.BLUE if view == "Side" else UI.RED, 0.35)
		o.draw_line(_screen(base + ax_u * u + ax_v * (cv - half)), _screen(base + ax_u * u + ax_v * (cv + half)), col, 1.0)
	for k in n:
		var v := v0 + k * step
		var col := Color(1, 1, 1, 0.10 if is_zero_approx(fmod(v, 5.0)) else 0.045)
		if is_zero_approx(v):
			col = Color(UI.BLUE if view == "Top" else UI.GREEN, 0.35)
		o.draw_line(_screen(base + ax_v * v + ax_u * (cu - half)), _screen(base + ax_v * v + ax_u * (cu + half)), col, 1.0)


# ---------------------------------------------------------------- input

func _input_overlay(e: InputEvent) -> void:
	if e is InputEventMouseButton:
		_mouse_button(e)
	elif e is InputEventMouseMotion:
		_mouse_motion(e)
	elif e is InputEventMagnifyGesture:
		_zoom(1.0 / e.factor)
	elif e is InputEventPanGesture:
		if view == "Perspective":
			orbit._orbit(e.delta * Vector2(0.03, 0.03))
		else:
			_pan_px(-e.delta * 8.0)
	elif e is InputEventKey and e.pressed and e.keycode == KEY_ESCAPE:
		ed.cancel_pending()


func _mouse_button(e: InputEventMouseButton) -> void:
	if e.button_index == MOUSE_BUTTON_WHEEL_UP and e.pressed:
		_zoom(1.0 / 1.12)
		return
	if e.button_index == MOUSE_BUTTON_WHEEL_DOWN and e.pressed:
		_zoom(1.12)
		return
	if e.button_index in [MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
		_mode = "pan" if e.pressed else ""
		_last_pos = e.position
		return
	if e.button_index != MOUSE_BUTTON_LEFT:
		return
	if e.pressed:
		overlay.grab_focus()
		_press_pos = e.position
		_last_pos = e.position
		if ed.pending_add != null:
			ed.place_pending(ground_point(e.position), self)
			return
		if ed.live:
			_mode = "orbit" if view == "Perspective" else "pan"
			return
		var h := _hit_handle(e.position)
		if h >= 0:
			_begin_drag(h, e.alt_pressed)
			return
		_press_uid = pick(e.position)
		if _press_uid >= 0:
			if e.shift_pressed or e.ctrl_pressed or e.meta_pressed:
				ed.toggle_select(_press_uid)
				_mode = ""
				return
			# Floors and haze boxes fill most of the view: dragging on one that is
			# not selected yet orbits / box-selects like empty space (it used to
			# drag the floor away). A click still selects it.
			var kind: String = ed.rig.get_item(_press_uid).get("kind", "")
			if kind in ["plane", "haze"] and not (_press_uid in ed.selection):
				_mode = "orbit_or_pick" if view == "Perspective" else "box_or_pick"
				return
			if not (_press_uid in ed.selection):
				ed.select([_press_uid])
			# Dragging a selected item moves it (Alt = copy first); a click just selects.
			_mode = "maybe_free"
			_alt_copy = e.alt_pressed
			return
		if view == "Perspective" and not e.shift_pressed:
			_mode = "orbit_or_clear"
		else:
			_mode = "box"
	else:
		match _mode:
			"orbit_or_clear":
				if e.position.distance_to(_press_pos) < 4.0:
					ed.select([])
			"orbit_or_pick":
				ed.select([_press_uid])
			"box_or_pick":
				if e.position.distance_to(_press_pos) < 4.0:
					ed.select([_press_uid])
				else:
					_finish_box(e.shift_pressed or e.ctrl_pressed)
			"box":
				_finish_box(e.shift_pressed or e.ctrl_pressed)
			"move_axis", "rotate_axis", "scale_axis", "move_free":
				ed.rig.end()
		_mode = ""
		_axis = -1
		overlay.queue_redraw()


var _alt_copy := false


func _mouse_motion(e: InputEventMouseMotion) -> void:
	var d: Vector2 = e.position - _last_pos
	_last_pos = e.position
	match _mode:
		"pan":
			_pan_px(d)
		"orbit", "orbit_or_clear", "orbit_or_pick":
			if _mode != "orbit" and e.position.distance_to(_press_pos) < 4.0:
				return
			_mode = "orbit"
			orbit._orbit(d * orbit.orbit_speed)
		"box", "box_or_pick":
			overlay.queue_redraw()
		"maybe_free":
			if e.position.distance_to(_press_pos) > 5.0:
				ed.rig.begin()  # copy + move = one undo step
				if _alt_copy:
					ed.select(ed.rig.duplicate_items(ed.selection))
				_begin_free_drag()
				ed.rig.end()
		"move_free":
			_drag_free(e.position)
		"move_axis", "rotate_axis", "scale_axis":
			_drag_axis(e.position, d)


func _pan_px(d: Vector2) -> void:
	if view == "Perspective":
		orbit._pan(d)
		return
	var ppm := overlay.size.y / _o_size
	var b := ortho.global_basis
	_o_center += (-b.x * d.x + b.y * d.y) / ppm
	_apply_ortho()


func _zoom(f: float) -> void:
	if view == "Perspective":
		orbit._zoom(f)
	else:
		_o_size = clampf(_o_size * f, 1.0, 200.0)
		_apply_ortho()


func _finish_box(add: bool) -> void:
	var r := Rect2(_press_pos, _last_pos - _press_pos).abs()
	var picked: Array = []
	for it in ed.rig.items:
		if it.kind != "fixture" and not ed.objects_selectable:
			continue
		var w := Vector3(it.pos[0], it.pos[1], it.pos[2])
		if _visible_pt(w) and r.has_point(_screen(w)):
			picked.append(it.uid)
	if add:
		for u in ed.selection:
			if not (u in picked):
				picked.append(u)
	ed.select(picked)


func _snapshot_start() -> void:
	_start.clear()
	for uid in ed.selection:
		var it: Dictionary = ed.rig.get_item(uid)
		if it.is_empty():
			continue
		_start[uid] = {"pos": Vector3(it.pos[0], it.pos[1], it.pos[2]), "rot": Vector3(it.rot[0], it.rot[1], it.rot[2]),
			"size": (it.get("size", []) as Array).duplicate(), "length": float(it.get("length", 0.0)),
			"length_axis": (1 if it.get("piece") == "tower" else 0) if it.get("kind") == "truss" and it.get("piece") != "corner" else -1}
	_start_center = _sel_center()
	_accum = 0.0


func _begin_drag(axis: int, copy: bool) -> void:
	ed.rig.begin()  # copy + move = one undo step
	if copy:
		ed.select(ed.rig.duplicate_items(ed.selection))
	_axis = axis
	_mode = ed.tool + "_axis"
	_snapshot_start()


func _begin_free_drag() -> void:
	_mode = "move_free"
	ed.rig.begin()
	_snapshot_start()
	_start_hit = _drag_plane_point(_press_pos)


func _drag_plane_point(p: Vector2) -> Vector3:
	var r := _ray(p)
	var plane: Plane
	if view == "Perspective":
		plane = Plane(Vector3.UP, _start_center.y)
	else:
		plane = Plane(-ortho.global_basis.z, _start_center)
	var x = plane.intersects_ray(r[0], r[1])
	return x if x != null else _start_center


func _snap(v: float, step: float) -> float:
	return snappedf(v, step) if ed.snap else v


func _drag_free(p: Vector2) -> void:
	var delta := _drag_plane_point(p) - _start_hit
	delta = Vector3(_snap(delta.x, 0.1), _snap(delta.y, 0.1), _snap(delta.z, 0.1))
	for uid in _start:
		var np: Vector3 = _start[uid].pos + delta
		ed.rig.update(uid, {"pos": [np.x, np.y, np.z]})


func _drag_axis(p: Vector2, d: Vector2) -> void:
	var s := _axis_screen(_start_center, AXES[_axis])
	match _mode:
		"move_axis":
			_accum += d.dot(s[0]) / maxf(s[1], 0.001)
			var amt := _snap(_accum, 0.1)
			for uid in _start:
				var np: Vector3 = _start[uid].pos + AXES[_axis] * amt
				ed.rig.update(uid, {"pos": [np.x, np.y, np.z]})
		"rotate_axis":
			var c := _screen(_start_center)
			var a0 := (p - d - c).angle()
			var a1 := (p - c).angle()
			var da := wrapf(a1 - a0, -PI, PI)
			# Screen angles run clockwise; flip when the axis points away from the camera.
			var toward: bool = AXES[_axis].dot(cam.global_basis.z) > 0.0
			_accum += -da if toward else da
			var ang := deg_to_rad(_snap(rad_to_deg(_accum), 15.0))
			var rb := Basis(AXES[_axis], ang)
			for uid in _start:
				var st: Dictionary = _start[uid]
				var np: Vector3 = _start_center + rb * (st.pos - _start_center)
				var b := rb * Basis.from_euler(st.rot * (PI / 180.0))
				var e := b.get_euler() * (180.0 / PI)
				ed.rig.update(uid, {"pos": [np.x, np.y, np.z], "rot": [e.x, e.y, e.z]})
		"scale_axis":
			_accum += d.dot(s[0]) / maxf(s[1], 0.001)
			for uid in _start:
				if int(_start[uid].length_axis) == _axis:
					# truss: the scale handle along its axis changes the length
					ed.rig.update(uid, {"length": maxf(0.5, _snap(float(_start[uid].length) + _accum, 0.5))})
					continue
				var size: Array = (_start[uid].size as Array).duplicate()
				if size.is_empty():
					continue  # fixtures don't scale
				# Sizes are local: grow the side that lines up with the dragged
				# world axis (a box turned 90° about Y grows its depth on X).
				var b := Basis.from_euler((_start[uid].rot as Vector3) * (PI / 180.0))
				var best := 0
				var best_d := -1.0
				for k in 3:
					var dk := absf(b[k].dot(AXES[_axis]))
					if dk > best_d:
						best_d = dk
						best = k
				var idx := best
				if size.size() == 2:
					if best == 1:
						continue  # planes have no height
					idx = 0 if best == 0 else 1
				size[idx] = maxf(0.05, _snap(float(size[idx]) + _accum, 0.1))
				ed.rig.update(uid, {"size": size})


# ---------------------------------------------------------------- drag & drop from the library

func _can_drop(_p: Vector2, data) -> bool:
	return data is Dictionary and data.has("library")


func _drop(p: Vector2, data) -> void:
	ed.pending_add = data.library
	ed.place_pending(ground_point(p), self)
