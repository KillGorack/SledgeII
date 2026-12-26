extends Resource
class_name WeaponSettings

@export var weapon_name: String = "Default Weapon"
@export var weapon_icon: Texture
# Seeds the checkbox state on the host's Create Game weapon list - read-only
# at runtime (see UI/_scripts/index.gd and Networking/match.gd), never
# written back to, since this Resource is shared/cached across every match.
@export var default_available: bool = true
# Which recon stations can refill this weapon's ammo (see weapon_node.gd::
# refill_ammo). NEUTRAL: any station, whoever holds it. CAPTURED: only a
# station captured by the craft's own team.
enum ReloadOn { NEUTRAL, CAPTURED }
@export var reload_on: ReloadOn = ReloadOn.NEUTRAL
@export var hit_points: float = 0.0
# Where hit_points land on a craft's shields / armor / life - see damage_routing.gd. SEQUENTIAL (shields, then
# armor, then life) ignores the three factors. SPLIT gives each pool hit_points x its factor, and what an
# empty pool can't take is lost.
@export var damage_routing: DamageRouting.Mode = DamageRouting.Mode.SEQUENTIAL
@export var shields_factor: float = 1.0 / 3.0
@export var armor_factor: float = 1.0 / 3.0
@export var life_factor: float = 1.0 / 3.0
# Healing instead of (or as well as) damage: a hit restores this much to the craft it lands on, shields first, then
# armor, then life (health_node.gd::heal). Not a negative hit_points - that never reaches a craft (every damage path
# requires hit_points > 0) and apply_damage() can't take it. No crits, no damage spread, and it never pauses shield
# regen or credits the shooter. Direct hits heal the full amount; with an explosion (explosive_force_distance > 0) it
# falls off with distance like damage does. Whom it can land on still follows friendly_fire (on = any craft).
@export var heal_points: float = 0.0
# Only heal the shooter's own team (the shooter included); enemies in reach are left alone.
@export var heal_allies_only: bool = false
# Life steal: the SHOOTER is healed this fraction of the damage this weapon really takes off an enemy craft (0.1 = 10%),
# shields first, then armor, then life. The target takes exactly what it would have anyway. Only damage that landed
# counts (an empty pool, a dead target or a builder's immunity give nothing back), and hits on your own team or
# yourself never heal. Set by a powerup (Defence Drain), see collision_handler.gd::_apply_damage_to.
@export var lifesteal: float = 0.0
@export var crit_chance: float = 0.0
@export var crit_multiplier: float = 1.0
@export var cool_down: float = 0.5
# Deducted from the firing craft's power_node on each shot - see
# weapon_node.gd::request_fire(). 0 means free to fire, same convention as
# projectile_count_capacity's "0 is infinite".
@export var power_consumption: float = 0.0

@export var projectile_prefab: PackedScene
# What sort of weapon this is. Boosts (powerup.gd) only apply to the
# kinds they list: lasers and plasma are LASER, rockets and shells are MISSILE,
# thrown objects like the D20 are OBJECT. No powerup affects a BULLET (the Chain Gun).
# 4, not 3: a kind's bit is 1 << kind, and bit 3 is StatChange.CRAFT_BIT.
enum WeaponKind { LASER, MISSILE, OBJECT, BULLET = 4 }
@export var weapon_kind: WeaponKind = WeaponKind.LASER
# Multiplies the colour of this weapon's exhaust smoke (particles). White does
# nothing; a boost raises it above 1 to make the smoke glow white. Unrelated
# to projectile_color, which never touched the smoke.
@export var exhaust_color: Color = Color.WHITE
# Tint for this weapon's projectile - see collision_handler.gd::_apply_projectile_color.
# Projectile scenes (rocket/laser/shell) now carry one shared grayscale-ready
# material/trail/light setup each, instead of a separate color-baked scene per
# weapon; this is what actually paints that shared setup per weapon. No-alpha
# so the picker can't accidentally leave a projectile half-transparent.
@export_color_no_alpha var projectile_color: Color = Color.WHITE
@export var explosion_prefab: PackedScene
@export var bullet_hole_prefab: PackedScene
# Continuous exhaust/trail effect (smoke, sparks, glow...) rather than
# explosion/bullet_hole's one-shot cosmetics. The scene's root must carry
# exhaust.gd (ProjectileExhaust); put any number of GPUParticles3D under it
# to combine effects. Instanced as a sibling of the projectile, not a child,
# and tracks it every frame via follow() rather than normal scene-tree
# transform inheritance. See collision_handler.gd::_spawn_exhaust - a
# GPUParticles3D actually parented under the projectile only sees its raw,
# stepped replicated transform (unlike Trail3D, which samples
# get_global_transform_interpolated() itself), so puffs would clump and jump
# with every network update instead of trailing smoothly. Being a sibling
# also lets the exhaust keep fading out after the projectile itself is freed.
@export var exhaust_prefab: PackedScene

@export var launch_sound: AudioStream
# How loud launch_sound plays: 1 = as loud as every other weapon, 2 = +6 dB.
@export var launch_volume: float = 1.0
@export var hit_sound: AudioStream
@export var crit_sound: AudioStream

@export var projectile_count_capacity: int = 0 # 0 is infinite
@export var projectile_count_actual: int = 0

@export var projectile_ricochet_count: int = 0
@export var freeze_timer: float = 0.0
@export var unfreeze: bool = false
@export var projectile_force: float = 0.0

@export var explosive_force: float = 0.0
@export var explosive_force_distance: float = 0.0
@export var body_collection_max: int = 0

@export var targeting_system: bool = false
@export var target_rotation_speed: float = 0.0
@export var target_system_scan_radius: float = 40.0

@export var projectile_count: int = 1
@export var projectile_spacing: float = 0.0
# Each shot leaves up to this many degrees off the barrel, in a random direction. 0 = dead straight.
# Rolled once by the shooter (weapon_node.gd::_fire_current), so every peer sees the same shot.
@export var spread_degrees: float = 0.0

@export var projectile_recoil: float = 0.0

@export var projectile_range: float = 100.0
@export var projectile_speed: float = 45.0
# When true, collision_handler.gd only sets the launch velocity once instead
# of resetting it to a constant straight line every physics tick - the
# projectile's own gravity_scale then curves the trajectory naturally, same
# as any other RigidBody3D. False (the default) keeps lasers/missiles exactly
# as they are, dead straight regardless of gravity.
@export var affected_by_gravity: bool = false

@export var launch_offset: float = -0.5
# Seconds between a projectile being destroyed (hit/range/lifetime) and its
# node actually being freed - lets trails/sounds finish. NOT a lifetime.
@export var projectile_destruction_delay: float = 0.0
# Seconds of flight after which the projectile destroys itself, whatever it
# has or hasn't hit. 0 = no limit (range alone ends it). Essential for
# thrown objects (object_handler.gd), which rest instead of flying out of range.
@export var projectile_lifetime: float = 0.0
@export var friendly_fire: bool = false
@export var turncoat: String = ""

# The three SPLIT factors as one value, for DamageRouting.deal().
func pool_factors() -> Vector3:
	return Vector3(shields_factor, armor_factor, life_factor)
