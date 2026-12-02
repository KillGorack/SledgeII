extends OmniLight3D

# Paired with colorable_mesh.gd and Trail3D.gd::apply_projectile_color - see
# collision_handler.gd::_apply_projectile_color for how these all get called.
func _ready() -> void:
	visible = VideoSettings.is_on("lights") # Settings > Video > Light sources

func apply_projectile_color(color: Color) -> void:
	light_color = color
