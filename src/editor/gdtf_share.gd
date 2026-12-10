class_name GdtfShare
extends Node
## GDTF Share (gdtf-share.com) client: login, fixture list, download.
##
## API (https://www.gdtf.eu/gdtf/share_api/share-api/):
##   POST apis/public/login.php   JSON {user, password} -> {result, error?} + session cookie
##   GET  apis/public/getList.php -> {result, list: [{rid, fixture, manufacturer,
##        revision, creationDate, lastModified, uploader ("Manuf."|"User"), rating,
##        version, creator, uuid, filesize, modes: [{name, dmxfootprint}]}]}
##   GET  apis/public/downloadFile.php?rid=N -> the .gdtf file (JSON on error)
## The session expires after two hours without use.
##
## Terms we follow: each installation logs in with its own account (stored in
## user://, never in a .pultvis or the repo); the list is cached and refreshed
## about every two hours and never used when older than 24 hours; results show
## whether the manufacturer or a user uploaded the file; the UI credits
## "Powered by GDTF". Downloaded types go into user://library/gdtf-share/ and
## stay there (the user imported them).

signal list_changed            # list, status or error changed
signal downloaded(path: String, error: String)

const API := "https://gdtf-share.com/apis/public"
const SETTINGS := "user://gdtf_share.json"
const CACHE := "user://cache/gdtf-share-list.json"
const REFRESH := 2 * 3600      # refresh the list after this many seconds
const MAX_AGE := 24 * 3600     # never use a list older than this
const SESSION := 2 * 3600 - 60 # re-login before the server forgets us

var user := ""
var password := ""
var items: Array = []          # parsed list (see parse_list)
var fetched_at := 0
var busy := ""                 # "", "login", "list", "download"
var error := ""
var downloading := -1          # rid being downloaded

var _http: HTTPRequest
var _cookie := ""
var _last_used := 0
## Test hook: when set, called as fake(url, method, body) -> [code, headers, bytes]
## instead of the network.
var fake: Callable = Callable()


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.timeout = 60
	_http.use_threads = true
	add_child(_http)
	load_settings()
	_load_cache()


# ── settings ─────────────────────────────────────────────────────────────

func load_settings() -> void:
	var f := FileAccess.open(SETTINGS, FileAccess.READ)
	if f == null:
		return
	var d = JSON.parse_string(f.get_as_text())
	if d is Dictionary:
		user = str(d.get("user", ""))
		password = str(d.get("password", ""))


func save_settings() -> void:
	var f := FileAccess.open(SETTINGS, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify({"user": user, "password": password}))
	f.close()
	# Owner-only on macOS/Linux (no-op on Windows).
	FileAccess.set_unix_permissions(SETTINGS, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)


func has_account() -> bool:
	return user != "" and password != ""


func log_out() -> void:
	user = ""
	password = ""
	_cookie = ""
	save_settings()
	list_changed.emit()


# ── pure helpers (tested in tools/test_gdtf_share.gd) ────────────────────

static func parse_list(v) -> Array:
	var out: Array = []
	if not (v is Dictionary) or not v.get("result", false):
		return out
	for i in v.get("list", []):
		if not (i is Dictionary) or not i.has("rid"):
			continue
		var modes: Array = []
		for m in i.get("modes", []):
			if m is Dictionary:
				modes.append({"name": str(m.get("name", "")), "channels": int(str(m.get("dmxfootprint", 0)))})
		var up := str(i.get("uploader", ""))
		out.append({
			"rid": int(i.rid),
			"fixture": str(i.get("fixture", "")),
			"manufacturer": str(i.get("manufacturer", "")),
			"revision": str(i.get("revision", "")),
			"modified": int(str(i.get("lastModified", 0))),
			"uploader": up,
			"by_manufacturer": up.to_lower().begins_with("manuf"),
			"creator": str(i.get("creator", "")),
			"rating": float(str(i.get("rating", 0))),
			"filesize": int(str(i.get("filesize", 0))),
			"modes": modes,
		})
	return out


static func compact(s: String) -> String:
	var o := ""
	for c in s.to_lower():
		if (c >= "a" and c <= "z") or (c >= "0" and c <= "9") or c.unicode_at(0) > 127:
			o += c
	return o


## Every word must appear in "manufacturer fixture" (spaces and punctuation
## ignored). Manufacturer uploads first, then newest revision; only the newest
## revision of each manufacturer/fixture pair.
static func search(list: Array, query: String, limit := 200) -> Array:
	var words: Array = []
	for w in query.split(" ", false):
		var c := compact(w)
		if c != "":
			words.append(c)
	var best := {}
	for it in list:
		var hay := compact(it.manufacturer + it.fixture)
		var ok := true
		for w in words:
			if not (w in hay):
				ok = false
				break
		if not ok:
			continue
		var key := compact(it.manufacturer) + "/" + compact(it.fixture) + "/" + ("m" if it.by_manufacturer else "u")
		if not best.has(key) or it.modified > best[key].modified:
			best[key] = it
	var out: Array = best.values()
	out.sort_custom(func(a, b):
		if a.manufacturer.to_lower() != b.manufacturer.to_lower():
			return a.manufacturer.naturalnocasecmp_to(b.manufacturer) < 0
		if a.fixture.to_lower() != b.fixture.to_lower():
			return a.fixture.naturalnocasecmp_to(b.fixture) < 0
		return a.by_manufacturer and not b.by_manufacturer)
	return out.slice(0, limit) if limit > 0 else out


## "fresh" (< 2 h), "stale" (usable, refresh due), "expired" (> 24 h) or "none".
static func cache_state(fetched: int, now: int) -> String:
	if fetched <= 0:
		return "none"
	var age := now - fetched
	if age < REFRESH:
		return "fresh"
	if age < MAX_AGE:
		return "stale"
	return "expired"


## Session cookie ("name=value; …") from Set-Cookie response headers.
static func cookies_from(headers: PackedStringArray, old := "") -> String:
	var jar := {}
	for c in old.split(";", false):
		var kv := c.strip_edges().split("=", true, 1)
		if kv.size() == 2:
			jar[kv[0]] = kv[1]
	for h in headers:
		if h.to_lower().begins_with("set-cookie:"):
			var first := h.substr(11).strip_edges().split(";")[0]
			var kv := first.split("=", true, 1)
			if kv.size() == 2:
				jar[kv[0].strip_edges()] = kv[1].strip_edges()
	var parts: Array = []
	for k in jar:
		parts.append("%s=%s" % [k, jar[k]])
	return "; ".join(parts)


static func file_name(it: Dictionary) -> String:
	var s := "%s@%s" % [it.manufacturer, it.fixture]
	for bad in ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]:
		s = s.replace(bad, "_")
	return "%s@r%d.gdtf" % [s, it.rid]


static func download_dir() -> String:
	return ProjectSettings.globalize_path("user://library/gdtf-share")


## Local path if this revision was downloaded before, else "".
static func local_path(it: Dictionary) -> String:
	var p := download_dir().path_join(file_name(it))
	return p if FileAccess.file_exists(p) else ""


# ── cache ────────────────────────────────────────────────────────────────

func _load_cache() -> void:
	var f := FileAccess.open(CACHE, FileAccess.READ)
	if f == null:
		return
	var d = JSON.parse_string(f.get_as_text())
	if d is Dictionary:
		fetched_at = int(d.get("fetched_at", 0))
		items = parse_list({"result": true, "list": d.get("list", [])})
	if cache_state(fetched_at, now()) == "expired":
		items = []


func _save_cache(raw_list: Array) -> void:
	DirAccess.make_dir_recursive_absolute("user://cache")
	var f := FileAccess.open(CACHE, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify({"fetched_at": fetched_at, "list": raw_list}))


static func now() -> int:
	return int(Time.get_unix_time_from_system())


## The list to show: empty when the cache is older than 24 hours.
func usable_items() -> Array:
	return items if cache_state(fetched_at, now()) in ["fresh", "stale"] else []


# ── network ──────────────────────────────────────────────────────────────

func _request(url: String, method := HTTPClient.METHOD_GET, body := "") -> Array:
	if fake.is_valid():
		var r: Array = fake.call(url, method, body)
		await get_tree().process_frame
		return r
	var headers := PackedStringArray(["User-Agent: PultVis"])
	if _cookie != "":
		headers.append("Cookie: " + _cookie)
	if body != "":
		headers.append("Content-Type: application/json")
	var err := _http.request(url, headers, method, body)
	if err != OK:
		return [0, PackedStringArray(), PackedByteArray(), "request failed (%d)" % err]
	var res: Array = await _http.request_completed
	# res = [result, code, headers, body]
	if res[0] != HTTPRequest.RESULT_SUCCESS:
		return [0, PackedStringArray(), PackedByteArray(), "offline (cannot reach gdtf-share.com)"]
	return [res[1], res[2], res[3]]


static func _json_error(bytes: PackedByteArray, fallback: String) -> String:
	var v = JSON.parse_string(bytes.get_string_from_utf8())
	if v is Dictionary and v.has("error"):
		return str(v.error)
	return fallback


func _login() -> String:
	if not has_account():
		return "Log in with your GDTF Share account."
	var r := await _request(API + "/login.php", HTTPClient.METHOD_POST,
		JSON.stringify({"user": user, "password": password}))
	if r.size() > 3:
		return r[3]
	_cookie = cookies_from(r[1], "")
	var v = JSON.parse_string((r[2] as PackedByteArray).get_string_from_utf8())
	if r[0] != 200 or not (v is Dictionary) or not v.get("result", false):
		_cookie = ""
		return "Login failed: " + (str(v.get("error", "")) if v is Dictionary and v.has("error") else "HTTP %d" % r[0])
	_last_used = now()
	return ""


## GET with the session, logging in when needed; retries once after 401.
func _share_get(url: String) -> Array:
	for attempt in 2:
		if attempt == 1 or _cookie == "" or now() - _last_used > SESSION:
			var e := await _login()
			if e != "":
				return [0, PackedStringArray(), PackedByteArray(), e]
		var r := await _request(url)
		if r.size() > 3:
			return r
		if r[0] == 401 or r[0] == 403:
			_cookie = ""
			continue
		_cookie = cookies_from(r[1], _cookie)
		_last_used = now()
		return r
	return [0, PackedStringArray(), PackedByteArray(), "not authorised"]


## Log in with new credentials and fetch the list. Saves them only on success.
func sign_in(u: String, p: String) -> void:
	var ou := user
	var op := password
	user = u.strip_edges()
	password = p
	_cookie = ""
	busy = "login"
	error = ""
	list_changed.emit()
	var e := await _login()
	busy = ""
	if e != "":
		user = ou
		password = op
		error = e
		list_changed.emit()
		return
	save_settings()
	await refresh(true)


## Fetch the list unless the cache is fresh (or force).
func refresh(force := false) -> void:
	if busy != "":
		return
	if not force and cache_state(fetched_at, now()) == "fresh":
		return
	if not has_account():
		error = ""
		list_changed.emit()
		return
	busy = "list"
	error = ""
	list_changed.emit()
	var r := await _share_get(API + "/getList.php")
	busy = ""
	if r.size() > 3:
		error = r[3]
	elif r[0] != 200:
		error = _json_error(r[2], "HTTP %d" % r[0])
	else:
		var v = JSON.parse_string((r[2] as PackedByteArray).get_string_from_utf8())
		if not (v is Dictionary) or not v.get("result", false):
			error = str(v.get("error", "bad list")) if v is Dictionary else "bad list"
		else:
			fetched_at = now()
			items = parse_list(v)
			_save_cache(v.get("list", []))
	if cache_state(fetched_at, now()) == "expired":
		items = []
	list_changed.emit()


## Download one revision into user://library/gdtf-share/. Emits downloaded().
func download(it: Dictionary) -> void:
	var have := local_path(it)
	if have != "":
		downloaded.emit(have, "")
		return
	if busy != "":
		return
	busy = "download"
	downloading = it.rid
	error = ""
	list_changed.emit()
	var r := await _share_get(API + "/downloadFile.php?rid=%d" % it.rid)
	busy = ""
	downloading = -1
	var e := ""
	var bytes: PackedByteArray = r[2] if r.size() > 2 else PackedByteArray()
	if r.size() > 3:
		e = r[3]
	elif r[0] != 200:
		e = _json_error(bytes, "HTTP %d" % r[0])
	elif bytes.size() < 4 or bytes[0] != 0x50 or bytes[1] != 0x4B:  # not a zip: JSON error
		e = _json_error(bytes, "download failed")
	var path := ""
	if e == "":
		DirAccess.make_dir_recursive_absolute(download_dir())
		path = download_dir().path_join(file_name(it))
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f == null:
			e = "cannot write " + path
			path = ""
		else:
			f.store_buffer(bytes)
			f.close()
	error = e
	list_changed.emit()
	downloaded.emit(path, e)


# ── thumbnails ───────────────────────────────────────────────────────────

static var _thumbs := {}

## The fixture picture inside a .gdtf (FixtureType Thumbnail="…" → .png/.jpg/.svg
## at the zip root), or null.
static func thumbnail(path: String) -> Texture2D:
	var key := path + ":" + str(FileAccess.get_modified_time(path))
	if _thumbs.has(key):
		return _thumbs[key]
	var tex: Texture2D = null
	var z := ZIPReader.new()
	if z.open(path) == OK:
		var files := z.get_files()
		var name := ""
		if files.has("description.xml"):
			var xml := z.read_file("description.xml").slice(0, 8192).get_string_from_utf8()
			var re := RegEx.create_from_string("Thumbnail=\"([^\"]*)\"")
			var m := re.search(xml)
			if m:
				name = m.get_string(1)
		var cands: Array = []
		if name != "":
			cands += [name + ".png", name + ".jpg", name + ".jpeg", name + ".svg"]
		cands += ["thumbnail.png", "thumbnail.jpg", "thumbnail.svg"]
		for c in cands:
			if files.has(c):
				var img := Image.new()
				var data := z.read_file(c)
				var ext: String = c.get_extension().to_lower()
				var ok := ERR_FILE_UNRECOGNIZED
				if ext == "png":
					ok = img.load_png_from_buffer(data)
				elif ext == "svg":
					ok = img.load_svg_from_buffer(data, 2.0)
				else:
					ok = img.load_jpg_from_buffer(data)
				if ok == OK and img.get_width() > 0:
					var s := 64.0 / maxf(img.get_width(), img.get_height())
					if s < 1.0:
						img.resize(maxi(1, int(img.get_width() * s)), maxi(1, int(img.get_height() * s)), Image.INTERPOLATE_BILINEAR)
					tex = ImageTexture.create_from_image(img)
					break
		z.close()
	_thumbs[key] = tex
	return tex
