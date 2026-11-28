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
