class_name Rig
extends RefCounted
## The document: fixtures and scene objects, with undo/redo, patch helpers
## and .pultvis save/load. Pure data (no nodes), so it can be tested headless.
##
## Item (Dictionary):
##   uid: int (unique in this rig, never reused)
##   kind: "fixture" | "plane" | "box" | "haze" | "truss"
##   name: String, pos: [x, y, z] metres, rot: [x, y, z] degrees
##   fixture: id (int), gdtf (path), type (display name), mode, channels (int),
##            universe (int, 1-based), address (int, 1-based)
##   plane: size [w, d]; box: size [w, h, d]; haze: size [w, h, d], density, variation
##   truss: style (F34/F44/F33/F32), piece (straight/corner/tower), length (see Truss)

signal changed

const FORMAT := 1
const UNDO_LIMIT := 200

var items: Array = []
var _next_uid := 1
var _undo: Array = []
var _redo: Array = []
var path := ""          ## file it was loaded from / saved to
var dirty := false


# ---------------------------------------------------------------- queries

func get_item(uid: int) -> Dictionary:
	for it in items:
		if it.uid == uid:
			return it
	return {}


func fixtures() -> Array:
	return items.filter(func(it): return it.kind == "fixture")


func objects() -> Array:
	return items.filter(func(it): return it.kind != "fixture")


func next_free_id(start := 101) -> int:
	var used := {}
	for it in fixtures():
		used[int(it.id)] = true
	var i := start
	while used.has(i):
		i += 1
	return i


## First address >= `after` in `universe` where `channels` channels fit
## without overlapping another fixture. 0 if the universe is full.
func next_free_address(universe: int, channels: int, after := 1, ignore: Array = []) -> int:
	var spans: Array = []
	for it in fixtures():
		if int(it.universe) == universe and not (it.uid in ignore):
			spans.append([int(it.address), int(it.address) + maxi(int(it.channels), 1) - 1])
	var a := maxi(after, 1)
	var moved := true
	while moved:
		moved = false
		for s in spans:
			if a <= s[1] and a + channels - 1 >= s[0]:
				a = s[1] + 1
				moved = true
	return a if a + channels - 1 <= 512 else 0


## [universe, address] for `channels` channels: the first free gap from
## `after` in `universe`, else the next universe that has room.
func next_free_patch(universe: int, channels: int, after := 1) -> Array:
	var u := universe
	var a := next_free_address(u, channels, after)
	while a == 0 and u < universe + 64 and channels <= 512:
		u += 1
		a = next_free_address(u, channels)
	return [u, a] if a > 0 else [universe, 1]


## uid -> reason for every fixture whose channels overlap another's, run past
## 512 or share an ID.
func conflicts() -> Dictionary:
	var out := {}
	var fx := fixtures()
	var ids := {}
	for it in fx:
		var last := int(it.address) + maxi(int(it.channels), 1) - 1
		if int(it.address) < 1 or last > 512:
			out[it.uid] = "address out of range"
		if ids.has(int(it.id)):
			out[it.uid] = "duplicate ID %d" % it.id
			out[ids[int(it.id)]] = "duplicate ID %d" % it.id
		ids[int(it.id)] = it.uid
	for i in fx.size():
		var a: Dictionary = fx[i]
		var a0 := int(a.address)
		var a1 := a0 + maxi(int(a.channels), 1) - 1
		for j in range(i + 1, fx.size()):
			var b: Dictionary = fx[j]
			if int(b.universe) != int(a.universe):
				continue
			var b0 := int(b.address)
			var b1 := b0 + maxi(int(b.channels), 1) - 1
			if a0 <= b1 and b0 <= a1:
				out[a.uid] = "overlaps %d" % b.id
				out[b.uid] = "overlaps %d" % a.id
	return out


# ---------------------------------------------------------------- edits
# Every public edit records one undo step. Group several with begin()/end().

var _batch := 0

func begin() -> void:
	if _batch == 0:
		_push_undo()
	_batch += 1


func end() -> void:
	_batch = maxi(_batch - 1, 0)
	if _batch == 0:
		_changed()


func add(item: Dictionary) -> int:
	begin()
	var it := _normalize(item.duplicate(true))
	it.uid = _next_uid
	_next_uid += 1
	items.append(it)
	end()
	return it.uid


## Fixture from a type: fills id/address with the next free ones when not given.
func add_fixture(gdtf: String, type_name: String, mode: String, channels: int, pos: Vector3, fields := {}) -> int:
	var u := int(fields.get("universe", 1))
	var item := {"kind": "fixture", "gdtf": gdtf, "type": type_name, "mode": mode, "channels": channels,
		"universe": u, "pos": [pos.x, pos.y, pos.z], "rot": [0.0, 0.0, 0.0]}
	item.merge(fields, true)
	if not item.has("id"):
		item.id = next_free_id()
	if not item.has("address"):
		var ua := next_free_patch(u, channels)
		item.universe = ua[0]
		item.address = ua[1]
	if not item.has("name"):
		item.name = "%s %d" % [type_name, item.id]
	return add(item)


func remove(uids: Array) -> void:
	if uids.is_empty():
		return
	begin()
	items = items.filter(func(it): return not (it.uid in uids))
	end()


## Merges `fields` into the item.
func update(uid: int, fields: Dictionary) -> void:
	var it := get_item(uid)
	if it.is_empty():
		return
	var after := it.duplicate(true)
	for k in fields:
		after[k] = fields[k]
	_normalize(after)
	if after == it:
		return  # nothing changes: no undo step (a field re-applied on focus loss)
	begin()
	for k in after:
		it[k] = after[k]
	end()
	if _batch > 0:
		changed.emit()  # live edits inside a batch (gizmo drags) still redraw


## Copies of the items, shifted by `offset`, with new IDs and addresses (the
## next free ones, in the same universe). Returns the new uids.
func duplicate_items(uids: Array, offset := Vector3.ZERO) -> Array:
	var out: Array = []
	begin()
	for uid in uids:
		var src := get_item(uid)
		if src.is_empty():
			continue
		var it: Dictionary = src.duplicate(true)
		it.erase("uid")
		var p: Array = it.pos
		it.pos = [p[0] + offset.x, p[1] + offset.y, p[2] + offset.z]
		if it.kind == "fixture":
			it.id = next_free_id(int(src.id))
			var ua := next_free_patch(int(it.universe), int(it.channels), int(src.address))
			it.universe = ua[0]
			it.address = ua[1]
			it.name = _bump_name(String(src.name), int(src.id), int(it.id))
		out.append(add(it))
	end()
	return out


## Line / grid / circle copies. `opts`:
##   pattern "line" | "grid" | "circle", copies (per selected item, line/circle),
##   step Vector3 (line), cols/rows + step (grid, x along step.x, z along step.z),
##   radius + arc_deg (circle, around the selection centre), rot_step Vector3 (deg per copy).
func array_items(uids: Array, opts: Dictionary) -> Array:
	var out: Array = []
	var pattern: String = opts.get("pattern", "line")
	var step: Vector3 = opts.get("step", Vector3(1, 0, 0))
	var rot_step: Vector3 = opts.get("rot_step", Vector3.ZERO)
	var offsets: Array = []  # [Vector3 offset, Vector3 rotation add]
	match pattern:
		"grid":
			var cols := maxi(int(opts.get("cols", 2)), 1)
			var rows := maxi(int(opts.get("rows", 2)), 1)
			for r in rows:
				for c in cols:
					if r == 0 and c == 0:
						continue
					offsets.append([Vector3(step.x * c, 0, step.z * r), Vector3.ZERO])
		"circle":
			var n := maxi(int(opts.get("copies", 4)), 1)
			var radius := float(opts.get("radius", 3.0))
			var arc := float(opts.get("arc_deg", 360.0))
			# The original sits at angle 0, the centre is `radius` behind it (-z).
			var div := float(n + 1) if is_equal_approx(arc, 360.0) else float(n)
			for i in range(1, n + 1):
				var a := deg_to_rad(arc * float(i) / div)
				var off := Vector3(radius * sin(a), 0, radius * cos(a) - radius)
				offsets.append([off, Vector3(0, rad_to_deg(a), 0)])
		_:
			var n := maxi(int(opts.get("copies", 1)), 1)
			for i in range(1, n + 1):
				offsets.append([step * i, rot_step * i])
	begin()
	for o in offsets:
		var new_uids := duplicate_items(uids, o[0])
		for nu in new_uids:
			var it := get_item(nu)
			var r: Array = it.rot
			var add_r: Vector3 = o[1]
			it.rot = [r[0] + add_r.x, r[1] + add_r.y, r[2] + add_r.z]
		out.append_array(new_uids)
	end()
	return out


func _bump_name(n: String, old_id: int, new_id: int) -> String:
	var s := str(old_id)
	if n.ends_with(" " + s):
		return n.substr(0, n.length() - s.length()) + str(new_id)
	return n


func _normalize(it: Dictionary) -> Dictionary:
	if not it.has("kind"):
		it.kind = "box"
	for k in ["pos", "rot"]:
		var v = it.get(k, [0.0, 0.0, 0.0])
		if v is Vector3:
			v = [v.x, v.y, v.z]
		it[k] = [float(v[0]), float(v[1]), float(v[2])]
	match it.kind:
		"fixture":
			it.id = int(it.get("id", 101))
			it.universe = clampi(int(it.get("universe", 1)), 1, 63999)
			it.address = clampi(int(it.get("address", 1)), 1, 512)
			it.channels = maxi(int(it.get("channels", 1)), 1)
			it.mode = String(it.get("mode", ""))
			it.gdtf = String(it.get("gdtf", ""))
			it.type = String(it.get("type", it.gdtf.get_file().get_basename()))
			it.name = String(it.get("name", "%s %d" % [it.type, it.id]))
		"plane":
			var s = it.get("size", [10.0, 10.0])
			it.size = [maxf(float(s[0]), 0.05), maxf(float(s[1]), 0.05)]
			it.name = String(it.get("name", "Plane"))
		"box", "haze":
			var s = it.get("size", [1.0, 1.0, 1.0])
			it.size = [maxf(float(s[0]), 0.05), maxf(float(s[1]), 0.05), maxf(float(s[2]), 0.05)]
			it.name = String(it.get("name", "Haze box" if it.kind == "haze" else "Box"))
			if it.kind == "haze":
				it.density = clampf(float(it.get("density", 0.5)), 0.0, 1.0)
				it.variation = clampf(float(it.get("variation", 0.7)), 0.0, 1.0)
		"truss":
			it.style = String(it.get("style", "F34"))
			if not Truss.STYLES.has(it.style):
				it.style = "F34"
			it.piece = String(it.get("piece", "straight"))
			if not (it.piece in Truss.PIECES):
				it.piece = "straight"
			it.length = clampf(float(it.get("length", 3.0)), 0.1, 100.0)
			it.erase("size")
			it.name = String(it.get("name", "Tower" if it.piece == "tower" else ("Corner" if it.piece == "corner" else "Truss")))
	return it


## Truss items.
func trusses() -> Array:
	return items.filter(func(it): return it.kind == "truss")


## Moves fixtures so they hang under a truss bottom chord: under `onto` (a truss
## uid, spread evenly along it in the given order) or, when onto is 0, under the
## nearest chord to each fixture. `top` = uid -> distance from the fixture origin
## up to its clamp point (metres; 0 when unknown). Returns how many moved.
func hang_on_truss(uids: Array, onto := 0, top := {}) -> int:
	var fx: Array = uids.map(func(u): return get_item(u)).filter(func(it): return not it.is_empty() and it.kind == "fixture")
	if fx.is_empty():
		return 0
	var moved := 0
	begin()
	if onto != 0 and get_item(onto).get("kind") == "truss":
		var lines := Truss.hang_lines(get_item(onto))
		if not lines.is_empty():
			# chord nearest to the fixtures' average position (front / back chord)
			var avg := Vector3.ZERO
			for it in fx:
				avg += Vector3(it.pos[0], it.pos[1], it.pos[2])
			avg /= fx.size()
			var line: Array = lines[0]
			for l in lines:
				if Geometry3D.get_closest_point_to_segment(avg, l[0], l[1]).distance_to(avg) < Geometry3D.get_closest_point_to_segment(avg, line[0], line[1]).distance_to(avg):
					line = l
			var a: Vector3 = line[0]
			var b: Vector3 = line[1]
			# keep the current left-to-right order along the truss
			var dir := (b - a).normalized()
			fx.sort_custom(func(p, q): return Vector3(p.pos[0], p.pos[1], p.pos[2]).dot(dir) < Vector3(q.pos[0], q.pos[1], q.pos[2]).dot(dir))
			var n := fx.size()
			for i in n:
				var q := a.lerp(b, (float(i) + 0.5) / n)
				_hang(fx[i], q, top)
				moved += 1
	else:
		var tr := trusses()
		for it in fx:
			var hp := Truss.nearest_hang_point(tr, Vector3(it.pos[0], it.pos[1], it.pos[2]))
			if hp.is_empty():
				continue
			_hang(it, hp.point, top)
			moved += 1
	end()
	return moved


func _hang(it: Dictionary, clamp_point: Vector3, top: Dictionary) -> void:
	var off := float(top.get(it.uid, 0.0))
	update(it.uid, {"pos": [clamp_point.x, clamp_point.y - off, clamp_point.z], "rot": [0.0, it.rot[1], 0.0]})


# ---------------------------------------------------------------- undo

func _snapshot() -> Dictionary:
	return {"items": items.duplicate(true), "next": _next_uid}


func _push_undo() -> void:
	_undo.append(_snapshot())
	if _undo.size() > UNDO_LIMIT:
		_undo.pop_front()
	_redo.clear()


func can_undo() -> bool:
	return not _undo.is_empty()


func can_redo() -> bool:
	return not _redo.is_empty()


func undo() -> void:
	# Not while an edit is open (a gizmo drag): its batch would end on the wrong state.
	if _undo.is_empty() or _batch > 0:
		return
	_redo.append(_snapshot())
	_restore(_undo.pop_back())


func redo() -> void:
	if _redo.is_empty() or _batch > 0:
		return
	_undo.append(_snapshot())
	_restore(_redo.pop_back())


func _restore(s: Dictionary) -> void:
	items = s.items.duplicate(true)
	_next_uid = s.next
	_changed()


func _changed() -> void:
	dirty = true
	changed.emit()


## Replaces everything (new / load): no undo step, clears history.
func reset(new_items: Array = []) -> void:
	items = []
	_next_uid = 1
	for it in new_items:
		var n := _normalize(it.duplicate(true))
		n.uid = _next_uid
		_next_uid += 1
		items.append(n)
	_undo.clear()
	_redo.clear()
	dirty = false
	changed.emit()


# ---------------------------------------------------------------- files

## .pultvis = zip with rig.json and gdtf/<file>.gdtf (shows are self-contained).
func save(file: String) -> Error:
	var zp := ZIPPacker.new()
	var err := zp.open(file)
	if err != OK:
		return err
	var out_items: Array = []
	var packed := {}   # source path -> inner name
	var inner_used := {}
	for it in items:
		var c: Dictionary = it.duplicate(true)
		c.erase("uid")
		if c.kind == "fixture" and c.gdtf != "":
			var src: String = c.gdtf
			if packed.has(src):
				c.gdtf = packed[src]
			elif FileAccess.file_exists(src):
				# Two different files with the same name (bundled and Pult library)
				# get "name (2).gdtf" so neither overwrites the other.
				var base := src.get_file().get_basename()
				var inner := "gdtf/%s.gdtf" % base
				var k := 2
				while inner_used.has(inner):
					inner = "gdtf/%s (%d).gdtf" % [base, k]
					k += 1
				zp.start_file(inner)
				zp.write_file(FileAccess.get_file_as_bytes(src))
				zp.close_file()
				packed[src] = inner
				inner_used[inner] = true
				c.gdtf = inner
			# else: missing file, keep its path so it can be found again later.
		out_items.append(c)
	zp.start_file("rig.json")
	zp.write_file(JSON.stringify({"format": FORMAT, "app": "Pult Vis", "items": out_items}, "\t").to_utf8_buffer())
	zp.close_file()
	zp.close()
	path = file
	dirty = false
	return OK


## Loads a .pultvis; GDTFs are unpacked to user://shows/<name>/.
func load_file(file: String) -> Error:
	var zr := ZIPReader.new()
	var err := zr.open(file)
	if err != OK:
		return err
	var data = JSON.parse_string(zr.read_file("rig.json").get_string_from_utf8())
	if typeof(data) != TYPE_DICTIONARY:
		zr.close()
		return ERR_PARSE_ERROR
	var dir := ProjectSettings.globalize_path("user://shows").path_join(file.get_file().get_basename())
	DirAccess.make_dir_recursive_absolute(dir.path_join("gdtf"))
	for f in zr.get_files():
		if f.begins_with("gdtf/") and f.ends_with(".gdtf"):
			var fa := FileAccess.open(dir.path_join(f), FileAccess.WRITE)
			if fa:
				fa.store_buffer(zr.read_file(f))
				fa.close()
	zr.close()
	var list: Array = data.get("items", [])
	for it in list:
		if it.get("kind") == "fixture" and String(it.get("gdtf", "")).begins_with("gdtf/"):
			it.gdtf = dir.path_join(it.gdtf)
	reset(list)
	path = file
	return OK


## The try-it patch.json: fixtures (gdtf = part of a file name, resolved with
## `resolve(key) -> {path, type, modes: PackedStringArray, channels: Callable(mode)}`) and objects.
func import_patch_json(text: String, resolve: Callable) -> PackedStringArray:
	var errors: PackedStringArray = []
	var data = JSON.parse_string(text)
	if typeof(data) != TYPE_DICTIONARY:
		return ["patch.json is not valid JSON"]
	var list: Array = []
	for o in data.get("objects", []):
		var kind := String(o.get("type", "box"))
		var it := {"kind": kind, "pos": o.get("pos", [0, 0, 0]), "rot": o.get("rot", [0, 0, 0]), "size": o.get("size", [1, 1, 1])}
		if kind == "haze":
			it.density = o.get("density", 0.5)
			it.variation = o.get("variation", 0.7)
		if kind == "truss":
			for k in ["style", "piece", "length"]:
				if o.has(k):
					it[k] = o[k]
		if o.has("name"):
			it.name = o.name
		list.append(it)
	var next_id := 101
	for f in data.get("fixtures", []):
		var r: Dictionary = resolve.call(String(f.get("gdtf", "")))
		if r.is_empty():
			errors.append("%s: no .gdtf matching \"%s\"" % [f.get("name", "?"), f.get("gdtf", "")])
			continue
		var mode := String(f.get("mode", ""))
		if not (mode in r.modes):
			mode = r.modes[0] if r.modes.size() > 0 else ""
		var it := {"kind": "fixture", "gdtf": r.path, "type": r.type, "mode": mode, "channels": r.channels.call(mode),
			"universe": f.get("universe", 1), "address": f.get("address", 1), "pos": f.get("pos", [0, 6, 0]),
			"rot": f.get("rot", [0, 0, 0]), "id": f.get("id", next_id), "name": f.get("name", r.type)}
		next_id = int(it.id) + 1
		list.append(it)
	reset(list)
	return errors
