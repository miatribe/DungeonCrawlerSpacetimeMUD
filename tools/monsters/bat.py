"""Bat: a furry body with big ears and scalloped membrane wings, hovering at head height.
Flaps to move, dives in to bite, crashes to the floor when it dies. Wingspan about 0.8 m
at scale 1; the hover height is part of the model (the root stays on the floor)."""
from common import Model, animate, body_mats, mat

TINT = (0.32, 0.24, 0.36)
CAM_TARGET = (0, 0, 0.36)
CAM_DIST = 1.35
H = 0.5   # hover height of the body center


def _wing_pts(side):
    """Membrane points (x, y) for the right wing, mirrored for side = -1."""
    pts = [
        (0.035, 0.03), (0.035, -0.05), (0.12, -0.085), (0.2, 0.045), (0.2, -0.07),
        (0.4, 0.0), (0.33, -0.045), (0.33, -0.12), (0.27, -0.085), (0.24, -0.14),
    ]
    return [(side * x, y, H + (x - 0.035) * 0.12) for x, y in pts]


def build():
    body, dark, light = body_mats()
    eye = mat("Eye", (1.0, 0.15, 0.1), 0.3, emit=(1.0, 0.12, 0.05), emit_strength=3.0)
    tooth = mat("Tooth", (0.95, 0.93, 0.85), 0.4)
    nose = mat("Nose", (0.1, 0.06, 0.07), 0.5)

    m = Model("Bat")
    m.bone("root", (0, 0, 0), (0, 0, 0.1))
    m.bone("body", (0, -0.05, H), (0, 0.05, H), "root")
    m.bone("head", (0, 0.05, H + 0.02), (0, 0.12, H + 0.03), "body")
    for s, n in ((1, "R"), (-1, "L")):
        m.bone("wing1." + n, (s * 0.035, 0, H), (s * 0.2, 0.045, H + 0.02), "body")
        m.bone("wing2." + n, (s * 0.2, 0.045, H + 0.02), (s * 0.4, 0, H + 0.04), "wing1." + n)

    # Body, belly and little feet.
    m.sphere("body", body, (0, -0.005, H), (0.06, 0.075, 0.068), segments=12, rings=8)
    m.sphere("body", light, (0, 0.025, H - 0.018), (0.042, 0.05, 0.045), segments=10, rings=6)
    for s in (-1, 1):
        m.limb("body", dark, (s * 0.02, -0.04, H - 0.05), (s * 0.024, -0.05, H - 0.085), 0.008, 0.003)

    # Head: skull, snout, ears, eyes, fangs.
    m.sphere("head", body, (0, 0.075, H + 0.03), (0.05, 0.048, 0.046), segments=12, rings=8)
    m.sphere("head", light, (0, 0.112, H + 0.018), (0.026, 0.026, 0.02), segments=8, rings=6)
    m.sphere("head", nose, (0, 0.136, H + 0.024), (0.01, 0.006, 0.006), segments=6, rings=4)
    for s in (-1, 1):
        m.cone("head", body, (s * 0.028, 0.068, H + 0.06), 0.024, 0.0, 0.075,
               rot=(-12, s * 28, 0), verts=6, scale=(1, 0.45, 1))
        m.cone("head", dark, (s * 0.029, 0.073, H + 0.064), 0.014, 0.0, 0.055,
               rot=(-12, s * 28, 0), verts=6, scale=(1, 0.3, 1))
        m.sphere("head", eye, (s * 0.022, 0.112, H + 0.045), 0.011, segments=8, rings=6)
        m.cone("head", tooth, (s * 0.011, 0.122, H + 0.008), 0.005, 0.0, 0.02, rot=(180, 0, 0), verts=4)

    # Wings: membrane (inner part follows wing1, outer part wing2, the wrist edge is shared)
    # plus finger bones along the edges.
    for s, n in ((1, "R"), (-1, "L")):
        w1, w2 = "wing1." + n, "wing2." + n
        pts = _wing_pts(s)
        weights = [{"body": 1}, {"body": 1}, {w1: 1}, {w1: 1}, {w1: 0.5, w2: 0.5},
                   {w2: 1}, {w2: 1}, {w2: 1}, {w2: 1}, {w2: 1}]
        faces = [[0, 1, 2, 4, 3], [3, 4, 9, 8, 7, 6, 5]]
        if s < 0:
            faces = [list(reversed(f)) for f in faces]
        m.skinned(dark, pts, faces, weights)
        m.limb(w1, body, pts[0], pts[3], 0.012, 0.009)
        for tip in (5, 7, 9):
            m.limb(w2, body, pts[3], pts[tip], 0.007, 0.002, verts=5)
        m.cone(w2, dark, pts[3], 0.006, 0.0, 0.03, rot=(-70, 0, 0), verts=4)   # thumb claw

    arm = m.finish()

    def wings(r1, r2, sweep1=0, sweep2=0):
        """Right-wing angles in degrees (positive = down / forward), mirrored to the left."""
        return {
            "wing1.R": {"r": (0, r1, sweep1)}, "wing2.R": {"r": (0, r2, sweep2)},
            "wing1.L": {"r": (0, -r1, -sweep1)}, "wing2.L": {"r": (0, -r2, -sweep2)},
        }

    def keys(*frames):
        """frames: (frame, {bone: key}) -> {bone: [(frame, key)]}"""
        out = {}
        for f, bones in frames:
            for b, k in bones.items():
                out.setdefault(b, []).append((f, k))
        return out

    def flap(length, lift, pitch):
        q = length // 4
        return keys(
            (1, {**wings(-55, -30), "root": {"l": (0, 0, -lift)}, "body": {"r": (pitch, 0, 0)}}),
            (1 + q, {**wings(-10, -40)}),
            (1 + 2 * q, {**wings(42, 30), "root": {"l": (0, 0, lift)}}),
            (1 + 3 * q, {**wings(10, 40), "body": {"r": (pitch + 4, 0, 0)}}),
        )

    animate(arm, "idle", flap(16, 0.02, 0), 17, loop=True)
    animate(arm, "move", flap(12, 0.015, -14), 13, loop=True)

    animate(arm, "attack", keys(
        (1, {**wings(-40, -30), "root": {}, "head": {}}),
        (6, {**wings(-70, -30), "root": {"l": (0, -0.05, 0.06), "r": (20, 0, 0)},
             "head": {"r": (15, 0, 0)}}),
        (10, {**wings(10, 20, -40, -20), "root": {"l": (0, 0.24, -0.1), "r": (-35, 0, 0)},
              "head": {"r": (-25, 0, 0)}}),
        (13, {**wings(30, 30), "root": {"l": (0, 0.17, -0.06), "r": (-15, 0, 0)},
              "head": {"r": (-5, 0, 0)}}),
        (20, {**wings(-30, -20), "root": {}, "head": {}}),
    ), 20)

    animate(arm, "hit", keys(
        (1, {**wings(-20, -10), "root": {}}),
        (3, {**wings(-75, -40), "root": {"l": (0, -0.08, 0.04), "r": (25, 0, 18)}}),
        (7, {**wings(20, 20), "root": {"l": (0, -0.03, 0.01), "r": (-6, 0, -6)}}),
        (12, {**wings(-20, -10), "root": {}}),
    ), 12)

    floor = -(H - 0.055)
    animate(arm, "die", keys(
        (1, {**wings(-20, -10), "root": {}, "head": {}}),
        (4, {**wings(-70, -40), "root": {"l": (0, -0.04, 0.03), "r": (25, 0, 20)}}),
        (12, {**wings(-20, 60), "root": {"l": (0, -0.02, -0.15), "r": (-20, 0, 50)},
              "head": {"r": (10, 0, 0)}}),
        (22, {**wings(10, 14), "root": {"l": (0, 0.02, floor), "r": (-4, 0, 20)},
              "head": {"r": (-18, 0, 25)}}),
        (26, {**wings(4, 8), "root": {"l": (0, 0.025, floor + 0.03), "r": (-4, 0, 22)}}),
        (30, {**wings(12, 16), "root": {"l": (0, 0.03, floor), "r": (-4, 0, 22)}}),
        (40, {**wings(12, 16), "root": {"l": (0, 0.03, floor), "r": (-4, 0, 22)},
              "head": {"r": (-18, 0, 25)}}),
    ), 40)
    return arm
