"""Build the monster models into client/assets/monsters/<name>.glb.

    blender -b --factory-startup --python tools/monsters/build.py -- [names...] [--preview]

With no names, builds every monster. --preview also renders a contact sheet per monster
(one row per animation) to tools/monsters/previews/<name>.png; --closeup renders one large
idle frame to previews/<name>_closeup.png.
"""
import importlib
import math
import os
import sys

import bpy
import numpy as np
from mathutils import Vector

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import common  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(HERE))
OUT = os.path.join(ROOT, "client", "assets", "monsters")
PREVIEWS = os.path.join(HERE, "previews")
MONSTERS = ["slime", "bat", "goblin"]
ANIMS = ["idle", "move", "attack", "hit", "die"]
CELL = 256
COLS = 6


def main() -> None:
    argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    preview = "--preview" in argv
    names = [a for a in argv if not a.startswith("--")] or MONSTERS
    os.makedirs(OUT, exist_ok=True)
    for name in names:
        common.reset()
        common._mats.clear()
        mod = importlib.import_module(name)
        arm = mod.build()
        path = os.path.join(OUT, name + ".glb")
        common.export(arm, path)
        print("BUILT", path)
        if "--closeup" in argv:
            os.makedirs(PREVIEWS, exist_ok=True)
            closeup(arm, mod, os.path.join(PREVIEWS, name + "_closeup.png"))
        if preview:
            os.makedirs(PREVIEWS, exist_ok=True)
            render_sheet(arm, mod, os.path.join(PREVIEWS, name + ".png"))


def closeup(arm, mod, path: str) -> None:
    """One large frame of idle, closer in."""
    global CELL, COLS, ANIMS
    saved = CELL, COLS, ANIMS
    dist = getattr(mod, "CAM_DIST", 1.6)
    CELL, COLS, ANIMS = 640, 1, ["idle"]
    mod.CAM_DIST = dist * 0.55
    render_sheet(arm, mod, path)
    CELL, COLS, ANIMS = saved
    mod.CAM_DIST = dist


def render_sheet(arm, mod, path: str) -> None:
    scene = bpy.context.scene
    tint = getattr(mod, "TINT", (0.5, 0.5, 0.5))
    for m in bpy.data.materials:
        p = m.node_tree.nodes.get("Principled BSDF") if m.use_nodes else None
        if p is None:
            continue
        if m.name == "Body":
            p.inputs["Base Color"].default_value = (*tint, 1)
        elif m.name == "BodyDark":
            p.inputs["Base Color"].default_value = (*[c * 0.55 for c in tint], 1)
        elif m.name == "BodyLight":
            p.inputs["Base Color"].default_value = (*[min(1, c * 0.6 + 0.4) for c in tint], 1)

    # Floor, lights, camera.
    bpy.ops.mesh.primitive_plane_add(size=4)
    floor = bpy.context.active_object
    fm = bpy.data.materials.new("Floor")
    fm.use_nodes = True
    fm.node_tree.nodes["Principled BSDF"].inputs["Base Color"].default_value = (0.18, 0.17, 0.16, 1)
    floor.data.materials.append(fm)
    sun = bpy.data.objects.new("Sun", bpy.data.lights.new("Sun", "SUN"))
    sun.data.energy = 2.2
    sun.rotation_euler = (math.radians(50), 0, math.radians(30))
    scene.collection.objects.link(sun)
    fill = bpy.data.objects.new("Fill", bpy.data.lights.new("Fill", "SUN"))
    fill.data.energy = 1.0
    fill.rotation_euler = (math.radians(60), 0, math.radians(200))
    scene.collection.objects.link(fill)
    world = bpy.data.worlds.new("W")
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs["Color"].default_value = (0.25, 0.27, 0.3, 1)
    scene.world = world

    target = Vector(getattr(mod, "CAM_TARGET", (0, 0, 0.3)))
    dist = getattr(mod, "CAM_DIST", 1.6)
    cam = bpy.data.objects.new("Cam", bpy.data.cameras.new("Cam"))
    cam.data.lens = 50
    scene.collection.objects.link(cam)
    scene.camera = cam
    ang = math.radians(35)
    cam.location = target + Vector((math.sin(ang) * dist, math.cos(ang) * dist, dist * 0.35))
    cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()

    try:
        scene.render.engine = "BLENDER_EEVEE"
    except TypeError:
        scene.render.engine = "BLENDER_EEVEE_NEXT"
    scene.render.resolution_x = CELL
    scene.render.resolution_y = CELL
    scene.render.image_settings.file_format = "PNG"
    scene.render.film_transparent = False
    scene.view_settings.view_transform = "Standard"
    tmp = os.path.join(PREVIEWS, "_frame.png")

    sheet = np.zeros((len(ANIMS) * CELL, COLS * CELL, 4), dtype=np.float32)
    for row, anim in enumerate(ANIMS):
        act = bpy.data.actions.get(anim)
        if act is None:
            continue
        arm.animation_data.action = act
        if hasattr(arm.animation_data, "action_slot") and act.slots:
            arm.animation_data.action_slot = act.slots[0]
        end = int(act.frame_range[1])
        for col in range(COLS):
            f = 1 + round((end - 1) * col / max(1, COLS - 1))
            scene.frame_set(f)
            scene.render.filepath = tmp
            bpy.ops.render.render(write_still=True)
            img = bpy.data.images.load(tmp)
            px = np.array(img.pixels[:], dtype=np.float32).reshape(CELL, CELL, 4)
            bpy.data.images.remove(img)
            # Image rows run bottom-up; the sheet is built top-down then flipped once.
            y = (len(ANIMS) - 1 - row) * CELL
            sheet[y:y + CELL, col * CELL:(col + 1) * CELL] = px
    for o in (floor, sun, fill, cam):
        bpy.data.objects.remove(o)
    out = bpy.data.images.new("sheet", COLS * CELL, len(ANIMS) * CELL, alpha=True)
    out.pixels = sheet.ravel()
    out.filepath_raw = path
    out.file_format = "PNG"
    out.save()
    os.remove(tmp)
    print("PREVIEW", path)


main()
