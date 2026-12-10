extends SceneTree
## Screenshots of the + Add pop-over with GDTF Share (fake list, no network).
## xvfb-run -a -s "-screen 0 1600x1000x24" godot --path . --resolution 1600x1000 --script res://tools/share_shot.gd -- <out dir>
var ed
var lib
var n := 0
var out := "/tmp/share"
var stage := 0
var made: Array = []

const FAKE := [
	["Martin", "MAC Aura XB", "Manuf.", [["Standard", 14], ["Extended", 25]]],
	["Martin", "MAC Viper AirFX", "Manuf.", [["Standard", 25], ["Extended", 33]]],
	["Martin", "Rush MH 1 Profile Plus", "User", [["Standard", 17]]],
	["Clay Paky", "Alpha Beam 700", "Manuf.", [["Standard", 16], ["Vector", 22]]],
	["Clay Paky", "Sharpy", "Manuf.", [["Standard", 16]]],
	["Stairville", "Remus Quad-Zoom 610", "User", [["5CH", 5], ["10CH", 10]]],
	["Robe", "MegaPointe", "Manuf.", [["Mode 1", 34], ["Mode 2", 39]]],
	["Robe", "Spiider", "Manuf.", [["Mode 1", 22], ["Mode 2", 49], ["Mode 3", 71]]],
	["Ayrton", "Diablo", "Manuf.", [["Standard", 37], ["Extended", 47]]],
	["GLP", "impression X4 Bar 20", "Manuf.", [["Single", 13], ["Pixel", 84]]],
	["Chauvet Professional", "Rogue R2X Wash", "User", [["15CH", 15], ["21CH", 21]]],
	["Showtec", "Sunstrip Active MKII", "User", [["10CH", 10]]],
]
# downloaded ones get a real GDTF so their thumbnail shows
const LOCAL := {"Alpha Beam 700": "/tmp/gdtf/alpha-beam-700.src.gdtf", "Rush MH 1 Profile Plus": "res://fixtures/Martin@Rush_MH_1_Profile_Plus.gdtf", "Remus Quad-Zoom 610": "/tmp/gdtf/remus-quad-zoom-610.src.gdtf"}

func _initialize() -> void:
	var a := OS.get_cmdline_user_args()
	if a.size() > 0: out = a[0]
	_go.call_deferred()

func _go() -> void:
	DirAccess.make_dir_recursive_absolute(out)
	ed = load("res://main.tscn").instantiate()
	root.add_child(ed)
	process_frame.connect(_frame)

func shot(name: String) -> void:
	root.get_viewport().get_texture().get_image().save_png(out.path_join(name + ".png"))
	print("shot ", name)

func _fake_list() -> Dictionary:
	var l: Array = []
	var rid := 1000
	for f in FAKE:
		rid += 1
		var modes: Array = []
		for m in f[3]:
			modes.append({"name": m[0], "dmxfootprint": m[1]})
		l.append({"rid": rid, "manufacturer": f[0], "fixture": f[1], "uploader": f[2], "revision": "Rev %d" % (rid % 4 + 1), "lastModified": 1700000000 + rid, "modes": modes})
	return {"result": true, "list": l}

func _frame() -> void:
	n += 1
	if n < 30 or n % 15 != 0:
		return
	lib = ed._library
	var sh: GdtfShare = lib._share
	match stage:
		0:
			sh.user = ""
			sh.password = ""
			ed.toggle_library()
			lib._source = "share"
			lib._src_bar.get_child(1).button_pressed = true
			lib._rebuild()
		1:
			shot("share-1-login")
			sh.user = "moriz"
			sh.password = "x"   # in memory only, never saved
			sh.items = GdtfShare.parse_list(_fake_list())
			sh.fetched_at = GdtfShare.now() - 37 * 60
			for it in sh.items:
				if LOCAL.has(it.fixture) and FileAccess.file_exists(LOCAL[it.fixture]):
					DirAccess.make_dir_recursive_absolute(GdtfShare.download_dir())
					var p := GdtfShare.download_dir().path_join(GdtfShare.file_name(it))
					DirAccess.copy_absolute(ProjectSettings.globalize_path(LOCAL[it.fixture]), p)
					made.append(p)
			lib._entries = lib.scan()
			lib._rebuild()
		2:
			shot("share-2-list")
			lib._search.text = "martin"
			lib._rebuild()
		3:
			sh.downloading = sh.items[0].rid
			sh.busy = "download"
			lib._rebuild()
		4:
			shot("share-3-search-downloading")
			sh.downloading = -1
			sh.busy = ""
			lib._search.text = ""
			var al: Dictionary = GdtfShare.search(sh.items, "alpha")[0]
			lib._pick({"kind": "share", "item": al, "path": GdtfShare.local_path(al), "name": "Clay Paky Alpha Beam 700"})
		5:
			shot("share-4-chosen")
			lib._source = "local"
			lib._src_bar.get_child(0).button_pressed = true
			lib._rebuild()
		6:
			shot("share-5-local-thumbs")
			for p in made:
				DirAccess.remove_absolute(p)
			quit()
	stage += 1
