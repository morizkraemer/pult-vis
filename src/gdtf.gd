class_name GdtfType
extends RefCounted
## A GDTF fixture type (zip with description.xml, models/, wheels/), parsed
## into what the visualizer needs: models, the geometry tree, wheels and the
## DMX modes with their channel functions.
##
## Supported: Geometry, Axis, Beam (+ other geometry kinds as plain nodes),
## GeometryReference (template copied per reference, template channels get
## the reference's break offset), glTF models (models/gltf/*.glb|gltf),
## wheel slot colours (CIE xyY) and gobo images (wheels/*.png).
## Not supported: 3ds models (callers draw primitives), DMX breaks other than
## the reference overwrite (all breaks are read as one address range),
## relations/modes masters, emitters/filters spectra, MediaServer geometries.

static var last_error := ""

var name := ""
var manufacturer := ""
var long_name := ""
var thumbnail: PackedByteArray = PackedByteArray()
## name -> {file, primitive, length, width, height}
var models := {}
## name -> geometry dict (top level geometries, incl. templates)
var geometries := {}
## name -> Array of slot dicts {name, color: Color, image: Image or null}
var wheels := {}
## Array of mode dicts {name, geometry: root geometry dict, channels: Array}
var modes: Array = []
## Raw files of the zip that we may want later (glb by model file name).
var _files := {}

# ---------------------------------------------------------------- loading

static func load_file(path: String) -> GdtfType:
	last_error = ""
	var zip := ZIPReader.new()
	var err := zip.open(path)
	if err != OK:
		last_error = "cannot open %s (%s)" % [path, error_string(err)]
		return null
	var files := {}
	for f in zip.get_files():
		files[f] = zip.read_file(f)
	zip.close()
	return from_files(files)


## Parses the unpacked zip: file name -> bytes.
static func from_files(files: Dictionary) -> GdtfType:
	if not files.has("description.xml"):
		last_error = "no description.xml in the GDTF file"
		return null
	var dom := _parse_xml(files["description.xml"])
	if dom.is_empty():
		last_error = "description.xml is not valid XML"
		return null
	var ft := _child(dom, "FixtureType")
	if ft.is_empty():
		last_error = "no FixtureType in description.xml"
		return null
	var t := GdtfType.new()
	t._files = files
	t._parse(ft)
	return t


func mode_names() -> PackedStringArray:
	var out := PackedStringArray()
	for m in modes:
		out.append(m.name)
	return out


func get_mode(mode_name: String) -> Dictionary:
	for m in modes:
		if m.name == mode_name:
			return m
	return modes[0] if modes.size() > 0 else {}


## Number of DMX channels (footprint) of a mode.
func channel_count(mode_name: String) -> int:
	var m := get_mode(mode_name)
	var top := 0
	for ch in m.get("channels", []):
		for o in ch.offsets:
			top = maxi(top, o)
	return top


## glTF bytes of a model file, or empty when the model has only 3ds/none.
func model_gltf(file: String) -> PackedByteArray:
	if file == "":
		return PackedByteArray()
	for p in ["models/gltf/%s.glb" % file, "models/gltf/%s.gltf" % file, "models/gltf/%s" % file]:
		if _files.has(p):
			return _files[p]
	return PackedByteArray()


func file_bytes(p: String) -> PackedByteArray:
	return _files.get(p, PackedByteArray())


# ---------------------------------------------------------------- parsing

func _parse(ft: Dictionary) -> void:
	var a: Dictionary = ft.attrs
	name = a.get("Name", "")
	manufacturer = a.get("Manufacturer", "")
	long_name = a.get("LongName", name)
	var thumb: String = a.get("Thumbnail", "")
	for ext in [".png", ".svg"]:
		if thumb != "" and _files.has(thumb + ext):
			thumbnail = _files[thumb + ext]
			break

	for w in _child(ft, "Wheels").get("children", []):
		if w.tag != "Wheel":
			continue
		var slots: Array = []
		for s in w.children:
			if s.tag != "Slot":
				continue
			var media: String = s.attrs.get("MediaFileName", "")
			var facets: Array = []
			for fc in s.children:
				if fc.tag == "Facet":
					facets.append({
						"color": cie_to_color(fc.attrs.get("Color", "0.3127,0.3290,100")),
						"rows": _matrix_rows(fc.attrs.get("Rotation", "")),
					})
			slots.append({
				"facets": facets,
				"name": s.attrs.get("Name", ""),
				"color": cie_to_color(s.attrs.get("Color", "0.3127,0.3290,100")),
				"image": _wheel_image(media),
				"media": media,
			})
		wheels[w.attrs.get("Name", "")] = slots

	for m in _child(ft, "Models").get("children", []):
		if m.tag != "Model":
			continue
		models[m.attrs.get("Name", "")] = {
			"file": m.attrs.get("File", ""),
			"primitive": m.attrs.get("PrimitiveType", "Undefined"),
			"length": float(m.attrs.get("Length", "0")),
			"width": float(m.attrs.get("Width", "0")),
			"height": float(m.attrs.get("Height", "0")),
		}

	for g in _child(ft, "Geometries").get("children", []):
		var gd := _geometry(g)
		if not gd.is_empty():
			geometries[gd.name] = gd

	for m in _child(ft, "DMXModes").get("children", []):
		if m.tag == "DMXMode":
			modes.append(_mode(m))


## "{a,b,c}{d,e,f}{g,h,i}" -> [Vector3 row0, row1, row2] (identity when unreadable).
static func _matrix_rows(txt: String) -> Array:
	var rows: Array = []
	for part in txt.replace("}", "").split("{", false):
		var v := part.split(",", false)
		if v.size() >= 3:
			rows.append(Vector3(float(v[0]), float(v[1]), float(v[2])))
	if rows.size() != 3:
		return [Vector3(1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, 1)]
	return rows


func _wheel_image(media: String) -> Image:
	if media == "":
		return null
	for ext in [".png", ".jpg", ".jpeg", ".svg"]:
		var p: String = "wheels/" + media + ext
		if not _files.has(p):
			continue
		var img := Image.new()
		var bytes: PackedByteArray = _files[p]
		var err := FAILED
		match ext:
			".png": err = img.load_png_from_buffer(bytes)
			".svg": err = img.load_svg_from_buffer(bytes)
			_: err = img.load_jpg_from_buffer(bytes)
		if err == OK:
			return img
	return null


const GEOMETRY_TAGS := ["Geometry", "Axis", "Beam", "GeometryReference", "FilterBeam", "FilterColor",
	"FilterGobo", "FilterShaper", "MediaServerLayer", "MediaServerCamera", "MediaServerMaster",
	"Display", "Laser", "WiringObject", "Inventory", "Structure", "Support", "Magnet"]


func _geometry(n: Dictionary) -> Dictionary:
	if not GEOMETRY_TAGS.has(n.tag):
		return {}
	var a: Dictionary = n.attrs
	var g := {
		"type": n.tag,
		"name": a.get("Name", ""),
		"model": a.get("Model", ""),
		"transform": parse_matrix(a.get("Position", "")),
		"children": [],
	}
	if n.tag == "Beam":
		g["beam_angle"] = float(a.get("BeamAngle", "25"))
		g["field_angle"] = float(a.get("FieldAngle", a.get("BeamAngle", "25")))
		g["beam_radius"] = float(a.get("BeamRadius", "0.05"))
		g["lumens"] = float(a.get("LuminousFlux", "10000"))
		g["color_temp"] = float(a.get("ColorTemperature", "6000"))
		g["beam_type"] = a.get("BeamType", "Wash")
	elif n.tag == "GeometryReference":
		g["ref"] = a.get("Geometry", "")
		var breaks: Array = []
		for b in n.children:
			if b.tag == "Break":
				breaks.append({"break": int(b.attrs.get("DMXBreak", "1")), "offset": int(b.attrs.get("DMXOffset", "1"))})
		g["breaks"] = breaks
	for c in n.children:
		var cg := _geometry(c)
		if not cg.is_empty():
			g.children.append(cg)
	return g


## Builds a mode: root geometry with references resolved, and its channels.
func _mode(m: Dictionary) -> Dictionary:
	var root_name: String = m.attrs.get("Geometry", "")
	var root: Dictionary = geometries.get(root_name, {})
	# GeometryReference -> template; collect references in document order.
	var refs := {}  # template name -> Array of reference geometry dicts
	if not root.is_empty():
		root = _resolve_refs(root, refs)
	var channels: Array = []
	for dc in _child(m, "DMXChannels").get("children", []):
		if dc.tag != "DMXChannel":
			continue
		var ch := _channel(dc)
		if ch.is_empty():
			continue
		if refs.has(ch.geometry):
			# Template channel: one copy per reference, shifted by its break offset.
			for r in refs[ch.geometry]:
				var copy: Dictionary = ch.duplicate(true)
				copy.geometry = r.name
				var off := 1
				var brks: Array = r.get("breaks", [])
				if brks.size() > 0:
					off = brks[brks.size() - 1].offset
					for b in brks:
						if b.break == ch.break:
							off = b.offset
				var shifted := PackedInt32Array()
				for o in ch.offsets:
					shifted.append(o + off - 1)
				copy.offsets = shifted
				channels.append(copy)
		else:
			channels.append(ch)
	return {"name": m.attrs.get("Name", ""), "geometry": root, "channels": channels}


func _resolve_refs(g: Dictionary, refs: Dictionary) -> Dictionary:
	var out: Dictionary = g.duplicate()
	out.children = []
	if g.type == "GeometryReference":
		var tmpl: Dictionary = geometries.get(g.ref, {})
		if not tmpl.is_empty():
			if not refs.has(g.ref):
				refs[g.ref] = []
			refs[g.ref].append(g)
			var inst: Dictionary = tmpl.duplicate(true)
			# The copy sits at the reference's position.
			inst.transform = Transform3D.IDENTITY
			inst.name = g.ref
			# The reference's Model overrides the template's; draw it once, on
			# the copy (so a Beam template keeps its lens instead of a primitive).
			if g.model != "":
				inst.model = g.model
			out.model = ""
			out.children.append(_resolve_refs(inst, refs))
	for c in g.children:
		out.children.append(_resolve_refs(c, refs))
	return out


func _channel(dc: Dictionary) -> Dictionary:
	var a: Dictionary = dc.attrs
	var offs_s: String = a.get("Offset", "None")
	var offsets := PackedInt32Array()
	if offs_s != "None" and offs_s != "":
		for p in offs_s.split(","):
			offsets.append(int(p))
	if offsets.is_empty():
		return {}  # virtual channel, nothing on the wire
	var brk_s: String = a.get("DMXBreak", "1")
	var bytes := offsets.size()
	var functions: Array = []
	var lc_attr := ""
	for lc in dc.children:
		if lc.tag != "LogicalChannel":
			continue
		lc_attr = lc.attrs.get("Attribute", "")
		for cf in lc.children:
			if cf.tag != "ChannelFunction":
				continue
			var fa: Dictionary = cf.attrs
			var sets: Array = []
			for cs in cf.children:
				if cs.tag == "ChannelSet":
					sets.append({
						"dmx_from": _dmx_value(cs.attrs.get("DMXFrom", "0/1"), bytes),
						"slot": int(cs.attrs.get("WheelSlotIndex", "0")),
						"name": cs.attrs.get("Name", ""),
					})
			functions.append({
				"attribute": fa.get("Attribute", lc_attr),
				"name": fa.get("Name", ""),
				"dmx_from": _dmx_value(fa.get("DMXFrom", "0/1"), bytes),
				"physical_from": float(fa.get("PhysicalFrom", "0")),
				"physical_to": float(fa.get("PhysicalTo", "1")),
				"wheel": fa.get("Wheel", ""),
				"sets": sets,
			})
	functions.sort_custom(func(x, y): return x.dmx_from < y.dmx_from)
	# Each function runs up to the next one's start.
	var top := (1 << (8 * bytes)) - 1
	for i in functions.size():
		functions[i]["dmx_to"] = (functions[i + 1].dmx_from - 1) if i + 1 < functions.size() else top
		var sets: Array = functions[i].sets
		for k in sets.size():
			sets[k]["dmx_to"] = (sets[k + 1].dmx_from - 1) if k + 1 < sets.size() else functions[i].dmx_to
	return {
		"geometry": a.get("Geometry", ""),
		"break": 0 if brk_s == "Overwrite" else int(brk_s),
		"offsets": offsets,
		"attribute": lc_attr,
		"default": _dmx_value(a.get("Default", "0/1"), bytes) if a.has("Default") else 0,
		"functions": functions,
	}


## "32768/2" -> value in a channel of `bytes` bytes.
static func _dmx_value(s: String, bytes: int) -> int:
	var parts := s.split("/")
	var v := int(parts[0])
	var n := int(parts[1]) if parts.size() > 1 else 1
	if n < bytes:
		v = v << (8 * (bytes - n))
	elif n > bytes:
		v = v >> (8 * (n - bytes))
	return v


## GDTF "{a,b,c,d}{e,f,g,h}{i,j,k,l}{0,0,0,1}" (rows) -> Transform3D.
static func parse_matrix(s: String) -> Transform3D:
	if s == "":
		return Transform3D.IDENTITY
	var rows: Array = []
	for r in s.replace("}", "").split("{", false):
		var vals := PackedFloat64Array()
		for v in r.split(","):
			vals.append(float(v))
		rows.append(vals)
	if rows.size() < 3 or rows[0].size() < 4:
		return Transform3D.IDENTITY
	var b := Basis(
		Vector3(rows[0][0], rows[1][0], rows[2][0]),
		Vector3(rows[0][1], rows[1][1], rows[2][1]),
		Vector3(rows[0][2], rows[1][2], rows[2][2]))
	return Transform3D(b, Vector3(rows[0][3], rows[1][3], rows[2][3]))


## GDTF colour "x,y,Y" (CIE 1931 xyY, Y 0..100) -> sRGB Color, normalised so
## the brightest component is 1 (filters keep a little of their darkness).
static func cie_to_color(s: String) -> Color:
	var p := s.split(",")
	if p.size() < 2:
		return Color.WHITE
	var x := float(p[0])
	var y := float(p[1])
	var yy := (float(p[2]) if p.size() > 2 else 100.0) / 100.0
	if y <= 0.0001:
		return Color.WHITE
	var X := x * yy / y
	var Z := (1.0 - x - y) * yy / y
	var r := maxf(0.0, 3.2406 * X - 1.5372 * yy - 0.4986 * Z)
	var g := maxf(0.0, -0.9689 * X + 1.8758 * yy + 0.0415 * Z)
	var b := maxf(0.0, 0.0557 * X - 0.2040 * yy + 1.0570 * Z)
	var m := maxf(r, maxf(g, b))
	if m <= 0.0:
		return Color.BLACK
	var c := Color(r / m, g / m, b / m)
	return c.linear_to_srgb()


# ---------------------------------------------------------------- tiny XML DOM

## {tag, attrs, children} tree of the document (root element).
static func _parse_xml(bytes: PackedByteArray) -> Dictionary:
	var p := XMLParser.new()
	if p.open_buffer(bytes) != OK:
		return {}
	var stack: Array = []
	var root := {}
	while p.read() == OK:
		match p.get_node_type():
			XMLParser.NODE_ELEMENT:
				var n := {"tag": p.get_node_name(), "attrs": {}, "children": []}
				for i in p.get_attribute_count():
					n.attrs[p.get_attribute_name(i)] = p.get_attribute_value(i)
				if stack.is_empty():
					root = n
				else:
					stack[-1].children.append(n)
				if not p.is_empty():
					stack.append(n)
			XMLParser.NODE_ELEMENT_END:
				if not stack.is_empty():
					stack.pop_back()
	return root


static func _child(n: Dictionary, tag: String) -> Dictionary:
	if n.is_empty():
		return {}
	if n.tag == tag:
		return n
	for c in n.get("children", []):
		if c.tag == tag:
			return c
	return {}
