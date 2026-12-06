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


# --- Props -------------------------------------------------------------------

func _build_prop(p: Dictionary) -> void:
	if p.type in HIDDEN_PROP_TYPES:
		return
	var cell: Vector3i = p._cell
	var side: String = p.get("side", "")
	var off: Dictionary = p.get("offset", {})
	var u := float(off.get("u", 0.0))
	var v := float(off.get("v", 0.0))
	var g := Vector3.ZERO  # grid position: x, y, height above floor (fraction)
	var size := Vector3(0.25, 0.25, 0.25)
	match side:
		"north": g = Vector3(cell.x + 0.5 + u, cell.y + 0.04, 0.5 + v)
		"east": g = Vector3(cell.x + 0.96, cell.y + 0.5 + u, 0.5 + v)
		"south": g = Vector3(cell.x + 0.5 - u, cell.y + 0.96, 0.5 + v)
		"west": g = Vector3(cell.x + 0.04, cell.y + 0.5 - u, 0.5 + v)
		"up": g = Vector3(cell.x + 0.5 + u, cell.y + 0.5 + v, 0.92)
		_: g = Vector3(cell.x + 0.5 + u, cell.y + 0.5 + v, 0.125)
	if side in ["north", "south"]:
		size = Vector3(0.18, 0.25, 0.08)
	elif side in ["east", "west"]:
		size = Vector3(0.08, 0.25, 0.18)
	var mat := StandardMaterial3D.new()
	var preview: Dictionary = map.prop_types.get(p.type, {}).get("preview", {})
	mat.albedo_color = Color.from_string(preview.get("color", "#c0a040"), Color.GOLD)
	var mi := _box(self, size, to_world(Vector3(g.x, g.y, cell.z + g.z)), mat)
	mi.name = "Prop_%s" % p.id
	_prop_nodes[p.id] = mi
	_apply_prop_state(p)


## Until props get real models, a prop that has left its initial state glows.
func _apply_prop_state(p: Dictionary) -> void:
	var mi: MeshInstance3D = _prop_nodes.get(p.id)
	if mi == null:
		return
	if not p.has("_initial_state"):
		p["_initial_state"] = p.state
	var initial: String = p._initial_state
	var mat: StandardMaterial3D = mi.material_override
	mat.emission_enabled = p.state != initial
	mat.emission = mat.albedo_color
	mat.emission_energy_multiplier = 0.8
