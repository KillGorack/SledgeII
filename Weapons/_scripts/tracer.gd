extends MeshInstance3D

# A bullet's glowing streak: one fixed mesh instead of a Trail3D ribbon, which rebuilds itself in script every
# frame - far too slow for a chain gun's hundreds of bullets. Bullets fly dead straight, so it looks the same.

# Seconds after launch until the streak is full length, so it doesn't start out behind the muzzle.
const GROW_SECONDS := 0.05

var _age := 0.0


func _ready() -> void:
	_set_length(0.01)


func _physics_process(delta: float) -> void:
	_age += delta
	_set_length(clampf(_age / GROW_SECONDS, 0.01, 1.0))
	if _age >= GROW_SECONDS:
		set_physics_process(false)


# 1 = the mesh's full height. The mesh is a cone lying along +Z (backwards): its wide end stays on the bullet.
func _set_length(amount: float) -> void:
	scale.y = amount
	position.z = (mesh as CylinderMesh).height * 0.5 * amount


# See collision_handler.gd::_apply_projectile_color.
func apply_projectile_color(color: Color) -> void:
	material_override = Utilities.tinted(material_override, color)
