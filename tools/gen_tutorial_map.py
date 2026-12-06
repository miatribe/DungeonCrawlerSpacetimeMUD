"""Generates client/maps/tutorial.json, a DCMM runtime export (dcmm-map v1).

The tutorial is solo and client-only. It teaches walking, turning, using a
sign, opening a door, two levers that together open a gate, and climbing a
ladder, then fires the custom `completeTutorial` action.

Run:  python tools/gen_tutorial_map.py
This stands in for a DCMM-authored map until the tutorial is drawn in DCMM.
"""
import json
import pathlib

OUT = pathlib.Path(__file__).resolve().parent.parent / "client" / "maps" / "tutorial.json"

DELTA = {"east": (1, 0, 0), "south": (0, 1, 0), "up": (0, 0, 1)}


def P(x, y, z=0):
    return {"x": x, "y": y, "z": z}


def rect(x0, y0, x1, y1, z=0):
    return [(x, y, z) for y in range(y0, y1 + 1) for x in range(x0, x1 + 1)]


# --- Areas: cells that share a wall material and connect to each other ---------
areas = {
    "start": (rect(0, 0, 2, 2), "brick"),
    "hall1": (rect(3, 1, 4, 1), "stone"),
    "levers": (rect(5, 0, 7, 2), "stone"),
    "hall2": (rect(8, 1, 9, 1) + [(9, 0, 0)], "stone"),
    "upper": (rect(9, 0, 11, 0, 1), "wood"),
}
cell_area = {}
for name, (cs, _) in areas.items():
    for c in cs:
        cell_area[c] = name

# Extra links between areas (canonical from-cell, dir, type, state, extra fields).
special = {
    ((2, 1, 0), "east"): {"type": "opening", "state": "open"},
    ((4, 1, 0), "east"): {"id": "first_door", "type": "door", "state": "closed"},
    ((7, 1, 0), "east"): {"id": "gate", "type": "gate", "state": "closed", "onBump": "bumpGate"},
    ((9, 0, 0), "up"): {"type": "ladder", "state": "open"},
}

# --- Cell triggers ---------------------------------------------------------------
cell_events = {
    (4, 1, 0): {"onEnter": {"once": True, "actions": [
        {"type": "showMessage", "text": "A door blocks the way. Face it and press Space to open it."}]}},
    (5, 1, 0): {"onEnter": {"once": True, "actions": [
        {"type": "showMessage", "text": "Gates have no handle. Look around this room for levers."}]}},
    (9, 1, 0): {"onEnter": {"once": True, "actions": [
        {"type": "showMessage", "text": "There's a ladder to the north. Walk forward into it to climb."}]}},
    (11, 0, 1): {"onEnter": "finish"},
}

events = {
    "readSign": {"actions": [
        {"type": "showMessage", "text": "\"Every delver starts in the cellar. Doors open, levers pull, ladders climb.\""}]},
    "pullLeverA": {
        "conditions": [{"type": "state", "target": {"kind": "prop", "id": "lever_a"}, "equals": "off"}],
        "actions": [{"type": "setPropState", "target": {"kind": "prop", "id": "lever_a"}, "state": "on"},
                    {"type": "runEvent", "event": "checkGate"}],
        "else": [{"type": "setPropState", "target": {"kind": "prop", "id": "lever_a"}, "state": "off"},
                 {"type": "runEvent", "event": "checkGate"}],
    },
    "pullLeverB": {
        "conditions": [{"type": "state", "target": {"kind": "prop", "id": "lever_b"}, "equals": "off"}],
        "actions": [{"type": "setPropState", "target": {"kind": "prop", "id": "lever_b"}, "state": "on"},
                    {"type": "runEvent", "event": "checkGate"}],
        "else": [{"type": "setPropState", "target": {"kind": "prop", "id": "lever_b"}, "state": "off"},
                 {"type": "runEvent", "event": "checkGate"}],
    },
    "checkGate": {
        "conditions": [
            {"type": "state", "target": {"kind": "prop", "id": "lever_a"}, "equals": "on"},
            {"type": "state", "target": {"kind": "prop", "id": "lever_b"}, "equals": "on"}],
        "actions": [
            {"type": "setConnectionState", "target": {"kind": "edge", "id": "gate"}, "state": "open"},
            {"type": "addFlag", "name": "gate_openings", "amount": 1},
            {"type": "showMessage", "text": "Both levers are down. The gate rattles open!"}],
        "else": [
            {"type": "setConnectionState", "target": {"kind": "edge", "id": "gate"}, "state": "closed"},
            {"type": "showMessage", "text": "A lever clicks. Somewhere, a mechanism waits for its partner."}],
        "notes": "Runs after either lever moves. Both on opens the gate; anything else closes it.",
    },
    "bumpGate": {
        "conditions": [{"type": "flag", "name": "gate_openings", "op": ">", "value": 0}],
        "actions": [{"type": "showMessage", "text": "The gate has closed again. Both levers must be down."}],
        "else": [{"type": "showMessage", "text": "The iron gate won't budge. There are two levers in this room."}],
    },
    "finish": {"once": True, "actions": [
        {"type": "showMessage", "text": "Daylight! You've made it out of the cellar."},
        {"type": "custom", "custom": "completeTutorial", "params": {}}]},
}

props = [
    {"id": "sign_start", "type": "sign", "cell": P(1, 0), "side": "north", "state": "default",
     "onUse": "readSign", "params": {"text": "Every delver starts in the cellar."}},
    {"id": "lever_a", "type": "lever", "cell": P(5, 0), "side": "north", "state": "off", "onUse": "pullLeverA"},
    {"id": "lever_b", "type": "lever", "cell": P(7, 2), "side": "south", "state": "off", "onUse": "pullLeverB"},
]

# --- Build cells and edges ---------------------------------------------------------
cells = []
for (x, y, z), area in sorted(cell_area.items(), key=lambda kv: (kv[0][2], kv[0][1], kv[0][0])):
    wall = areas[area][1]
    c = {"pos": P(x, y, z), "surfaces": {
        "north": wall, "east": wall, "south": wall, "west": wall,
        "up": "ceiling", "down": "wood" if area == "upper" else "flagstone"}}
    c.update(cell_events.get((x, y, z), {}))
    cells.append(c)

edges = []
for (x, y, z), area in cell_area.items():
    for d, (dx, dy, dz) in DELTA.items():
        to = (x + dx, y + dy, z + dz)
        spec = special.get(((x, y, z), d))
        if spec is None:
            if d == "up" or cell_area.get(to) != area:
                continue
            spec = {"type": "opening", "state": "open"}
        e = {"from": P(x, y, z), "to": P(*to), "dir": d}
        e.update(spec)
        edges.append(e)
edges.sort(key=lambda e: (e["from"]["z"], e["from"]["y"], e["from"]["x"], e["dir"]))

all_cells = list(cell_area)
doc = {
    "format": "dcmm-map",
    "schemaVersion": 1,
    "generator": "tools/gen_tutorial_map.py",
    "map": {
        "id": "tutorial",
        "name": "The Cellar (Tutorial)",
        "cellSize": 1,
        "levelHeight": 1,
        "bounds": {"min": P(*(min(c[i] for c in all_cells) for i in range(3))),
                   "max": P(*(max(c[i] for c in all_cells) for i in range(3)))},
        "start": {"cell": P(1, 1), "facing": "east"},
        "defaults": {"wall": "stone", "floor": "flagstone", "ceiling": "ceiling"},
        "onLoad": {"actions": [{"type": "showMessage", "text":
            "Welcome, delver. W/S walk, A/D sidestep, Q/E turn. Turn to the sign on the north wall and press Space."}]},
        "tags": ["tutorial"],
    },
    "levels": [{"z": 0, "name": "Cellar"}, {"z": 1, "name": "Stairwell"}],
    "cells": cells,
    "edges": edges,
    "props": props,
    "materials": {
        "brick": {"name": "Red brick", "color": "#a5503a"},
        "ceiling": {"name": "Ceiling", "color": "#2a2630"},
        "flagstone": {"name": "Flagstone", "color": "#4a4440"},
        "iron": {"name": "Iron", "color": "#9aa0a8"},
        "stone": {"name": "Grey stone", "color": "#7b8190"},
        "wood": {"name": "Oak planks", "color": "#8a5a2b"},
    },
    "connectionTypes": {
        "door": {"name": "Wooden door", "kind": "door", "axis": "horizontal", "material": "wood", "initialState": "closed",
                 "states": {"closed": {"passable": False, "blocksSight": True, "transitions": ["open"]},
                            "open": {"passable": True, "blocksSight": False, "transitions": ["closed"]},
                            "locked": {"passable": False, "blocksSight": True, "transitions": []}}},
        "gate": {"name": "Iron gate", "kind": "gate", "axis": "horizontal", "material": "iron", "initialState": "closed",
                 "states": {"closed": {"passable": False, "blocksSight": False, "transitions": []},
                            "open": {"passable": True, "blocksSight": False, "transitions": []}}},
        "ladder": {"name": "Ladder", "kind": "ladder", "axis": "vertical", "material": "wood", "initialState": "open",
                   "states": {"open": {"passable": True, "blocksSight": False}}},
        "opening": {"name": "Opening", "kind": "opening", "axis": "horizontal", "initialState": "open",
                    "states": {"open": {"passable": True, "blocksSight": False}}},
    },
    "propTypes": {
        "lever": {"name": "Lever", "states": ["off", "on"], "initialState": "off",
                  "preview": {"color": "#c9ccd1", "icon": "lever"}},
        "sign": {"name": "Sign", "states": ["default"], "initialState": "default",
                 "params": [{"name": "text", "type": "string", "default": ""}],
                 "preview": {"color": "#c8a46e", "icon": "sign"}},
    },
    "customTypes": {
        "completeTutorial": {"category": "action", "name": "Complete tutorial", "params": []},
    },
    "events": events,
    "flags": {"gate_openings": {"type": "int", "initial": 0}},
}

OUT.write_text(json.dumps(doc, indent=2) + "\n", encoding="utf-8")
print(f"wrote {OUT} ({len(cells)} cells, {len(edges)} edges, {len(props)} props)")
