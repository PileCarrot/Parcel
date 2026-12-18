# Draws the app icon: python3 make_icon.py ../App/Assets.xcassets/AppIcon.appiconset/AppIcon.png (needs Pillow).
# Parcel as a puzzle: pieces of a life fitting together, the last one still being placed.
import sys
from PIL import Image, ImageDraw

S = 4096
def p(v): return int(v * S)

img = Image.new("RGB", (S, S))
d = ImageDraw.Draw(img)
top, bottom = (160, 226, 210), (120, 205, 186)
for y in range(S):
    t = y / S
    d.line([(0, y), (S, y)], fill=tuple(int(a + (b - a) * t) for a, b in zip(top, bottom)))

ink, green, cream, orange = (23, 61, 46), (44, 104, 80), (250, 246, 236), (242, 122, 64)
X0, Y0, C = 0.185, 0.185, 0.30      # grid origin and cell size
R, OUT = 0.05, 0.03             # knob radius, and how far its center sits past the edge
GAP = 0.006                       # thin seam between pieces

def knob(cx, cy):
    return [p(cx - R), p(cy - R), p(cx + R), p(cy + R)]

def piece(col, row, color, tabs=(), blanks=(), shift=(0.0, 0.0)):
    """tabs / blanks: edges ('r', 'b', 'l', 't') with a knob sticking out / cut in."""
    dx, dy = shift
    x0, y0 = X0 + col * C + dx, Y0 + row * C + dy
    x1, y1 = x0 + C, y0 + C
    mid = {"r": (x1, (y0 + y1) / 2), "l": (x0, (y0 + y1) / 2), "b": ((x0 + x1) / 2, y1), "t": ((x0 + x1) / 2, y0)}
    out = {"r": (OUT, 0), "l": (-OUT, 0), "b": (0, OUT), "t": (0, -OUT)}
    mask = Image.new("L", (S, S), 0)
    m = ImageDraw.Draw(mask)
    m.rounded_rectangle([p(x0 + GAP), p(y0 + GAP), p(x1 - GAP), p(y1 - GAP)], radius=p(0.035), fill=255)
    for edge in tabs:
        (mx, my), (ox, oy) = mid[edge], out[edge]
        m.ellipse(knob(mx + ox, my + oy), fill=255)
    for edge in blanks:
        (mx, my), (ox, oy) = mid[edge], out[edge]
        # The neighbour's knob, plus the seam.
        cx, cy = mx - ox, my - oy
        m.ellipse([p(cx - R - GAP), p(cy - R - GAP), p(cx + R + GAP), p(cy + R + GAP)], fill=0)
    img.paste(color, (0, 0), mask)

piece(0, 0, ink, tabs="rb")
piece(1, 0, cream, tabs="b", blanks="l")
piece(0, 1, green, tabs="r", blanks="t")
# The last piece, a little off to the lower right: still being placed.
piece(1, 1, orange, blanks="tl", shift=(0.035, 0.035))

img.resize((1024, 1024), Image.Resampling.LANCZOS if hasattr(Image, "Resampling") else Image.LANCZOS).save(sys.argv[1])
