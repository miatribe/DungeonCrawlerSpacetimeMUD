class_name DcmmLevelBuilder
extends Node3D
## Builds a DcmmMap into geometry: one quad per visible surface (batched into
## one mesh per material), plus a node per connection and per prop whose look
## follows its live state. Follows "Building geometry" in the export format doc.

const WALL_THICKNESS := 0.06
## Server-side markers (spawner -> SpawnPoint) that aren't drawn.
const HIDDEN_PROP_TYPES: Array[String] = ["spawner"]

var map: DcmmMap
var _materials: Dictionary = {}    # material id -> StandardMaterial3D
var _edge_nodes: Dictionary = {}   # edge._key -> Node3D
var _prop_nodes: Dictionary = {}   # prop id -> MeshInstance3D
var _surface_nodes: Array[MeshInstance3D] = []
## Optional (map key: String) -> String display name for portal labels; falls back to the key.
var destination_name: Callable


func build(new_map: DcmmMap) -> void:
	clear()
	map = new_map
	map.edge_state_changed.connect(_apply_edge_state)
	map.prop_state_changed.connect(_apply_prop_state)
	map.surface_changed.connect(_on_surface_changed)
	_build_surfaces()
	for e in map.edges:
		_build_connection(e)
	for p in map.props:
		_build_prop(p)
	for pos: Vector3i in map.cells:
		var dest := portal_destination(map, pos)
		if dest != "":
			_build_portal(pos, dest)


func clear() -> void:
	if map:
		map.edge_state_changed.disconnect(_apply_edge_state)
		map.prop_state_changed.disconnect(_apply_prop_state)
		map.surface_changed.disconnect(_on_surface_changed)
	_surface_nodes.clear()
	for c in get_children():
		c.queue_free()
	_materials.clear()
	_edge_nodes.clear()
	_prop_nodes.clear()
	map = null


## DCMM grid position (x east, y south, z up) to Godot world space.
func to_world(g: Vector3) -> Vector3:
	return Vector3(g.x * map.cell_size, g.z * map.level_height, g.y * map.cell_size)


## Godot-space center of a cell's floor.
func cell_floor_center(pos: Vector3i) -> Vector3:
	return to_world(Vector3(pos.x + 0.5, pos.y + 0.5, pos.z))


## Godot-space unit vector for a DCMM direction.
static func dir_vector(dir: String) -> Vector3:
	var d: Vector3i = DcmmMap.DELTA[dir]
	return Vector3(d.x, d.z, d.y)


# --- Static surfaces ---------------------------------------------------------

func _build_surfaces() -> void:
	var tools: Dictionary = {}  # material id -> SurfaceTool
	var half_x := map.cell_size * 0.5
	var half_y := map.level_height * 0.5
	for pos: Vector3i in map.cells:
		var cell: Dictionary = map.cells[pos]
		var surf: Dictionary = cell.get("surfaces", {})
		var center := to_world(Vector3(pos.x + 0.5, pos.y + 0.5, pos.z + 0.5))
		if map.edge_on(pos, "down") == null:
			_quad(tools, surf.get("down", ""), center + Vector3(0, -half_y, 0), Vector3.UP, Vector3.FORWARD, half_x, half_x)
		if map.edge_on(pos, "up") == null:
			_quad(tools, surf.get("up", ""), center + Vector3(0, half_y, 0), Vector3.DOWN, Vector3.FORWARD, half_x, half_x)
		for f in DcmmMap.FACINGS:
			var e: Variant = map.edge_on(pos, f)
			if e == null or not map.has_cell(pos + DcmmMap.DELTA[f]):
				var out := dir_vector(f)
				_quad(tools, surf.get(f, ""), center + out * half_x, -out, Vector3.UP, half_x, half_y)
	for mat_id: String in tools:
		var st: SurfaceTool = tools[mat_id]
		st.generate_tangents()
		var mi := MeshInstance3D.new()
		mi.name = "Surfaces_%s" % mat_id
		mi.mesh = st.commit()
		mi.material_override = _material(mat_id)
		add_child(mi)
		_surface_nodes.append(mi)


## setSurface at runtime: rebuild the batched surfaces (cheap at our map sizes).
func _on_surface_changed(_pos: Vector3i, _side: String) -> void:
	for mi in _surface_nodes:
		mi.queue_free()
	_surface_nodes.clear()
	_build_surfaces()


## Adds a quad facing `normal`, seen with `up` pointing up on screen. Corners go
## clockwise as seen from the front, which is Godot's front-face winding.
func _quad(tools: Dictionary, mat_id: String, center: Vector3, normal: Vector3, up: Vector3, half_w: float, half_h: float) -> void:
	if not tools.has(mat_id):
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		tools[mat_id] = st
	var st: SurfaceTool = tools[mat_id]
	var right := (-normal).cross(up).normalized()
	var r := right * half_w
	var u := up * half_h
	var corners := [center - r + u, center + r + u, center + r - u, center - r - u]
	var uvs := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
	for i in [0, 1, 2, 0, 2, 3]:
		st.set_normal(normal)
		st.set_uv(uvs[i])
		st.add_vertex(corners[i])


func _material(mat_id: String) -> StandardMaterial3D:
	if _materials.has(mat_id):
		return _materials[mat_id]
	var def: Dictionary = map.materials.get(mat_id, {})
	var m := StandardMaterial3D.new()
	m.albedo_color = Color.from_string(def.get("color", "#808080"), Color.GRAY)
	m.roughness = 1.0
	var tex := _texture_from_data_uri(def.get("texture", ""))
	if tex:
		m.albedo_texture = tex
		m.albedo_color = Color.WHITE
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS
	_materials[mat_id] = m
	return m


## Decodes an embedded `data:image/...;base64,` texture. `builtin:` patterns
## are editor-only and fall back to the material's color.
static func _texture_from_data_uri(uri: String) -> Texture2D:
	if not uri.begins_with("data:image/"):
		return null
	var comma := uri.find(",")
	if comma < 0:
		return null
	var bytes := Marshalls.base64_to_raw(uri.substr(comma + 1))
	var img := Image.new()
	var err := ERR_FILE_UNRECOGNIZED
	if uri.begins_with("data:image/png"):
		err = img.load_png_from_buffer(bytes)
	elif uri.begins_with("data:image/jpeg") or uri.begins_with("data:image/jpg"):
		err = img.load_jpg_from_buffer(bytes)
	elif uri.begins_with("data:image/webp"):
		err = img.load_webp_from_buffer(bytes)
	if err != OK:
		return null
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


# --- Connections (doors, gates, hatches, ladders, secret walls) ---------------

func _build_connection(e: Dictionary) -> void:
	var kind := map.edge_kind(e)
	if kind == "opening" or kind == "pit":
		return
	var ctype := map.connection_type(e)
	var mat := _material(ctype.get("material", ""))
	var root := Node3D.new()
	root.name = "Edge_%s" % e.get("id", e._key.replace(":", "_").replace(",", "_"))
	add_child(root)
	_edge_nodes[e._key] = root

	var from: Vector3i = e._from
	var cs := map.cell_size
	var lh := map.level_height
	if e.dir == "up":
		# Horizontal slab between two levels.
		root.position = to_world(Vector3(from.x + 0.5, from.y + 0.5, from.z + 1))
		match kind:
			"ladder":
				_build_ladder(root, e, mat)
			"grate":
				for i in 5:
					var off := (i - 2) * cs * 0.18
					_box(root, Vector3(cs * 0.9, 0.04, 0.04), Vector3(0, 0, off), mat)
			_:
				_box(root, Vector3(cs, 0.05, cs), Vector3.ZERO, mat)
	else:
		# Vertical panel on the boundary between two cells.
		var along_x: bool = e.dir == "south"  # a south edge's panel runs east-west
		root.position = to_world(Vector3(from.x + 0.5, from.y + 0.5, from.z + 0.5)) + dir_vector(e.dir) * cs * 0.5
		if not along_x:
			root.rotation.y = PI / 2
		match kind:
			"gate", "grate":
				for i in 5:
					var off := (i - 2) * cs * 0.18
					_box(root, Vector3(0.05, lh, 0.05), Vector3(off, 0, 0), mat)
				_box(root, Vector3(cs, 0.06, 0.06), Vector3(0, lh * 0.42, 0), mat)
			"wall":
				# A secret wall wears the wall material of the cell it's seen from.
				var surf: Dictionary = map.cells.get(from, {}).get("surfaces", {})
				_box(root, Vector3(cs, lh, WALL_THICKNESS), Vector3.ZERO, _material(surf.get(e.dir, "")))
			_:
				_box(root, Vector3(cs * 0.8, lh * 0.9, WALL_THICKNESS), Vector3(0, -lh * 0.05, 0), mat)
	_apply_edge_state(e)


## A ladder leans on the first real wall (N, E, S, W) of its lower cell.
func _build_ladder(root: Node3D, e: Dictionary, mat: Material) -> void:
	var from: Vector3i = e._from
	var lean := Vector3.ZERO
	for f in DcmmMap.FACINGS:
		var side: Variant = map.edge_on(from, f)
		if side == null or not map.has_cell(from + DcmmMap.DELTA[f]):
			lean = dir_vector(f)
			break
	var lh := map.level_height
	var cs := map.cell_size
	var holder := Node3D.new()
	root.add_child(holder)
	holder.position = Vector3(0, -lh * 0.5, 0) + lean * cs * 0.42
	if lean != Vector3.ZERO:
		holder.basis = Basis.looking_at(-lean, Vector3.UP)
	var h := lh * 2.0
	for sx in [-0.18, 0.18]:
		_box(holder, Vector3(0.04, h, 0.04), Vector3(sx * cs, 0, 0), mat)
	for i in 8:
		_box(holder, Vector3(cs * 0.36, 0.03, 0.03), Vector3(0, -h * 0.5 + (i + 0.5) * h / 8.0, 0), mat)


func _box(parent: Node3D, size: Vector3, pos: Vector3, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.position = pos
	mi.material_override = mat
	parent.add_child(mi)
	return mi


## Connections are drawn while impassable and hidden once passable (doors,
## gates and hatches open, secret walls vanish). Ladders always show.
func _apply_edge_state(e: Dictionary) -> void:
	var node: Node3D = _edge_nodes.get(e._key)
	if node == null:
		return
	node.visible = map.edge_kind(e) == "ladder" or not map.is_passable(e)


# --- Portals (cells whose onEnter changes map) ----------------------------------

const PORTAL_COLOR := Color(0.45, 0.55, 1.0)
## Where completeTutorial sends players (the server's default HubMapKey).
const TUTORIAL_EXIT_MAP := "hub"

## The map key a cell's onEnter sends the player to (a changeMap custom action, directly or
## through runEvent / else branches), or "" if it doesn't. The tutorial's completeTutorial
## counts as a way to the hub.
static func portal_destination(m: DcmmMap, pos: Vector3i) -> String:
	var cell: Dictionary = m.cells.get(pos, {})
	return _find_change_map(m, cell.get("onEnter"), 0)


static func _find_change_map(m: DcmmMap, ref: Variant, depth: int) -> String:
	if depth > 4 or ref == null:
		return ""
	var ev: Variant = m.events.get(ref) if ref is String else ref
	if not (ev is Dictionary):
		return ""
	for list: Variant in [ev.get("actions", []), ev.get("else", [])]:
		for a: Variant in list:
			if not (a is Dictionary):
				continue
			if a.get("type") == "custom" and a.get("custom") == "changeMap":
				return str(a.get("params", {}).get("map", ""))
			if a.get("type") == "custom" and a.get("custom") == "completeTutorial":
				return TUTORIAL_EXIT_MAP
			if a.get("type") == "runEvent":
				var found := _find_change_map(m, a.get("event"), depth + 1)
				if found != "":
					return found
	return ""


## A stone arch with a glowing, pulsing sheet, standing at the far side of the cell and
## facing the way in, plus a floating label with the destination.
func _build_portal(pos: Vector3i, dest: String) -> void:
	var cs := map.cell_size
	var lh := map.level_height
	var entry := ""
	for f in DcmmMap.FACINGS:
		var e: Variant = map.edge_on(pos, f)
		if e != null and map.is_passable(e) and map.has_cell(pos + DcmmMap.DELTA[f]):
			entry = f
			break
	var root := Node3D.new()
	root.name = "Portal_%d_%d_%d" % [pos.x, pos.y, pos.z]
	add_child(root)
	var toward := dir_vector(entry) if entry != "" else Vector3.BACK
	root.position = cell_floor_center(pos) - toward * cs * 0.3
	root.basis = Basis.looking_at(-toward, Vector3.UP)  # +Z faces the way in
	var stone := _mat(Color(0.35, 0.34, 0.38))
	var w := cs * 0.7
	var h := lh * 0.72
	for sx in [-1.0, 1.0]:
		_box(root, Vector3(cs * 0.1, h, cs * 0.1), Vector3(sx * w * 0.5, h * 0.5, 0), stone)
	_box(root, Vector3(w + cs * 0.1, cs * 0.1, cs * 0.12), Vector3(0, h, 0), stone)
	var sheet_mat := _mat(PORTAL_COLOR, 1.5)
	sheet_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	sheet_mat.albedo_color.a = 0.75
	sheet_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	sheet_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var sheet := _box(root, Vector3(w - cs * 0.1, h - cs * 0.05, cs * 0.02), Vector3(0, (h - cs * 0.05) * 0.5, 0), sheet_mat)
	var light := OmniLight3D.new()
	light.position = Vector3(0, h * 0.5, cs * 0.3)
	light.light_color = PORTAL_COLOR
	light.light_energy = 1.0
	light.omni_range = cs * 3.0
	root.add_child(light)
	var label := Label3D.new()
	var shown := ""
	if destination_name.is_valid():
		shown = str(destination_name.call(dest))
	label.text = shown if shown != "" else dest.capitalize()
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.position = Vector3(0, h + lh * 0.12, cs * 0.05)
	label.pixel_size = 0.0035 * cs
	label.modulate = PORTAL_COLOR.lightened(0.5)
	label.outline_size = 8
	root.add_child(label)
	# Pulse the sheet and its light; the tween dies with the node when the level is rebuilt.
	var t := root.create_tween().set_loops()
	t.tween_property(sheet, "scale", Vector3(1.0, 1.0, 1.0) * 0.96, 0.9).set_trans(Tween.TRANS_SINE)
	t.parallel().tween_property(light, "light_energy", 0.6, 0.9).set_trans(Tween.TRANS_SINE)
	t.tween_property(sheet, "scale", Vector3.ONE, 0.9).set_trans(Tween.TRANS_SINE)
	t.parallel().tween_property(light, "light_energy", 1.2, 0.9).set_trans(Tween.TRANS_SINE)


# --- Props -------------------------------------------------------------------
# Simple shapes per prop type, built in a local frame where -Z points at the wall the prop
# hangs on (+Z into the cell) and Y is up. Types without a shape here get a plain box that
# glows once it leaves its initial state. Each prop's root carries "parts" metadata so
# _apply_prop_state can show its state.

const STATE_TWEEN_S := 0.25

func _build_prop(p: Dictionary) -> void:
	if p.type in HIDDEN_PROP_TYPES:
		return
	var cell: Vector3i = p._cell
	var side: String = p.get("side", "")
	var off: Dictionary = p.get("offset", {})
	var u := float(off.get("u", 0.0))
	var v := float(off.get("v", 0.0))
	var cs := map.cell_size
	var lh := map.level_height
	var root := Node3D.new()
	root.name = "Prop_%s" % p.id
	add_child(root)
	if side in DcmmMap.FACINGS:
		var out := dir_vector(side)
		var along := Vector3(-out.z, 0, out.x)  # u runs left to right as seen from the cell
		root.position = cell_floor_center(cell) + out * cs * 0.5 + along * u * cs + Vector3(0, (0.5 + v) * lh, 0)
		root.basis = Basis.looking_at(out, Vector3.UP)
	elif side == "up":
		root.position = cell_floor_center(cell) + Vector3(u * cs, lh, v * cs)
	else:
		root.position = cell_floor_center(cell) + Vector3(u * cs, 0, v * cs)
	var color := Color.from_string(map.prop_types.get(p.type, {}).get("preview", {}).get("color", "#c0a040"), Color.GOLD)
	var parts := {}
	match p.type:
		"lever": parts = _shape_lever(root, color)
		"torch": parts = _shape_torch(root, color)
		"sign": parts = _shape_sign(root, color)
		"fountain": parts = _shape_fountain(root, color, side)
		"altar": parts = _shape_altar(root, color, side)
		_: parts = _shape_box(root, color, side)
	root.set_meta("parts", parts)
	_prop_nodes[p.id] = root
	_apply_prop_state(p, false)


static func _mat(color: Color, glow := 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.9
	if glow > 0.0:
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = glow
	return m


## A wall plate with a handle that points up when off and down when on.
func _shape_lever(root: Node3D, color: Color) -> Dictionary:
	var cs := map.cell_size
	_box(root, Vector3(cs * 0.14, cs * 0.24, cs * 0.03), Vector3(0, 0, cs * 0.015), _mat(color.darkened(0.5)))
	var pivot := Node3D.new()
	pivot.position = Vector3(0, 0, cs * 0.03)
	root.add_child(pivot)
	_box(pivot, Vector3(cs * 0.035, cs * 0.2, cs * 0.035), Vector3(0, cs * 0.1, 0), _mat(color))
	var knob := _box(pivot, Vector3(cs * 0.07, cs * 0.07, cs * 0.07), Vector3(0, cs * 0.2, 0), _mat(Color(0.75, 0.2, 0.15)))
	return {"pivot": pivot, "knob": knob}


## A bracket and stick; while lit, a flame and a warm light.
func _shape_torch(root: Node3D, color: Color) -> Dictionary:
	var cs := map.cell_size
	_box(root, Vector3(cs * 0.06, cs * 0.06, cs * 0.08), Vector3(0, -cs * 0.08, cs * 0.04), _mat(Color(0.25, 0.25, 0.27)))
	var stick := _box(root, Vector3(cs * 0.04, cs * 0.22, cs * 0.04), Vector3(0, 0, cs * 0.08), _mat(Color(0.35, 0.22, 0.12)))
	stick.rotation.x = 0.35
	var flame := _box(root, Vector3(cs * 0.07, cs * 0.1, cs * 0.07), Vector3(0, cs * 0.13, cs * 0.12), _mat(color, 3.0))
	var light := OmniLight3D.new()
	light.position = Vector3(0, cs * 0.15, cs * 0.25)
	light.light_color = color.lightened(0.2)
	light.light_energy = 1.2
	light.omni_range = cs * 3.5
	root.add_child(light)
	return {"flame": flame, "light": light}


func _shape_sign(root: Node3D, color: Color) -> Dictionary:
	var cs := map.cell_size
	_box(root, Vector3(cs * 0.4, cs * 0.24, cs * 0.04), Vector3(0, 0, cs * 0.02), _mat(color))
	_box(root, Vector3(cs * 0.44, cs * 0.28, cs * 0.02), Vector3(0, 0, cs * 0.005), _mat(color.darkened(0.45)))
	for i in 3:  # "text" lines
		_box(root, Vector3(cs * 0.28 - i * cs * 0.05, cs * 0.02, cs * 0.01), Vector3(0, cs * (0.05 - i * 0.05), cs * 0.045), _mat(color.darkened(0.7)))
	return {}


## A basin with water, on the floor in front of its wall (or the middle of the cell).
func _shape_fountain(root: Node3D, color: Color, side: String) -> Dictionary:
	var cs := map.cell_size
	var lh := map.level_height
	var base := _floor_anchor(root, side)
	var stone := _mat(Color(0.55, 0.55, 0.58))
	_box(base, Vector3(cs * 0.6, lh * 0.18, cs * 0.6), Vector3(0, lh * 0.09, 0), stone)
	var water := _box(base, Vector3(cs * 0.5, lh * 0.02, cs * 0.5), Vector3(0, lh * 0.18, 0), _mat(color, 0.6))
	_box(base, Vector3(cs * 0.08, lh * 0.3, cs * 0.08), Vector3(0, lh * 0.3, 0), stone)
	return {"water": water}


## A stone block; when glowing, its top lights up.
func _shape_altar(root: Node3D, color: Color, side: String) -> Dictionary:
	var cs := map.cell_size
	var lh := map.level_height
	var base := _floor_anchor(root, side)
	_box(base, Vector3(cs * 0.5, lh * 0.36, cs * 0.34), Vector3(0, lh * 0.18, 0), _mat(Color(0.5, 0.48, 0.45)))
	var top := _box(base, Vector3(cs * 0.56, lh * 0.04, cs * 0.4), Vector3(0, lh * 0.38, 0), _mat(color))
	var light := OmniLight3D.new()
	light.position = Vector3(0, lh * 0.6, 0)
	light.light_color = color
	light.light_energy = 0.0
	light.omni_range = cs * 2.5
	base.add_child(light)
	return {"top": top, "light": light}


## Wall-side props that stand on the floor: a node at floor level, pulled into the cell.
func _floor_anchor(root: Node3D, side: String) -> Node3D:
	var n := Node3D.new()
	root.add_child(n)
	if side in DcmmMap.FACINGS:
		n.position = Vector3(0, -0.5 * map.level_height, map.cell_size * 0.25)
	return n


func _shape_box(root: Node3D, color: Color, side: String) -> Dictionary:
	var cs := map.cell_size
	var size := Vector3(cs * 0.25, cs * 0.25, cs * 0.08) if side in DcmmMap.FACINGS else Vector3.ONE * cs * 0.25
	var pos := Vector3(0, 0, size.z * 0.5) if side in DcmmMap.FACINGS else Vector3(0, size.y * 0.5, 0)
	return {"box": _box(root, size, pos, _mat(color))}


## Shows a prop's state. Known types have their own look; others glow when changed.
func _apply_prop_state(p: Dictionary, animate := true) -> void:
	var root: Node3D = _prop_nodes.get(p.id)
	if root == null:
		return
	if not p.has("_initial_state"):
		p["_initial_state"] = p.state
	var parts: Dictionary = root.get_meta("parts", {})
	match p.type:
		"lever":
			var pivot: Node3D = parts.pivot
			var angle := PI * 0.8 if p.state == "on" else 0.0
			if animate and is_inside_tree():
				create_tween().tween_property(pivot, "rotation:x", angle, STATE_TWEEN_S).set_trans(Tween.TRANS_BACK)
			else:
				pivot.rotation.x = angle
			(parts.knob as MeshInstance3D).material_override = _mat(Color(0.2, 0.75, 0.3) if p.state == "on" else Color(0.75, 0.2, 0.15), 0.5 if p.state == "on" else 0.0)
		"torch":
			var lit: bool = p.state != "out"
			(parts.flame as Node3D).visible = lit
			(parts.light as Node3D).visible = lit
		"altar":
			var glowing: bool = p.state == "glowing"
			var top: MeshInstance3D = parts.top
			var m: StandardMaterial3D = top.material_override
			m.emission_enabled = glowing
			m.emission = m.albedo_color
			m.emission_energy_multiplier = 2.0
			var light: OmniLight3D = parts.light
			if animate and is_inside_tree():
				create_tween().tween_property(light, "light_energy", 1.6 if glowing else 0.0, 0.4)
			else:
				light.light_energy = 1.6 if glowing else 0.0
		_:
			var box: MeshInstance3D = parts.get("box")
			if box != null:
				var m: StandardMaterial3D = box.material_override
				m.emission_enabled = p.state != p._initial_state
				m.emission = m.albedo_color
				m.emission_energy_multiplier = 0.8


## Feedback that the player used a prop: a quick bounce, so even props whose state
## doesn't change (signs, fountains) visibly react.
func pulse_prop(prop_id: String) -> void:
	var root: Node3D = _prop_nodes.get(prop_id)
	if root == null or not is_inside_tree():
		return
	var t := create_tween()
	t.tween_property(root, "scale", Vector3.ONE * 1.12, 0.08)
	t.tween_property(root, "scale", Vector3.ONE, 0.16)
