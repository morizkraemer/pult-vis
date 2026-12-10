extends SceneTree
## Prints modes/channels of every .gdtf in /tmp/gdtf (or the first user arg).
## godot --headless --path . --script res://tools/gdtf_dump.gd -- <dir>
func _initialize():
	var dir: String = OS.get_cmdline_user_args()[0] if OS.get_cmdline_user_args().size() > 0 else "/tmp/gdtf"
	for f in DirAccess.get_files_at(dir):
		var t = load("res://src/gdtf.gd").load_file(dir.path_join(f))
		if t == null:
			print(f, " ERR ", load("res://src/gdtf.gd").last_error); continue
		print(f, ": ", t.manufacturer, " / ", t.name, " modes ", t.mode_names(), " models ", t.models.keys(), " wheels ", t.wheels.keys())
		for m in t.modes:
			var attrs = []
			for c in m.channels: attrs.append("%s@%s%s" % [c.attribute, c.geometry, Array(c.offsets)])
			print("  ", m.name, " ", t.channel_count(m.name), " ", " ".join(attrs).left(400))
	quit()
