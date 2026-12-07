"""Lists "thin walls" in DCMM runtime exports: two cells that touch (side by side, or one
on top of the other) with no connection between them. The renderer draws a paper-thin
wall or floor there, which looks wrong. Rooms should be kept apart by solid ground (at
least one empty cell) and joined through connections.

    python tools/check_thin_walls.py client/maps/*.json
Exit code 1 if any map has one.
"""
import json
import sys

STEPS = {"east": (1, 0, 0), "south": (0, 1, 0), "up": (0, 0, 1)}


def thin_walls(doc):
    cells = {(c["pos"]["x"], c["pos"]["y"], c["pos"]["z"]) for c in doc["cells"]}
    edges = {((e["from"]["x"], e["from"]["y"], e["from"]["z"]), e["dir"]) for e in doc["edges"]}
    found = []
    for (x, y, z) in sorted(cells):
        for d, (dx, dy, dz) in STEPS.items():
            if (x + dx, y + dy, z + dz) in cells and ((x, y, z), d) not in edges:
                found.append(((x, y, z), d))
    return found


def main(paths):
    bad = 0
    for path in paths:
        with open(path, encoding="utf-8") as f:
            doc = json.load(f)
        walls = thin_walls(doc)
        bad += len(walls)
        print(f"{path}: {len(walls)} thin wall(s)")
        for cell, d in walls:
            print(f"  {cell} {d}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
