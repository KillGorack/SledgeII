extends Node3D

# Proximity power charging - ported from the old game's power_node.gd.
# Recon stations (Game_Objects/recon_station.tscn, spawned onto each map's
# "recon_locations" markers - see match.gd) are tagged with the "Recon"
# group; being within stats.max_effect_distance of one charges power,
# faster the closer you are.
#
# Server-authoritative, same shape as health_node.gd's regen - not because
# charging itself needs defending yet, but because weapon_node.gd's
# request_fire() has to trust current_power enough to gate whether a shot is
# even allowed to fire, so the server has to be the one actually holding that
# number. Its own MultiplayerSynchronizer (see lightning.tscn) replicates
# .:current_power out to the owning client afterward, same reason
# health_node needed one for .:shields - a per-frame value that changes on
# its own has to be pushed, there's no discrete already-broadcast event to
# hang it off.

@export var stats: CraftStats

# A base gun's feed (and drain, when it's an enemy's) as a fraction of a recon pad's.
const GUN_POWER_SCALE := 0.5

var current_power: float = 0.0

# Seconds between charging steps: each one measures the distance to every recon and gun on the map.
const CHARGE_INTERVAL := 0.1
var _since_charge := randf() * CHARGE_INTERVAL # random start, so crafts don't all step in the same frame

@onready var body: Node3D = get_parent()


func _process(delta: float) -> void:
	# Not plain is_server() - that errors every frame while a peer isn't
	# connected (mid-connect, or after the host left). See is_live_server().
	if not NetworkManager.is_live_server():
		return
	if stats == null:
		return
	_since_charge += delta
	if _since_charge < CHARGE_INTERVAL:
		return
	delta = _since_charge
	_since_charge = 0.0
	# Real team now that one exists (was a host/client placeholder before -
	# see ReconStation.color_for_team for the string<->enum translation).
	var weapon_node = body.get_node_or_null("weapon_node")
	var my_color = ReconStation.color_for_team(weapon_node.team) if weapon_node else ReconStation.StationColor.NONE
	# Ravenous: powerups speed up how fast a FRIENDLY source charges you (enemy drain is left alone).
	var gain_factor: float = weapon_node.powerups.factor("power_gain_rate") if weapon_node else 1.0
	var total_gain := 0.0
	for recon in get_tree().get_nodes_in_group("Recon"):
		# Uncolored (never map-tagged, not yet captured) stations are inert
		# for now - only a colored one actually transmits, in either
		# direction, until a real capture mechanic decides what "neutral"
		# should mean.
		if recon.captured_color == ReconStation.StationColor.NONE:
			continue
		total_gain += _source_rate(recon.global_position, recon.captured_color == my_color, 1.0, delta, gain_factor)
	# Base guns transmit too, weaker than a pad, and stack with it and each
	# other. Turrets are in their own "Turret" group and don't feed; a recon
	# station's own gun is skipped because the station already counts above.
	for gun in get_tree().get_nodes_in_group("BaseGun"):
		if not (gun is BaseGun) or gun.recon != null or gun.is_dead or gun.team == "":
			continue
		total_gain += _source_rate(gun.global_position, ReconStation.color_for_team(gun.team) == my_color, GUN_POWER_SCALE, delta, gain_factor)
	current_power = clamp(current_power + total_gain, 0.0, stats.power_capacity)


# Signed power change this frame from one source: positive from a friendly one,
# negative from an enemy, tapering with distance. strength weakens it relative to
# a recon pad. gain_factor scales only a friendly (charging) source.
func _source_rate(source_position: Vector3, friendly: bool, strength: float, delta: float, gain_factor: float = 1.0) -> float:
	var distance = body.global_position.distance_to(source_position)
	if distance > stats.max_effect_distance:
		return 0.0
	var t: float = distance / stats.max_effect_distance
	var closeness: float = stats.power_falloff_curve.sample_baked(t) if stats.power_falloff_curve else 1.0 - t
	var rate: float = stats.power_gain_rate * closeness * strength * delta
	return rate * gain_factor if friendly else -rate


func get_power_ratio() -> float:
	return current_power / stats.power_capacity if stats and stats.power_capacity > 0.0 else 0.0


# Server-only. Adds power (loot pickups); returns whether anything was added,
# so a full craft leaves the pickup for someone else. current_power reaches the
# owning client through the synchronizer, same as charging.
func add_power(amount: float) -> bool:
	if not NetworkManager.is_live_server() or stats == null or amount <= 0.0:
		return false
	if current_power >= stats.power_capacity:
		return false
	current_power = minf(stats.power_capacity, current_power + amount)
	return true


# Server-only, called from weapon_node.gd::request_fire(). Returns false (and
# leaves current_power untouched) if there isn't enough to cover the cost, so
# the caller can reject the shot outright rather than letting power go negative.
func try_spend(amount: float) -> bool:
	if amount > current_power:
		return false
	current_power -= amount
	return true
