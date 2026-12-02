class_name CraftBuilder

# Dresses the shared craft.tscn body as a specific CraftDef. Runs identically on
# every peer (inside match.gd::_spawn_craft, before the craft enters the tree),
# purely from the def + team, so nothing here is replicated.

const SPAWN_CLEARANCE := 0.12
const FLOOR_SENSOR_HEIGHT := 0.35
const FLOOR_SENSOR_BELOW_HULL := 0.06
const RAY_INSET_X := 0.75
const RAY_Z_FRACTION := 0.35
# Each team's tank paint: it replaces every camo surface on the tank (any surface whose material name contains
# "cammo" - the Hull and Turret pieces); stripes, metal, pads, lights and glass keep the model's own.
# Edit the look (colour, emission, ...) in these files; mines use the same ones (Weapons/_scripts/mine.gd).
const TEAM_MATERIALS := {
	"team_red": preload("res://Materials/PBR/digi_red.tres"),
	"team_green": preload("res://Materials/PBR/digi_green.tres"),
	"team_blue": preload("res://Materials/PBR/digi_blue.tres"),
	"team_gray": preload("res://Materials/PBR/digi_gray.tres"),
}
# The models' red stripe material would put red on every team's tank, so any surface whose material name contains
# "stripe" (the stripe, bezels, ledges...) is painted plain gun metal instead.
const STRIPE_MATERIAL := preload("res://Materials/PBR/Gun_Metal.tres")
# Any surface whose material name contains "hoverpad" gets this (grey texture, emissive), tinted and lit in the team
# colour - the same colour as the glow under it. Edit the look in the file; the colour is set per team here.
const PAD_MATERIAL := preload("res://Materials/PBR/hover_pad.tres")
static var _pad_materials := {}
# Team-coloured glow cast on the ground under the hover pads (any surface whose material name contains "hoverpad"),
# so the hover gap reads as thrust. Its texture is the pads' own footprint, grown by GLOW_MARGIN and blurred.
const GLOW_MARGIN := 0.2
const GLOW_BLUR := 0.06
const GLOW_PIXEL := 0.01
# Full glow on ground right under the pads, fading to none GLOW_REACH below them (per pixel, so a tank with its
# nose up keeps a full glow at the back and a fading one toward the front). GLOW_FALLOFF > 1 fades faster near the pads.
const GLOW_REACH := 0.2
const GLOW_FALLOFF := 1.5
const GLOW_ENERGY := 2.0
static var _glow_textures := {}
# Heat ripple: an invisible band around the pad outline (pushed out RIPPLE_OUTSET) that bends what is behind it,
# from RIPPLE_BELOW under the pads (into the ground) to RIPPLE_ABOVE up the hull. Look: Materials/hover_ripple.tres.
const RIPPLE_MATERIAL := preload("res://Materials/hover_ripple.tres")
const RIPPLE_NODE := &"HoverRipple"
const RIPPLE_OUTSET := 0.02
const RIPPLE_BELOW := 0.1
const RIPPLE_ABOVE := 0.05
static var _ripple_meshes := {}


# Groups the extra meshes added to the hull and turret, so ShieldShell gives them a skin too.
const PART_GROUP := &"craft_part"


# The model is any number of meshes. "Turret" (with whatever hangs under it - "Barrel" and any extras) turns; "Barrel"
# (found anywhere) also tilts; every other mesh is part of the hull. The game's own Hull / Turret / Turret/Barrel
# nodes set where things sit and pivot, so each piece is placed relative to its owner: hull extras relative to the
# main hull piece ("Hull", or "Body" in older models), turret extras relative to the turret.
static func build(craft: RigidBody3D, def: CraftDef, team: String) -> void:
	var model := def.model.instantiate()
	var parts := _parts(model)
	var main_hull: MeshInstance3D = parts.hull[0]
	var turret_src: MeshInstance3D = parts.turret
	var barrel_src: MeshInstance3D = parts.barrel

	var hull := craft.get_node("Hull") as MeshInstance3D
	var turret := craft.get_node("Turret") as MeshInstance3D
	var barrel := craft.get_node("Turret/Barrel") as MeshInstance3D
	hull.mesh = main_hull.mesh
	turret.mesh = turret_src.mesh if turret_src else null
	barrel.mesh = barrel_src.mesh if barrel_src else null
	var painted: Array[MeshInstance3D] = [hull, turret, barrel]
	var main_t := _model_transform(main_hull, model)
	for part in parts.hull.slice(1):
		painted.append(_add_part(hull, part, main_t.affine_inverse() * _model_transform(part, model)))
	for part in parts.turret_extras:
		painted.append(_add_part(turret, part, _model_transform(turret_src, model).affine_inverse() * _model_transform(part, model)))
	for mi in painted:
		_apply_team_material(mi, team)
	var pad_faces := _hover_pad_faces(hull, painted)
	if not pad_faces.is_empty() and VideoSettings.is_on("hover_effect"):
		_add_hover_glow(hull, pad_faces, def.id, team)
		_add_hover_ripple(hull, pad_faces, def.id)

	var body_box := _hull_box(parts.hull, model)
	var hull_points: PackedVector3Array
	if def.collider:
		hull_points = def.collider.get_faces()
	else:
		for part in parts.hull:
			hull_points.append_array(_model_transform(part, model) * part.mesh.get_faces())
		if turret_src:
			hull_points.append_array(turret_src.mesh.get_faces())
	var top := body_box.end.y
	if turret_src:
		top = maxf(top, turret_src.mesh.get_aabb().end.y)
	var bottom := body_box.position.y
	var centre := body_box.get_center()

	var shape := ConvexPolygonShape3D.new()
	shape.points = hull_points
	craft.get_node("Collider").shape = shape

	var sensor_shape := BoxShape3D.new()
	sensor_shape.size = Vector3(body_box.size.x * 0.95, FLOOR_SENSOR_HEIGHT, body_box.size.z)
	var sensor := craft.get_node("FloorDetection/CollisionShape3D") as CollisionShape3D
	sensor.shape = sensor_shape
	sensor.position = Vector3(centre.x, bottom - FLOOR_SENSOR_BELOW_HULL, centre.z)

	var rays := craft.get_node("Suspension")
	var x := body_box.size.x * 0.5 * RAY_INSET_X
	var z := body_box.size.z * RAY_Z_FRACTION
	rays.get_node("FrontLeft").position = Vector3(x, bottom, centre.z - z)
	rays.get_node("FrontRight").position = Vector3(-x, bottom, centre.z - z)
	rays.get_node("RearLeft").position = Vector3(x, bottom, centre.z + z)
	rays.get_node("RearRight").position = Vector3(-x, bottom, centre.z + z)

	craft.center_of_mass = Vector3(centre.x, bottom, centre.z)
	craft.mass = maxf(def.stats.mass, 0.1)
	craft.get_node("DamageSmoke").position = Vector3(centre.x, top, body_box.end.z - body_box.size.z * 0.2)

	# Which craft this is, readable on every peer (the target info tile shows its icon).
	craft.set_meta(&"craft_id", def.id)
	craft.get_node("movement_node").stats = def.stats
	craft.get_node("health_node").stats = def.stats
	craft.get_node("power_node").stats = def.stats
	model.free()
	# The visible shield skin over the meshes assigned above - see shield_shell.gd.
	ShieldShell.attach(craft)


# How far above a marker's ground point the craft origin must sit to clear it.
static func spawn_lift(def: CraftDef) -> float:
	var model := def.model.instantiate()
	var lift := -_hull_box(_parts(model).hull, model).position.y + SPAWN_CLEARANCE
	model.free()
	return lift


# {hull: [MeshInstance3D, main piece first], turret, turret_extras: [...], barrel}
static func _parts(model: Node) -> Dictionary:
	var turret := model.find_child("Turret", true, false) as MeshInstance3D
	var barrel := model.find_child("Barrel", true, false) as MeshInstance3D
	var hull: Array[MeshInstance3D] = []
	var turret_extras: Array[MeshInstance3D] = []
	for mi in model.find_children("*", "MeshInstance3D", true, false):
		if mi == turret or mi == barrel or mi.mesh == null:
			continue
		if turret != null and turret.is_ancestor_of(mi):
			turret_extras.append(mi)
		elif mi.name == "Hull" or mi.name == "Body":
			hull.push_front(mi)
		else:
			hull.append(mi)
	return {"hull": hull, "turret": turret, "turret_extras": turret_extras, "barrel": barrel}


# A node's transform relative to the model root (the model isn't in the tree, so no global_transform).
static func _model_transform(node: Node3D, model: Node) -> Transform3D:
	var t := Transform3D.IDENTITY
	var n: Node = node
	while n != null and n != model:
		t = (n as Node3D).transform * t
		n = n.get_parent()
	return t


# All hull pieces together, in the main hull piece's space (that is where the game's Hull node puts them).
static func _hull_box(hull_parts: Array, model: Node) -> AABB:
	var main_inv := _model_transform(hull_parts[0], model).affine_inverse()
	var box := AABB()
	for i in hull_parts.size():
		var part: MeshInstance3D = hull_parts[i]
		var part_box: AABB = (main_inv * _model_transform(part, model)) * part.mesh.get_aabb()
		box = part_box if i == 0 else box.merge(part_box)
	return box


static func _add_part(owner: Node3D, src: MeshInstance3D, local: Transform3D) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = src.name
	mi.mesh = src.mesh
	mi.transform = local
	mi.add_to_group(PART_GROUP)
	owner.add_child(mi)
	return mi


static func _apply_team_material(mi: MeshInstance3D, team: String) -> void:
	if mi.mesh == null:
		return
	var material: Material = TEAM_MATERIALS.get(team, TEAM_MATERIALS["team_gray"])
	for s in mi.mesh.get_surface_count():
		var own := mi.mesh.surface_get_material(s)
		var own_name := own.resource_name.to_lower() if own != null else ""
		if own_name.contains("cammo"):
			mi.set_surface_override_material(s, material)
		elif own_name.contains("stripe"):
			mi.set_surface_override_material(s, STRIPE_MATERIAL)
		elif own_name.contains("hoverpad"):
			mi.set_surface_override_material(s, _pad_material(team))


static func _pad_material(team: String) -> StandardMaterial3D:
	if not _pad_materials.has(team):
		var material := PAD_MATERIAL.duplicate() as StandardMaterial3D
		var colour := ReconStation.render_color_for_team(team)
		material.albedo_color = colour
		material.emission = colour
		_pad_materials[team] = material
	return _pad_materials[team]


# The hover pad triangles (any surface whose material name contains "hoverpad"), in the Hull node's space.
static func _hover_pad_faces(hull: MeshInstance3D, parts: Array[MeshInstance3D]) -> PackedVector3Array:
	var faces := PackedVector3Array()
	for mi in parts:
		if mi.mesh == null or mi.get_parent() != hull and mi != hull:
			continue
		var t := Transform3D.IDENTITY if mi == hull else mi.transform
		for s in mi.mesh.get_surface_count():
			var mat := mi.mesh.surface_get_material(s)
			if mat != null and mat.resource_name.to_lower().contains("hoverpad"):
				var arrays := mi.mesh.surface_get_arrays(s)
				var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
				var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
				if indices.is_empty():
					for v in verts:
						faces.append(t * v)
				else:
					for i in indices:
						faces.append(t * verts[i])
	return faces


# One emissive decal under the hull, shaped like the hover pads, pointing down onto the ground.
static func _add_hover_glow(hull: MeshInstance3D, faces: PackedVector3Array, id: StringName, team: String) -> void:
	var box := AABB(faces[0], Vector3.ZERO)
	for v in faces:
		box = box.expand(v)
	box = box.grow(GLOW_MARGIN)
	if not _glow_textures.has(id):
		_glow_textures[id] = _glow_texture(faces, box)
	var decal := Decal.new()
	decal.name = "HoverGlow"
	decal.texture_emission = _glow_textures[id]
	decal.modulate = ReconStation.render_color_for_team(team)
	decal.emission_energy = GLOW_ENERGY
	# A decal fades from its box's middle plane outward, so the middle sits just under the pads. The upper half (up
	# into the tank) fades out at once so it never lights the tank itself.
	decal.size = Vector3(box.size.x, GLOW_REACH * 2.0, box.size.z)
	decal.position = Vector3(box.get_center().x, box.position.y + GLOW_MARGIN - 0.01, box.get_center().z)
	decal.lower_fade = GLOW_FALLOFF
	decal.upper_fade = 1000.0
	hull.add_child(decal)


# The pads' top-down footprint (x right, z down the image), blurred so the decal has no hard edge.
static func _glow_texture(faces: PackedVector3Array, box: AABB) -> ImageTexture:
	var w := ceili(box.size.x / GLOW_PIXEL)
	var h := ceili(box.size.z / GLOW_PIXEL)
	var mask := PackedFloat32Array()
	mask.resize(w * h)
	for y in h:
		for x in w:
			var p := Vector2(box.position.x + (x + 0.5) * GLOW_PIXEL, box.position.z + (y + 0.5) * GLOW_PIXEL)
			for i in range(0, faces.size(), 3):
				if Geometry2D.point_is_inside_triangle(p, Vector2(faces[i].x, faces[i].z), Vector2(faces[i + 1].x, faces[i + 1].z), Vector2(faces[i + 2].x, faces[i + 2].z)):
					mask[y * w + x] = 1.0
					break
	var r := maxi(1, roundi(GLOW_BLUR / GLOW_PIXEL))
	for _pass in 3:
		mask = _box_blur(mask, w, h, r, 1, w)
		mask = _box_blur(mask, w, h, r, w, h)
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	for y in h:
		for x in w:
			var m := mask[y * w + x]
			img.set_pixel(x, y, Color(m, m, m, m))
	return ImageTexture.create_from_image(img)


# One direction of a box blur: step is 1 along rows, w along columns; length is the row or column length.
static func _box_blur(src: PackedFloat32Array, w: int, h: int, r: int, step: int, length: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(src.size())
	var lines := h if step == 1 else w
	var line_step := w if step == 1 else 1
	for line in lines:
		var base := line * line_step
		for i in length:
			var sum := 0.0
			for k in range(-r, r + 1):
				var j := clampi(i + k, 0, length - 1)
				sum += src[base + j * step]
			out[base + i * step] = sum / (2 * r + 1)
	return out


# The heat ripple band: one vertical wall around each pad island's outline.
static func _add_hover_ripple(hull: MeshInstance3D, faces: PackedVector3Array, id: StringName) -> void:
	if not _ripple_meshes.has(id):
		_ripple_meshes[id] = _ripple_mesh(faces)
	var mi := MeshInstance3D.new()
	mi.name = RIPPLE_NODE
	mi.mesh = _ripple_meshes[id]
	mi.material_override = RIPPLE_MATERIAL
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	hull.add_child(mi)


static func _ripple_mesh(faces: PackedVector3Array) -> ArrayMesh:
	var pad_y := faces[0].y
	# Merge the pad triangles into outlines (one per separate pad).
	var islands: Array[PackedVector2Array] = []
	for i in range(0, faces.size(), 3):
		var poly := PackedVector2Array([Vector2(faces[i].x, faces[i].z), Vector2(faces[i + 1].x, faces[i + 1].z), Vector2(faces[i + 2].x, faces[i + 2].z)])
		var k := 0
		while k < islands.size():
			var merged := Geometry2D.merge_polygons(islands[k], poly)
			if merged.size() == 1:
				poly = merged[0]
				islands.remove_at(k)
				k = 0
			else:
				k += 1
		islands.append(poly)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var bottom := pad_y - RIPPLE_BELOW
	var top := pad_y + RIPPLE_ABOVE
	for island in islands:
		for outline in Geometry2D.offset_polygon(island, RIPPLE_OUTSET, Geometry2D.JOIN_ROUND):
			if Geometry2D.is_polygon_clockwise(outline):
				continue
			var along := 0.0
			for i in outline.size():
				var a := outline[i]
				var b := outline[(i + 1) % outline.size()]
				var length := a.distance_to(b)
				var normal := Vector3(b.y - a.y, 0.0, a.x - b.x).normalized()
				var quad := [
					[Vector3(a.x, bottom, a.y), Vector2(along, 0.0)],
					[Vector3(b.x, bottom, b.y), Vector2(along + length, 0.0)],
					[Vector3(b.x, top, b.y), Vector2(along + length, 1.0)],
					[Vector3(a.x, top, a.y), Vector2(along, 1.0)],
				]
				for corner in [0, 1, 2, 0, 2, 3]:
					st.set_normal(normal)
					st.set_uv(quad[corner][1])
					st.add_vertex(quad[corner][0])
				along += length
	return st.commit()
