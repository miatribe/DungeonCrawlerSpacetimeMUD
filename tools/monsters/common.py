"""Shared helpers for the scripted monster models (run inside Blender, see build.py).

A monster is built from simple primitives (often rounded with a subdivision pass), each
rigidly bound to one bone, joined into one mesh under an armature. Animations are keyed as
Euler rotations, locations and scales per bone, one Blender action per animation, and
exported to glTF together.

Conventions (match the Godot client, cell = 1 m, ceiling = 1 m):
  * The model faces Blender +Y (Godot -Z, "forward") and stands on Z = 0.
  * Materials named "Body", "BodyDark" and "BodyLight" are tinted per enemy type in Godot
    (tint, darker tint, lighter tint); every other material keeps its own color.
  * Animations: idle, move, attack, hit, die. idle and move loop.
"""
import math

import bmesh
import bpy
from mathutils import Euler, Matrix, Vector

FPS = 30


def reset() -> None:
    bpy.ops.wm.read_factory_settings(use_empty=True)
    s = bpy.context.scene
    s.render.fps = FPS
    s.frame_start = 1


# --- Materials ----------------------------------------------------------------------------

_mats: dict = {}


def mat(name: str, color=(1, 1, 1), rough=0.6, metal=0.0, emit=None, emit_strength=1.0):
    """A Principled material. Tintable materials ("Body*") are exported white-ish: Godot
    replaces their color. Their preview color is set by build.py."""
    if name in _mats:
        return _mats[name]
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    p = m.node_tree.nodes.get("Principled BSDF")
    p.inputs["Base Color"].default_value = (*color, 1)
    p.inputs["Roughness"].default_value = rough
    p.inputs["Metallic"].default_value = metal
    if emit is not None:
        p.inputs["Emission Color"].default_value = (*emit, 1)
        p.inputs["Emission Strength"].default_value = emit_strength
    _mats[name] = m
    return m


def body_mats():
    return (mat("Body", (1, 1, 1), 0.55), mat("BodyDark", (0.55, 0.55, 0.55), 0.7),
            mat("BodyLight", (1, 1, 1), 0.5))


# --- Mesh parts ---------------------------------------------------------------------------

class Model:
    """Collects parts, each bound to one bone, then joins them under an armature."""

    def __init__(self, name: str):
        self.name = name
        self.parts: list = []
        self.bones: list = []   # (name, head, tail, parent)

    # Bones are given in rest pose world space.
    def bone(self, name, head, tail, parent=None):
        self.bones.append((name, Vector(head), Vector(tail), parent))

    def _add(self, obj, bone, material, smooth, subdiv):
        obj.data.materials.clear()
        obj.data.materials.append(material)
        if subdiv:
            mod = obj.modifiers.new("sub", "SUBSURF")
            mod.levels = subdiv
            mod.render_levels = subdiv
            dg = bpy.context.evaluated_depsgraph_get()
            me = bpy.data.meshes.new_from_object(obj.evaluated_get(dg))
            obj.modifiers.clear()
            old = obj.data
            obj.data = me
            bpy.data.meshes.remove(old)
        for poly in obj.data.polygons:
            poly.use_smooth = smooth
        vg = obj.vertex_groups.new(name=bone)
        vg.add(list(range(len(obj.data.vertices))), 1.0, "REPLACE")
        self.parts.append(obj)
        return obj

    def _place(self, obj, loc, rot, scale):
        obj.location = loc
        obj.rotation_euler = Euler([math.radians(a) for a in rot])
        obj.scale = scale
        bpy.context.view_layer.update()
        # Bake the transform into the mesh so joining keeps it.
        obj.data.transform(obj.matrix_world)
        obj.matrix_world = Matrix.Identity(4)

    def box(self, bone, material, loc, size, rot=(0, 0, 0), smooth=False, subdiv=0, taper=None):
        """A box of the given full size. taper=(sx, sy) scales the top face (+Z)."""
        me = bpy.data.meshes.new("box")
        bm = bmesh.new()
        bmesh.ops.create_cube(bm, size=1.0)
        if taper:
            for v in bm.verts:
                if v.co.z > 0:
                    v.co.x *= taper[0]
                    v.co.y *= taper[1]
        bm.to_mesh(me)
        bm.free()
        obj = bpy.data.objects.new("box", me)
        bpy.context.collection.objects.link(obj)
        self._place(obj, loc, rot, size)
        return self._add(obj, bone, material, smooth, subdiv)

    def sphere(self, bone, material, loc, radius, rot=(0, 0, 0), segments=12, rings=8,
               smooth=True, subdiv=0):
        """An ellipsoid: radius is a number or (rx, ry, rz)."""
        r = radius if isinstance(radius, (tuple, list)) else (radius,) * 3
        me = bpy.data.meshes.new("sphere")
        bm = bmesh.new()
        bmesh.ops.create_uvsphere(bm, u_segments=segments, v_segments=rings, radius=1.0)
        bm.to_mesh(me)
        bm.free()
        obj = bpy.data.objects.new("sphere", me)
        bpy.context.collection.objects.link(obj)
        self._place(obj, loc, rot, r)
        return self._add(obj, bone, material, smooth, subdiv)

    def cone(self, bone, material, loc, r1, r2, depth, rot=(0, 0, 0), verts=8, smooth=False,
             scale=(1, 1, 1)):
        """A cone/cylinder along local +Z from loc (base) to loc + depth."""
        me = bpy.data.meshes.new("cone")
        bm = bmesh.new()
        bmesh.ops.create_cone(bm, cap_ends=True, segments=verts, radius1=r1, radius2=r2,
                              depth=depth)
        bmesh.ops.translate(bm, verts=bm.verts, vec=(0, 0, depth / 2))
        bm.to_mesh(me)
        bm.free()
        obj = bpy.data.objects.new("cone", me)
        bpy.context.collection.objects.link(obj)
        self._place(obj, loc, rot, scale)
        return self._add(obj, bone, material, smooth, 0)

    def limb(self, bone, material, a, b, r1, r2, verts=6, smooth=True):
        """A cone/cylinder from point a (radius r1) to point b (radius r2)."""
        a, b = Vector(a), Vector(b)
        d = b - a
        rot = d.to_track_quat("Z", "Y").to_euler()
        return self.cone(bone, material, a, r1, r2, d.length,
                         rot=[math.degrees(x) for x in rot], verts=verts, smooth=smooth)

    def poly(self, bone, material, verts, faces, smooth=False):
        """Raw geometry (both sides get faces if double=True in faces data)."""
        me = bpy.data.meshes.new("poly")
        me.from_pydata([Vector(v) for v in verts], [], faces)
        me.update()
        obj = bpy.data.objects.new("poly", me)
        bpy.context.collection.objects.link(obj)
        return self._add(obj, bone, material, smooth, 0)

    def skinned(self, material, verts, faces, weights, smooth=False, double=True,
                thickness=0.002):
        """Geometry with per-vertex bone weights: weights[i] is {bone: weight}. With double, a
        reversed copy (offset by thickness) makes it visible from both sides."""
        verts = [Vector(v) for v in verts]
        faces = [list(f) for f in faces]
        if double:
            n = len(verts)
            me0 = bpy.data.meshes.new("tmp")
            me0.from_pydata(verts, [], faces)
            me0.update()
            normals = [v.normal.copy() for v in me0.vertices]
            bpy.data.meshes.remove(me0)
            verts = verts + [v - nrm * thickness for v, nrm in zip(verts, normals)]
            faces = faces + [[i + n for i in reversed(f)] for f in faces]
            weights = list(weights) + list(weights)
        me = bpy.data.meshes.new("skinned")
        me.from_pydata(verts, [], faces)
        me.update()
        obj = bpy.data.objects.new("skinned", me)
        bpy.context.collection.objects.link(obj)
        obj.data.materials.append(material)
        for poly in me.polygons:
            poly.use_smooth = smooth
        groups = {}
        for i, w in enumerate(weights):
            for bone, val in w.items():
                if bone not in groups:
                    groups[bone] = obj.vertex_groups.new(name=bone)
                groups[bone].add([i], val, "REPLACE")
        self.parts.append(obj)
        return obj

    def finish(self):
        """Join the parts into one mesh and bind it to a new armature. Returns the armature."""
        arm_data = bpy.data.armatures.new(self.name + "Rig")
        arm = bpy.data.objects.new(self.name, arm_data)
        bpy.context.collection.objects.link(arm)
        bpy.context.view_layer.objects.active = arm
        arm.select_set(True)
        bpy.ops.object.mode_set(mode="EDIT")
        for name, head, tail, parent in self.bones:
            eb = arm_data.edit_bones.new(name)
            eb.head = head
            eb.tail = tail
            if parent:
                eb.parent = arm_data.edit_bones[parent]
        bpy.ops.object.mode_set(mode="OBJECT")
        for pb in arm.pose.bones:
            pb.rotation_mode = "XYZ"

        bpy.ops.object.select_all(action="DESELECT")
        for p in self.parts:
            p.select_set(True)
        bpy.context.view_layer.objects.active = self.parts[0]
        bpy.ops.object.join()
        body = self.parts[0]
        body.name = self.name + "Mesh"
        body.data.name = self.name + "Mesh"
        # Merge coincident verts per part only would weld across parts; keep parts separate.
        body.parent = arm
        mod = body.modifiers.new("Armature", "ARMATURE")
        mod.object = arm
        return arm


# --- Animation ----------------------------------------------------------------------------

def animate(arm, name: str, keys: dict, length: int, loop: bool = False):
    """keys: bone -> list of (frame, {"r": (deg x, y, z), "l": (x, y, z), "s": (x, y, z) or s}).
    Channels a key leaves out are rest. Every bone is keyed at the first and last frame so
    each animation fully defines the pose. Frames are 1-based; length is the last frame.
    With loop, the last frame copies the first."""
    arm.animation_data_create()
    act = bpy.data.actions.new(name)
    act.use_fake_user = True
    arm.animation_data.action = act
    for pb in arm.pose.bones:
        frames = list(keys.get(pb.name, []))
        if not any(f == 1 for f, _ in frames):
            frames.insert(0, (1, {}))
        if loop:
            frames = [k for k in frames if k[0] != length] + [(length, frames[0][1])]
        elif not any(f == length for f, _ in frames):
            frames.append((length, frames[-1][1]))
        # Keys are written in world (rest armature) axes, X right, Y forward, Z up, and
        # converted to the bone's own axes here.
        rest = pb.bone.matrix_local.to_3x3()
        inv = rest.inverted()
        prev = Euler((0, 0, 0))
        frames.sort(key=lambda k: k[0])
        for f, k in frames:
            rw = Euler([math.radians(a) for a in k.get("r", (0, 0, 0))]).to_matrix()
            prev = (inv @ rw @ rest).to_euler("XYZ", prev)
            pb.rotation_euler = prev
            pb.location = inv @ Vector(k.get("l", (0, 0, 0)))
            s = k.get("s", 1.0)
            sw = Vector((s, s, s) if isinstance(s, (int, float)) else s)
            sl = inv @ Matrix.Diagonal(sw) @ rest
            pb.scale = (abs(sl[0][0]), abs(sl[1][1]), abs(sl[2][2]))
            pb.keyframe_insert("rotation_euler", frame=f)
            pb.keyframe_insert("location", frame=f)
            pb.keyframe_insert("scale", frame=f)
    track = arm.animation_data.nla_tracks.new()
    track.name = name
    track.strips.new(name, 1, act)
    track.mute = True
    arm.animation_data.action = None
    for pb in arm.pose.bones:
        pb.rotation_euler = (0, 0, 0)
        pb.location = (0, 0, 0)
        pb.scale = (1, 1, 1)


def export(arm, path: str) -> None:
    bpy.ops.object.select_all(action="DESELECT")
    arm.select_set(True)
    for c in arm.children:
        c.select_set(True)
    bpy.ops.export_scene.gltf(
        filepath=path,
        export_format="GLB",
        use_selection=True,
        export_animations=True,
        export_animation_mode="ACTIONS",
        export_force_sampling=True,
        export_optimize_animation_size=False,
        export_optimize_animation_keep_anim_armature=True,
        export_def_bones=False,
        export_skins=True,
        export_apply=False,
        export_yup=True,
    )
