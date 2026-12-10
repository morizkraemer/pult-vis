class_name DmxInput
extends Node
## Receives DMX512 over Art-Net (UDP 6454) and sACN / E1.31 (UDP 5568).
##
## Universe numbering in the vis:
##   Art-Net: port address (Net<<8 | SubNet<<4 | Universe, 15 bit) + artnet_offset
##            (default 1, so Art-Net 0:0:0 = universe 1, like Pult / MA / Capture).
##   sACN:    the E1.31 universe number as-is (1..63999).
## When both protocols feed the same universe the most recent packet wins.

const ARTNET_PORT := 6454
const SACN_PORT := 5568
const UNIVERSE_SIZE := 512
const SACN_SOURCE_TIMEOUT := 2.5 # E1.31 "network data loss" timeout
const REBIND_INTERVAL := 2.0
const MCAST_REFRESH_INTERVAL := 5.0
const FPS_WINDOW := 0.5

const ARTNET_ID := "Art-Net"
const OP_DMX := 0x5000
const ACN_ID := [0x41, 0x53, 0x43, 0x2d, 0x45, 0x31, 0x2e, 0x31, 0x37, 0x00, 0x00, 0x00] # "ASC-E1.17\0\0\0"

var artnet_enabled := true
var sacn_enabled := true
var artnet_offset := 1
## Human readable state, e.g. bind errors. Empty-ish when all is well.
var status_text := ""

var _artnet: PacketPeerUDP = null
var _sacn: PacketPeerUDP = null
var _artnet_error := ""
var _sacn_error := ""
var _artnet_retry_at := 0.0
var _sacn_retry_at := 0.0
var _mcast_refresh_at := 0.0

## universe -> PackedByteArray(512). Replaced (not mutated) on every packet.
var _universes := {}
var _zero := PackedByteArray()
## universe -> {proto, source, last, count, window_start, fps}
var _stats := {}
## sACN merge state: universe -> {cid_hex -> {prio, data, last, name, ip}}
var _sacn_sources := {}
var _wanted: Array[int] = []
## Joined multicast groups: "group|ifname" -> [group, ifname]
var _joined := {}


func _init() -> void:
	_zero.resize(UNIVERSE_SIZE)


func _ready() -> void:
	_update_sockets(true)


func _exit_tree() -> void:
	_close_artnet()
	_close_sacn()


func _process(_delta: float) -> void:
	_update_sockets(false)
	var now := _now()
	if _artnet:
		while _artnet.get_available_packet_count() > 0:
			var pkt := _artnet.get_packet()
			if _artnet.get_packet_error() == OK:
				_handle_artnet(pkt, _artnet.get_packet_ip(), now)
	if _sacn:
		while _sacn.get_available_packet_count() > 0:
			var pkt := _sacn.get_packet()
			if _sacn.get_packet_error() == OK:
				_handle_sacn(pkt, _sacn.get_packet_ip(), now)
		_expire_sacn_sources(now)
		if now >= _mcast_refresh_at:
			_mcast_refresh_at = now + MCAST_REFRESH_INTERVAL
			_sync_multicast()
	_update_fps(now)


# --- public API ---------------------------------------------------------------

## Current 512 channel values of a vis universe. Returns the stored array
## (no copy); treat it as read-only. Zeros if nothing was ever received.
func get_universe(u: int) -> PackedByteArray:
	return _universes.get(u, _zero)


## Universes the vis needs; used to join the sACN multicast groups.
func set_wanted_universes(list: Array) -> void:
	_wanted.clear()
	for u in list:
		var n := int(u)
		if n >= 1 and n <= 63999 and not _wanted.has(n):
			_wanted.append(n)
	_sync_multicast()


## universe -> {"proto", "fps", "source", "age"}
func stats() -> Dictionary:
	var now := _now()
	var out := {}
	for u in _stats:
		var s: Dictionary = _stats[u]
		out[u] = {
			"proto": s.proto,
			"fps": s.fps,
			"source": s.source,
			"age": now - float(s.last),
		}
	return out


# --- sockets ------------------------------------------------------------------

func _now() -> float:
	return Time.get_ticks_msec() / 1000.0


func _update_sockets(force: bool) -> void:
	var now := _now()
	var changed := false
	if artnet_enabled and _artnet == null and (force or now >= _artnet_retry_at):
		_artnet = _open(ARTNET_PORT, "Art-Net")
		if _artnet == null:
			_artnet_retry_at = now + REBIND_INTERVAL
		changed = true
	elif not artnet_enabled and (_artnet != null or _artnet_error != ""):
		_close_artnet()
		changed = true
	if sacn_enabled and _sacn == null and (force or now >= _sacn_retry_at):
		_sacn = _open(SACN_PORT, "sACN")
		if _sacn == null:
			_sacn_retry_at = now + REBIND_INTERVAL
		else:
			_sync_multicast()
		changed = true
	elif not sacn_enabled and (_sacn != null or _sacn_error != ""):
		_close_sacn()
		changed = true
	if changed:
		_update_status()


func _open(port: int, label: String) -> PacketPeerUDP:
	var sock := PacketPeerUDP.new()
	# Bind IPv4 any; both protocols are IPv4 in practice.
	# 4 MB: a slow render frame (or a console sending many universes) can
	# queue hundreds of packets between two polls; 64 KB overflowed.
	var err := sock.bind(port, "0.0.0.0", 1 << 22)
	if err != OK:
		var msg := "%s: cannot bind UDP %d (%s) - port in use?" % [label, port, error_string(err)]
		if label == "Art-Net":
			_artnet_error = msg
		else:
			_sacn_error = msg
		return null
	sock.set_broadcast_enabled(true) # Art-Net is often broadcast to 2.255.255.255 / x.x.x.255
	if label == "Art-Net":
		_artnet_error = ""
	else:
		_sacn_error = ""
	return sock


func _close_artnet() -> void:
	if _artnet:
		_artnet.close()
	_artnet = null
	_artnet_error = ""


func _close_sacn() -> void:
	if _sacn:
		for key in _joined:
			var g: Array = _joined[key]
			_sacn.leave_multicast_group(g[0], g[1])
		_sacn.close()
	_joined.clear()
	_sacn = null
	_sacn_error = ""
	_sacn_sources.clear()


func _update_status() -> void:
	var parts: PackedStringArray = []
	if artnet_enabled:
		parts.append(_artnet_error if _artnet_error != "" else "Art-Net: listening on UDP %d" % ARTNET_PORT)
	else:
		parts.append("Art-Net: off")
	if sacn_enabled:
		if _sacn_error != "":
			parts.append(_sacn_error)
		else:
			parts.append("sACN: listening on UDP %d (%d multicast joins)" % [SACN_PORT, _joined.size()])
	else:
		parts.append("sACN: off")
	status_text = "\n".join(parts)


## Joins 239.255.hi.lo for each wanted universe on every IPv4 interface, and
## leaves groups no longer wanted. join_multicast_group needs an interface name.
func _sync_multicast() -> void:
	if _sacn == null:
		return
	var ifaces: PackedStringArray = []
	for iface in IP.get_local_interfaces():
		for addr in iface.addresses:
			if addr.is_valid_ip_address() and not ":" in addr:
				ifaces.append(iface.name)
				break
	var want := {}
	for u in _wanted:
		var group := "239.255.%d.%d" % [u >> 8, u & 255]
		for ifname in ifaces:
			want["%s|%s" % [group, ifname]] = [group, ifname]
	for key in _joined.keys():
		if not want.has(key):
			var g: Array = _joined[key]
			_sacn.leave_multicast_group(g[0], g[1])
			_joined.erase(key)
	for key in want:
		if not _joined.has(key):
			var g: Array = want[key]
			if _sacn.join_multicast_group(g[0], g[1]) == OK:
				_joined[key] = g
	_update_status()


# --- protocol parsing ---------------------------------------------------------

func _handle_artnet(p: PackedByteArray, ip: String, now: float) -> void:
	if not artnet_enabled or p.size() < 18:
		return
	# Header "Art-Net\0"
	if p[7] != 0 or p.slice(0, 7).get_string_from_ascii() != ARTNET_ID:
		return
	var opcode := p[8] | (p[9] << 8) # little endian, unlike the rest
	if opcode != OP_DMX:
		return
	# p[10..11] protocol version, p[12] sequence, p[13] physical
	var port_addr := ((p[15] & 0x7f) << 8) | p[14] # Net(7 bit) : SubUni(8 bit)
	var length := (p[16] << 8) | p[17] # big endian, 2..512
	length = mini(mini(length, UNIVERSE_SIZE), p.size() - 18)
	if length <= 0:
		return
	_store(port_addr + artnet_offset, p.slice(18, 18 + length), "Art-Net", ip, now)


func _handle_sacn(p: PackedByteArray, ip: String, now: float) -> void:
	if not sacn_enabled or p.size() < 126:
		return
	# Root layer: preamble 0x0010, postamble 0, ACN packet identifier.
	if p[0] != 0x00 or p[1] != 0x10 or p[2] != 0 or p[3] != 0:
		return
	for i in ACN_ID.size():
		if p[4 + i] != ACN_ID[i]:
			return
	if _u32(p, 18) != 0x00000004: # VECTOR_ROOT_E131_DATA (0x08 = extended: sync/discovery)
		return
	if _u32(p, 40) != 0x00000002: # VECTOR_E131_DATA_PACKET
		return
	if p[117] != 0x02 or p[118] != 0xa1: # VECTOR_DMP_SET_PROPERTY, address/data type
		return
	var cid := p.slice(22, 38).hex_encode()
	var priority := p[108]
	var options := p[112]
	var universe := (p[113] << 8) | p[114]
	if universe < 1 or universe > 63999:
		return
	var sources: Dictionary = _sacn_sources.get(universe, {})
	if options & 0x40: # Stream_Terminated: source is going away
		sources.erase(cid)
		_sacn_sources[universe] = sources
		return
	if options & 0x80: # Preview_Data: meant for visualisers only... we are one, accept it.
		pass
	if p[125] != 0: # start code; non-zero (e.g. 0xDD per-address priority) is ignored
		return
	var count := ((p[123] << 8) | p[124]) - 1 # property count includes the start code
	count = mini(mini(count, UNIVERSE_SIZE), p.size() - 126)
	if count <= 0:
		return
	var name := p.slice(44, 108).get_string_from_utf8()
	var data := p.slice(126, 126 + count)
	sources[cid] = {"prio": priority, "last": now, "name": name, "ip": ip}
	_sacn_sources[universe] = sources
	# Highest priority wins; equal priorities: latest packet wins.
	var top := 0
	for c in sources:
		top = maxi(top, int(sources[c].prio))
	if priority >= top:
		var src := ip if name == "" else "%s (%s)" % [ip, name]
		_store(universe, data, "sACN", src, now)


func _expire_sacn_sources(now: float) -> void:
	for u in _sacn_sources:
		var sources: Dictionary = _sacn_sources[u]
		for c in sources.keys():
			if now - float(sources[c].last) > SACN_SOURCE_TIMEOUT:
				sources.erase(c)


static func _u32(p: PackedByteArray, o: int) -> int:
	return (p[o] << 24) | (p[o + 1] << 16) | (p[o + 2] << 8) | p[o + 3]


func _store(u: int, data: PackedByteArray, proto: String, source: String, now: float) -> void:
	if data.size() < UNIVERSE_SIZE:
		data.resize(UNIVERSE_SIZE) # pads with zeros
	_universes[u] = data
	var s: Dictionary = _stats.get(u, {})
	if s.is_empty():
		s = {"fps": 0.0, "count": 0, "window_start": now}
		_stats[u] = s
	s.proto = proto
	s.source = source
	s.last = now
	s.count += 1


## Packets per second, measured over FPS_WINDOW and exponentially smoothed.
func _update_fps(now: float) -> void:
	for u in _stats:
		var s: Dictionary = _stats[u]
		var dt: float = now - float(s.window_start)
		if dt >= FPS_WINDOW:
			var inst: float = float(s.count) / dt
			s.fps = inst if s.fps == 0.0 else lerpf(s.fps, inst, 0.5)
			if inst == 0.0 and s.fps < 0.5:
				s.fps = 0.0
			s.count = 0
			s.window_start = now
