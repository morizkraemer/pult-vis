extends SceneTree
## Headless self-test for DmxInput:
##   godot --headless --path /home/user/pult-vis --script res://tools/test_dmx_input.gd
## Sends Art-Net and sACN to 127.0.0.1 and checks the received universes.
## Extra arg after "--": "listen" = just print received data for N seconds
## (to test tools/send_test.py), e.g. `... --script res://tools/test_dmx_input.gd -- listen 5`.

const DmxInputScript := preload("res://src/dmx_input.gd")

var dmx: Node
var tx := PacketPeerUDP.new()
var failures := 0
var checks := 0


func _initialize() -> void:
	dmx = DmxInputScript.new()
	root.add_child(dmx)
	var args := OS.get_cmdline_user_args()
	if args.size() > 0 and args[0] == "listen":
		_listen(float(args[1]) if args.size() > 1 else 5.0)
	else:
		_run()


func _check(cond: bool, what: String) -> void:
	checks += 1
	if cond:
		print("  ok   ", what)
	else:
		failures += 1
		printerr("  FAIL ", what)


func _frames(n: int = 3) -> void:
	for i in n:
		await process_frame
	# Loopback delivery is not strictly synchronous; give it a moment.
	await create_timer(0.03).timeout
	await process_frame


func _send(port: int, pkt: PackedByteArray, host: String = "127.0.0.1") -> void:
	tx.set_dest_address(host, port)
	tx.put_packet(pkt)


static func artnet(port_addr: int, values: Dictionary, length: int = 512, opcode: int = 0x5000) -> PackedByteArray:
	var p := PackedByteArray()
	p.append_array("Art-Net".to_ascii_buffer())
	p.append(0)
	p.append_array([opcode & 0xff, opcode >> 8, 0, 14, 0, 0, port_addr & 0xff, (port_addr >> 8) & 0x7f, length >> 8, length & 0xff])
	var data := PackedByteArray()
	data.resize(length)
	for ch in values:
		data[int(ch) - 1] = int(values[ch])
	p.append_array(data)
	return p


static func sacn(universe: int, values: Dictionary, priority: int = 100, cid_byte: int = 1,
		name: String = "test", options: int = 0, start_code: int = 0) -> PackedByteArray:
	var count := 512
	var p := PackedByteArray()
	p.resize(126 + count)
	var put16 := func(o: int, v: int) -> void:
		p[o] = (v >> 8) & 0xff
		p[o + 1] = v & 0xff
	put16.call(0, 0x0010)
	var acn := "ASC-E1.17".to_ascii_buffer()
	for i in acn.size():
		p[4 + i] = acn[i]
	put16.call(16, 0x7000 | (p.size() - 16)) # flags+length
	p[21] = 0x04 # root vector
	for i in 16:
		p[22 + i] = cid_byte
	put16.call(38, 0x7000 | (p.size() - 38))
	p[43] = 0x02 # framing vector
	var nb := name.to_utf8_buffer()
	for i in mini(nb.size(), 63):
		p[44 + i] = nb[i]
	p[108] = priority
	p[112] = options
	put16.call(113, universe)
	put16.call(115, 0x7000 | (p.size() - 115))
	p[117] = 0x02
	p[118] = 0xa1
	put16.call(121, 1)
	put16.call(123, count + 1)
	p[125] = start_code
	for ch in values:
		p[126 + int(ch) - 1] = int(values[ch])
	return p


func _run() -> void:
	await _frames()
	print("status: ", dmx.status_text.replace("\n", " | "))
	_check(dmx.get_universe(1).size() == 512, "unreceived universe is 512 zeros")
	_check(dmx.get_universe(1)[0] == 0, "unreceived universe value is 0")

	print("Art-Net")
	_send(6454, artnet(0, {1: 10, 512: 77}))
	_send(6454, artnet((1 << 8) | 0x23, {5: 200})) # net 1, subnet 2, universe 3
	_send(6454, artnet(7, {1: 99}, 512, 0x2000)) # ArtPoll: must be ignored
	await _frames()
	_check(dmx.get_universe(1)[0] == 10 and dmx.get_universe(1)[511] == 77, "Art-Net 0 -> universe 1")
	_check(dmx.get_universe(0x123 + 1)[4] == 200, "Art-Net 1:2:3 (0x123) -> universe 292")
	_check(dmx.get_universe(8)[0] == 0, "non-ArtDmx opcode ignored")
	_send(6454, artnet(0, {1: 1, 4: 4}, 4))
	await _frames()
	var u1: PackedByteArray = dmx.get_universe(1)
	_check(u1.size() == 512 and u1[3] == 4 and u1[511] == 0, "short ArtDmx padded to 512 with zeros")
	dmx.artnet_offset = 0
	_send(6454, artnet(5, {2: 55}))
	await _frames()
	_check(dmx.get_universe(5)[1] == 55, "artnet_offset = 0: Art-Net 5 -> universe 5")
	dmx.artnet_offset = 1

	print("sACN")
	_send(5568, sacn(10, {1: 50}, 100, 0xA, "srcA"))
	await _frames()
	_check(dmx.get_universe(10)[0] == 50, "sACN universe 10 received")
	_send(5568, sacn(10, {1: 99}, 50, 0xB, "srcB"))
	await _frames()
	_check(dmx.get_universe(10)[0] == 50, "lower priority source ignored")
	_send(5568, sacn(10, {1: 150}, 150, 0xB, "srcB"))
	await _frames()
	_check(dmx.get_universe(10)[0] == 150, "higher priority source takes over")
	_send(5568, sacn(10, {1: 51}, 100, 0xA, "srcA"))
	await _frames()
	_check(dmx.get_universe(10)[0] == 150, "prio 100 ignored while prio 150 active")
	_send(5568, sacn(10, {1: 0}, 150, 0xB, "srcB", 0x40))
	_send(5568, sacn(10, {1: 52}, 100, 0xA, "srcA"))
	await _frames()
	_check(dmx.get_universe(10)[0] == 52, "stream-terminated source dropped")
	_send(5568, sacn(10, {1: 200}, 100, 0xA, "srcA", 0, 0xDD))
	await _frames()
	_check(dmx.get_universe(10)[0] == 52, "non-zero start code ignored")
	var bad := sacn(10, {1: 201}, 100, 0xA)
	bad[21] = 0x08
	_send(5568, bad)
	await _frames()
	_check(dmx.get_universe(10)[0] == 52, "wrong root vector ignored")

	print("sACN source timeout")
	_send(5568, sacn(11, {1: 30}, 100, 0xC))
	_send(5568, sacn(11, {1: 200}, 200, 0xD))
	await _frames()
	_check(dmx.get_universe(11)[0] == 200, "prio 200 wins on universe 11")
	await create_timer(2.8).timeout
	_send(5568, sacn(11, {1: 31}, 100, 0xC))
	await _frames()
	_check(dmx.get_universe(11)[0] == 31, "silent prio 200 source dropped after 2.5 s")

	print("Mixed protocols")
	_send(5568, sacn(3, {1: 33}))
	await _frames()
	_send(6454, artnet(2, {1: 22})) # Art-Net 2 -> universe 3
	await _frames()
	_check(dmx.get_universe(3)[0] == 22, "latest packet (Art-Net) wins")
	_send(5568, sacn(3, {1: 34}))
	await _frames()
	_check(dmx.get_universe(3)[0] == 34, "latest packet (sACN) wins")

	print("Stats")
	for i in 20:
		_send(6454, artnet(0, {1: i}))
		await create_timer(0.025).timeout
	await create_timer(0.6).timeout
	var st: Dictionary = dmx.stats()
	print("  ", st)
	_check(st.has(1) and st[1].proto == "Art-Net" and st[1].source == "127.0.0.1", "stats for universe 1")
	_check(st.has(10) and st[10].proto == "sACN" and "srcA" in st[10].source, "stats for universe 10 incl. source name")
	_check(st.has(1) and st[1].fps > 5.0, "fps measured (%.1f)" % (st[1].fps if st.has(1) else 0.0))
	_check(st.has(1) and st[1].age >= 0.0 and st[1].age < 2.0, "age sane")

	print("Toggle")
	dmx.artnet_enabled = false
	await _frames()
	_send(6454, artnet(0, {1: 123}))
	await _frames()
	_check(dmx.get_universe(1)[0] != 123, "disabled Art-Net ignores packets")
	print("  status: ", dmx.status_text.replace("\n", " | "))
	dmx.artnet_enabled = true
	await _frames()
	_send(6454, artnet(0, {1: 124}))
	await _frames()
	_check(dmx.get_universe(1)[0] == 124, "re-enabled Art-Net receives again")

	print("Second instance (port possibly in use)")
	var dmx2: Node = DmxInputScript.new()
	root.add_child(dmx2)
	await _frames()
	print("  status: ", dmx2.status_text.replace("\n", " | "))
	_check(true, "second instance did not crash")
	dmx2.queue_free()

	print("Multicast (informational)")
	dmx.set_wanted_universes([1, 10, 300])
	print("  status: ", dmx.status_text.replace("\n", " | "))
	_send(5568, sacn(300, {7: 77}), "239.255.1.44")
	await create_timer(0.2).timeout
	await process_frame
	print("  multicast universe 300 ch7 = ", dmx.get_universe(300)[6], " (77 if multicast loopback works here)")

	print("%d checks, %d failures" % [checks, failures])
	quit(1 if failures > 0 else 0)


func _listen(seconds: float) -> void:
	dmx.set_wanted_universes(range(1, 9))
	await _frames()
	print("status: ", dmx.status_text.replace("\n", " | "))
	var t_end := Time.get_ticks_msec() / 1000.0 + seconds
	while Time.get_ticks_msec() / 1000.0 < t_end:
		await create_timer(1.0).timeout
		var st: Dictionary = dmx.stats()
		for u in st:
			var d: PackedByteArray = dmx.get_universe(u)
			print("u%d %s fps=%.1f src=%s age=%.2f ch1-8=%s" % [u, st[u].proto, st[u].fps, st[u].source, st[u].age, d.slice(0, 8)])
	quit(0)
