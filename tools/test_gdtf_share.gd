extends SceneTree
## Tests for the GDTF Share client with a fake server (no network, no account).
## godot --headless --path . --script res://tools/test_gdtf_share.gd

var _fails := 0
var _n := 0
var share: GdtfShare
var calls: Array = []
var logged_in := false
var expire_next := false
var zip_bytes := PackedByteArray()

const LIST := {"result": true, "list": [
	{"rid": 101, "fixture": "MAC Aura XB", "manufacturer": "Martin", "revision": "v1", "lastModified": 1700000000, "uploader": "Manuf.", "rating": "4.5", "creator": "Martin", "uuid": "a", "filesize": 1234,
		"modes": [{"name": "Standard", "dmxfootprint": 14}, {"name": "Extended", "dmxfootprint": 25}]},
	{"rid": 102, "fixture": "MAC Aura XB", "manufacturer": "Martin", "revision": "v2", "lastModified": 1710000000, "uploader": "Manuf.", "rating": 5, "modes": [{"name": "Standard", "dmxfootprint": "14"}]},
	{"rid": 200, "fixture": "MAC Aura XB", "manufacturer": "Martin", "revision": "fix", "lastModified": 1720000000, "uploader": "User", "rating": "", "modes": []},
	{"rid": 300, "fixture": "Remus Quad-Zoom 610", "manufacturer": "Stairville", "revision": "1", "lastModified": 1, "uploader": "User", "modes": [{"name": "10CH", "dmxfootprint": 10}]},
	{"rid": 400, "fixture": "Sharpy", "manufacturer": "Clay Paky", "uploader": "Manuf.", "modes": []},
	{"nonsense": true},
]}


func check(cond: bool, what: String) -> void:
	_n += 1
	if not cond:
		_fails += 1
		print("FAIL: ", what)


func fake(url: String, method: int, body: String) -> Array:
	calls.append(url.get_file())
	if url.ends_with("/login.php"):
		var v = JSON.parse_string(body)
		if method == HTTPClient.METHOD_POST and v is Dictionary and v.user == "moriz" and v.password == "pw":
			logged_in = true
			return [200, PackedStringArray(["Set-Cookie: PHPSESSID=abc123; path=/; HttpOnly"]), JSON.stringify({"result": true}).to_utf8_buffer()]
		return [200, PackedStringArray(), JSON.stringify({"result": false, "error": "Wrong username or password"}).to_utf8_buffer()]
	if not logged_in or expire_next:
		expire_next = false
		logged_in = false
		return [401, PackedStringArray(), JSON.stringify({"result": false, "error": "not logged in"}).to_utf8_buffer()]
	if url.ends_with("/getList.php"):
		return [200, PackedStringArray(), JSON.stringify(LIST).to_utf8_buffer()]
	if "downloadFile.php?rid=" in url:
		if url.ends_with("rid=999"):
			return [200, PackedStringArray(), JSON.stringify({"result": false, "error": "file not found"}).to_utf8_buffer()]
		return [200, PackedStringArray(), zip_bytes]
	return [404, PackedStringArray(), PackedByteArray()]


func _initialize() -> void:
	_run.call_deferred()


func _backup(p: String) -> PackedByteArray:
	return FileAccess.get_file_as_bytes(p) if FileAccess.file_exists(p) else PackedByteArray([0xFF])


func _restore(p: String, b: PackedByteArray) -> void:
	if b.size() == 1 and b[0] == 0xFF:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(p))
	else:
		var f := FileAccess.open(p, FileAccess.WRITE)
		f.store_buffer(b)


func _run() -> void:
	# ── pure helpers
	var items := GdtfShare.parse_list(LIST)
	check(items.size() == 5, "parse skips junk (%d)" % items.size())
	check(items[0].by_manufacturer and not items[2].by_manufacturer, "uploader label")
	check(items[0].modes[1].channels == 25 and items[1].modes[0].channels == 14, "mode footprints (int + string)")
	check(is_equal_approx(items[0].rating, 4.5) and items[2].rating == 0.0, "rating string/empty")
	check(GdtfShare.parse_list({"result": false, "error": "x"}).is_empty(), "result false -> empty")
	var hits := GdtfShare.search(items, "aura")
	check(hits.size() == 2, "newest revision per uploader kind (%d)" % hits.size())
	check(hits[0].rid == 102 and hits[1].rid == 200, "manufacturer first, newest revision")
	check(GdtfShare.search(items, "quadzoom").size() == 1, "punctuation ignored")
	check(GdtfShare.search(items, "stairville 610").size() == 1, "all words, any order")
	check(GdtfShare.search(items, "martin sharpy").is_empty(), "words must all match")
	check(GdtfShare.search(items, "").size() == 4, "empty query lists all")
	check(GdtfShare.search(items, "", 2).size() == 2, "limit")
	check(GdtfShare.search(items, "")[0].manufacturer == "Clay Paky", "sorted by manufacturer")
	var now := 1_000_000
	check(GdtfShare.cache_state(0, now) == "none", "cache none")
	check(GdtfShare.cache_state(now - 60, now) == "fresh", "cache fresh")
	check(GdtfShare.cache_state(now - 3 * 3600, now) == "stale", "cache stale")
	check(GdtfShare.cache_state(now - 25 * 3600, now) == "expired", "cache expired >24h")
	var ck := GdtfShare.cookies_from(PackedStringArray(["Content-Type: x", "Set-Cookie: PHPSESSID=abc; path=/", "set-cookie: lang=de"]), "old=1; PHPSESSID=zzz")
	check("PHPSESSID=abc" in ck and "lang=de" in ck and "old=1" in ck and not ("zzz" in ck), "cookie jar: " + ck)
	check(GdtfShare.file_name({"manufacturer": "A/B", "fixture": "X: Y", "rid": 7}) == "A_B@X_ Y@r7.gdtf", "safe file name")
	check(LibraryPopover.display_name("/a/Martin@MAC Aura XB@r102.gdtf") == "Martin MAC Aura XB", "display name drops rid")

	# thumbnails from GDTF zips
	check(GdtfShare.thumbnail("res://fixtures/Martin@Rush_MH_1_Profile_Plus.gdtf") != null, "png thumbnail via Thumbnail attr")
	check(GdtfShare.thumbnail("res://fixtures/Cameo@LED_Mini_Quad_PAR_Can_8W.gdtf") == null, "no thumbnail -> null")
	if FileAccess.file_exists("/tmp/gdtf/remus-quad-zoom-610.src.gdtf"):
		check(GdtfShare.thumbnail("/tmp/gdtf/remus-quad-zoom-610.src.gdtf") != null, "svg thumbnail")

	# ── client against the fake server
	var bak_set := _backup(GdtfShare.SETTINGS)
	var bak_cache := _backup(GdtfShare.CACHE)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(GdtfShare.SETTINGS))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(GdtfShare.CACHE))
	zip_bytes = FileAccess.get_file_as_bytes("res://fixtures/Martin@Rush_MH_1_Profile_Plus.gdtf")
	share = GdtfShare.new()
	share.fake = fake
	root.add_child(share)
	check(not share.has_account(), "no account at start")
	await share.refresh(true)
	check(calls.is_empty() and share.items.is_empty(), "no account: no request")

	await share.sign_in("moriz", "wrong")
	check(share.error.begins_with("Login failed") and "Wrong username" in share.error, "bad login error: " + share.error)
	check(not share.has_account() and not FileAccess.file_exists(GdtfShare.SETTINGS), "bad login not saved")

	calls.clear()
	await share.sign_in(" moriz ", "pw")
	check(share.error == "", "login ok: " + share.error)
	check(share.user == "moriz", "user trimmed")
	check(FileAccess.file_exists(GdtfShare.SETTINGS), "settings saved")
	if OS.get_name() in ["Linux", "macOS"]:
		var perm := FileAccess.get_unix_permissions(GdtfShare.SETTINGS)
		check(perm & 63 == 0, "settings owner-only (%o)" % perm)
	check(share.items.size() == 5 and share.fetched_at > 0, "list loaded")
	check(calls == ["login.php", "getList.php"], "calls: %s" % [calls])
	check(FileAccess.file_exists(GdtfShare.CACHE), "list cached")

	calls.clear()
	await share.refresh()
	check(calls.is_empty(), "fresh cache: no refetch")

	# a second client reads the cache and the login (another app start)
	var s2 := GdtfShare.new()
	s2.fake = fake
	root.add_child(s2)
	check(s2.has_account() and s2.items.size() == 5, "cache + settings reload")
	# an old cache: stale is still shown, expired is not
	s2.fetched_at = GdtfShare.now() - 3 * 3600
	check(s2.usable_items().size() == 5, "stale list usable")
	s2.fetched_at = GdtfShare.now() - 25 * 3600
	check(s2.usable_items().is_empty(), "expired list hidden")
	s2.queue_free()

	# session expired on the server -> re-login and retry once
	calls.clear()
	expire_next = true
	var got: Array = []
	share.downloaded.connect(func(p, e): got.clear(); got.append_array([p, e]))
	var it: Dictionary = GdtfShare.search(share.items, "aura")[0]
	DirAccess.remove_absolute(GdtfShare.download_dir().path_join(GdtfShare.file_name(it)))
	await share.download(it)
	check(calls == ["downloadFile.php?rid=102", "login.php", "downloadFile.php?rid=102"], "re-login after 401: %s" % [calls])
	check(got.size() == 2 and got[1] == "" and FileAccess.file_exists(got[0]), "downloaded: %s" % [got])
	check(GdtfShare.local_path(it) == got[0], "local_path finds download")
	check(GdtfShare.thumbnail(got[0]) != null, "downloaded thumbnail")
	var found := false
	for e in LibraryPopover.scan():
		if e.path == got[0]:
			found = e.source == "GDTF Share"
	check(found, "download appears in local library as GDTF Share")
	calls.clear()
	await share.download(it)
	check(calls.is_empty(), "second download uses local file")

	await share.download({"rid": 999, "manufacturer": "X", "fixture": "Y"})
	check(got[1] == "file not found" and share.error == "file not found", "download JSON error: %s" % [got])

	share.log_out()
	check(not share.has_account(), "log out")
	DirAccess.remove_absolute(GdtfShare.download_dir().path_join(GdtfShare.file_name(it)))
	_restore(GdtfShare.SETTINGS, bak_set)
	_restore(GdtfShare.CACHE, bak_cache)
	print("%d checks, %d failed" % [_n, _fails])
	quit(1 if _fails > 0 else 0)
