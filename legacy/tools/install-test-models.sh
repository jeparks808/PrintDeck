#!/bin/sh
# Puts a small test design on the iPad, for testing Send to slicer and slicing with their progress bars:
#   Designs/Test - house.pddesign   a house of basic shapes (walls, roof, chimney, door, windows, step): enough
#                                   to combine and slice for a little while on the iPad 1 (Design 1's threaded
#                                   parts take many minutes), small enough to print quickly
# Send to slicer turns it into "Test - house (design).stl", which is then the model to slice.
# Usage: tools/install-test-models.sh <ssh host of the iPad, as root>   e.g. root@192.168.0.50
set -e
host=${1:?usage: $0 <ssh host of the iPad>}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

python3 -I - "$tmp" <<'EOF'
import plistlib, sys
out = sys.argv[1]

# Design: shapes are unit meshes with a column-major matrix in mm (size on the diagonal, centre in the last column).
def shape(kind, x, y, z, w, d, h, color):
    return {"kind": kind, "hole": False, "color": color,
            "matrix": [w, 0, 0, 0, 0, d, 0, 0, 0, 0, h, 0, x, y, z + h / 2, 1.0]}
cx, cy = 128.0, 128.0
house = [
    shape("box",      cx,      cy,      0,  40, 30, 24, 0xE8D8B0),   # walls
    shape("roof",     cx,      cy,      24, 46, 36, 16, 0xC04030),   # roof
    shape("box",      cx + 12, cy + 6,  28, 6,  6,  18, 0x806050),   # chimney
    shape("box",      cx,      cy - 15, 0,  10, 3,  16, 0x704020),   # door
    shape("box",      cx - 13, cy - 15, 9,  8,  2,  8,  0x60A0E0),   # window, left
    shape("box",      cx + 13, cy - 15, 9,  8,  2,  8,  0x60A0E0),   # window, right
    shape("cylinder", cx,      cy - 18, 0,  14, 8,  2,  0x909090),   # front step
    shape("sphere",   cx + 12, cy + 6,  45, 6,  6,  6,  0xDDDDDD),   # smoke puff on the chimney
]
with open(f"{out}/Test - house.pddesign", "wb") as f:
    plistlib.dump({"version": 1, "shapes": house}, f, fmt=plistlib.FMT_BINARY)
EOF

docs=/var/mobile/Documents/PrintDeck
scp -q "$tmp/Test - house.pddesign" "$host:$docs/Designs/"
ssh "$host" "chown mobile '$docs/Designs/Test - house.pddesign'"
echo "Installed: Design \"Test - house\"."
