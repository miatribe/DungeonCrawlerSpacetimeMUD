"""Generates the online maps: client/maps/hub.json (the town everyone returns to) and
client/maps/crypt.json (the first shared dungeon). They stand in for DCMM-drawn maps.

    python tools/gen_world_maps.py
    python tools/import_map.py client/maps/hub.json client/maps/crypt.json

Shared-map conventions (see docs/status.md): flags and named events are per map unless the
name starts with "p."; inline `once` events are per player; messages and teleports reach
only the player who triggered them.
"""
import pathlib

from mapgen import MapBuilder, rect, msg, custom, edge_target, prop_target

MAPS = pathlib.Path(__file__).resolve().parent.parent / "client" / "maps"

# Hub arrival cell when coming back from the crypt (just south of the crypt portal).
HUB_FROM_CRYPT = (6, 2, 0)


def lever_events(b, lever_a, lever_b, gate, opened_text, closed_text):
    def pull(lever):
        return {
            "conditions": [{"type": "state", "target": prop_target(lever), "equals": "off"}],
            "actions": [{"type": "setPropState", "target": prop_target(lever), "state": "on"},
                        {"type": "runEvent", "event": "checkGate"}],
            "else": [{"type": "setPropState", "target": prop_target(lever), "state": "off"},
                     {"type": "runEvent", "event": "checkGate"}],
        }
    b.event("pull_" + lever_a, **pull(lever_a))
    b.event("pull_" + lever_b, **pull(lever_b))
    b.event("checkGate",
            conditions=[{"type": "state", "target": prop_target(lever_a), "equals": "on"},
                        {"type": "state", "target": prop_target(lever_b), "equals": "on"}],
            actions=[{"type": "setConnectionState", "target": edge_target(gate), "state": "open"}, msg(opened_text)],
            **{"else": [{"type": "setConnectionState", "target": edge_target(gate), "state": "closed"}, msg(closed_text)]})


def torch(b, pid, cell, side):
    """A wall torch anyone can snuff out or relight (shared with everyone on the map)."""
    b.prop(pid, "torch", cell, side=side, onUse="use_" + pid)
    b.event("use_" + pid,
            conditions=[{"type": "state", "target": prop_target(pid), "equals": "lit"}],
            actions=[{"type": "setPropState", "target": prop_target(pid), "state": "out"},
                     msg("You snuff out the torch.")],
            **{"else": [{"type": "setPropState", "target": prop_target(pid), "state": "lit"},
                        msg("You relight the torch.")]})


def altar_flare(pid, ms=3000):
    """Actions that light an altar up for a moment (the dim event comes from altar_dim)."""
    return [{"type": "setPropState", "target": prop_target(pid), "state": "glowing"},
            {"type": "runEvent", "event": "dim_" + pid, "delayMs": ms}]


def altar_dim(b, pid):
    b.event("dim_" + pid, actions=[{"type": "setPropState", "target": prop_target(pid), "state": "dormant"}])


def hub():
    b = MapBuilder("hub", "Lanternfall Square", start=(6, 6, 0), facing="north", levels={0: "Square"})
    b.area("square", rect(3, 3, 9, 9), wall="plaster", floor="cobble", ceiling="sky")
    b.area("crypt_road", [(6, 0, 0), (6, 1, 0), (6, 2, 0)], wall="stone", floor="dirt", ceiling="sky")
    b.area("shrine", rect(0, 5, 1, 7), wall="moss", floor="flagstone")
    b.area("shrine_hall", [(2, 6, 0)], wall="moss", floor="flagstone")  # one cell of rock between rooms
    b.link((6, 2, 0), "south")                                    # road opens onto the square
    b.link((1, 6, 0), "east")                                     # shrine -> its passage
    b.link((2, 6, 0), "east", "door", id="shrine_door")           # anyone can open or close it

    b.prop("sign_welcome", "sign", (7, 3, 0), side="north", onUse="readWelcome",
           params={"text": "Lanternfall Square"})
    b.prop("sign_crypt", "sign", (6, 1, 0), side="east", onUse="readCryptSign",
           params={"text": "The Old Crypt"})
    b.prop("fountain", "fountain", (9, 6, 0), side="east", onUse="drink")
    b.prop("shrine_altar", "altar", (0, 6, 0), side="west", onUse="pray")
    torch(b, "torch_w", (3, 9, 0), "south")
    torch(b, "torch_e", (9, 9, 0), "south")

    b.on((6, 0, 0), "onEnter", "toCrypt")
    b.on((5, 5, 0), "onEnter", {"once": True, "actions": [
        msg("Welcome to Lanternfall. The fountain to the east heals; the road north leads to the Old Crypt.")]})

    b.event("readWelcome", actions=[msg("\"Lanternfall Square. Delvers rest here; the dead do not follow.\"")])
    b.event("readCryptSign", actions=[msg("\"The Old Crypt. Rats in the halls, bones in the deep. Two levers open the ossuary gate.\"")])
    # The hub has no monsters, so its heals have no cooldown.
    b.event("drink", actions=[custom("heal", cooldownSec=0), msg("The cold water restores you.")])
    b.event("pray",
            conditions=[custom_condition("minLevel", level=5)],
            actions=[msg("The shrine hums. The deep crypt will not turn you away."), custom("heal", cooldownSec=0),
                     *altar_flare("shrine_altar")],
            **{"else": [msg("The shrine is silent. Return when you are stronger (level 5).")]})
    altar_dim(b, "shrine_altar")
    b.event("toCrypt", actions=[custom("changeMap", map="crypt")])
    return b


def custom_condition(cid, **params):
    return {"type": "custom", "custom": cid, "params": params}


def crypt():
    b = MapBuilder("crypt", "The Old Crypt", start=(2, 1, 0), facing="east", levels={-1: "Ossuary", 0: "Crypt"})
    b.area("entry", rect(1, 0, 3, 2), wall="bone", floor="flagstone")
    b.area("exit", [(0, 1, 0)], wall="stone", floor="dirt", ceiling="sky")
    b.area("hall", rect(4, 1, 8, 1), wall="stone")
    b.area("levers", rect(9, 0, 11, 4), wall="stone")
    b.area("gate_pass", [(10, 5, 0)], wall="stone")                # rock between the lever room and the bones
    b.area("bones", rect(9, 6, 11, 9), wall="bone")
    # The ossuary lies south of the bone hall, not under it: only the ladder shaft (10,9) is
    # stacked, so no floor is shared without a connection.
    b.area("shaft_foot", [(10, 9, -1)], wall="bone", floor="dirt")
    b.area("ossuary", rect(8, 10, 12, 13, -1), wall="bone", floor="dirt")

    b.link((0, 1, 0), "east")                                      # the way out, west of the start
    b.link((3, 1, 0), "east")                                      # entry -> hall
    b.link((8, 1, 0), "east", "door", id="lever_door")             # hall -> lever room
    b.link((10, 4, 0), "south", "gate", id="bone_gate", onBump="bumpGate")
    b.link((10, 5, 0), "south")                                    # gate passage -> bone hall
    b.link((10, 9, 0), "down", "ladder")                           # bone hall -> ossuary
    b.link((10, 9, -1), "south")                                   # foot of the ladder -> ossuary

    b.on((0, 1, 0), "onEnter", "toHub")
    b.on((1, 1, 0), "onEnter", {"once": True, "actions": [msg("The air smells of dust. West leads back to town.")]})
    b.on((9, 1, 0), "onEnter", {"once": True, "actions": [msg("Two levers, two walls. Pull both and the gate south opens for everyone.")]})
    b.on((10, 9, 0), "onEnter", {"once": True, "actions": [msg("A ladder leads down into the ossuary.")]})

    b.prop("sign_entry", "sign", (2, 0, 0), side="north", onUse="readEntry", params={"text": "Mind the slimes."})
    b.prop("lever_w", "lever", (9, 0, 0), side="north", onUse="pull_lever_w")
    b.prop("lever_e", "lever", (11, 4, 0), side="south", onUse="pull_lever_e")
    b.prop("altar", "altar", (12, 12, -1), side="east", onUse="touchAltar")
    torch(b, "torch_entry", (1, 2, 0), "south")

    b.spawner("sp_slime_hall", (7, 1, 0), "slime", respawn=20, aggro=4)
    b.spawner("sp_slime_levers", (10, 2, 0), "slime", respawn=25, aggro=4)
    b.spawner("sp_bat_levers", (11, 0, 0), "bat", respawn=30, aggro=5)
    b.spawner("sp_goblin_a", (9, 8, 0), "goblin", respawn=45)
    b.spawner("sp_goblin_b", (11, 7, 0), "goblin", respawn=45)
    b.spawner("sp_goblin_c", (8, 12, -1), "goblin", respawn=60)
    b.spawner("sp_goblin_d", (11, 11, -1), "goblin", respawn=90, aggro=4)

    lever_events(b, "lever_w", "lever_e", "bone_gate",
                 "Both levers are down. The bone gate grinds open!",
                 "A lever clicks. The gate waits for its partner.")
    b.event("bumpGate", actions=[msg("The iron gate won't budge. Two levers in this room work it.")])
    b.event("readEntry", actions=[msg("\"Mind the slimes. Pull both levers to reach the bones. The altar below blesses the brave.\"")])
    b.event("touchAltar",
            conditions=[custom_condition("minLevel", level=4)],
            actions=[{"type": "runEvent", "event": "altarHeal"}],
            **{"else": [msg("The altar is cold to the touch. (Level 4 to use it.)")]})
    # Mid-dungeon heal: once a minute per player, so it can't be spammed during a fight.
    b.event("altarHeal",
            conditions=[custom_condition("healReady")],
            actions=[custom("heal", cooldownSec=60), msg("The altar flares. Your wounds close."), *altar_flare("altar")],
            **{"else": [msg("The altar's glow is faint. It needs time to gather strength.")]})
    altar_dim(b, "altar")
    b.event("toHub", actions=[custom("changeMap", map="hub", cell={"x": HUB_FROM_CRYPT[0], "y": HUB_FROM_CRYPT[1], "z": 0},
                                     facing="south")])
    return b


if __name__ == "__main__":
    hub().write(MAPS / "hub.json")
    crypt().write(MAPS / "crypt.json")
