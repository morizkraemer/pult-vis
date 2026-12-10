"""Static look-test scene (universe 1), patch as in tools/look_v2.gd.

Crossing beams, saturated colours, one open white, a gobo on the Alpha Beam.
"""

U = 1


def frame(t):
    out = {}

    def s(ch, v):
        out[(U, ch)] = max(0, min(255, int(v)))

    def s16(ch, v, fine=None):
        v = max(0, min(65535, int(v)))
        s(ch, v >> 8)
        s(fine if fine else ch + 1, v & 255)

    # MH1 @1: aim across to stage right, deep blue (colour wheel 1 slot)
    s16(1, 32768 + 5500); s16(3, 32768 + 9000)
    s(6, 255); s(7, 10); s(8, 140)
    # Involight @18: crossing the other way, red, zoom wide-ish
    s16(18, 32768 - 4000, 30); s16(19, 32768 + 9000, 31)
    s(21, 255); s(22, 255); s(23, 0); s(24, 25); s(25, 0); s(26, 90); s(27, 0)
    # Remus @32: open white, narrow zoom
    s(32, 255); s(33, 0); s(34, 255); s(35, 255); s(36, 255); s(37, 255); s(41, 255)
    # Cameo PAR @42: magenta
    s(42, 255); s(43, 0); s(44, 255); s(45, 0); s(46, 200); s(47, 0)
    # Alpha Beam 700 @49: gobo, deep blue (CMY), tilted to the riser
    s(49, 255); s(50, 190); s(51, 0); s(52, 0); s(53, 105)
    s16(54, 65535); s(56, 0); s(57, 18)
    s16(64, 32768 - 2500); s16(66, 32768 + 5500)
    # Hex bar @71: amber
    for c in range(6):
        b = 71 + c * 6
        s(b, 255); s(b + 1, 110); s(b + 2, 0); s(b + 3, 0); s(b + 4, 60); s(b + 5, 0)
    return out
