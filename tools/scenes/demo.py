"""Demo show for tools/fixture_test.gd (universe 1).

Patch (1-based addresses):
  MH1 Profile Plus  @1   (17)    Involight MH368ZW @18 (14)
  Remus QZ610 10CH  @32  (10)    Cameo Mini PAR 7CH @42 (7)
  Alpha Beam 700    @49  (22)    ADJ Ultra Hex Bar 12 @71 (36)
Run: python3 tools/send_test.py --py tools/scenes/demo.py
"""
import math

U = 1


def _16(v):
    v = max(0, min(65535, int(v)))
    return v >> 8, v & 255


def frame(t):
    out = {}

    def s(ch, v):
        out[(U, ch)] = max(0, min(255, int(v)))

    def s16(ch, v, fine=None):
        hi, lo = _16(v)
        s(ch, hi)
        s(fine if fine else ch + 1, lo)

    sw = math.sin(t * 0.6)
    # MH1: pan/tilt sweep, open shutter, colour wheel slot, gobo
    s16(1, 32768 + 9000 * sw)
    s16(3, 32768 + 12000 + 4000 * math.cos(t * 0.6))
    s(6, 255); s(7, 10); s(8, 20); s(10, 30)
    # Involight: pan coarse 18 / fine 30, tilt 19 / 31
    s16(18, 32768 - 9000 * sw, 30)
    s16(19, 32768 + 7000, 31)
    s(21, 255); s(22, 30); s(23, 80); s(24, 255); s(25, 0); s(26, 128 + 100 * sw); s(27, 0)
    # Remus: dimmer, RGBW amber-ish, zoom
    s(32, 255); s(33, 0); s(34, 255); s(35, 90); s(36, 0); s(37, 40); s(41, 200)
    # Cameo PAR: magenta
    s(42, 255); s(43, 0); s(44, 255); s(45, 0); s(46, 160); s(47, 0)
    # Alpha Beam 700: CMY cyan-ish, open, dimmer full, pan/tilt sweep
    s(49, 200); s(50, 40); s(51, 0); s(52, 0); s(53, 105)
    s16(54, 65535); s(56, 0); s(57, 18)  # gobo 2
    s16(64, 32768 + 6000 * math.sin(t * 0.8 + 1))
    s16(66, 32768 - 4000)
    # Hex bar: 6 cells chase in RGB
    for c in range(6):
        base = 71 + c * 6
        ph = t * 2 + c
        s(base, 127 + 127 * math.sin(ph)); s(base + 1, 127 + 127 * math.sin(ph + 2.1))
        s(base + 2, 127 + 127 * math.sin(ph + 4.2))
    return out
