extends Node3D

const CRAFT_SCENE := preload("res://Crafts/Scenes/craft.tscn")
const MAP_SCENE_PATH := "res://secret_level.tscn"
# Each downloaded map gets its own file, named by file_id, rather than one
# shared filename every download used to overwrite - see _load_map/_download_map.
# Safe to keep forever: file_id is assigned fresh per upload (confirmed with
# the user), so a given id's content never changes after the fact - there is
# no staleness case to invalidate against.
const MAP_CACHE_DIR := "user://secret_levels/"
const LOCAL_TEST_PACK := "res://map.pck"
const DOWNLOAD_URL := "https://www.killgorack.com/PX4/downloader.php?ap=tanarusmaps&fileid=%s&type=file&cn=fls"
# A self-contained WorldEnvironment scene that replaces whatever sky/env
# each downloaded map ships with its own - no need to touch or re-export any
# map file for this.
const CUSTOM_ENVIRONMENT_SCENE := preload("res://Materials/Environments/env.tscn")
# Maps mark recon station spots with anchor placeholders (bare Marker3D or a
# lit recon_placeholder.tscn instance, grouped under a "recon_locations"
# folder node) rather than shipping the actual station scene in every map
# pck - see _spawn_recon_stations.
const RECON_STATION_SCENE := preload("res://Game_Objects/recon_station.tscn")
const RECON_LOCATIONS_NODE_NAME := "recon_locations"
# Every weapon's explosion_prefab, deduplicated - see _prewarm_effect_shaders.
# sparks.tscn covers the bulk of weapons (Detno, MKIV_CEB, plasma, Repulsor,
# plasma_base); shockwave.tscn is basic_cannon's own. This is a separate,
# hand-kept list rather than scanned from WEAPON_CATALOG_DIRS (index.gd) -
# that list is about which weapons a host can pick, this is about which
# distinct shaders actually need warming, and a prefab five weapons share
# only needs warming once regardless of how many weapons use it.
const PREWARM_EFFECT_SCENES: Array[PackedScene] = [
	preload("res://Weapons/Scenes/explosions/sparks.tscn"),
	preload("res://Weapons/Scenes/explosions/shockwave.tscn"),
]
const RESPAWN_DELAY := 4.0
# Must match movement.gd's SELF_RENDER_LAYER - whichever craft is currently
# locally-owned puts its own body meshes on this layer (see
# movement.gd::_hide_own_body), and the one persistent camera below
# permanently excludes it, regardless of which craft currently owns the
# camera across spawns/respawns.
const SELF_RENDER_LAYER := 20

@onready var craft_container: Node3D = $Crafts
@onready var spawner: MultiplayerSpawner = $CraftSpawner
@onready var projectiles_container: Node3D = $Projectiles
@onready var loading_screen: CanvasLayer = $LoadingScreen
# The one Camera3D that exists for this client, for the whole match. It is
# never created/destroyed alongside a craft - only ever reparented onto
# whichever craft you currently own (see _attach_local_camera) - so there is
# never a window with zero or ambiguous cameras during spawn/respawn, and
# nothing else in the scene ever competes with it for "current".
@onready var local_camera: Camera3D = $LocalCamera

# Kill feed phrases, picked at random per defeat - see _announce_defeat.
# "<victim> was <verb> by <killer>"
const DEFEAT_VERBS := ["Kiboshed", "Slain", "Wrecked", "Obliterated", "Demolished", "Flattened", "Vanquished", "Scrapped", "Annihilated", "Dispatched", "Trounced", "Decommissioned", "Pulverized", "Toppled"]
const DEFEAT_SHOVED := ["%s sent %s plummeting to their doom", "%s knocked %s into the abyss", "%s launched %s into oblivion", "%s sent %s to a long, fatal fall"]
const DEFEAT_SELF := ["blew themselves up", "self-destructed", "was undone by their own hand", "met an explosive end"]
const DEFEAT_FALL := ["took a fatal tumble", "met the ground a little too hard", "forgot how landings work", "was flattened by gravity", "fell to their doom"]
const DEFEAT_VOID := ["fell off the world", "tumbled into the abyss", "drove off the edge of existence"]
const DEFEAT_MINE := ["%s blew %s sky-high with a mine", "%s caught %s with a mine", "%s left a mine for %s"]
const DEFEAT_STEPPED := ["stepped on a mine", "found a mine the hard way"]
const DEFEAT_BASE_GUN := ["was blasted by a base gun", "wandered into a base gun's sights", "was vaporized by base defenses", "got on the wrong end of a base gun"]

var _spawned_peers: Dictionary = {}
# Server-only: peer_id -> username, for the join/leave lines in chat. Filled
# from _notify_ready, so it only holds peers who actually made it into the
# match - someone who drops on the team-select screen never gets a "left".
var _peer_names: Dictionary = {}
# Server-only: peer_id -> [takedowns, wrecks]. Sent with the names in
# _sync_roster. Cleared when a player leaves.
var _peer_scores: Dictionary = {}
# Bounties - one number per player: their score and the price on their head.
# Server-only, mirrored into _peer_scores[peer][2] next to takedowns and
# wrecks. Session state only: nothing here is saved past the match.
# It grows slowly while the player stays alive, jumps for taking players down
# (their bounty plus a bonus), capturing recons and destroying base guns, and
# resets when the player is taken down.
const BOUNTY_START := 100.0
const BOUNTY_PER_SECOND := 2.0
const BOUNTY_KILL_BONUS := 250
const BOUNTY_GUN_DESTROYED := 100
const BOUNTY_RECON_NEUTRAL := 200
const BOUNTY_RECON_ENEMY := 400
var _peer_bounty: Dictionary = {}
# Score - [3] in _peer_scores. Every credit a player is awarded (kill payouts,
# base guns, recons; not the slow burn) times SCORE_PER_CREDIT, and unlike the
# bounty it never resets on death. Each client posts its own gains to the site
# (NetworkManager._upload_stats). Server-only, kept as a float so halves add up.
const SCORE_PER_CREDIT := 0.5
var _peer_score_points: Dictionary = {}
# Client side: this player's own bounty as last told by the server, and when.
# The slow burn is perfectly linear while alive, so the HUD extrapolates
# between syncs (see get_my_bounty) instead of the server streaming it - the
# server only sends on an actual change: spawn, death, objective bonuses.
var _my_bounty_base: float = 0.0
var _my_bounty_msec: int = 0
const MAX_NAME_LENGTH := 24
# Server-only: which peers have confirmed THEIR OWN match.tscn actually
# exists yet (see _notify_ready below) - used purely to decide who to grant
# visibility to and when. Every craft's synchronizers default to
# public_visibility=false (see lightning.tscn) specifically so
# MultiplayerSpawner/Synchronizer never attempt to replicate anything to a
# peer before we know they're ready to receive it - Godot tries this
# unconditionally the instant a peer's raw ENet connection completes
# (long before their own scene loads), which is what caused the original
# "stuck at Loading map... forever" bug: a spawn/sync packet aimed at a path
# that doesn't exist yet is just silently dropped, permanently, no retry.
var _ready_peers: Dictionary = {}
# A team's base pad markers are tagged in the map source with these group
# names, same convention as recon_red/green/blue/gray on recon markers (see
# recon_station.gd) - no script needed in whatever separate project builds
# the map .pck, map authors just tag Marker3D nodes in the editor's Groups
# tab. Maps that don't have any of these tagged yet fall back to the
# older flat "PlayerSpawn" pool (see _load_map) rather than nobody spawning.
const BASE_PAD_GROUPS := {
	"team_red": "base_pad_red",
	"team_green": "base_pad_green",
	"team_blue": "base_pad_blue",
	"team_gray": "base_pad_gray",
}
# Keep spawned craft centers at least this far from each pad edge. The
# resulting grid gives a 7x7 pad nine separated spawn spots.
const BASE_AMBIENCE := {
	"team_red": preload("res://Crafts/Sounds/base_red.ogg"),
	"team_green": preload("res://Crafts/Sounds/base_green.ogg"),
	"team_blue": preload("res://Crafts/Sounds/base_blue.ogg"),
	"team_gray": preload("res://Crafts/Sounds/base_gray.ogg"),
}
const BASE_AMBIENCE_UNIT_SIZE := 6.0
const BASE_AMBIENCE_MAX_DISTANCE := 12.0
const SPAWN_SLOT_EDGE_MARGIN := 1.0
const SPAWN_SLOT_SPACING := 2.25
const DEFAULT_BASE_PAD_SIZE := Vector2(7.0, 7.0)
# The craft's own origin sits at the turret's center, not its bottom, and every
# hull sits at a different depth below it, so spawning/respawning AT a marker's
# exact position buries the hull in the pad. The lift is therefore per craft -
# see _spawn_lift_for_peer / CraftBuilder.spawn_lift, applied by the two
# callers of _pick_spawn_transform - and this shared offset stays at zero. Lifting here, once, centrally, means spawn markers
# can just sit naturally at ground level in the map editor - no per-marker
# manual offset for every map author to get right (or re-do if the craft's
# own dimensions ever change).
const SPAWN_HEIGHT_OFFSET := 0.0
# 9 of these hover in a 3x3 grid above each team's base (centered on the
# average position of that team's own base_pad markers), waiting to fly out
# and capture a recon on that team's behalf - see _spawn_base_guns and
# base_gun.gd's own flight logic.
const BASE_GUN_SCENE := preload("res://Game_Objects/base_gun.tscn")
const BASE_GUN_GRID_SPACING := 3.0
const BASE_GUN_HEIGHT_ABOVE_PAD := 4.0
const RECON_GUN_HEIGHT := 2.0

@onready var base_guns_container: Node3D = $BaseGuns

# "Universe juice" (name's a placeholder) - a team-wide resource that gates
# how fast an overly motivated team can churn through captures, generated by
# whatever recons that team already holds. Server-only source of truth,
# broadcast out via NetworkManager (see _broadcast_team_juice) since a HUD
# needs to display it regardless of which craft it's attached to - this
# isn't per-craft state the way power/ammo are.
const JUICE_CAPACITY := 100.0
const JUICE_CAPTURE_COST := 50.0
# Deliberately per-recon and additive (2 recons = 2x the rate, not some
# diminishing-returns curve) - "the more cons you have the more juice you
# get" was explicit, and a flat per-recon rate is the simplest thing that's
# actually true to that.
const JUICE_PER_RECON_PER_SEC := 0.05
const JUICE_SYNC_INTERVAL := 0.5

var _team_juice: Dictionary = {}
var _juice_sync_elapsed := 0.0
# Last juice values actually broadcast, in TEAM_NAMES order - lets the
# periodic sync skip sending when nothing moved (see _broadcast_juice).
var _last_sent_juice := PackedFloat32Array()

var _spawn_points_by_team: Dictionary = {}
var _fallback_spawn_points: Array = []
var _base_guns_by_team: Dictionary = {}
# Server-only: recons currently mid-capture, so a second request for the
# same one (another player, or the same one mashing the button) doesn't
# start a redundant flight or double-book the gun already flying it.
var _capturing_recons: Dictionary = {}
# The local player's own craft, for the capture_recon input below - set once,
# when it spawns (see _spawn_craft's own-craft branch), same moment
# _attach_local_camera runs.
var _my_craft: Node3D = null
# Lays/blows/replicates mines - see mine_manager.gd.
var mines: MineManager = null
# Everything about drops - see loot_manager.gd. Made in _ready.
const LOOT_MANAGER_SCENE := preload("res://Game_Objects/Loot/Scenes/loot_manager.tscn")
var loot: LootManager = null
# The Controller special: calling base guns out and home - see gun_controller.gd.
var gun_control: GunController = null
# This peer's own copy of env.tscn (see _apply_custom_environment) - kept so
# _notify_ready can immediately hand a freshly-ready peer the server's
# current time_of_day, rather than making them wait for env.gd's own
# periodic sync (see env.gd::SYNC_INTERVAL) and sit at the wrong lighting
# until then.
var _env: Node3D = null
var _map_ready: bool = false
var _map_root: Node = null # the loaded map, for _bake_bot_navigation
var _pending_unfreeze: Array = []


func _ready() -> void:
	add_to_group("match")
	# Named, because its RPCs find their way to the same node on every peer by path.
	loot = LOOT_MANAGER_SCENE.instantiate()
	loot.name = "LootManager"
	add_child(loot)
	mines = MineManager.new()
	mines.name = "MineManager"
	add_child(mines)
	gun_control = GunController.new()
	gun_control.name = "GunController"
	add_child(gun_control)
	local_camera.current = true
	local_camera.cull_mask = _cull_mask(false)
	spawner.spawn_function = _spawn_craft
	await _load_map()
	_map_ready = true
	if NetworkManager.spectating:
		_start_spectating()
	# Which teams this map has bases for, before any craft spawns (the backfill below): nobody plays a colour it lacks.
	if multiplayer.is_server() and not NetworkManager.creative_session:
		var on_map: Array[String] = []
		for team in NetworkManager.TEAM_NAMES:
			if not _spawn_points_by_team.get(team, []).is_empty():
				on_map.append(team)
		NetworkManager.set_map_teams(on_map)
	for craft in _pending_unfreeze:
		# Remote copies stay frozen kinematic for good - see movement.gd::_ready.
		if is_instance_valid(craft) and craft.is_multiplayer_authority():
			craft.freeze = false
	_pending_unfreeze.clear()
	NetworkManager.player_registered.connect(_on_player_registered)
	NetworkManager.player_unregistered.connect(_on_player_unregistered)
	# Godot only ever fires this on clients (never on the host about its own
	# connection), so no is_host check needed - this can't fire for the one
	# player it wouldn't make sense for.
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	# Tell the server our own scene (and CraftSpawner) genuinely exists now -
	# see _ready_peers above and _notify_ready/_on_player_registered below.
	# The host doesn't need the round trip; it already knows its own state.
	if multiplayer.is_server():
		_ready_peers[1] = true
		_peer_names[1] = _clean_name(UserData.username, 1)
		_push_roster()
	else:
		_notify_ready.rpc_id(1, UserData.username)
	# Backfill: peers may already be registered (e.g. the host itself) by the
	# time this scene loads, since NetworkManager persists across the scene
	# change and its signal can fire before match.tscn finishes loading.
	for peer_id in NetworkManager.peer_teams.keys():
		_on_player_registered(peer_id, NetworkManager.peer_teams[peer_id])
	if multiplayer.is_server():
		for team in NetworkManager.TEAM_NAMES:
			_team_juice[team] = JUICE_CAPACITY
		_broadcast_juice(true)
		if not NetworkManager.creative_session:
			_add_bots(NetworkManager.bots_per_team)


func _process(delta: float) -> void:
	if _leave_left >= 0.0:
		_tick_leave(delta)
	if _spectate_label:
		_follow_watched(delta)
	# See NetworkManager.is_live_server() for why not plain is_server().
	if not NetworkManager.is_live_server():
		return
	_generate_juice(delta)
	_tick_bounty(delta)
	_juice_sync_elapsed += delta
	if _juice_sync_elapsed >= JUICE_SYNC_INTERVAL:
		_juice_sync_elapsed = 0.0
		_broadcast_juice()


# One packed message for all four teams (instead of one RPC per team), and
# only when a value actually changed - juice sits at capacity for long
# stretches, and this used to resend all four reliably every half second
# regardless. force skips the change check (match start, a capture spend).
func _broadcast_juice(force: bool = false) -> void:
	var values := _juice_values()
	if not force and values == _last_sent_juice:
		return
	_last_sent_juice = values
	NetworkManager._update_all_team_juice.rpc(values)


# Server-only (loot pickups). Returns whether anything was added, so a team
# already at capacity leaves the pickup for someone else.
func add_team_juice(team: String, amount: float) -> bool:
	if not multiplayer.is_server() or not NetworkManager.TEAM_NAMES.has(team) or amount <= 0.0:
		return false
	var current: float = _team_juice.get(team, 0.0)
	if current >= JUICE_CAPACITY:
		return false
	_team_juice[team] = minf(JUICE_CAPACITY, current + amount)
	_broadcast_juice()
	return true


func _juice_values() -> PackedFloat32Array:
	var values := PackedFloat32Array()
	for team in NetworkManager.TEAM_NAMES:
		values.append(_team_juice.get(team, 0.0))
	return values


# Additive per-recon, per team - "the more cons you have the more juice you
# get". O(teams * recons) every frame, which is fine at this scale (a
# handful of teams, rarely more than a couple dozen recons on a map); not
# worth caching until that's actually not true.
func _generate_juice(delta: float) -> void:
	for team in NetworkManager.TEAM_NAMES:
		var color = ReconStation.color_for_team(team)
		var count := 0
		for recon in get_tree().get_nodes_in_group("Recon"):
			if recon.captured_color == color:
				count += 1
		if count == 0:
			continue
		var current: float = _team_juice.get(team, 0.0)
		_team_juice[team] = min(JUICE_CAPACITY, current + JUICE_PER_RECON_PER_SEC * count * delta)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("exit_main"):
		_toggle_leave_countdown()
	elif event.is_action_pressed("capture_recon"):
		_try_start_capture()
	elif event.is_action_pressed("toggle_view"):
		_toggle_view()
	elif _third_person and event is InputEventMouseButton and event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		_zoom_view(-1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1)
	elif _spectate_label and event.is_action_pressed("spectate_auto"):
		_auto_left = SPECTATE_AUTO_SECONDS if _auto_left < 0.0 else -1.0
		_watch_next(0) # same craft, new label
	elif _spectate_label and event.is_action_pressed("ui_left"):
		_watch_next(-1)
	elif _spectate_label and event.is_action_pressed("ui_right"):
		_watch_next(1)


# Client -> server -> broadcast, same shape as _request_capture/_assign_team.
# any_peer + call_local: a client's call routes to the server as normal; the
# host calling this on itself (rpc_id(1, ...) targeting its own id) only
# actually runs anything locally because of call_local, and is_server() is
# true there too, so both cases fall through to the same broadcast below -
# one path, not two.  Trusting the client-supplied sender name here since
# chat is display-only, not worth a server-side peer_id->username registry
# for - the same reasoning as this file no longer validating team requests
# on this being cosmetic (see e.g. base_gun.gd for what IS trusted).
@rpc("any_peer", "call_local", "reliable")
func _send_chat_message(sender: String, text: String) -> void:
	if not multiplayer.is_server():
		return
	# Remote sender id is 0 when the host calls this on itself.
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id == 0:
		sender_id = 1
	var chat_name: String = _peer_names.get(sender_id, sender)
	_announce("%s: %s" % [_colored_name(sender_id, chat_name), _bb_escape(text)])


# BBCode for a name tinted with its peer's team color (white if no team yet).
func _colored_name(peer_id: int, display_name: String) -> String:
	var team: String = NetworkManager.peer_teams.get(peer_id, "")
	var color := ReconStation.render_color_for_team(team)
	return "[color=#%s]%s[/color]" % [color.to_html(false), _bb_escape(display_name)]


# Player-supplied text must not be able to inject tags.
func _bb_escape(text: String) -> String:
	return text.replace("[", "[lb]")


@rpc("authority", "call_local", "reliable")
func _broadcast_chat_message(line: String) -> void:
	# Each peer only has its OWN craft's Chat visible (see hud_controller.gd
	# hiding the whole HUD for every non-owning copy) - find and deliver to
	# just that one rather than every craft's (mostly invisible) chat log.
	var my_craft := craft_container.get_node_or_null("Craft_%d" % multiplayer.get_unique_id())
	if not my_craft:
		return
	var chat := my_craft.get_node_or_null("Hud_InGame/Chat")
	if chat:
		chat.receive_line(line)


# Client-supplied, so keep it to one short line.
func _clean_name(username: String, peer_id: int) -> String:
	return NetworkManager.clean_name(username, peer_id)


# Server-only. The whole name list to every loaded peer, on every join/leave -
# a handful of short strings, so not worth sending diffs.
func _push_roster() -> void:
	# [takedowns, wrecks, bounty, score]: the bounty is as of this push, so the
	# F4 list only refreshes it on events, not as the slow burn ticks.
	for peer_id in _peer_names.keys():
		var score := _score_of(peer_id)
		score[2] = int(_peer_bounty.get(peer_id, BOUNTY_START))
		score[3] = int(_peer_score_points.get(peer_id, 0.0))
		_peer_scores[peer_id] = score
	for peer_id in _ready_peers.keys():
		_sync_roster.rpc_id(peer_id, _peer_names, _peer_scores)


@rpc("authority", "call_local", "reliable")
func _sync_roster(names: Dictionary, scores: Dictionary) -> void:
	NetworkManager.peer_names = names
	NetworkManager.peer_scores = scores
	NetworkManager.roster_changed.emit()


# Server-only. Join/leave lines, shown as an ordinary chat line from that
# player ("Name: has entered the arena."). Only to peers whose match has
# loaded - a broadcast would also hit peers still loading, which have no Match
# node to receive it on.
func _announce(line: String) -> void:
	for peer_id in _ready_peers.keys():
		_broadcast_chat_message.rpc_id(peer_id, line)


const LEAVE_DELAY := 5.0

var _leave_left := -1.0  # < 0 = not leaving
var _leave_label: Label = null


# Esc starts a 5 s countdown, shown on screen; Esc again cancels. When it runs
# out the craft must also be on the ground - no logging out in the air.
func _toggle_leave_countdown() -> void:
	if _leave_left >= 0.0:
		_cancel_leave()
		return
	if _my_craft == null or not is_instance_valid(_my_craft) or not _my_craft.visible:
		_exit_to_main_menu()  # nothing to be stranded in the air
		return
	_leave_left = LEAVE_DELAY
	if _leave_label == null:
		var layer := CanvasLayer.new()
		layer.layer = 90
		add_child(layer)
		_leave_label = Label.new()
		_leave_label.add_theme_font_size_override("font_size", 28)
		_leave_label.add_theme_color_override("font_outline_color", Color.BLACK)
		_leave_label.add_theme_constant_override("outline_size", 8)
		_leave_label.set_anchors_preset(Control.PRESET_CENTER_TOP)
		_leave_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
		_leave_label.position.y = 90
		layer.add_child(_leave_label)
	_leave_label.show()
	_update_leave_label(true)


func _cancel_leave() -> void:
	_leave_left = -1.0
	if _leave_label:
		_leave_label.hide()


func _update_leave_label(grounded: bool) -> void:
	if _leave_left > 0.0:
		_leave_label.text = "Leaving to lobby in %d...  (Again to cancel)" % ceili(_leave_left)
	else:
		_leave_label.text = "Land to leave..." if not grounded else "Leaving..."


func _tick_leave(delta: float) -> void:
	if _my_craft == null or not is_instance_valid(_my_craft):
		_exit_to_main_menu()
		return
	_leave_left = maxf(0.0, _leave_left - delta)
	var movement := _my_craft.get_node_or_null("movement_node")
	var grounded: bool = movement == null or movement.is_grounded()
	_update_leave_label(grounded)
	if _leave_left <= 0.0 and grounded:
		_leave_left = -1.0
		_exit_to_main_menu()


func _exit_to_main_menu() -> void:
	get_tree().paused = false
	NetworkManager.leave_game()
	get_tree().change_scene_to_file("res://UI/index.tscn")


# Host rage-quit/crash - built plainly with code instead of a scene, this is
# a one-shot message with nothing else going on. Held for a few seconds
# (instead of exiting immediately, same reasoning as index.gd's host-start
# feedback hold) so it's actually readable before the scene changes out from
# under it.
func _on_server_disconnected() -> void:
	# Freeze the match while the message is up: with the network gone, every craft, projectile and HUD
	# asking "who am I?" each frame is an engine error (hundreds of them in a few seconds). Only the
	# message below keeps running.
	get_tree().paused = true
	var layer := CanvasLayer.new()
	layer.process_mode = Node.PROCESS_MODE_ALWAYS
	layer.layer = 100
	add_child(layer)
	var background := ColorRect.new()
	background.color = Color(0, 0, 0, 0.85)
	background.set_anchors_preset(Control.PRESET_FULL_RECT)
	background.mouse_filter = Control.MOUSE_FILTER_STOP
	layer.add_child(background)
	var label := Label.new()
	label.text = "Host has left the game..."
	label.add_theme_font_size_override("font_size", 32)
	label.set_anchors_preset(Control.PRESET_FULL_RECT)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	background.add_child(label)
	await get_tree().create_timer(3.0).timeout
	_exit_to_main_menu()


# Client-side only - just finds a plausible target and asks the server,
# which re-validates everything for real (see _request_capture). Cheap early
# exits here just avoid a doomed RPC round trip for an obviously bad attempt
# (not standing in a capturable pad, or it's already your own color).
func _try_start_capture() -> void:
	if not NetworkManager.recon_capture_enabled:
		return
	if _my_craft == null or not NetworkManager.peer_teams.has(multiplayer.get_unique_id()):
		return
	var my_team: String = NetworkManager.peer_teams[multiplayer.get_unique_id()]
	for recon in get_tree().get_nodes_in_group("Recon"):
		if not recon.changeable or not recon.is_body_inside(_my_craft):
			continue
		if recon.captured_color == ReconStation.color_for_team(my_team):
			continue
		# The host can't rpc_id(1, ...) to itself - Godot rejects a
		# self-targeted "any_peer" RPC with no call_local outright ("RPC on
		# yourself is not allowed by selected mode"), so the host's own
		# attempts go straight to the same validation logic as a plain local
		# call instead of through the RPC at all - see _start_capture_request.
		if multiplayer.is_server():
			_start_capture_request(multiplayer.get_unique_id(), get_path_to(recon))
		else:
			_request_capture.rpc_id(1, get_path_to(recon))
		return


func _load_map() -> void:
	var target_file_id = NetworkManager.current_map_file_id
	if not NetworkManager.creative_level.is_empty():
		var editing: bool = NetworkManager.creative_editing
		var creative_map := CreativeLevelBuilder.build(NetworkManager.creative_level, editing)
		add_child(creative_map)
		if editing:
			var editor := CreativeEditor.new()
			editor.name = "CreativeEditor"
			editor.setup(NetworkManager.creative_level, creative_map, local_camera)
			add_child(editor)
		await _finish_map_setup(creative_map)
		apply_level_environment(NetworkManager.creative_level.get("environment", {}))
		return
	if target_file_id > 0:
		# Every map's .pck exports the same virtual path, so "does
		# res://secret_level.tscn already exist" can't tell maps apart - the
		# mounted_map_file_id check is just a same-session fast path (skip all
		# of this if we're already using this exact map right now); the real
		# cache is the per-file_id path on disk below, which survives an app
		# restart too.
		if NetworkManager.mounted_map_file_id != target_file_id:
			var pck_path = _cached_map_path(target_file_id)
			var was_cached = FileAccess.file_exists(pck_path)
			if not was_cached:
				await _download_map(target_file_id, pck_path)
			if not FileAccess.file_exists(pck_path):
				push_warning("Match: map %d unavailable, download failed" % target_file_id)
				return
			# The file is either a map pack or a Creative level's data (a published level is listed
			# and downloaded exactly like a map); the first bytes say which, so nothing else has to
			# travel through the lobby for a joining player.
			if not _is_map_pack(pck_path):
				var level := CreativeLevel.parse(FileAccess.get_file_as_string(pck_path))
				if level.is_empty():
					push_warning("Match: file %d is neither a map pack nor level data" % target_file_id)
					DirAccess.remove_absolute(pck_path)   # don't keep a bad download (e.g. an error page) as the cache
					return
				var creative_map := CreativeLevelBuilder.build(level, false)
				add_child(creative_map)
				await _finish_map_setup(creative_map)
				apply_level_environment(level.get("environment", {}))
				return
			ProjectSettings.load_resource_pack(pck_path)
			NetworkManager.mounted_map_file_id = target_file_id
	elif not ResourceLoader.exists(MAP_SCENE_PATH):
		# No map selected (e.g. match.tscn opened directly for testing) -
		# fall back to whatever local test pack is sitting in the project.
		if FileAccess.file_exists(LOCAL_TEST_PACK):
			ProjectSettings.load_resource_pack(LOCAL_TEST_PACK)
	if not ResourceLoader.exists(MAP_SCENE_PATH):
		push_warning("Match: could not load map scene at %s" % MAP_SCENE_PATH)
		return
	# Bypass Godot's default load() caching-by-path - without this, a second
	# map mounted over the same virtual path would still return the first
	# map's already-cached scene instead of the new one. Note: this forces a
	# full re-parse from the .pck every time regardless of file-level
	# caching above - worth optimizing (skip CACHE_MODE_REPLACE entirely when
	# mounted_map_file_id didn't actually change) if this step ever turns out
	# to be the slow one.
	var map_scene: PackedScene = ResourceLoader.load(MAP_SCENE_PATH, "", ResourceLoader.CACHE_MODE_REPLACE)
	var map_instance := map_scene.instantiate()
	add_child(map_instance)
	await _finish_map_setup(map_instance)


func _finish_map_setup(map_instance: Node) -> void:
	_map_root = map_instance
	await _prewarm_effect_shaders()
	_apply_custom_environment(map_instance)
	_spawn_recon_stations(map_instance)
	for team in BASE_PAD_GROUPS:
		_spawn_points_by_team[team] = get_tree().get_nodes_in_group(BASE_PAD_GROUPS[team])
		_spawn_base_guns(team, _spawn_points_by_team[team])
		_spawn_base_ambience(team, _spawn_points_by_team[team])
	var overrides = get_tree().get_nodes_in_group("PlayerSpawnOverride")
	_fallback_spawn_points = overrides if overrides.size() > 0 else get_tree().get_nodes_in_group("PlayerSpawn")


# One looping hum per team base (each team has its own), at the average position of its pad markers.
# Local and cosmetic - never replicated - and parented to the first marker so it
# goes away with the map. Skipped on a headless server.
func _spawn_base_ambience(team: String, pads: Array) -> void:
	if pads.is_empty() or DisplayServer.get_name() == "headless":
		return
	var centre := Vector3.ZERO
	for pad in pads:
		centre += _pad_center(pad)
	centre /= pads.size()
	var player := AudioStreamPlayer3D.new()
	player.name = "BaseAmbience"
	player.stream = BASE_AMBIENCE[team]
	player.unit_size = BASE_AMBIENCE_UNIT_SIZE
	player.max_distance = BASE_AMBIENCE_MAX_DISTANCE
	player.autoplay = true
	pads[0].add_child(player)
	player.global_position = centre


# A fresh machine has no shader cache, so the GPU driver has to actually
# compile a material's shader the first time it's rendered - that compile is
# what caused the visible hitch on someone's first explosion. Godot 4.4+
# precompiles a pipeline as soon as its scene is instantiated anywhere in the
# tree, even off-screen, so spawning one hidden copy of each effect here -
# while LoadingScreen is still covering the screen (see _spawn_craft, the
# only place it gets hidden) - pays that one-time cost during a moment a
# hitch is already invisible, instead of during a player's first real hit.
# Placed far outside the map rather than just visible=false - the pipeline
# still needs to actually be eligible for rendering, not skipped entirely.
# Runs once per peer per match (every peer's own GPU needs its own warm-up,
# this isn't something the host can do on anyone else's behalf).
func _prewarm_effect_shaders() -> void:
	var far_away := Vector3(0.0, -100000.0, 0.0)
	var instances: Array[Node] = []
	for scene in PREWARM_EFFECT_SCENES:
		var instance := scene.instantiate()
		add_child(instance)
		if instance is Node3D:
			instance.global_position = far_away
		instances.append(instance)
	for i in 3:
		await get_tree().process_frame
	for instance in instances:
		instance.queue_free()


# These are auto-generated/community maps - neither their baked environment
# nor their sun's direction/color is deliberate art direction worth keeping,
# just whatever the map editor defaulted to. Rather than swap the environment
# and separately patch shadow properties onto the map's own light in place,
# strip both of the map's nodes and drop in one self-contained env.tscn that
# owns sky, fog, and the sun together - one thing to tune, applied uniformly.
func _apply_custom_environment(map_instance: Node) -> void:
	var map_world_env := _find_world_environment(map_instance)
	if map_world_env:
		map_world_env.queue_free()
	var map_sun := _find_directional_light(map_instance)
	if map_sun:
		map_sun.queue_free()
	_env = CUSTOM_ENVIRONMENT_SCENE.instantiate()
	add_child(_env)


# A Creative level's look (see CreativeLevel.ENVIRONMENT). Public: the editor's Environment tool previews
# its sliders through it.
func apply_level_environment(settings: Dictionary) -> void:
	if _env and _env.has_method("apply_level"):
		_env.apply_level(settings)


func _find_world_environment(node: Node) -> WorldEnvironment:
	if node is WorldEnvironment:
		return node
	for child in node.get_children():
		var found := _find_world_environment(child)
		if found:
			return found
	return null


func _find_directional_light(node: Node) -> DirectionalLight3D:
	if node is DirectionalLight3D:
		return node
	for child in node.get_children():
		var found := _find_directional_light(child)
		if found:
			return found
	return null


# Replaces each anchor under the map's "recon_locations" folder with a real
# recon station, parented to the anchor so it inherits its transform with no
# manual math. An anchor is either a bare Marker3D (older test packs) or a
# recon_placeholder.tscn instance (its own transform matches where the
# Marker3D it replaced used to sit - see MaulGrounds' _replace_recon_markers.gd)
# - either way, everything directly under recon_locations is a spot to fill,
# so no type check needed. Maps aren't required to have the folder at all -
# just skip silently if it's absent.
func _spawn_recon_stations(map_instance: Node) -> void:
	var recon_locations := _find_named_node(map_instance, RECON_LOCATIONS_NODE_NAME)
	if not recon_locations:
		return
	for anchor in recon_locations.get_children():
		spawn_recon_station(anchor)


# One station (with its gun) on an anchor. Public because the Creative editor fills the anchors it places
# while building, so a recon shows as the real thing straight away.
func spawn_recon_station(anchor: Node3D) -> void:
	var station := RECON_STATION_SCENE.instantiate()
	# power_node.gd charges craft near any node in this group - see
	# Crafts/_scripts/power_node.gd.
	station.add_to_group("Recon")
	anchor.add_child(station)
	# Every station carries a gun of its own, hovering above the pad - it
	# works for whichever team holds the station (see base_gun.gd::recon).
	var gun := BASE_GUN_SCENE.instantiate()
	gun.name = "ReconGun"
	gun.recon = station
	gun.position = Vector3.UP * RECON_GUN_HEIGHT
	station.add_child(gun)


func _find_named_node(node: Node, target_name: String) -> Node:
	if node.name == target_name:
		return node
	for child in node.get_children():
		var found := _find_named_node(child, target_name)
		if found:
			return found
	return null


# Godot packs start with "GDPC".
func _is_map_pack(path: String) -> bool:
	var file := FileAccess.open(path, FileAccess.READ)
	return file != null and file.get_buffer(4).get_string_from_ascii() == "GDPC"


func _cached_map_path(file_id: int) -> String:
	return MAP_CACHE_DIR.path_join("%d.pck" % file_id)


# Writes the file only - _load_map decides whether/when to mount it, and
# checking FileAccess.file_exists() again there after this returns is what
# actually tells it whether this succeeded, rather than a separate return
# value here.
func _download_map(map_file_id: int, pck_path: String) -> void:
	var dir_access = DirAccess.open("user://")
	dir_access.make_dir_recursive(MAP_CACHE_DIR)
	var http_request := HTTPRequest.new()
	add_child(http_request)
	http_request.request(DOWNLOAD_URL % str(map_file_id))
	var result = await http_request.request_completed
	http_request.queue_free()
	var response_code = result[1]
	var body = result[3]
	if response_code != 200:
		push_warning("Match: map download failed with code %d" % response_code)
		return
	var file = FileAccess.open(pck_path, FileAccess.WRITE)
	if not file:
		push_warning("Match: could not write map pack to %s" % pck_path)
		return
	file.store_buffer(body)
	file.close()


func _on_player_registered(peer_id: int, team: String) -> void:
	if not multiplayer.is_server():
		return
	if _spawned_peers.has(peer_id):
		return
	_spawned_peers[peer_id] = true
	_peer_bounty[peer_id] = BOUNTY_START
	var spawn_transform := _pick_spawn_transform(team)
	spawn_transform.origin.y += _spawn_lift_for_peer(peer_id)
	var craft: Node = spawner.spawn({
		"peer_id": peer_id,
		"team": team,
		"position": spawn_transform.origin,
		"basis": spawn_transform.basis,
		"craft": NetworkManager.peer_crafts.get(peer_id, CraftCatalog.DEFAULT_ID)
	})
	# Starts invisible to everyone (see lightning.tscn's synchronizers, all
	# public_visibility=false) - grant it to every peer already fully caught
	# up. The owning peer usually isn't one of these yet (their own scene is
	# rarely ready the instant they're assigned a team) - they get this same
	# craft, along with everything else, from _notify_ready once they are.
	for ready_peer_id in _ready_peers.keys():
		_grant_visibility(craft, ready_peer_id)


# Called by a peer's own match.gd once ITS _load_map() has actually finished -
# see _ready() above. Granting visibility only now, rather than the moment
# they're assigned a team, is what keeps MultiplayerSpawner/Synchronizer from
# ever attempting to replicate anything toward a peer before their own scene
# can receive it - see _ready_peers' comment for the bug that caused.
@rpc("any_peer", "reliable")
func _notify_ready(username: String = "") -> void:
	if not multiplayer.is_server():
		return
	var requester_id := multiplayer.get_remote_sender_id()
	if requester_id == 0:
		return
	_ready_peers[requester_id] = true
	var display_name := _clean_name(username, requester_id)
	_peer_names[requester_id] = display_name
	_announce("%s has entered the arena." % _colored_name(requester_id, display_name))
	_push_roster()
	_sync_bounty(requester_id)
	# Drops already on the floor, so a late joiner doesn't miss them.
	loot.sync_to(requester_id)
	for other_peer_id in _spawned_peers.keys():
		var craft = craft_container.get_node_or_null("Craft_%d" % other_peer_id)
		if is_instance_valid(craft):
			_grant_visibility(craft, requester_id)
	# ...and the powerups those crafts already have running. After the grant above, so the crafts are visible to them.
	PowerupState.sync_all_to(get_tree(), requester_id)
	# The other direction: everyone already here seeing THIS peer's craft.
	# _on_player_registered already tried, but only this peer can open its own
	# root synchronizer, and it was still loading then - see _grant_visibility.
	var own_craft = craft_container.get_node_or_null("Craft_%d" % requester_id)
	if is_instance_valid(own_craft):
		for viewer_peer_id in _ready_peers.keys():
			if viewer_peer_id != requester_id:
				_grant_visibility(own_craft, viewer_peer_id)
	if is_instance_valid(_env):
		_env.sync_time_to.rpc_id(requester_id, _env.time_of_day)
	# Juice is only broadcast on change now (see _broadcast_juice), so a late
	# joiner could otherwise sit on an empty bar until the next capture.
	NetworkManager._update_all_team_juice.rpc_id(requester_id, _juice_values())
	# Catch up on every recon someone else already captured before this peer
	# connected - see _sync_recon_capture. Fixed map-authored stations are
	# skipped: recon.changeable is false for those, and they already came out
	# of this peer's own _spawn_recon_stations with the right color for free,
	# no network round trip needed.
	for recon in get_tree().get_nodes_in_group("Recon"):
		if recon.changeable and recon.captured_color != ReconStation.StationColor.NONE:
			var team := ReconStation.team_for_color(recon.captured_color)
			_sync_recon_capture.rpc_id(requester_id, get_path_to(recon), team)
	# ...and every gun currently shot down, so it isn't standing there for them.
	mines.sync_to(requester_id)
	for gun in get_tree().get_nodes_in_group("BaseGunAll"):
		if gun.is_dead:
			gun._sync_dead.rpc_id(requester_id)
	# ...and every barrel that is broken.
	for barrel in get_tree().get_nodes_in_group("Barrels"):
		if barrel.is_dead:
			barrel._sync_dead.rpc_id(requester_id)
	# ...and every gun a player called out, so it's where everyone else sees it.
	gun_control.sync_to(requester_id)


# MultiplayerSpawner defers to a spawned node's own MultiplayerSynchronizer to
# decide whether a given peer even learns it was spawned at all - granting
# visibility here is what actually makes the spawn, and every future
# position/health/power update, reach viewer_peer_id, once (and only once)
# we know it's safe to.
#
# set_visibility_for() only has any effect when called BY the peer that's
# actually authoritative for the synchronizer in question - calling it from
# the wrong peer doesn't error, it just silently does nothing. health_node's
# and power_node's synchronizers are server-authoritative (see _spawn_craft),
# so the server calling it directly here is correct for those. The craft's
# OWN root synchronizer (position/rotation) is authored by the OWNING peer
# instead - the server granting that one itself would have no effect, which
# is exactly why health/power synced but position never did. That one has to
# be granted by the owning peer itself instead (see _grant_own_craft_visibility).
func _grant_visibility(craft: Node, viewer_peer_id: int) -> void:
	var owner_peer_id: int = craft.get_multiplayer_authority()
	# Lets the spawn itself reach viewer_peer_id - see SpawnGate in _spawn_craft.
	var spawn_gate = craft.get_node_or_null("SpawnGate")
	if spawn_gate:
		spawn_gate.set_visibility_for(viewer_peer_id, true)
	# HP has to stay visible to EVERY peer, even though only the owner's HUD
	# reads it: Godot only delivers RPCs on a node to peers its synchronizer
	# is visible to, and health_node carries the death/respawn/knockback RPCs
	# - owner-only visibility silently swallowed other tanks' explosions and
	# respawns. It's on-change and rate-limited (lightning.tscn), so this is
	# cheap. power_node has no RPCs and only the owner reads it (HUD, local
	# fire prediction), so that one stays owner-only.
	var health_sync = craft.get_node_or_null("health_node/MultiplayerSynchronizer")
	if health_sync:
		health_sync.set_visibility_for(viewer_peer_id, true)
	if viewer_peer_id == owner_peer_id:
		var power_sync = craft.get_node_or_null("power_node/MultiplayerSynchronizer")
		if power_sync:
			power_sync.set_visibility_for(viewer_peer_id, true)
	if owner_peer_id == multiplayer.get_unique_id():
		# The owning peer IS the server (this is the host's own craft) - no
		# RPC round trip needed, just do it directly.
		var root_sync = craft.get_node_or_null("MultiplayerSynchronizer")
		if root_sync:
			root_sync.set_visibility_for(viewer_peer_id, true)
	elif _ready_peers.has(owner_peer_id):
		# An owner still loading has no Match node to receive this on, so it
		# was silently dropped and nobody ever saw that tank move. _notify_ready
		# repeats the grant once the owner is loaded.
		_grant_own_craft_visibility.rpc_id(owner_peer_id, viewer_peer_id)


# Runs on whichever peer owns a given craft (see _grant_visibility above) -
# looks up their OWN craft by their OWN id, since that's the only one this
# peer is ever authoritative for, and grants viewer_peer_id visibility into
# its root transform sync themselves, since only they actually can.
@rpc("authority", "reliable")
func _grant_own_craft_visibility(viewer_peer_id: int) -> void:
	var my_craft = craft_container.get_node_or_null("Craft_%d" % multiplayer.get_unique_id())
	if my_craft:
		var root_sync = my_craft.get_node_or_null("MultiplayerSynchronizer")
		if root_sync:
			root_sync.set_visibility_for(viewer_peer_id, true)


# The roster entry was dropped on disconnect but the craft node never was, so
# a player who logged out left a permanent husk standing in the level - and
# _spawned_peers kept their old id forever, so if ENet handed that same id back
# on rejoin, _on_player_registered above early-returned and the returning
# player got no craft at all.
func _on_player_unregistered(peer_id: int) -> void:
	_spawned_peers.erase(peer_id)
	_ready_peers.erase(peer_id)
	if not multiplayer.is_server():
		return
	mines.remove_player_mines(peer_id)
	gun_control.remove_player(peer_id)
	if _peer_names.has(peer_id):
		_announce("%s has left the arena." % _colored_name(peer_id, _peer_names[peer_id]))
		_peer_names.erase(peer_id)
		_peer_scores.erase(peer_id)
		_peer_bounty.erase(peer_id)
		_peer_score_points.erase(peer_id)
		_push_roster()
	# Only the server frees it. Every craft now always goes through the real
	# spawner (see _on_player_registered/_notify_ready) - MultiplayerSpawner
	# replicates this despawn out, by itself, to every peer who currently has
	# visibility into it. Doing it on clients too would double-free.
	var craft = craft_container.get_node_or_null("Craft_%d" % peer_id)
	if is_instance_valid(craft):
		craft.queue_free()


# Spreads craft across the available space on this team's pads, choosing the
# spawn spot whose nearest craft is farthest away. Legacy PlayerSpawn points
# remain single-position candidates.
func _pick_spawn_transform(team: String) -> Transform3D:
	var candidates: Array = _spawn_points_by_team.get(team, [])
	var is_base_pad := not candidates.is_empty()
	if candidates.is_empty():
		candidates = _fallback_spawn_points
	if candidates.is_empty():
		return Transform3D.IDENTITY
	var spawn_transforms: Array[Transform3D] = []
	for candidate in candidates:
		if is_base_pad:
			spawn_transforms.append_array(_spawn_transforms_for_pad(candidate))
		else:
			spawn_transforms.append(_lift_spawn_transform(candidate.global_transform))
	var roomiest := spawn_transforms[0]
	var roomiest_distance := -1.0
	for spawn_transform in spawn_transforms:
		var distance := _distance_to_nearest_craft(spawn_transform.origin)
		if distance > roomiest_distance:
			roomiest = spawn_transform
			roomiest_distance = distance
	_recent_spawns.append([roomiest.origin, Time.get_ticks_msec()])
	return roomiest


# A pad's position, or for a Creative level's pad (origin at a corner) the middle of its footprint. Maps made
# any other way keep using the pad's own origin, exactly as before.
func _pad_center(pad: Node3D) -> Vector3:
	if pad.has_meta("corner_origin") and pad is MeshInstance3D and pad.mesh:
		var middle: Vector3 = pad.mesh.get_aabb().get_center()
		return pad.global_transform * Vector3(middle.x, 0.0, middle.z)
	return pad.global_position


func _spawn_transforms_for_pad(pad: Node3D) -> Array[Transform3D]:
	var pad_size := DEFAULT_BASE_PAD_SIZE
	var local_center := Vector3.ZERO
	if pad is MeshInstance3D and pad.mesh:
		var bounds: AABB = pad.mesh.get_aabb()
		if bounds.size.x > 0.0 and bounds.size.z > 0.0:
			pad_size = Vector2(bounds.size.x, bounds.size.z)
			local_center = Vector3(bounds.get_center().x, 0.0, bounds.get_center().z)

	var x_offsets := _spawn_axis_offsets(pad_size.x)
	var z_offsets := _spawn_axis_offsets(pad_size.y)
	var pad_basis := pad.global_basis.orthonormalized()
	var spawn_transforms: Array[Transform3D] = []
	for x_offset in x_offsets:
		for z_offset in z_offsets:
			var local_position := local_center + Vector3(x_offset, 0.0, z_offset)
			var pad_position := pad.global_transform * local_position
			spawn_transforms.append(_lift_spawn_transform(Transform3D(pad_basis, pad_position)))
	return spawn_transforms


func _spawn_axis_offsets(axis_size: float) -> Array[float]:
	var available_extent := maxf(0.0, axis_size * 0.5 - SPAWN_SLOT_EDGE_MARGIN)
	if available_extent == 0.0:
		return [0.0]
	var offset := minf(SPAWN_SLOT_SPACING, available_extent)
	return [-offset, 0.0, offset]


func _spawn_lift_for_peer(peer_id: int) -> float:
	return CraftBuilder.spawn_lift(CraftCatalog.get_def(NetworkManager.peer_crafts.get(peer_id, CraftCatalog.DEFAULT_ID)))


func _lift_spawn_transform(spawn_transform: Transform3D) -> Transform3D:
	spawn_transform.origin.y += SPAWN_HEIGHT_OFFSET
	return spawn_transform


# Spots handed out in the last SPAWN_RESERVE_MSEC count as occupied too. A
# dead craft still sits at its death position until respawn_at() moves it,
# so two players respawning in the same instant both used to see the same
# "empty" slot and land inside each other - and since every peer only ever
# sees other craft as immovable kinematic bodies, the overlap launches the
# simulated one out hard enough to kill it again.
const SPAWN_RESERVE_MSEC := 3000
var _recent_spawns: Array = [] # [position, ticks_msec]


func _distance_to_nearest_craft(spawn_position: Vector3) -> float:
	var nearest := INF
	for craft in craft_container.get_children():
		if craft is Node3D:
			nearest = min(nearest, spawn_position.distance_to(craft.global_position))
	var now := Time.get_ticks_msec()
	_recent_spawns = _recent_spawns.filter(func(entry): return now - entry[1] < SPAWN_RESERVE_MSEC)
	for entry in _recent_spawns:
		nearest = min(nearest, spawn_position.distance_to(entry[0]))
	return nearest


# 9 guns in a 3x3 grid, centered on the average position of this team's own
# base_pad markers (not hand-placed per map - one less thing for a map author
# to get right, and it automatically follows wherever those markers are).
# Runs identically on every peer - these are purely local visual actors until
# a capture actually starts, driven at that point by a broadcast RPC (see
# _run_capture), so there's nothing server-specific about creating them.
func _spawn_base_guns(team: String, pads: Array) -> void:
	if pads.is_empty():
		return
	var center := Vector3.ZERO
	for pad in pads:
		center += _pad_center(pad)
	center /= pads.size()
	center.y += BASE_GUN_HEIGHT_ABOVE_PAD
	var guns: Array = []
	for row in range(3):
		for col in range(3):
			var offset := Vector3((col - 1) * BASE_GUN_GRID_SPACING, 0, (row - 1) * BASE_GUN_GRID_SPACING)
			var gun := BASE_GUN_SCENE.instantiate()
			# Explicit, deterministic name (team + grid index) rather than
			# letting every instance default to "BaseGun" and relying on
			# Godot's auto-dedup suffixing (BaseGun, BaseGun2, BaseGun3, ...)
			# to land in the same order on every peer. _run_capture resolves
			# a gun by a NodePath the SERVER computed, on each peer's own
			# separately-loaded copy of this same map - if the auto-naming
			# order isn't guaranteed bit-identical across peers, that path
			# can silently resolve to null (or a different gun entirely) for
			# anyone who didn't compute it themselves, which reads exactly
			# like "works when I start my own capture, does nothing when
			# capturing from elsewhere" - a name that's a pure function of
			# (team, index) can never diverge like that.
			gun.name = "BaseGun_%s_%d" % [team, row * 3 + col]
			# Position set BEFORE add_child, deliberately - base_gun.gd's
			# _ready() (which fires the instant it enters the tree) reads its
			# starting position as "rest", so setting it after would have
			# every gun think its rest position is wherever add_child left it
			# (the origin), not its actual grid slot.
			gun.position = center + offset
			base_guns_container.add_child(gun)
			gun.set_team(team)
			# radar_controller.gd finds these the same generic group-based way
			# it finds crafts/recon stations.
			gun.add_to_group("BaseGun")
			guns.append(gun)
	_base_guns_by_team[team] = guns


# Thin RPC wrapper - only ever reached for a REMOTE client's request (the
# host's own attempts go straight to _start_capture_request instead, see
# _try_start_capture, since a self-targeted rpc_id is illegal here). All this
# does is turn "who sent this" into an explicit id before handing off to the
# actual validation, which doesn't care how it was invoked.
@rpc("any_peer", "reliable")
func _request_capture(recon_path: NodePath) -> void:
	if not multiplayer.is_server():
		return
	var requester_id := multiplayer.get_remote_sender_id()
	if requester_id == 0:
		return
	_start_capture_request(requester_id, recon_path)


# Server-side validation for a capture attempt - re-checks everything
# _try_start_capture already screened client-side (never trust that alone),
# plus the two things only the server can know: whether this recon already
# has a capture in flight, and which of the team's 9 guns (if any) is free.
func _start_capture_request(requester_id: int, recon_path: NodePath) -> void:
	if not NetworkManager.recon_capture_enabled:
		return
	if not NetworkManager.peer_teams.has(requester_id):
		return
	var team: String = NetworkManager.peer_teams[requester_id]
	var recon = get_node_or_null(recon_path)
	if not (recon is ReconStation) or not recon.changeable:
		return
	if recon.captured_color == ReconStation.color_for_team(team):
		return
	if _capturing_recons.has(recon):
		return
	if _team_juice.get(team, 0.0) < JUICE_CAPTURE_COST:
		return
	var gun := _find_available_gun(team, recon.global_position)
	if gun == null:
		return
	# Spent up front, when the gun actually launches - not refunded if the
	# capture is somehow interrupted later, same "spend on attempt, not on
	# success" rule power/ammo already follow.
	_team_juice[team] -= JUICE_CAPTURE_COST
	_broadcast_juice(true)
	_capturing_recons[recon] = requester_id
	# Only peers whose match scene exists - a broadcast also hits peers still loading (see _ready_peers).
	for peer_id in _ready_peers.keys():
		_run_capture.rpc_id(peer_id, get_path_to(gun), recon_path, team)


# A gun at base first. With none left, captures outrank the Controller special:
# the called-out gun nearest the recon is taken (it flies home after, see
# base_gun.gd::begin_capture).
func _find_available_gun(team: String, near: Vector3) -> Node:
	var nearest: Node = null
	for gun in _base_guns_by_team.get(team, []):
		if gun.is_busy or gun.is_dead:
			continue
		if gun.deployed_owner == 0:
			return gun
		if nearest == null or gun.global_position.distance_squared_to(near) < nearest.global_position.distance_squared_to(near):
			nearest = gun
	return nearest


# Broadcast (call_local so the host's own gun/recon play it too) - every peer
# runs the exact same flight off the exact same gun/recon paths, so the
# animation and the eventual color change land identically everywhere with
# no separate sync needed for either. See base_gun.gd::begin_capture for the
# actual flight, and recon_station.gd::capture for what runs at the hold's
# end - only the server actually clears _capturing_recons, since that dict
# doesn't exist as meaningful state anywhere else.
@rpc("authority", "call_local", "reliable")
func _run_capture(gun_path: NodePath, recon_path: NodePath, team: String) -> void:
	var gun = get_node_or_null(gun_path)
	var recon = get_node_or_null(recon_path)
	if gun == null or recon == null:
		push_warning("match.gd: _run_capture couldn't resolve gun=%s (path %s) or recon=%s (path %s) on this peer" % [gun, gun_path, recon, recon_path])
		return
	gun.begin_capture(recon, func():
		var previous_color: int = recon.captured_color
		recon.capture(team)
		if multiplayer.is_server():
			var requester_id: int = _capturing_recons.get(recon, 0)
			_capturing_recons.erase(recon)
			_on_recon_captured(requester_id, previous_color)
	, func():
		# The gun was shot down mid-flight - recon is left as it was.
		if multiplayer.is_server():
			_capturing_recons.erase(recon)
	)


# _run_capture's "no separate sync needed" only holds for peers who were
# actually connected to receive that broadcast. A peer who joins afterward
# never ran it, so their own recon_station instance sits at StationColor.NONE
# forever regardless of what the rest of the match already captured - this is
# the catch-up path for exactly that case, called once per already-captured
# station from _notify_ready below. Runs recon.capture() directly rather than
# gun.begin_capture()'s flight - a late joiner should just see the pad already
# owned, not watch a capture animation replay for something that finished
# before they connected.
@rpc("authority", "reliable")
func _sync_recon_capture(recon_path: NodePath, team: String) -> void:
	var recon = get_node_or_null(recon_path)
	if recon is ReconStation:
		recon.capture(team)


# --- Projectiles -----------------------------------------------------------
# No projectile is ever streamed per frame (they used to each carry a
# MultiplayerSynchronizer sending position+rotation every rendered frame to
# every peer - by far the biggest bandwidth cost in the game). Instead:
#   spawn  - one reliable event per volley; every peer creates its own copy
#            and flies it locally (collision_handler.gd::_cosmetic_step).
#   correct- only for what clients can't predict: guided course (unreliable
#            stream) and ricochets (reliable, one-off).
#   end    - one reliable event; explosion/bullet hole ride _play_impact_fx.
# The server's own copy stays the only one that resolves hits.
#
# Latency compensation: the server advances its copy by the shooter's
# one-way latency (the shot left their barrel that long ago), and every
# other peer by that plus its own one-way latency. The shooter themselves
# never waits at all - see predict_shot.
const PROJECTILE_MAX_FAST_FORWARD := 0.15
const _VOLLEY_START_ANGLES := [0, 0, -30, 45, 18, 0]

# Server-only id counter. Every peer's copy of one projectile shares its id.
var _next_projectile_id := 1
# net_id -> projectile, on every peer.
var _projectiles: Dictionary = {}
# Shooter-only: shot_seq -> Array of locally predicted projectiles, waiting
# for the server to confirm (adopt) or reject them.
var _predicted_shots: Dictionary = {}
# Server-only: volley ids (a volley's first_id) that have already scored a hit
# for weapon accuracy stats, so a multi-projectile, splash or ricochet shot
# counts as one hit no matter how many things it damages. Pruned by age -
# volley ids only grow, so anything this far behind _next_projectile_id is
# long dead.
var _scored_volleys: Dictionary = {}
const SCORED_VOLLEY_KEEP := 5000


# Server-only. shooter_peer 0 = not a player (base guns). The launch sound
# plays either way, whenever the weapon's settings define one.
func spawn_projectile(weapon_settings_path: String, team: String, muzzle_transform: Transform3D, use_team_color: bool = false, shooter_peer: int = 0, shot_seq: int = -1, fast_forward: float = 0.0, reverse_force: bool = false, overrides: Dictionary = {}) -> void:
	if not multiplayer.is_server():
		return
	var settings: WeaponSettings = load(weapon_settings_path)
	if settings == null or settings.projectile_prefab == null:
		return
	var first_id := _next_projectile_id
	_next_projectile_id += maxi(Powerup.apply_ops(settings, overrides).projectile_count, 1)
	_create_volley(first_id, weapon_settings_path, team, muzzle_transform, use_team_color, fast_forward, true, shooter_peer, reverse_force, overrides)
	# The host's own shot; a client counts theirs when this event reaches them.
	if shooter_peer == multiplayer.get_unique_id():
		NetworkManager.note_weapon_shot(settings.weapon_name, 1, 0)
	var team_index := NetworkManager.TEAM_NAMES.find(team)
	# Only to peers whose match scene actually exists - see _ready_peers.
	for peer_id in _ready_peers:
		if peer_id != 1:
			_spawn_projectile_event.rpc_id(peer_id, first_id, weapon_settings_path, team_index, muzzle_transform, use_team_color, fast_forward, shooter_peer, shot_seq, overrides)


@rpc("authority", "call_remote", "reliable", 2)
func _spawn_projectile_event(first_id: int, weapon_settings_path: String, team_index: int, muzzle_transform: Transform3D, use_team_color: bool, fast_forward: float, shooter_peer: int, shot_seq: int, overrides: Dictionary = {}) -> void:
	# Server-confirmed shot of ours: one "fired" for accuracy stats (a rejected
	# shot never gets here, so it never counts).
	if shooter_peer == multiplayer.get_unique_id():
		var fired_settings: WeaponSettings = load(weapon_settings_path)
		if fired_settings:
			NetworkManager.note_weapon_shot(fired_settings.weapon_name, 1, 0)
	if shooter_peer == multiplayer.get_unique_id() and _predicted_shots.has(shot_seq):
		# Our own shot - already flying since the moment we fired. Adopt the
		# server's ids instead of spawning a duplicate.
		var predicted: Array = _predicted_shots[shot_seq]
		_predicted_shots.erase(shot_seq)
		for i in predicted.size():
			if is_instance_valid(predicted[i]):
				predicted[i].net_id = first_id + i
				_projectiles[first_id + i] = predicted[i]
		return
	var team: String = NetworkManager.TEAM_NAMES[team_index] if team_index >= 0 and team_index < NetworkManager.TEAM_NAMES.size() else ""
	_create_volley(first_id, weapon_settings_path, team, muzzle_transform, use_team_color, fast_forward + _one_way_latency(), true, shooter_peer, false, overrides)


# Shooter-only (never the host - its shots are the real ones already). Spawns
# the volley locally the instant the trigger is pulled; the server's spawn
# event later adopts it (see _spawn_projectile_event) or reject_predicted_shot
# removes it.
func predict_shot(shot_seq: int, weapon_settings_path: String, team: String, muzzle_transform: Transform3D, overrides: Dictionary = {}) -> void:
	_predicted_shots[shot_seq] = _create_volley(-1, weapon_settings_path, team, muzzle_transform, false, 0.0, true, 0, false, overrides)


func reject_predicted_shot(shot_seq: int) -> void:
	for projectile in _predicted_shots.get(shot_seq, []):
		if is_instance_valid(projectile):
			projectile.queue_free()
	_predicted_shots.erase(shot_seq)


# Server-only, from collision_handler.gd::destroy_self.
func notify_projectile_ended(net_id: int) -> void:
	_projectiles.erase(net_id)
	for peer_id in _ready_peers:
		if peer_id != 1:
			_end_projectile_event.rpc_id(peer_id, net_id)


@rpc("authority", "call_remote", "reliable", 2)
func _end_projectile_event(net_id: int) -> void:
	var projectile = _projectiles.get(net_id)
	_projectiles.erase(net_id)
	if is_instance_valid(projectile):
		projectile.end_cosmetic()


# Server-only, from collision_handler.gd::_send_correction.
func send_projectile_correction(net_id: int, server_transform: Transform3D, velocity: Vector3, snap: bool) -> void:
	for peer_id in _ready_peers:
		if peer_id == 1:
			continue
		if snap:
			_correct_projectile_reliable.rpc_id(peer_id, net_id, server_transform, velocity)
		else:
			_correct_projectile.rpc_id(peer_id, net_id, server_transform, velocity)


# Periodic guided-missile stream - a lost one is superseded 50ms later, so
# unreliable (and on its own channel, so it never queues behind anything).
@rpc("authority", "call_remote", "unreliable_ordered", 3)
func _correct_projectile(net_id: int, server_transform: Transform3D, velocity: Vector3) -> void:
	_apply_projectile_correction(net_id, server_transform, velocity, false)


# One-off course changes (ricochet etc.) - same channel as spawn/end so it
# can never arrive before the spawn it refers to.
@rpc("authority", "call_remote", "reliable", 2)
func _correct_projectile_reliable(net_id: int, server_transform: Transform3D, velocity: Vector3) -> void:
	_apply_projectile_correction(net_id, server_transform, velocity, true)


func _apply_projectile_correction(net_id: int, server_transform: Transform3D, velocity: Vector3, snap: bool) -> void:
	var projectile = _projectiles.get(net_id)
	if is_instance_valid(projectile):
		projectile.apply_correction(server_transform, velocity, _one_way_latency(), snap)


# Half the ENet-measured round trip to the server, capped. 0 on the server.
# Server-only, from wherever a projectile damages something (collision_handler,
# object_handler). Counts one hit per volley, and only on an enemy team's craft
# or base gun - walls, barrels, teammates and yourself are misses. Base guns
# (shooter 0) and bots aren't tracked.
func note_weapon_hit(volley_id: int, shooter_peer: int, shooter_team: String, weapon_name: String, body: Object) -> void:
	if not multiplayer.is_server() or volley_id < 0 or shooter_peer <= 0 or NetworkManager.is_bot_id(shooter_peer):
		return
	if _scored_volleys.has(volley_id) or not is_instance_valid(body) or not (body is Node):
		return
	var enemy := false
	for team_name in NetworkManager.TEAM_NAMES:
		if team_name != shooter_team and (body as Node).is_in_group(team_name):
			enemy = true
			break
	if not enemy:
		return
	_scored_volleys[volley_id] = true
	if _scored_volleys.size() > SCORED_VOLLEY_KEEP:
		var cutoff := _next_projectile_id - SCORED_VOLLEY_KEEP
		for id in _scored_volleys.keys():
			if id < cutoff:
				_scored_volleys.erase(id)
	credit_stat(shooter_peer, "weapon", weapon_name, 0, 1)


# Server-only. Hands one of a player's site stats to that player's own game,
# which adds it up and posts it with its session (NetworkManager._upload_stats).
# kind: "weapon" (fired, hit), "mine" (laid, caught) or "counter" (amount, -).
# Bots and base guns (peer 0) have no account, so they're skipped.
func credit_stat(peer_id: int, kind: String, item: String, a: int, b: int = 0) -> void:
	if not multiplayer.is_server() or peer_id <= 0 or NetworkManager.is_bot_id(peer_id):
		return
	if peer_id == multiplayer.get_unique_id():
		_apply_stat(kind, item, a, b)
	elif _ready_peers.has(peer_id):
		_stat_event.rpc_id(peer_id, kind, item, a, b)


@rpc("authority", "call_remote", "reliable")
func _stat_event(kind: String, item: String, a: int, b: int) -> void:
	_apply_stat(kind, item, a, b)


func _apply_stat(kind: String, item: String, a: int, b: int) -> void:
	match kind:
		"weapon":
			NetworkManager.note_weapon_shot(item, a, b)
		"mine":
			NetworkManager.note_mine(item, a, b)
		"counter":
			NetworkManager.note_counter(item, a)


func _one_way_latency() -> float:
	if multiplayer.is_server():
		return 0.0
	return minf(peer_one_way_latency(1), PROJECTILE_MAX_FAST_FORWARD)


# Half the ENet-measured round trip to peer_id (as seen from this machine).
func peer_one_way_latency(peer_id: int) -> float:
	var enet := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if enet == null:
		return 0.0
	var packet_peer := enet.get_peer(peer_id)
	if packet_peer == null:
		return 0.0
	return packet_peer.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME) / 2000.0


# Builds one volley locally - identical on every peer, which is what lets
# a single spawn event stand in for every projectile in it. net ids are
# first_id, first_id+1, ... (first_id -1 = predicted, ids assigned later).
func _create_volley(first_id: int, weapon_settings_path: String, team: String, muzzle_transform: Transform3D, use_team_color: bool, fast_forward: float, play_launch_sound: bool, shooter_peer: int = 0, reverse_force: bool = false, overrides: Dictionary = {}) -> Array:
	# weapon_settings_path is a string, not the Resource itself - every peer
	# has the same .tres locally, so each side just loads it by path.
	var settings: WeaponSettings = load(weapon_settings_path)
	if settings == null or settings.projectile_prefab == null:
		return []
	# Boosts: a duplicate with this craft's active boosts applied - see
	# powerup.gd. Done before anything reads the settings, so the volley
	# layout, tint and the projectile itself all see the boosted weapon.
	if not overrides.is_empty():
		settings = Powerup.apply_ops(settings, overrides)
	if use_team_color:
		# load() caches and shares this exact Resource across every shot of
		# this weapon by every player, so mutating projectile_color directly
		# would repaint every other shot using the same .tres. Duplicating
		# scopes it to just this volley - and since it happens before the
		# projectile ever sees weapon_settings, everything that reads
		# projectile_color for this shot's life (projectile tint, impact
		# sparks) picks up the team color automatically.
		settings = settings.duplicate()
		settings.projectile_color = ReconStation.render_color_for_team(team)
	var created: Array = []
	var transforms := _volley_transforms(settings, muzzle_transform)
	for i in transforms.size():
		var projectile := settings.projectile_prefab.instantiate()
		projectile.weapon_settings = settings
		projectile.weapon_settings_path = weapon_settings_path
		projectile.team = team
		projectile.shooter_peer = shooter_peer
		projectile.volley_id = first_id
		projectile.reverse_force = reverse_force
		projectile.transform = transforms[i]
		if first_id >= 0:
			projectile.net_id = first_id + i
			_projectiles[first_id + i] = projectile
		projectiles_container.add_child(projectile)
		projectile.fast_forward(fast_forward)
		created.append(projectile)
	if play_launch_sound and settings.launch_sound:
		Utilities.play_sound(settings.launch_sound, muzzle_transform.origin + Vector3.UP * 2.0, 0.1 * settings.launch_volume)
	return created


# Ported from the predecessor's shoot.gd::fire_weapon: a multi-shot weapon
# fires dead straight from several points on a small ring
# (projectile_spacing) rather than diverging, with a per-count start angle so
# each pattern sits symmetrically. Each shot is its own collision_handler
# instance, so each guided missile in a volley locks its own target.
func _volley_transforms(settings: WeaponSettings, muzzle: Transform3D) -> Array[Transform3D]:
	var count := maxi(settings.projectile_count, 1)
	var right := muzzle.basis.x.normalized()
	var up := muzzle.basis.y.normalized()
	var angle_step := 360.0 / count
	var start_angle: float = _VOLLEY_START_ANGLES[count - 1] if count - 1 < _VOLLEY_START_ANGLES.size() else 0
	var transforms: Array[Transform3D] = []
	for i in range(count):
		var angle := deg_to_rad(start_angle + i * angle_step)
		var offset := (right * cos(angle) + up * sin(angle)) * settings.projectile_spacing
		transforms.append(Transform3D(muzzle.basis, muzzle.origin + offset))
	return transforms


# Cosmetic only - explosion + bullet hole for one projectile impact, sent by
# collision_handler.gd::set_hit_scene on the server. Unreliable on its own
# channel: a dropped packet just means one missing spark, and it can never
# hold up gameplay-critical reliable traffic (spawns, damage, chat) queued
# behind it. Lives here on the persistent match node, not the projectile, so
# it still plays if the projectile's despawn wins the race to this peer.
# Server only. The one way to play it: to every peer whose match scene exists (see _ready_peers). A plain .rpc() also
# reaches peers still loading, which have no Match node and log "Node not found: Match" for every impact.
func send_impact_fx(settings_path: String, color: Color, impact_transform: Transform3D, show_hit: bool, show_hole: bool, hole_point: Vector3, hole_normal: Vector3, show_crit: bool = false) -> void:
	for peer_id in _ready_peers.keys():
		_play_impact_fx.rpc_id(peer_id, settings_path, color, impact_transform, show_hit, show_hole, hole_point, hole_normal, show_crit)


@rpc("authority", "call_local", "unreliable", 1)
func _play_impact_fx(settings_path: String, color: Color, impact_transform: Transform3D, show_hit: bool, show_hole: bool, hole_point: Vector3, hole_normal: Vector3, show_crit: bool = false) -> void:
	if settings_path.is_empty():
		return
	var settings: WeaponSettings = load(settings_path)
	if settings == null:
		return
	if show_hit:
		if settings.hit_sound:
			Utilities.play_sound(settings.hit_sound, impact_transform.origin, 0.1)
		if settings.explosion_prefab:
			var explosion_instance := settings.explosion_prefab.instantiate()
			add_child(explosion_instance)
			explosion_instance.transform = impact_transform
			Utilities.apply_projectile_color_recursive(explosion_instance, color)
	if show_crit and settings.crit_sound:
		Utilities.play_sound(settings.crit_sound, impact_transform.origin, 10.0)
	if show_hole and settings.bullet_hole_prefab:
		var bullet_hole_instance := settings.bullet_hole_prefab.instantiate()
		add_child(bullet_hole_instance)
		var offset_position := hole_point + hole_normal * 0.01
		bullet_hole_instance.global_transform.origin = offset_position
		if not hole_normal.is_zero_approx():
			var normal := hole_normal.normalized()
			var up_vector := Vector3.UP
			if normal.dot(up_vector) > 0.999:
				up_vector = Vector3.RIGHT
			up_vector = up_vector.rotated(normal, randf() * TAU)
			if not up_vector.cross(normal).is_zero_approx():
				bullet_hole_instance.look_at_from_position(offset_position, offset_position + normal, up_vector)


# Called exactly once, the first time YOUR craft spawns. It never needs to
# run again on respawn - the craft node itself is never destroyed (see
# respawn_at() in health_node.gd), so the camera just stays exactly where
# it's always been, riding along with the barrel via normal scene-tree
# parenting for the whole match.
func _attach_local_camera(craft: Node) -> void:
	var barrel = craft.get_node("Turret/Barrel")
	if local_camera.get_parent():
		local_camera.get_parent().remove_child(local_camera)
	barrel.add_child(local_camera)
	_apply_own_view()


# --- Views --------------------------------------------------------------------------------------------------------
# toggle_view (V) switches first / third person. Your own craft: the camera rides the barrel either way, in third
# person further back and up, looking at a point down the barrel so the middle of the screen is still where it fires;
# your hull (on SELF_RENDER_LAYER, see movement.gd::_hide_own_body) is shown only then.
#
# Spectating: the host can host with no craft (NetworkManager.spectating) and watch. Third person (the start) follows
# one craft from behind and above; first person rides its barrel, with its hull moved onto SELF_RENDER_LAYER so it
# isn't in the way. Left / Right switch craft, Esc leaves straight away (there is no craft to land).

const THIRD_PERSON_OFFSET := Vector3(0.0, 2.0, 6.5) # behind and above the barrel, in the barrel's own space
const THIRD_PERSON_AIM := 40.0 # looks at the point this far down the barrel
const SPECTATE_BACK := 7.0 # m behind the watched craft
const SPECTATE_UP := 3.0 # m above it
const SPECTATE_FOLLOW := 4.0 # how quickly the camera catches up (per second)
const SPECTATE_SNAP := 30.0 # further than this away (a respawn, a switch): jump there instead
const SPECTATE_AUTO_SECONDS := 30.0 # spectate_auto: moves to a random other craft this often ...
const SPECTATE_AWAY_FROM_BASE := 20.0 # ... one at least this far (m) from its own base pads, if there is one
const ZOOM_STEP := 1.15 # third person: each wheel notch moves the camera this much nearer / further
const ZOOM_RANGE := Vector2(0.35, 2.5) # times the usual distance

var _third_person := false
var _zoom := 1.0 # third person distance, times the usual (mouse wheel)
var _auto_left := -1.0 # spectating: seconds to the next automatic switch; < 0 = off
var _watched: Node3D = null
var _spectate_label: Label = null # also the "spectating" flag here: null = playing
var _hidden_layers := {} # MeshInstance3D -> its layers, for the craft watched in first person


# Everything but the 20 render layers' SELF_RENDER_LAYER, unless your own hull should show.
func _cull_mask(show_self: bool) -> int:
	var self_bit := 1 << (SELF_RENDER_LAYER - 1)
	return ((1 << 20) - 1) & ~(0 if show_self else self_bit)


func _toggle_view() -> void:
	_third_person = not _third_person
	if _spectate_label:
		_spectate_view()
	elif is_instance_valid(_my_craft):
		_apply_own_view()


# The wheel in third person: -1 nearer, +1 further.
func _zoom_view(step: int) -> void:
	_zoom = clampf(_zoom * pow(ZOOM_STEP, step), ZOOM_RANGE.x, ZOOM_RANGE.y)
	if not _spectate_label and is_instance_valid(_my_craft):
		_apply_own_view()


func _apply_own_view() -> void:
	local_camera.cull_mask = _cull_mask(_third_person)
	local_camera.transform = Transform3D(Basis(), THIRD_PERSON_OFFSET * _zoom).looking_at(Vector3(0.0, 0.0, -THIRD_PERSON_AIM), Vector3.UP) if _third_person else Transform3D.IDENTITY


func _start_spectating() -> void:
	loading_screen.hide()
	_third_person = true
	var layer := CanvasLayer.new()
	layer.layer = 90
	add_child(layer)
	_spectate_label = Label.new()
	_spectate_label.add_theme_font_size_override("font_size", 22)
	_spectate_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_spectate_label.add_theme_constant_override("outline_size", 8)
	_spectate_label.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_spectate_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_spectate_label.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_spectate_label.position.y -= 40
	layer.add_child(_spectate_label)
	_spectate_label.text = "Waiting for crafts..."


# The crafts there are to watch, in a fixed order (by node name).
func _watchable() -> Array:
	var crafts := craft_container.get_children().filter(func(c): return c is Node3D and not c.is_queued_for_deletion())
	crafts.sort_custom(func(a, b): return str(a.name) < str(b.name))
	return crafts


# Steps through the crafts in order, wrapping round (Left / Right).
func _watch_next(step: int) -> void:
	var crafts := _watchable()
	var at := crafts.find(_watched)
	_watch(null if crafts.is_empty() else crafts[0 if at < 0 else posmod(at + step, crafts.size())])


# The automatic switch: a random other craft at least SPECTATE_AWAY_FROM_BASE from its own team's pads (out in the
# action, not waiting to spawn or stuck at home); if none is, any other craft.
func _watch_random() -> void:
	var others := _watchable().filter(func(c): return c != _watched)
	if others.is_empty():
		_watch(_watched)
		return
	var away := others.filter(func(c): return _distance_from_base(c) >= SPECTATE_AWAY_FROM_BASE)
	_watch((away if not away.is_empty() else others).pick_random())


func _distance_from_base(craft: Node3D) -> float:
	var movement := craft.get_node_or_null("movement_node")
	var nearest := INF
	for pad in _spawn_points_by_team.get(movement.team if movement else "", []):
		if pad is Node3D:
			nearest = minf(nearest, craft.global_position.distance_to(_pad_center(pad)))
	return nearest


func _watch(craft: Node3D) -> void:
	_watched = craft
	if _auto_left >= 0.0:
		_auto_left = SPECTATE_AUTO_SECONDS # a full turn for whoever is next, picked by hand or not
	_spectate_view()
	if _watched == null:
		_spectate_label.text = "Waiting for crafts..."
		return
	var owner_id: int = _watched.get_meta(&"owner_id", 0)
	var shown: String = NetworkManager.lobby_names.get(owner_id, "")
	if shown.is_empty():
		shown = _peer_names.get(owner_id, "Craft")
	_spectate_label.text = "Watching %s   -   Left / Right to switch   -   %s auto switch: %s   -   %s for first / third person   -   Esc to leave" % [
		shown, Keybinds.key_text("spectate_auto"), "ON" if _auto_left >= 0.0 else "off", Keybinds.key_text("toggle_view")]


# Puts the camera where the spectator view wants it for _watched: on its barrel (first person) or free (third).
func _spectate_view() -> void:
	for mesh in _hidden_layers:
		if is_instance_valid(mesh):
			mesh.layers = _hidden_layers[mesh]
	_hidden_layers.clear()
	var barrel: Node3D = _watched.get_node_or_null("Turret/Barrel") if _watched else null
	if _third_person or barrel == null:
		var at := local_camera.global_transform
		_mount_camera(self)
		local_camera.global_transform = at
		return
	for mesh in _watched.find_children("*", "MeshInstance3D", true, false):
		_hidden_layers[mesh] = mesh.layers
		mesh.layers = 1 << (SELF_RENDER_LAYER - 1)
	_mount_camera(barrel)
	local_camera.transform = Transform3D.IDENTITY


func _mount_camera(parent: Node) -> void:
	if local_camera.get_parent() == parent:
		return
	if local_camera.get_parent():
		local_camera.get_parent().remove_child(local_camera)
	parent.add_child(local_camera)


func _follow_watched(delta: float) -> void:
	if not is_instance_valid(_watched) or _watched.is_queued_for_deletion():
		_mount_camera(self) # off a barrel that is about to go
		_watched = null
		_watch_next(1)
		if _watched == null:
			return
	if _auto_left >= 0.0:
		_auto_left -= delta
		if _auto_left <= 0.0:
			_auto_left = SPECTATE_AUTO_SECONDS # before the switch: just under 0 here would read as "off" to it
			_watch_random()
			if _watched == null:
				return
	if not _third_person:
		return
	var forward := -_watched.global_basis.z
	forward.y = 0.0
	forward = forward.normalized() if forward.length_squared() > 0.0001 else Vector3.FORWARD
	var target := _watched.global_position + (Vector3.UP * SPECTATE_UP - forward * SPECTATE_BACK) * _zoom
	if local_camera.global_position.distance_to(target) > SPECTATE_SNAP:
		local_camera.global_position = target
	else:
		local_camera.global_position = local_camera.global_position.lerp(target, minf(1.0, SPECTATE_FOLLOW * delta))
	local_camera.look_at(_watched.global_position + Vector3.UP, Vector3.UP)


# --- Bots ---------------------------------------------------------------------------------------------------------
# Server only. Bots join like players (NetworkManager.add_bot): the same number on every team this map has a base
# for, each in a random one of the crafts this game allows, and drive themselves (see _spawn_craft and bot_brain.gd).

const BOT_NAMES := ["Arch", "Debian", "Fedora", "Gentoo", "Mint", "Ubuntu", "Slackware", "Manjaro", "Alpine", "NixOS", "Kali", "Void", "openSUSE", "Rocky", "Pop!_OS", "Zorin", "Solus", "Mageia", "CentOS", "Tails", "Puppy", "Qubes", "Knoppix", "Raspbian"]


func _add_bots(per_team: int) -> void:
	if per_team <= 0:
		return
	_bake_bot_navigation()
	var crafts := NetworkManager.allowed_crafts()
	var names := BOT_NAMES.duplicate()
	names.shuffle()
	var made := 0
	for team in _bot_teams():
		for i in per_team:
			var def: CraftDef = crafts.pick_random()
			var bot_name := "BOT %s" % names[made % names.size()]
			if made >= names.size():
				@warning_ignore("integer_division")
				bot_name += " %d" % (made / names.size() + 1)
			# The name goes out with the bot's team, so the team-select screen can list it.
			var bot_id := NetworkManager.add_bot(team, def.id, bot_name)
			made += 1
			_peer_names[bot_id] = bot_name
			_announce("%s has entered the arena." % _colored_name(bot_id, bot_name))
	_push_roster()


# A navigation mesh of where a craft can drive, built from the map's collision, so bots can plan a route (see
# bot_brain.gd::_next_waypoint). Built in the background; until it is ready, and on a map it can't be built for, bots
# steer by feel alone.
func _bake_bot_navigation() -> void:
	if _map_root == null:
		return
	var nav := NavigationMesh.new()
	nav.geometry_parsed_geometry_type = NavigationMesh.PARSED_GEOMETRY_STATIC_COLLIDERS
	nav.geometry_collision_mask = 1 << (Utilities.GROUP_LAYER_SCOPE["world"]["layer"] - 1)
	nav.cell_size = 0.15
	nav.cell_height = 0.1
	# Keeps routes this far from an edge: a little under half the craft's width, so 1 m wide ramps and planks stay in.
	nav.agent_radius = 0.3
	nav.agent_height = 1.0
	nav.agent_max_climb = 0.3
	nav.agent_max_slope = 60.0
	var source := NavigationMeshSourceGeometryData3D.new()
	NavigationServer3D.parse_source_geometry_data(nav, source, _map_root)
	var nav_map := get_viewport().find_world_3d().navigation_map
	NavigationServer3D.map_set_cell_size(nav_map, nav.cell_size)
	NavigationServer3D.map_set_cell_height(nav_map, nav.cell_height)
	var region := NavigationRegion3D.new()
	region.name = "BotNavigation"
	_map_root.add_child(region)
	NavigationServer3D.bake_from_source_geometry_data_async(nav, source, func():
		if is_instance_valid(region):
			region.set_deferred("navigation_mesh", nav))


# The teams this map has a base for (all four if it has none, and players spawn at its fallback points).
func _bot_teams() -> Array[String]:
	var teams: Array[String] = []
	for team in NetworkManager.TEAM_NAMES:
		if not _spawn_points_by_team.get(team, []).is_empty():
			teams.append(team)
	if teams.is_empty():
		teams = NetworkManager.TEAM_NAMES.duplicate()
	return teams


func _spawn_craft(data: Dictionary) -> Node:
	var craft := CRAFT_SCENE.instantiate()
	craft.name = "Craft_%d" % data["peer_id"]
	# Who the craft belongs to, for scores, kill credit and names (Utilities.craft_owner_id). A player's craft is
	# also simulated by that player; a bot's by the host.
	var owner_id: int = data["peer_id"]
	var is_bot := NetworkManager.is_bot_id(owner_id)
	craft.set_meta(&"owner_id", owner_id)
	# radar_controller.gd finds other crafts the same generic group-based way
	# it finds anything else in its target_defs table.
	craft.add_to_group("Craft")
	craft.get_node("movement_node").team = data["team"]
	var weapon_node = craft.get_node("weapon_node")
	weapon_node.team = data["team"]
	# Runs identically on every peer, same as the team assignments above -
	# purely local visuals/collider, no authority/RPC involved. The craft id
	# rides in the spawn data so every peer builds the same tank.
	CraftBuilder.build(craft, CraftCatalog.get_def(data.get("craft", CraftCatalog.DEFAULT_ID)), data["team"])
	# craft.tscn bakes in the full weapon catalog - filter it down to this
	# match's ruleset here so it's identical on every peer (this function runs
	# locally on all of them, same as team above). Empty means unrestricted -
	# see the comment on NetworkManager.allowed_weapon_paths for why. This is
	# also the anti-cheat boundary: request_fire()'s existing weapon_index
	# bounds check already validates against the SERVER's own filtered copy of
	# this same array, so a disallowed weapon can't be fired by index even if
	# a modified client never actually filters its own local list.
	if not NetworkManager.allowed_weapon_paths.is_empty():
		weapon_node.weapon_settings = weapon_node.weapon_settings.filter(
			func(w: WeaponSettings): return NetworkManager.allowed_weapon_paths.has(w.resource_path)
		)
	if not NetworkManager.allowed_mine_paths.is_empty():
		weapon_node.mine_settings = weapon_node.mine_settings.filter(
			func(mine: MineSettings): return NetworkManager.allowed_mine_paths.has(mine.resource_path)
		)
	craft.set_multiplayer_authority(1 if is_bot else owner_id)
	# set_multiplayer_authority() above is recursive by default, so it just
	# silently reassigned health_node's authority to the owning client too.
	# health_node's _broadcast_destroyed/respawn_at RPCs are deliberately
	# @rpc("authority", ...) so ONLY the server can ever push HP or a
	# respawn transform (see the comments on those functions) - but Godot's
	# "authority" RPC mode is enforced against the target node's OWN
	# multiplayer authority, not its owner craft's. With health_node's
	# authority wrongly set to the client, the server's calls to those RPCs
	# were rejected on every remote peer (only running locally on the
	# server via call_local), while the client's own MultiplayerSynchronizer
	# kept broadcasting its stale, never-corrected transform right back out
	# to everyone - which is what made a destroyed client appear to "respawn"
	# exactly where it died instead of at the spawn point. Re-pin it to the
	# server explicitly so those RPCs actually replicate.
	craft.get_node("health_node").set_multiplayer_authority(1)
	# Godot refuses to send an RPC on a synchronizer-tracked node to a peer
	# that synchronizer isn't visible to - and that check runs on the SENDING
	# peer, against its own local copy. health_node's request_fall_damage is
	# client -> server, so every peer's copy has to count the server as a
	# viewer, or the call never leaves the client ("Attempt to call an RPC to
	# a peer that cannot see this node") - client fall damage never worked.
	craft.get_node("health_node/MultiplayerSynchronizer").set_visibility_for(1, true)
	# power_node needs the same fix, for the same reason: request_fire() below
	# has to trust its power total enough to gate whether a shot is even allowed
	# to fire, so the server has to be the one computing/holding it, not the
	# owning client - see power_node.gd's own _process gating.
	craft.get_node("power_node").set_multiplayer_authority(1)
	if is_bot:
		# The HUD (and the chat, radar and reticle inside it) only runs on the peer it belongs to - see
		# hud_controller.gd. Nobody sits in a bot, so it belongs to no real peer and stays off everywhere,
		# the host included, even though the host simulates the craft.
		craft.get_node("Hud_InGame").set_multiplayer_authority(owner_id)
		if multiplayer.is_server():
			var brain := BotBrain.new()
			brain.name = "BotBrain"
			craft.add_child(brain)
			craft.get_node("movement_node").brain = brain
	# Spawn gate. Godot decides who receives a spawn from the synchronizers
	# rooted at the spawned node, but on the server it skips any it isn't the
	# authority of - and the root synchronizer belongs to the owning client.
	# With nothing left to check, every client-owned craft counted as visible
	# to every connected peer and was spawned on them the moment its owner
	# picked a team, even on a peer still on team select or loading the map.
	# If that landed before Match/CraftSpawner existed there, the path cache
	# failed ("ID 2 not found in cache of peer 1") and that peer never saw a
	# tank again. This server-owned, property-less synchronizer is only made
	# visible in _grant_visibility, so spawns now wait for _notify_ready.
	# Added after set_multiplayer_authority above, which is recursive.
	var spawn_gate := MultiplayerSynchronizer.new()
	spawn_gate.name = "SpawnGate"
	spawn_gate.public_visibility = false
	spawn_gate.replication_config = SceneReplicationConfig.new()
	spawn_gate.set_multiplayer_authority(1)
	craft.add_child(spawn_gate)
	craft.transform = Transform3D(data["basis"], data["position"])
	# A craft's spawn instruction travels over the fast game connection and
	# can arrive (and materialize this node) before this peer's own slow
	# HTTP map download has finished - gravity would then pull it through a
	# floor that doesn't exist locally yet. Freeze it until _load_map() is
	# actually done here.
	if not _map_ready:
		craft.freeze = true
		_pending_unfreeze.append(craft)
	# This runs locally on every peer - both when the server spawns a craft
	# for itself, and when a client receives the replicated spawn for its
	# own craft. Either way, once YOUR craft exists you can actually see
	# something, so that's the right moment to drop the loading screen -
	# not just "the map finished loading", which for a joining client can
	# happen well before their own craft has replicated in.
	if data["peer_id"] == multiplayer.get_unique_id():
		loading_screen.hide()
		_attach_local_camera(craft)
		_my_craft = craft
	# The signal only actually fires on the server's own execution of
	# destroy_self() (it's guarded there), so connecting here unconditionally
	# on every peer is harmless - it simply never fires on client copies.
	craft.get_node("health_node").craft_defeated.connect(_on_craft_defeated)
	return craft


# Server-only. Scores are [takedowns, wrecks, bounty, score]; shorter
# entries are padded.
func _score_of(peer_id: int) -> Array:
	var score: Array = _peer_scores.get(peer_id, [0, 0, 0, 0])
	while score.size() < 4:
		score.append(0)
	return score


# Server-only. Every defeat is a wreck for the victim and resets their
# bounty; a takedown goes to the credited attacker if they're still here and
# on another team, and pays them the victim's bounty plus a kill bonus, times
# the juggle multiplier (their hits on the victim while it was in the air,
# air_juggle.gd). Returns the bounty collected (0 if none).
func _record_defeat(peer_id: int, attacker_id: int, multiplier: int = 1) -> int:
	var victim_score := _score_of(peer_id)
	victim_score[1] += 1
	_peer_scores[peer_id] = victim_score
	var collected := 0
	var teams := NetworkManager.peer_teams
	if attacker_id != 0 and teams.has(attacker_id) and teams.get(attacker_id) != teams.get(peer_id):
		var attacker_score := _score_of(attacker_id)
		attacker_score[0] += 1
		collected = (int(_peer_bounty.get(peer_id, BOUNTY_START)) + BOUNTY_KILL_BONUS) * multiplier
		_peer_scores[attacker_id] = attacker_score
		# The victim's bounty (plus the bonus) joins the killer's own.
		_peer_bounty[attacker_id] = _peer_bounty.get(attacker_id, BOUNTY_START) + collected
		_add_score(attacker_id, collected)
		_sync_bounty(attacker_id)
	_peer_bounty[peer_id] = BOUNTY_START
	_sync_bounty(peer_id)
	_push_roster()
	return collected


# Server-only. The slow burn: everyone who is alive gets a little more
# valuable every second.
func _tick_bounty(delta: float) -> void:
	for peer_id in _spawned_peers.keys():
		var craft = craft_container.get_node_or_null("Craft_%d" % peer_id)
		if is_instance_valid(craft) and craft.visible:
			_peer_bounty[peer_id] = _peer_bounty.get(peer_id, BOUNTY_START) + BOUNTY_PER_SECOND * delta


# Server-only. Tells just the owner what their bounty is right now.
func _sync_bounty(peer_id: int) -> void:
	if _ready_peers.has(peer_id):
		_receive_bounty.rpc_id(peer_id, float(_peer_bounty.get(peer_id, BOUNTY_START)))


@rpc("authority", "call_local", "reliable")
func _receive_bounty(value: float) -> void:
	_my_bounty_base = value
	_my_bounty_msec = Time.get_ticks_msec()


# HUD read: the last synced bounty plus the slow burn since, while alive.
func get_my_bounty() -> float:
	if _my_craft == null or not _my_craft.visible:
		return _my_bounty_base
	return _my_bounty_base + BOUNTY_PER_SECOND * (Time.get_ticks_msec() - _my_bounty_msec) / 1000.0


func _add_bounty(peer_id: int, amount: int, reason: String) -> void:
	if not _peer_names.has(peer_id):
		return
	_peer_bounty[peer_id] = _peer_bounty.get(peer_id, BOUNTY_START) + amount
	_add_score(peer_id, amount)
	_sync_bounty(peer_id)
	_push_roster()
	_say_to(peer_id, "[color=yellow]Bounty +%d: %s[/color]" % [amount, reason])


# Server-only. Callers push the roster afterwards (it rides in _peer_scores[3]).
func _add_score(peer_id: int, credits: float) -> void:
	_peer_score_points[peer_id] = _peer_score_points.get(peer_id, 0.0) + credits * SCORE_PER_CREDIT


# Server-only. A chat line for one player only.
func _say_to(peer_id: int, line: String) -> void:
	if _ready_peers.has(peer_id):
		_broadcast_chat_message.rpc_id(peer_id, line)


# Server only: a base gun or sentry that has just been shot down leaves loot, the
# same roll a destroyed craft gets (nobody is barred from picking it up). Their
# respawn delay (NetworkManager.base_gun_respawn_seconds) is what keeps this
# from being farmed.
func drop_loot_for_structure(drop_at: Vector3) -> void:
	loot.drop_at(drop_at)


# Server-only, called by base_gun.gd when a gun is shot down.
func on_gun_destroyed(attacker_id: int) -> void:
	if attacker_id != 0:
		_add_bounty(attacker_id, BOUNTY_GUN_DESTROYED, "base gun destroyed")


# Server-only, when a capture flight finishes. previous_color is what the
# recon was before this capture.
func _on_recon_captured(requester_id: int, previous_color: int) -> void:
	if not _peer_names.has(requester_id):
		return
	credit_stat(requester_id, "counter", "captures", 1)
	var who := _colored_name(requester_id, _peer_names[requester_id])
	if previous_color == ReconStation.StationColor.NONE:
		_announce("%s captured a neutral recon station" % who)
		_add_bounty(requester_id, BOUNTY_RECON_NEUTRAL, "recon captured")
	else:
		var color := ReconStation.render_color_for_station(previous_color)
		var from_team := "[color=#%s]%s[/color]" % [color.to_html(false), ReconStation.team_for_color(previous_color).trim_prefix("team_").capitalize()]
		_announce("%s captured a recon station from the %s team" % [who, from_team])
		_add_bounty(requester_id, BOUNTY_RECON_ENEMY, "enemy recon captured")


# Server-only. Kill feed line in chat, e.g. "KillGorack kiboshed Webmaster".
func _announce_defeat(peer_id: int, attacker_id: int, cause: int) -> void:
	var victim := _colored_name(peer_id, _peer_names.get(peer_id, "Player %d" % peer_id))
	var has_killer := attacker_id != 0 and _peer_names.has(attacker_id)
	var killer := _colored_name(attacker_id, _peer_names[attacker_id]) if has_killer else ""
	var line: String
	match cause:
		HealthNode.DeathCause.MINE:
			if has_killer:
				line = DEFEAT_MINE.pick_random() % [killer, victim]
			else:
				line = "%s %s" % [victim, DEFEAT_STEPPED.pick_random()]
		HealthNode.DeathCause.BASE_GUN:
			line = "%s %s" % [victim, DEFEAT_BASE_GUN.pick_random()]
		HealthNode.DeathCause.FALL, HealthNode.DeathCause.VOID:
			if has_killer:
				line = DEFEAT_SHOVED.pick_random() % [killer, victim]
			elif cause == HealthNode.DeathCause.FALL:
				line = "%s %s" % [victim, DEFEAT_FALL.pick_random()]
			else:
				line = "%s %s" % [victim, DEFEAT_VOID.pick_random()]
		_:
			if has_killer:
				line = "%s was %s by %s" % [victim, DEFEAT_VERBS.pick_random(), killer]
			else:
				line = "%s %s" % [victim, DEFEAT_SELF.pick_random()]
	_announce(line)


func _tint_emissive(mesh_instance: MeshInstance3D, color: Color) -> void:
	var mat := mesh_instance.material_override
	if not (mat is StandardMaterial3D):
		return
	mat = mat.duplicate()
	mat.albedo_color = color
	mat.emission = color
	mesh_instance.material_override = mat


func _on_craft_defeated(peer_id: int, attacker_id: int, cause: int) -> void:
	if not multiplayer.is_server():
		return
	_announce_defeat(peer_id, attacker_id, cause)
	# Read now: the health_node clears its air hits once this signal returns.
	var victim = craft_container.get_node_or_null("Craft_%d" % peer_id)
	var multiplier: int = victim.get_node("health_node").juggle_multiplier(attacker_id) if is_instance_valid(victim) and attacker_id != 0 else 1
	var collected := _record_defeat(peer_id, attacker_id, multiplier)
	if collected > 0:
		var juggle := " [color=orange]Juggled x%d![/color]" % multiplier if multiplier > 1 else ""
		# Second line of the kill feed, indented under the defeat line (which already names the killer).
		_announce("\u00A0\u00A0[color=yellow]- Bounty collected: %d[/color]%s" % [collected, juggle])
	if is_instance_valid(victim):
		loot.drop_at(victim.global_position, peer_id)
	await get_tree().create_timer(RESPAWN_DELAY).timeout
	if not NetworkManager.peer_teams.has(peer_id):
		return # player left during the respawn delay
	var craft = craft_container.get_node_or_null("Craft_%d" % peer_id)
	if not is_instance_valid(craft):
		return
	var spawn_transform := _pick_spawn_transform(NetworkManager.peer_teams[peer_id])
	spawn_transform.origin.y += _spawn_lift_for_peer(peer_id)
	craft.get_node("health_node").respawn_at.rpc(spawn_transform.origin, spawn_transform.basis)
	_sync_bounty(peer_id)
