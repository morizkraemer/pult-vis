class_name TestLight
## Lights fixtures from inside the app, on top of incoming DMX.
## params: {"highlight": true} or any of dim, r, g, b, pan, tilt, zoom (0..1).
## Highlight = full, open white, pan/tilt centred, other channels at their GDTF
## default (like MA3 Highlight). Test values only touch their own channels.
## override() returns {channel index in mode -> raw DMX value}.


static func _top(ch: Dictionary) -> int:
	return (1 << (8 * (ch.offsets as PackedInt32Array).size())) - 1


static func _is_open(name: String) -> bool:
	var n := name.to_lower()
	return n.contains("open") or n == "white" or n.contains("empty")


## Raw value of the first function or channel set named like "Open", else -1.
static func _open_value(ch: Dictionary) -> int:
	for f in ch.functions:
		for s in f.sets:
			if _is_open(String(s.name)):
				return int(s.dmx_from + s.dmx_to) / 2
		if _is_open(String(f.name)):
			return int(f.dmx_from + f.dmx_to) / 2
	return -1


## Shutter channel: the "Open" function or set, else a plain Shutter function.
static func _shutter_open(ch: Dictionary) -> int:
	var v := _open_value(ch)
	if v >= 0:
		return v
	for f in ch.functions:
		var n := String(f.name).to_lower()
		if String(f.attribute).begins_with("Shutter") and not String(f.attribute).contains("Strobe") \
				and not (n.contains("clos") or n.contains("strobe") or n.contains("pulse") or n.contains("random")):
			return int(f.dmx_to)
	return _top(ch)


## Raw value where the physical value is `phys` (e.g. pan/tilt 0°), else the middle.
static func _raw_at_phys(ch: Dictionary, phys: float) -> int:
	for f in ch.functions:
		var a: float = f.physical_from
		var b: float = f.physical_to
		if a != b and phys >= minf(a, b) and phys <= maxf(a, b):
			return int(round(lerpf(f.dmx_from, f.dmx_to, (phys - a) / (b - a))))
	return _top(ch) / 2


## Colour wheel channel without RGB/CMY: raw value of the slot nearest `rgb`, else -1.
static func _wheel_value(ch: Dictionary, wheels: Dictionary, rgb: Vector3) -> int:
	var best := -1
	var best_d := INF
	for f in ch.functions:
		var slots: Array = wheels.get(String(f.wheel), [])
		if slots.is_empty():
			continue
		for st in f.sets:
			var i := int(st.slot)
			if i < 1 or i > slots.size() or not (slots[i - 1] as Dictionary).has("color"):
				continue
			var c: Color = slots[i - 1].color
			var d := Vector3(c.r, c.g, c.b).distance_to(rgb)
			if d < best_d:
				best_d = d
				best = int(st.dmx_from + st.dmx_to) / 2
	return best


static func override(mode: Dictionary, params: Dictionary, wheels: Dictionary = {}) -> Dictionary:
	var out := {}
	if params.is_empty():
		return out
	var chans: Array = mode.get("channels", [])
	var hl: bool = params.get("highlight", false)
	var has_dimmer := false
	var has_mix := false
	for ch in chans:
		var ca := String(ch.attribute)
		if ca == "Dimmer":
			has_dimmer = true
		if ca.begins_with("ColorAdd_") or ca.begins_with("ColorRGB_") or ca.begins_with("ColorSub_"):
			has_mix = true
	var dim: float = 1.0 if hl else float(params.get("dim", -1.0))
	var colour: bool = hl or params.has("r") or params.has("g") or params.has("b")
	var rgb := Vector3(1, 1, 1) if hl else Vector3(params.get("r", 1.0), params.get("g", 1.0), params.get("b", 1.0))
	# No dimmer channel (pixel bars, simple PARs): the dimmer scales RGB.
	var scale := dim if (dim >= 0.0 and not has_dimmer) else 1.0
	if dim >= 0.0 and not has_dimmer:
		colour = true
	for i in chans.size():
		var ch: Dictionary = chans[i]
		var a := String(ch.attribute)
		var top := _top(ch)
		var v := -1
		if a == "Dimmer":
			if dim >= 0.0:
				v = int(round(dim * top))
		elif a.begins_with("Shutter"):
			if dim > 0.0:
				v = _shutter_open(ch)
		elif a.begins_with("ColorAdd_") or a.begins_with("ColorRGB_"):
			if colour:
				var k := a.get_slice("_", 1)
				var c := -1.0
				match k:
					"R", "Red": c = rgb.x
					"G", "Green": c = rgb.y
					"B", "Blue": c = rgb.z
					"W", "WW", "CW", "White": c = 1.0 if hl or rgb.is_equal_approx(Vector3.ONE) else 0.0
					_: c = 0.0  # amber, UV, lime... off for a clean white
				v = int(round(clampf(c * scale, 0.0, 1.0) * top))
		elif a.begins_with("ColorSub_"):
			if colour:
				var k := a.get_slice("_", 1)
				var c := 0.0
				match k:
					"C": c = 1.0 - rgb.x
					"M": c = 1.0 - rgb.y
					"Y": c = 1.0 - rgb.z
				v = int(round(clampf(c, 0.0, 1.0) * top))
		elif a.begins_with("Color") and not has_mix and colour and not hl and _wheel_value(ch, wheels, rgb) >= 0:
			v = _wheel_value(ch, wheels, rgb)
		elif a == "Pan" or a == "Tilt":
			var key := a.to_lower()
			if params.has(key):
				v = int(round(float(params[key]) * top))
			elif hl:
				v = _raw_at_phys(ch, 0.0)
		elif a == "Zoom":
			if params.has("zoom"):
				v = int(round(float(params.zoom) * top))
			elif hl:
				v = int(ch.default)
		elif hl:
			if a.begins_with("Color") or a.begins_with("Gobo"):
				var o := _open_value(ch)
				v = o if o >= 0 else int(ch.default)
			else:
				v = int(ch.default)
		if v >= 0:
			out[i] = clampi(v, 0, top)
	return out


## Copy of `data` with the override written at the fixture's address (1-based).
static func apply(data: PackedByteArray, address: int, mode: Dictionary, ovr: Dictionary) -> PackedByteArray:
	var d := data.duplicate()
	if d.size() < 512:
		d.resize(512)
	var chans: Array = mode.get("channels", [])
	for i in ovr:
		var offs: PackedInt32Array = chans[i].offsets
		var v: int = ovr[i]
		for k in range(offs.size() - 1, -1, -1):
			var at := address - 1 + offs[k] - 1
			if at >= 0 and at < d.size():
				d[at] = v & 0xFF
			v >>= 8
	return d
