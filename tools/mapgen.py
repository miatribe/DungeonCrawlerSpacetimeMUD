"""Small builder for DCMM runtime exports (dcmm-map v1), for maps generated in code until
they're drawn in DCMM. Areas are groups of cells that share materials and auto-connect with
openings; `link` adds doors, gates, ladders and other connections between cells.
"""
import json
import pathlib

DELTA = {"east": (1, 0, 0), "south": (0, 1, 0), "up": (0, 0, 1)}
OPP = {"west": "east", "north": "south", "down": "up"}
STEP = {"north": (0, -1, 0), "south": (0, 1, 0), "east": (1, 0, 0), "west": (-1, 0, 0), "up": (0, 0, 1), "down": (0, 0, -1)}

MATERIALS = {
    "brick": ("Red brick", "#a5503a"), "ceiling": ("Ceiling", "#2a2630"), "cobble": ("Cobblestone", "#6b665e"),
    "dirt": ("Dirt", "#5a4632"), "flagstone": ("Flagstone", "#4a4440"), "iron": ("Iron", "#9aa0a8"),
    "moss": ("Mossy stone", "#5b8a58"), "plaster": ("Plaster", "#b8ab92"), "stone": ("Grey stone", "#7b8190"),
    "bone": ("Bone wall", "#c9c0a8"), "water": ("Water", "#2f5f8a"), "wood": ("Oak planks", "#8a5a2b"),
    "sky": ("Night sky", "#1a2540"),
}

CONNECTIONS = {
    "opening": {"name": "Opening", "kind": "opening", "axis": "horizontal", "initialState": "open",
                "states": {"open": {"passable": True, "blocksSight": False}}},
    "door": {"name": "Wooden door", "kind": "door", "axis": "horizontal", "material": "wood", "initialState": "closed",
             "states": {"closed": {"passable": False, "blocksSight": True, "transitions": ["open"]},
                        "open": {"passable": True, "blocksSight": False, "transitions": ["closed"]},
                        "locked": {"passable": False, "blocksSight": True, "transitions": []}}},
    "gate": {"name": "Iron gate", "kind": "gate", "axis": "horizontal", "material": "iron", "initialState": "closed",
             "states": {"closed": {"passable": False, "blocksSight": False, "transitions": []},
                        "open": {"passable": True, "blocksSight": False, "transitions": []}}},
    "secretWall": {"name": "Secret wall", "kind": "wall", "axis": "horizontal", "initialState": "closed",
                   "states": {"closed": {"passable": False, "blocksSight": True, "transitions": []},
                              "open": {"passable": True, "blocksSight": False, "transitions": []}}},
    "ladder": {"name": "Ladder", "kind": "ladder", "axis": "vertical", "material": "wood", "initialState": "open",
               "states": {"open": {"passable": True, "blocksSight": False}}},
    "hatch": {"name": "Hatch", "kind": "hatch", "axis": "vertical", "material": "wood", "initialState": "closed",
              "states": {"closed": {"passable": False, "blocksSight": True, "transitions": ["open"]},
                         "open": {"passable": True, "blocksSight": False, "transitions": ["closed"]}}},
}

PROP_TYPES = {
    "sign": {"name": "Sign", "states": ["default"], "initialState": "default",
             "params": [{"name": "text", "type": "string", "default": ""}], "preview": {"color": "#c8a46e", "icon": "sign"}},
    "lever": {"name": "Lever", "states": ["off", "on"], "initialState": "off", "preview": {"color": "#c9ccd1", "icon": "lever"}},
    "button": {"name": "Button", "states": ["up", "down"], "initialState": "up", "preview": {"color": "#c9ccd1", "icon": "button"}},
    "chest": {"name": "Chest", "states": ["closed", "open"], "initialState": "closed", "preview": {"color": "#f2c744", "icon": "chest"}},
    "fountain": {"name": "Fountain", "states": ["default"], "initialState": "default", "preview": {"color": "#5fa8d8", "icon": "generic"}},
    "altar": {"name": "Altar", "states": ["dormant", "glowing"], "initialState": "dormant", "preview": {"color": "#d8c070", "icon": "generic"}},
    "torch": {"name": "Torch", "states": ["lit", "out"], "initialState": "lit", "preview": {"color": "#ff9a30", "icon": "generic"}},
    # Server-side: becomes a SpawnPoint row. Clients don't draw it.
    "spawner": {"name": "Monster spawner", "states": ["default"], "initialState": "default",
                "params": [{"name": "monster", "type": "enum", "options": ["rat", "bat", "skeleton", "goblin", "ghoul"], "required": True},
                           {"name": "respawnSec", "type": "int", "default": 30},
                           {"name": "aggro", "type": "int", "default": 5}],
                "preview": {"color": "#d04040", "icon": "generic"}},
}

CUSTOM_TYPES = {
    "changeMap": {"category": "action", "name": "Change map", "params": [
        {"name": "map", "type": "string", "required": True}, {"name": "cell", "type": "gridPos"},
        {"name": "facing", "type": "direction"}]},
    "spawnMonster": {"category": "action", "name": "Spawn monster", "params": [
        {"name": "monster", "type": "enum", "options": ["rat", "bat", "skeleton", "goblin", "ghoul"], "required": True},
        {"name": "at", "type": "gridPos", "required": True}]},
    "heal": {"category": "action", "name": "Heal player", "params": [
        {"name": "amount", "type": "int"}, {"name": "cooldownSec", "type": "int"}]},
    "minLevel": {"category": "condition", "name": "Player level at least", "params": [{"name": "level", "type": "int", "required": True}]},
    "healReady": {"category": "condition", "name": "Player can be healed (cooldown over)", "params": []},
    "completeTutorial": {"category": "action", "name": "Complete tutorial", "params": []},
}


def P(x, y, z=0):
    return {"x": x, "y": y, "z": z}


def rect(x0, y0, x1, y1, z=0):
    return [(x, y, z) for y in range(y0, y1 + 1) for x in range(x0, x1 + 1)]


def canonical(cell, d):
    x, y, z = cell
    if d in OPP:
        dx, dy, dz = STEP[d]
        return (x + dx, y + dy, z + dz), OPP[d]
    return cell, d


class MapBuilder:
    def __init__(self, map_id, name, start, facing, levels):
        self.id, self.name, self.start, self.facing, self.levels = map_id, name, start, facing, levels
        self.cells = {}        # (x,y,z) -> {area, wall, floor, ceiling}
        self.links = {}        # (from, dir) -> spec
        self.cell_events = {}  # (x,y,z) -> {"onEnter": ..., "onExit": ...}
        self.props, self.events, self.flags = [], {}, {}
        self.on_load = None
        self.custom = set()

    def area(self, name, cells, wall="stone", floor="flagstone", ceiling="ceiling"):
        for c in cells:
            self.cells[c] = {"area": name, "wall": wall, "floor": floor, "ceiling": ceiling}
        return self

    def link(self, cell, direction, type_="opening", state=None, **extra):
        frm, d = canonical(cell, direction)
        spec = {"type": type_, "state": state or CONNECTIONS[type_]["initialState"]}
        spec.update(extra)
        self.links[(frm, d)] = spec
        return self

    def on(self, cell, trigger, event):
        self.cell_events.setdefault(cell, {})[trigger] = event
        return self

    def prop(self, pid, type_, cell, side=None, **extra):
        p = {"id": pid, "type": type_, "cell": P(*cell), "state": extra.pop("state", PROP_TYPES[type_]["initialState"])}
        if side:
            p["side"] = side
        p.update(extra)
        self.props.append(p)
        return self

    def spawner(self, pid, cell, monster, respawn=30, aggro=None):
        params = {"monster": monster, "respawnSec": respawn}
        if aggro is not None:
            params["aggro"] = aggro
        return self.prop(pid, "spawner", cell, params=params)

    def event(self, eid, **ev):
        self.events[eid] = ev
        return self

    def flag(self, name, type_, initial):
        self.flags[name] = {"type": type_, "initial": initial}
        return self

    def build(self):
        cells = []
        for (x, y, z), c in sorted(self.cells.items(), key=lambda kv: (kv[0][2], kv[0][1], kv[0][0])):
            w = c["wall"]
            cell = {"pos": P(x, y, z), "surfaces": {"north": w, "east": w, "south": w, "west": w,
                                                   "up": c["ceiling"], "down": c["floor"]}}
            cell.update(self.cell_events.get((x, y, z), {}))
            cells.append(cell)
        edges = []
        for (x, y, z), c in self.cells.items():
            for d, (dx, dy, dz) in DELTA.items():
                to = (x + dx, y + dy, z + dz)
                spec = self.links.get(((x, y, z), d))
                if spec is None:
                    other = self.cells.get(to)
                    if d == "up" or other is None or other["area"] != c["area"]:
                        continue
                    spec = {"type": "opening", "state": "open"}
                e = {"from": P(x, y, z), "to": P(*to), "dir": d}
                e.update(spec)
                edges.append(e)
        for (frm, d), spec in self.links.items():
            if frm not in self.cells:
                raise ValueError(f"link from missing cell {frm} {d}")
        edges.sort(key=lambda e: (e["from"]["z"], e["from"]["y"], e["from"]["x"], e["dir"]))
        linked = {((e["from"]["x"], e["from"]["y"], e["from"]["z"]), e["dir"]) for e in edges}
        thin = [(c, d) for c in self.cells for d, (dx, dy, dz) in DELTA.items()
                if (c[0] + dx, c[1] + dy, c[2] + dz) in self.cells and (c, d) not in linked]
        if thin:
            # Touching cells with no connection render as paper-thin walls/floors. Keep rooms
            # apart with solid ground and join them through connections.
            raise ValueError(f"{self.id}: thin walls (touching cells, no connection): {sorted(thin)}")
        used_conn = sorted({e["type"] for e in edges})
        used_props = sorted({p["type"] for p in self.props})
        mats = sorted({m for c in self.cells.values() for m in (c["wall"], c["floor"], c["ceiling"])}
                      | {CONNECTIONS[t].get("material") for t in used_conn if CONNECTIONS[t].get("material")})
        allc = list(self.cells)
        bounds = {"min": P(*(min(c[i] for c in allc) for i in range(3))), "max": P(*(max(c[i] for c in allc) for i in range(3)))}
        used_custom = set()

        def scan(obj):
            if isinstance(obj, dict):
                if obj.get("type") == "custom":
                    used_custom.add(obj.get("custom"))
                for v in obj.values():
                    scan(v)
            elif isinstance(obj, list):
                for v in obj:
                    scan(v)
        scan(self.events)
        scan(self.cell_events)
        scan(self.on_load)
        m = {"id": self.id, "name": self.name, "cellSize": 1, "levelHeight": 1, "bounds": bounds,
             "start": {"cell": P(*self.start), "facing": self.facing},
             "defaults": {"wall": "stone", "floor": "flagstone", "ceiling": "ceiling"}}
        if self.on_load:
            m["onLoad"] = self.on_load
        return {
            "format": "dcmm-map", "schemaVersion": 1, "generator": "tools/mapgen.py",
            "map": m,
            "levels": [{"z": z, "name": n} for z, n in sorted(self.levels.items())],
            "cells": cells, "edges": edges, "props": self.props,
            "materials": {k: {"name": MATERIALS[k][0], "color": MATERIALS[k][1]} for k in mats},
            "connectionTypes": {t: CONNECTIONS[t] for t in used_conn},
            "propTypes": {t: PROP_TYPES[t] for t in used_props},
            "customTypes": {t: CUSTOM_TYPES[t] for t in sorted(used_custom)},
            "events": self.events,
            "flags": self.flags,
        }

    def write(self, path):
        doc = self.build()
        path = pathlib.Path(path)
        path.write_text(json.dumps(doc, indent=2) + "\n", encoding="utf-8", newline="\n")
        print(f"wrote {path} ({len(doc['cells'])} cells, {len(doc['edges'])} edges, {len(doc['props'])} props)")
        return doc


def msg(text):
    return {"type": "showMessage", "text": text}


def custom(cid, **params):
    return {"type": "custom", "custom": cid, "params": params}


def edge_target(eid):
    return {"kind": "edge", "id": eid}


def prop_target(pid):
    return {"kind": "prop", "id": pid}
