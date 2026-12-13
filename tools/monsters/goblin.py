"""Goblin: a hunched little humanoid with a big head, long ears and hooked nose, wearing a
loincloth and carrying a spiked club. Walks, swings the club overhead, staggers when hit
and falls on its back when it dies. About 0.62 m tall at scale 1."""
from common import Model, animate, body_mats, mat

TINT = (0.33, 0.55, 0.2)
CAM_TARGET = (0, 0, 0.3)
CAM_DIST = 1.6


def build():
    body, dark, light = body_mats()
    cloth = mat("Cloth", (0.32, 0.2, 0.11), 0.9)
    belt = mat("Leather", (0.16, 0.1, 0.06), 0.7)
    wood = mat("Wood", (0.38, 0.25, 0.13), 0.85)
    metal = mat("Metal", (0.55, 0.55, 0.58), 0.35, metal=0.8)
    eye = mat("Eye", (1.0, 0.85, 0.2), 0.3, emit=(1.0, 0.75, 0.1), emit_strength=2.0)
    pupil = mat("Pupil", (0.03, 0.02, 0.02), 0.3)
    tooth = mat("Tooth", (0.92, 0.88, 0.72), 0.5)
    mouth = mat("Mouth", (0.1, 0.03, 0.03), 0.6)

    m = Model("Goblin")
    m.bone("root", (0, 0, 0), (0, 0, 0.08))
    m.bone("hips", (0, 0, 0.25), (0, 0, 0.31), "root")
    m.bone("spine", (0, 0, 0.29), (0, 0.025, 0.43), "hips")
    m.bone("head", (0, 0.03, 0.43), (0, 0.05, 0.57), "spine")
    for s, n in ((-1, "L"), (1, "R")):
        m.bone("arm." + n, (s * 0.1, 0.02, 0.41), (s * 0.125, 0.025, 0.31), "spine")
        m.bone("forearm." + n, (s * 0.125, 0.025, 0.31), (s * 0.13, 0.04, 0.215), "arm." + n)
        m.bone("thigh." + n, (s * 0.05, 0, 0.26), (s * 0.055, 0.012, 0.14), "hips")
        m.bone("shin." + n, (s * 0.055, 0.012, 0.14), (s * 0.055, 0, 0.03), "thigh." + n)

    # Torso: pot belly, narrow shoulders, a loincloth and belt.
    m.box("spine", body, (0, 0.005, 0.36), (0.17, 0.13, 0.17), smooth=True, subdiv=2, taper=(1.15, 1.0))
    m.sphere("spine", light, (0, 0.04, 0.33), (0.07, 0.05, 0.065), segments=10, rings=6)
    m.box("hips", cloth, (0, 0, 0.255), (0.165, 0.125, 0.075), smooth=True, subdiv=1)
    m.box("hips", cloth, (0, 0.055, 0.2), (0.08, 0.02, 0.1), taper=(1.2, 1))
    m.box("hips", belt, (0, 0.003, 0.29), (0.172, 0.132, 0.022), smooth=True, subdiv=1)
    m.box("hips", metal, (0, 0.07, 0.29), (0.03, 0.01, 0.024))

    # Head.
    hz = 0.5
    m.box("head", body, (0, 0.035, hz), (0.165, 0.14, 0.13), smooth=True, subdiv=2, taper=(1.05, 0.9))
    m.box("head", body, (0, 0.06, hz - 0.045), (0.12, 0.1, 0.05), smooth=True, subdiv=2)   # jaw
    m.cone("head", body, (0, 0.095, hz + 0.0), 0.022, 0.006, 0.07, rot=(-110, 0, 0), verts=8, smooth=True)
    m.box("head", dark, (0, 0.1, hz + 0.035), (0.12, 0.03, 0.022), rot=(10, 0, 0), smooth=True, subdiv=1)
    for s in (-1, 1):
        # Ears: long, flat and swept back.
        m.cone("head", body, (s * 0.075, 0.03, hz + 0.01), 0.032, 0.0, 0.13,
               rot=(-25, s * 72, s * -18), verts=6, scale=(1, 0.4, 1))
        m.cone("head", dark, (s * 0.078, 0.034, hz + 0.012), 0.02, 0.0, 0.09,
               rot=(-25, s * 72, s * -18), verts=6, scale=(1, 0.3, 1))
        m.sphere("head", eye, (s * 0.038, 0.1, hz + 0.018), (0.02, 0.012, 0.016), segments=10, rings=6)
        m.sphere("head", pupil, (s * 0.036, 0.11, hz + 0.017), (0.007, 0.005, 0.011), segments=6, rings=4)
        m.cone("head", tooth, (s * 0.03, 0.105, hz - 0.045), 0.008, 0.0, 0.028, verts=4)
    m.box("head", mouth, (0, 0.108, hz - 0.035), (0.075, 0.01, 0.012), smooth=True, subdiv=1)

    # Arms and legs.
    for s, n in ((-1, "L"), (1, "R")):
        m.sphere("arm." + n, body, (s * 0.1, 0.02, 0.405), 0.035, segments=8, rings=6)
        m.limb("arm." + n, body, (s * 0.1, 0.02, 0.41), (s * 0.125, 0.025, 0.31), 0.026, 0.021, verts=8)
        m.limb("forearm." + n, body, (s * 0.125, 0.025, 0.31), (s * 0.13, 0.04, 0.225), 0.022, 0.018, verts=8)
        m.sphere("forearm." + n, body, (s * 0.13, 0.042, 0.2), (0.028, 0.03, 0.032), segments=8, rings=6)
        m.box("forearm." + n, belt, (s * 0.128, 0.035, 0.25), (0.05, 0.05, 0.03), smooth=True, subdiv=1)
        m.limb("thigh." + n, body, (s * 0.05, 0, 0.27), (s * 0.055, 0.012, 0.14), 0.032, 0.025, verts=8)
        m.limb("shin." + n, body, (s * 0.055, 0.012, 0.14), (s * 0.055, 0, 0.03), 0.024, 0.018, verts=8)
        m.box("shin." + n, body, (s * 0.057, 0.025, 0.017), (0.055, 0.1, 0.034), smooth=True, subdiv=2)

    # Spiked club in the right hand, pointing forward and up.
    grip = (0.13, 0.045, 0.2)
    # Points forward and a little down from the fist; spikes stick out of the thick end.
    from mathutils import Vector
    a = Vector((grip[0], grip[1] - 0.035, grip[2] + 0.01))
    d = Vector((0, 0.95, 0.12)).normalized()
    m.limb("forearm.R", wood, a, a + d * 0.27, 0.014, 0.036, verts=8)
    side = Vector((1, 0, 0))
    up = d.cross(side).normalized()
    for t, off in ((0.2, side), (0.2, -side), (0.22, -up), (0.24, up), (0.17, up * 0.7 + side * 0.7)):
        base = a + d * t + off * 0.025
        m.limb("forearm.R", metal, base, base + off * 0.03, 0.008, 0.0, verts=4, smooth=False)

    arm = m.finish()

    def keys(*frames):
        out = {}
        for f, bones in frames:
            for b, k in bones.items():
                out.setdefault(b, []).append((f, k))
        return out

    hunch = {"r": (-12, 0, 0)}
    animate(arm, "idle", keys(
        (1, {"spine": hunch, "head": {"r": (8, 0, 0)}, "arm.L": {"r": (5, 0, 6)},
             "arm.R": {"r": (15, 0, -4)}, "forearm.R": {"r": (25, 0, 0)}, "forearm.L": {"r": (15, 0, 0)},
             "hips": {}}),
        (21, {"spine": {"r": (-8, 0, 0), "s": 1.03}, "head": {"r": (4, 0, -10)},
              "arm.L": {"r": (0, 0, 8)}, "arm.R": {"r": (12, 0, -6)}, "forearm.R": {"r": (30, 0, 0)},
              "forearm.L": {"r": (10, 0, 0)}, "hips": {"l": (0, 0, -0.006)}}),
    ), 40, loop=True)

    walk = keys(
        (1, {"thigh.L": {"r": (30, 0, 0)}, "shin.L": {}, "thigh.R": {"r": (-28, 0, 0)},
             "shin.R": {"r": (-10, 0, 0)}, "arm.L": {"r": (-25, 0, 6)}, "arm.R": {"r": (30, 0, -4)},
             "forearm.L": {"r": (20, 0, 0)}, "forearm.R": {"r": (30, 0, 0)},
             "spine": {"r": (-14, 0, -4)}, "head": {"r": (10, 0, 3)}, "hips": {"r": (0, 0, 6)},
             "root": {}}),
        (6, {"shin.L": {"r": (-10, 0, 0)}, "shin.R": {"r": (-55, 0, 0)},
             "root": {"l": (0, 0, 0.018)}}),
        (11, {"thigh.L": {"r": (-28, 0, 0)}, "shin.L": {"r": (-10, 0, 0)},
              "thigh.R": {"r": (30, 0, 0)}, "shin.R": {}, "arm.L": {"r": (25, 0, 6)},
              "arm.R": {"r": (5, 0, -4)}, "forearm.L": {"r": (30, 0, 0)},
              "spine": {"r": (-14, 0, 4)}, "head": {"r": (10, 0, -3)}, "hips": {"r": (0, 0, -6)},
              "root": {}}),
        (16, {"shin.L": {"r": (-55, 0, 0)}, "shin.R": {"r": (-10, 0, 0)},
              "root": {"l": (0, 0, 0.018)}}),
    )
    animate(arm, "move", walk, 21, loop=True)

    animate(arm, "attack", keys(
        (1, {"spine": hunch, "arm.R": {"r": (15, 0, 0)}, "forearm.R": {"r": (25, 0, 0)},
             "arm.L": {}, "head": {}, "root": {}, "thigh.L": {}, "thigh.R": {}, "shin.R": {}}),
        (9, {"spine": {"r": (14, 0, 10)}, "arm.R": {"r": (175, 0, -10)}, "forearm.R": {"r": (60, 0, 0)},
             "arm.L": {"r": (20, -40, 0)}, "head": {"r": (-10, 0, 0)}, "root": {"l": (0, -0.02, 0)},
             "thigh.L": {"r": (20, 0, 0)}, "thigh.R": {"r": (-15, 0, 0)}, "shin.R": {"r": (-15, 0, 0)}}),
        (13, {"spine": {"r": (-32, 0, -8)}, "arm.R": {"r": (70, 0, 5)}, "forearm.R": {"r": (5, 0, 0)},
              "arm.L": {"r": (-30, -30, 0)}, "head": {"r": (20, 0, 0)}, "root": {"l": (0, 0.07, -0.01)},
              "thigh.L": {"r": (40, 0, 0)}, "thigh.R": {"r": (-25, 0, 0)}, "shin.R": {"r": (-20, 0, 0)}}),
        (17, {"spine": {"r": (-30, 0, -6)}, "arm.R": {"r": (60, 0, 5)}, "forearm.R": {"r": (5, 0, 0)},
              "root": {"l": (0, 0.06, -0.01)}}),
        (26, {"spine": hunch, "arm.R": {"r": (15, 0, 0)}, "forearm.R": {"r": (25, 0, 0)},
              "arm.L": {}, "head": {}, "root": {}, "thigh.L": {}, "thigh.R": {}, "shin.R": {}}),
    ), 26)

    animate(arm, "hit", keys(
        (1, {"spine": hunch, "head": {}, "root": {}, "arm.L": {}, "arm.R": {"r": (15, 0, 0)},
             "forearm.R": {"r": (25, 0, 0)}}),
        (3, {"spine": {"r": (18, 0, 12)}, "head": {"r": (28, 0, -10)}, "root": {"l": (0, -0.05, 0)},
             "arm.L": {"r": (-25, 45, 0)}, "arm.R": {"r": (-10, -45, 0)}, "forearm.R": {"r": (40, 0, 0)}}),
        (8, {"spine": {"r": (-4, 0, 4)}, "head": {"r": (10, 0, -4)}, "root": {"l": (0, -0.03, 0)},
             "arm.L": {"r": (-5, 15, 0)}, "arm.R": {"r": (10, -15, 0)}}),
        (14, {"spine": hunch, "head": {}, "root": {}, "arm.L": {}, "arm.R": {"r": (15, 0, 0)},
              "forearm.R": {"r": (25, 0, 0)}}),
    ), 14)

    animate(arm, "die", keys(
        (1, {"spine": hunch, "head": {}, "root": {}, "arm.L": {}, "arm.R": {"r": (15, 0, 0)},
             "thigh.L": {}, "thigh.R": {}, "shin.L": {}, "shin.R": {}}),
        (5, {"spine": {"r": (20, 0, 12)}, "head": {"r": (30, 0, -10)}, "root": {"l": (0, -0.04, 0)},
             "arm.L": {"r": (-30, 50, 0)}, "arm.R": {"r": (-20, -50, 0)}}),
        (12, {"spine": {"r": (10, 0, 6)}, "root": {"l": (0, -0.06, -0.02), "r": (12, 0, 0)},
              "thigh.L": {"r": (25, 0, 0)}, "shin.L": {"r": (-40, 0, 0)}}),
        (22, {"spine": {"r": (5, 0, 0)}, "head": {"r": (20, 0, 25)}, "root": {"l": (0, -0.07, 0.065), "r": (88, 0, 8)},
              "arm.L": {"r": (0, 75, 0)}, "arm.R": {"r": (10, -70, 0)},
              "thigh.L": {"r": (35, 0, 0)}, "shin.L": {"r": (-45, 0, 0)}, "thigh.R": {"r": (15, 0, 0)}}),
        (26, {"root": {"l": (0, -0.07, 0.085), "r": (80, 0, 8)}, "head": {"r": (10, 0, 25)}}),
        (30, {"root": {"l": (0, -0.07, 0.065), "r": (86, 0, 8)}, "head": {"r": (18, 0, 30)},
              "arm.L": {"r": (0, 80, 0)}, "arm.R": {"r": (10, -78, 0)}}),
        (40, {"spine": {"r": (5, 0, 0)}, "head": {"r": (18, 0, 30)}, "root": {"l": (0, -0.07, 0.065), "r": (86, 0, 8)},
              "arm.L": {"r": (0, 80, 0)}, "arm.R": {"r": (10, -78, 0)},
              "thigh.L": {"r": (35, 0, 0)}, "shin.L": {"r": (-45, 0, 0)}, "thigh.R": {"r": (15, 0, 0)},
              "shin.R": {}}),
    ), 40)
    return arm
