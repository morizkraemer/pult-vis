#!/usr/bin/env python3
"""Test DMX sender for pult-vis (Python 3 stdlib only).

Examples:
  send_test.py --set 1:1=255 --sweep 1:5:0:255:4          # Art-Net to 127.0.0.1
  send_test.py --proto sacn --set16 2:10=32768             # sACN multicast
  send_test.py --proto sacn --host 192.168.1.50 --py scene.py --seconds 10

Universes are vis universes: Art-Net sends port address U - offset (default 1,
so U1 = Art-Net 0:0:0); sACN sends universe U as-is.
--py FILE: FILE defines `def frame(t): return {(universe, channel): value}`
(channel 1-based, 8-bit values), evaluated every frame on top of --set/--sweep.
"""
import argparse
import math
import socket
import struct
import sys
import time
import uuid

ARTNET_PORT = 6454
SACN_PORT = 5568


def artnet_packet(port_addr, seq, data):
    if len(data) % 2:
        data = data + b"\0"  # ArtDmx length must be even
    return (b"Art-Net\0" + struct.pack("<H", 0x5000) + struct.pack(">H", 14)
            + bytes([seq, 0, port_addr & 0xFF, (port_addr >> 8) & 0x7F])
            + struct.pack(">H", len(data)) + data)


def sacn_packet(universe, seq, data, cid, name, priority):
    n = len(data)
    # Each PDU starts with flags (0x7) + 12 bit length from that point to the end.
    root = struct.pack(">HH12sHI16s", 0x0010, 0, b"ASC-E1.17\0\0\0",
                       0x7000 | (110 + n), 0x00000004, cid)
    framing = struct.pack(">HI64sBHBBH", 0x7000 | (88 + n), 0x00000002,
                          name.encode()[:63], priority, 0, seq, 0, universe)
    dmp = struct.pack(">HBBHHHB", 0x7000 | (11 + n), 0x02, 0xA1, 0, 1, n + 1, 0)
    return root + framing + dmp + data


def parse_target(s, with_value):
    """'U:CH=VAL' -> (u, ch, val) or 'U:CH[:lo:hi:period]' -> (u, ch, lo, hi, period)."""
    try:
        if with_value:
            left, val = s.split("=")
            u, ch = left.split(":")
            return int(u), int(ch), int(val)
        parts = s.split(":")
        u, ch = int(parts[0]), int(parts[1])
        lo = float(parts[2]) if len(parts) > 2 else None
        hi = float(parts[3]) if len(parts) > 3 else None
        period = float(parts[4]) if len(parts) > 4 else 4.0
        return u, ch, lo, hi, period
    except ValueError:
        sys.exit(f"bad spec: {s!r}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--proto", choices=["artnet", "sacn"], default="artnet")
    ap.add_argument("--host", help="target IP (default 127.0.0.1; sACN: multicast)")
    ap.add_argument("--fps", type=float, default=40.0)
    ap.add_argument("--seconds", type=float, help="run time (default forever)")
    ap.add_argument("--artnet-offset", type=int, default=1, help="vis universe - Art-Net port address")
    ap.add_argument("--priority", type=int, default=100, help="sACN priority")
    ap.add_argument("--name", default="send_test.py", help="sACN source name")
    ap.add_argument("--set", action="append", default=[], metavar="U:CH=VAL")
    ap.add_argument("--set16", action="append", default=[], metavar="U:CH=VAL")
    ap.add_argument("--sweep", action="append", default=[], metavar="U:CH[:lo:hi:period_s]")
    ap.add_argument("--sweep16", action="append", default=[], metavar="U:CH[:lo:hi:period_s]")
    ap.add_argument("--py", metavar="FILE", help="script defining frame(t) -> {(u, ch): val}")
    a = ap.parse_args()

    frame_fn = None
    if a.py:
        ns = {"__file__": a.py, "math": math}
        with open(a.py) as f:
            exec(compile(f.read(), a.py, "exec"), ns)
        frame_fn = ns.get("frame")
        if not callable(frame_fn):
            sys.exit(f"{a.py} must define frame(t)")

    sets = [parse_target(s, True) for s in a.set]
    sets16 = [parse_target(s, True) for s in a.set16]
    sweeps = [parse_target(s, False) for s in a.sweep]
    sweeps16 = [parse_target(s, False) for s in a.sweep16]
    universes = {t[0] for t in sets + sets16 + sweeps + sweeps16}
    if not universes and not frame_fn:
        ap.error("nothing to send: use --set/--set16/--sweep/--sweep16/--py")

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 4)
    cid = uuid.uuid4().bytes
    seq = 0
    t0 = time.monotonic()
    frames = 0
    print(f"sending {a.proto} at {a.fps:g} fps" + (f" to {a.host}" if a.host else ""), flush=True)
    try:
        while a.seconds is None or time.monotonic() - t0 < a.seconds:
            t = time.monotonic() - t0
            dmx = {u: bytearray(512) for u in universes}

            def put(u, ch, v):
                if 1 <= ch <= 512:
                    dmx.setdefault(u, bytearray(512))[ch - 1] = max(0, min(255, int(v)))

            def put16(u, ch, v):
                v = max(0, min(65535, int(v)))
                put(u, ch, v >> 8)
                put(u, ch + 1, v & 0xFF)

            for u, ch, v in sets:
                put(u, ch, v)
            for u, ch, v in sets16:
                put16(u, ch, v)
            for (u, ch, lo, hi, per), fn, top in ([(s, put, 255) for s in sweeps]
                                                  + [(s, put16, 65535) for s in sweeps16]):
                lo = 0 if lo is None else lo
                hi = top if hi is None else hi
                fn(u, ch, lo + (hi - lo) * (0.5 - 0.5 * math.cos(2 * math.pi * t / per)))
            if frame_fn:
                for (u, ch), v in frame_fn(t).items():
                    put(u, ch, v)

            universes |= dmx.keys()
            for u, data in sorted(dmx.items()):
                if a.proto == "artnet":
                    port_addr = u - a.artnet_offset
                    if not 0 <= port_addr < 32768:
                        continue
                    pkt = artnet_packet(port_addr, seq % 255 + 1, bytes(data))
                    sock.sendto(pkt, (a.host or "127.0.0.1", ARTNET_PORT))
                else:
                    if not 1 <= u <= 63999:
                        continue
                    pkt = sacn_packet(u, seq & 0xFF, bytes(data), cid, a.name, a.priority)
                    host = a.host or f"239.255.{u >> 8}.{u & 255}"
                    sock.sendto(pkt, (host, SACN_PORT))
            seq += 1
            frames += 1
            time.sleep(max(0.0, t0 + frames / a.fps - time.monotonic()))
    except KeyboardInterrupt:
        pass
    finally:
        if a.proto == "sacn":  # tell receivers we are leaving (Stream_Terminated, option bit 6)
            for u in universes:
                pkt = bytearray(sacn_packet(u, (seq + 1) & 0xFF, bytes(512), cid, a.name, a.priority))
                pkt[112] = 0x40
                for _ in range(3):
                    sock.sendto(bytes(pkt), (a.host or f"239.255.{u >> 8}.{u & 255}", SACN_PORT))
    print(f"sent {frames} frames", flush=True)


if __name__ == "__main__":
    main()
