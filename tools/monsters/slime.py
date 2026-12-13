"""Slime: a glossy gumdrop blob with a scowl and a mouth full of teeth. Moves by hopping, attacks by lunging and
splatting, dies by melting into a puddle. About 0.3 m tall at scale 1."""
import math

from common import Model, animate, body_mats, mat

TINT = (0.35, 0.8, 0.3)
CAM_TARGET = (0, 0, 0.14)
CAM_DIST = 1.1


def build():
    body, dark, light = body_mats()
    body.node_tree.nodes["Principled BSDF"].inputs["Roughness"].default_value = 0.18
    eye = mat("Eye", (1.0, 0.8, 0.15), 0.3, emit=(1.0, 0.65, 0.05), emit_strength=2.5)
    black = mat("Pupil", (0.02, 0.02, 0.03), 0.2)
    mouth = mat("Mouth", (0.06, 0.01, 0.02), 0.6)
    tooth = mat("Tooth", (0.9, 0.88, 0.72), 0.4)

    m = Model("Slime")
    m.bone("root", (0, 0, 0), (0, 0, 0.05))
    m.bone("body", (0, 0, 0), (0, 0, 0.15), "root")

    # Gumdrop: a sphere with a flattened base and a pulled-up peak.
    blob = m.sphere("body", body, (0, 0, 0.12), (0.19, 0.19, 0.14), segments=20, rings=12)
    for v in blob.data.vertices:
        z = v.co.z
        if z < 0.03:
            # Flatten the base and flare it a little so it sits on the floor.
            v.co.z = 0.0 + (z - (-0.02)) * 0.15 if z > -0.02 else 0.0
            v.co.x *= 1.06
            v.co.y *= 1.06
        elif z > 0.12:
            t = (z - 0.12) / 0.14
            v.co.z = z + 0.09 * t ** 2
            shrink = 1 - 0.25 * t ** 2
            v.co.x *= shrink
            v.co.y *= shrink
    # Highlight so it reads as wet.
    m.sphere("body", light, (0.05, 0.09, 0.2), (0.035, 0.02, 0.025), rot=(0, 0, 30), segments=8, rings=6)

    # Face: narrow glowing eyes with slit pupils under a heavy V-shaped brow, and a wide
    # maw full of crooked teeth.
    for s in (-1, 1):
        m.sphere("body", eye, (s * 0.056, 0.168, 0.158), (0.03, 0.012, 0.015),
                 rot=(0, -s * 18, -s * 18), segments=12, rings=6)
        m.sphere("body", black, (s * 0.054, 0.179, 0.157), (0.0045, 0.004, 0.012),
                 rot=(0, -s * 10, 0), segments=6, rings=4)
        m.box("body", dark, (s * 0.052, 0.168, 0.182), (0.075, 0.035, 0.02),
              rot=(0, -s * 28, -s * 16), smooth=True, subdiv=1)
    m.sphere("body", mouth, (0, 0.162, 0.082), (0.088, 0.032, 0.042), segments=16, rings=8)
    for i, x in enumerate((-0.06, -0.037, -0.013, 0.012, 0.036, 0.06)):
        y = 0.188 - 4 * x * x
        m.cone("body", tooth, (x, y, 0.112 - 0.004 * (i % 2)), 0.011, 0.0, 0.036 + 0.01 * (i % 2),
               rot=(165, 0, 0), verts=5)
    for i, x in enumerate((-0.048, -0.024, 0.0, 0.024, 0.048)):
        y = 0.186 - 4 * x * x
        m.cone("body", tooth, (x, y, 0.05), 0.009, 0.0, 0.028 + 0.008 * ((i + 1) % 2),
               rot=(-15, 0, 0), verts=5)

    arm = m.finish()

    animate(arm, "idle", {
        "body": [(1, {"s": (1.04, 1.04, 0.95)}), (21, {"s": (0.97, 0.97, 1.05)})],
    }, 40, loop=True)

    animate(arm, "move", {
        "root": [(1, {}), (6, {}), (10, {"l": (0, 0, 0.1)}), (14, {"l": (0, 0, 0.02)}), (16, {})],
        "body": [(1, {"s": (1.15, 1.15, 0.8)}), (6, {"s": (0.88, 0.88, 1.2), "r": (-8, 0, 0)}),
                 (10, {"s": (0.96, 0.96, 1.06)}), (16, {"s": (1.2, 1.2, 0.76)})],
    }, 20, loop=True)

    animate(arm, "attack", {
        "root": [(1, {}), (7, {"l": (0, -0.04, 0)}), (11, {"l": (0, 0.18, 0.08)}),
                 (14, {"l": (0, 0.22, 0)}), (24, {})],
        "body": [(1, {}), (7, {"s": (1.12, 1.12, 0.82), "r": (14, 0, 0)}),
                 (11, {"s": (0.85, 0.85, 1.22), "r": (-28, 0, 0)}),
                 (14, {"s": (1.3, 1.3, 0.7), "r": (-10, 0, 0)}), (19, {"s": (0.95, 0.95, 1.06)}),
                 (24, {})],
    }, 24)

    animate(arm, "hit", {
        "root": [(1, {}), (3, {"l": (0, -0.06, 0)}), (14, {})],
        "body": [(1, {}), (3, {"s": (1.22, 1.22, 0.74), "r": (14, 0, 0)}),
                 (7, {"s": (0.9, 0.9, 1.14), "r": (-4, 0, 0)}), (11, {"s": (1.04, 1.04, 0.97)}),
                 (14, {})],
    }, 14)

    animate(arm, "die", {
        "body": [(1, {}), (5, {"s": (1.22, 1.22, 0.78)}), (9, {"s": (0.84, 0.84, 1.28)}),
                 (18, {"s": (1.6, 1.6, 0.25)}), (30, {"s": (1.9, 1.9, 0.07)}),
                 (36, {"s": (1.95, 1.95, 0.05)})],
        "root": [(1, {}), (9, {"l": (0, 0, 0.04)}), (18, {}), (36, {})],
    }, 36)
    return arm
