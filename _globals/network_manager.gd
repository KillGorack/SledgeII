extends Node

signal player_registered(peer_id: int, team: String)
signal player_unregistered(peer_id: int)
# peer_names changed - see match.gd::_sync_roster. Emitted from match.gd, not in this class, hence the
# annotation: Godot only looks for emits in the file that declares a signal.
@warning_ignore("unused_signal")
signal roster_changed
# The host's ruleset (which crafts are allowed, ...) has just arrived or been set: pickers should rebuild.
signal ruleset_received
signal host_started(address: String)
signal host_failed(reason: String)
# Hosting itself still succeeds when this fires - port_forwarding just
# couldn't open the port automatically (UPnP unsupported/disabled on the
# router, or no real public IP at all behind CGNAT), so the UI can tell the
# host to forward the port by hand instead of leaving them wondering why
# nobody outside their LAN can join.
signal port_forward_failed(reason: String)
signal join_failed(reason: String)
signal games_listed(games: Array)
signal api_error(message: String)
# Sent back to just the peer whose request_team() got turned down (e.g. team
# already at MAX_PLAYERS_PER_TEAM) - player_registered never fires for them,
# so the UI needs its own signal to know to let the player pick again instead
# of just silently not proceeding.
signal team_request_rejected(reason: String)
# Which teams the host's map has a base for has just arrived (see map_teams): team pickers should rebuild.
signal map_teams_received
# "Universe juice" - a team-wide resource (not per-player) that gates how
# fast a team can churn through recon captures. Generated/spent server-side
# in match.gd (the actual mechanic), broadcast here purely so any HUD element
# can read "my team's current juice" the same way it already reads
# peer_teams - this isn't tied to any one craft, so it doesn't belong on a
# per-craft MultiplayerSynchronizer the way power/health are.
signal team_juice_changed(team: String, amount: float)

const API_URL := "https://www.killgorack.com/PX4/api.php"
const DEFAULT_PORT := 7777
const HEARTBEAT_INTERVAL := 15.0

# The 4 real team identities, matching ReconStation.StationColor's vocabulary
# (see recon_station.gd::color_for_team) - a future 2-team variant would just
# restrict a match to two of these four rather than needing separate names.
const TEAM_NAMES: Array[String] = ["team_red", "team_green", "team_blue", "team_gray"]
# Base pads are ~7x7 - capped low for now purely so there's room to spawn
# without stacking players on top of each other, not a balance number.
const MAX_PLAYERS_PER_TEAM := 5
# Bots (computer-driven crafts, see Crafts/_scripts/bot_brain.gd) take part in the match like players and use this
# reserved range of ids in peer_teams, peer_crafts, names and scores. Real peers get random ids from ENet, which could
# in theory land up here, but the chance is about one in three million per player.
const BOT_ID_BASE := 2147483000
# The bot count a host can pick: up to BOTS_PER_TEAM_USUAL, or MAX_BOTS_PER_TEAM on a 10vs10 arena (index.gd).
const BOTS_PER_TEAM_USUAL := 5
const MAX_BOTS_PER_TEAM := 10

# The teams the host's map has a base for, set once its map has loaded (match.gd -> set_map_teams). Empty = not known
# yet, or a map with no bases at all (everyone plays from its fallback spawn points) - every team is open then.
var map_teams: Array[String] = []

var peer: ENetMultiplayerPeer
# Non-null only while a port_forwarding host is up - holds the mapping open
# to delete on stop_hosting(), see _try_forward_port/stop_hosting.
var _upnp: UPNP
var _upnp_port: int = -1
var is_host: bool = false
var peer_teams: Dictionary = {}
# The host is only watching: no team, no craft (host_game with no team; see match.gd's spectating section).
var spectating := false
# peer_id -> CraftDef id, written alongside peer_teams (same request/assign path).
var peer_crafts: Dictionary = {}
# peer_id -> display name, written alongside peer_teams (same assign path), so the team-select screen can list who is
# on each team - players and bots - before any match scene exists. match.gd's peer_names is the in-match copy.
var lobby_names: Dictionary = {}
const MAX_NAME_LENGTH := 24
# What this machine picked in the UI (create-game / team-select) - sent with
# request_team() and used for the host's own craft in host_game().
var local_craft_id: StringName = CraftCatalog.DEFAULT_ID
# peer_id -> username for everyone in the match, pushed by the server
# (match.gd::_sync_roster). Read by the F4 player list.
var peer_names: Dictionary = {}
# peer_id -> [takedowns, wrecks], same source as peer_names.
var peer_scores: Dictionary = {}
var team_juice: Dictionary = {}
var current_map_file_id: int = -1
# Display name only (the HUD's arena label) - the lobby lists a hosted game
# under its map's title, so both host and joiner already have it in hand.
var current_map_title: String = ""
# Every map .pck exports under the same virtual path (res://secret_level.tscn),
# so "does that path already resolve" can't tell two different maps apart -
# this is the actual bookkeeping for which map_file_id is currently mounted.
var mounted_map_file_id: int = -1

# The host's per-match ruleset. Empty allowed_weapon_paths means unrestricted
# (every weapon allowed) rather than "nothing allowed" - that's what a plain
# new/untouched game (or a client that briefly hasn't received the ruleset
# yet) should default to, not an accidentally weaponless craft. Peer-to-peer
# only, not part of the public lobby listing - see _assign_ruleset below and
# match.gd's use of these two fields.
var allowed_weapon_paths: Array[String] = []
var day_night_enabled: bool = true
# Server-only: seconds a shot-down base gun stays gone. Set by the host UI.
# How long a shot-down base gun stays gone. A game rule, not a per-match setting.
const BASE_GUN_RESPAWN_SECONDS := 30.0
var base_gun_respawn_seconds: float = BASE_GUN_RESPAWN_SECONDS
# Host rule, whether mines can be laid at all (clients get it via _assign_ruleset).
var mines_enabled: bool = true
# Host rule: rockets (the R key, movement.gd). Off = no rocket lift for anyone; flipping a craft over is separate and always works.
var rockets_enabled: bool = true
# Host rule: whether recons can be captured (capture_recon, match.gd). Off = they
# stay as the map left them; healing and resupply at them still work.
var recon_capture_enabled: bool = true
# MineSettings paths the host allows (see allowed_weapon_paths); empty = all.
var allowed_mine_paths: Array[String] = []
# Built-in specials the host ticked (SpecialCatalog ids). Unlike the two lists
# above, empty means none: these are extras, off unless asked for.
var allowed_specials: Array[StringName] = []
# Crafts the host allows for this match (CraftCatalog ids), fixed when the game is created. Empty = all of them.
var allowed_craft_ids: Array[StringName] = []
# Host only: how many bots each team gets when the match starts (the host's "Bots" setting; 0 = none).
var bots_per_team: int = 0
# Host only: the "Bot skill" setting, an index into BotBrain.SKILLS (0 Easy, 1 Normal, 2 Hard).
var bot_skill: int = 1
# Host only: the "Drops" setting, an index into LootManager.LOOT_LEVELS (0 None, 1 Normal ... 4 Absolute madness).
var loot_level: int = LootManager.DEFAULT_LEVEL
# Host only: which loot items may drop (their resource paths, from the host screen's Drops tab), or null for
# every item (builder/test games). Read by LootManager when it rolls a drop; nothing about it is sent to clients.
var allowed_loot = null
# The host's Shields / Armor rules. Off = that pool doesn't exist on any craft (its max is 0 - see health_node.gd).
# Every peer needs them (HUD rings, the shield skin), so they travel in the ruleset like rockets do.
var shields_enabled: bool = true
var armor_enabled: bool = true

# Site stats (usr.game_score / game_vanquishes / game_falls, gameAPI addUserStats).
# Each player posts only their OWN gains - only their client has their session
# key - and only what changed, never totals, so a lost post or a second session
# can't wipe anything. Amounts are [score, vanquishes, falls], read off this
# player's own peer_scores entry (match.gd). _stats_seen is this match's totals
# already counted; _stats_unsent is earned but not yet accepted by the site, and
# outlives the match until a post succeeds. The site levels the player up itself.
const STATS_UPLOAD_SECONDS := 60.0
# The site drops posts closer together than 30s; retry just after that.
const STATS_RETRY_SECONDS := 31.0
# Per-post ceilings, matching gameAPI's; anything over waits for the next post.
const STATS_POST_CAPS := [100000, 50, 50]
var _stats_seen: Array = [0, 0, 0]
var _stats_unsent: Array = [0, 0, 0]
var _stats_in_flight: bool = false
# Weapon accuracy, posted alongside the above: weapon_name -> [fired, hit].
# One "fired" per trigger pull and at most one "hit" per pull (match.gd::
# note_weapon_hit), so hit/fired is a plain accuracy ratio. Misses are
# fired - hit; the site never stores them.
# Mines ride the same shape under "mines": laid / caught (a detonation that
# reached an enemy, once per mine). Keyed by the addUserStats field name.
var _shots_unsent: Dictionary = {"weapons": {}, "mines": {}}
const WEAPON_POST_CAP := 5000
# Plain per-player counts (sledge_profile columns), e.g. "captures" - the site
# keeps an allow-list of names and a per-post cap for each.
var _counters_unsent: Dictionary = {}
const COUNTER_POST_CAP := 50

# Community level (Creative origin) the match builds from data instead of
# mounting a .pck - see match.gd::_load_map. Empty = a normal .pck map.
# creative_editing turns on the in-game builder (Creative/creative_editor.gd).
var creative_level: Dictionary = {}
var creative_editing: bool = false
# True only while actually building; false while driving/testing (B key), which
# is how an editing session starts.
var creative_building: bool = false
# CreativeStore record being edited ("" when playing someone else's level).
var creative_level_id: String = ""
# True for a local-only session (build/test): never registered with the lobby API.
var creative_session: bool = false


var _heartbeat_timer: Timer

# --- Shared match clock -----------------------------------------------------
# Every peer needs to agree on "what time is it on the server" so remote craft
# can be drawn from timestamped snapshots (movement.gd's interpolation buffer)
# instead of from whenever packets happen to arrive. Clients ping the server
# once a second (unreliable, own channel - a retransmitted reliable ping would
# report a bogus RTT) and keep the offset from the fastest recent round trip:
# the lowest-RTT sample is the one least distorted by queueing delay. The
# server's own clock IS the reference (offset 0).
const CLOCK_PING_INTERVAL := 1.0
const CLOCK_SAMPLE_WINDOW := 10
# Small corrections are only ever nudged this much per sample, so ordinary
# jitter can't make server_time() (and with it every remote craft) visibly
# jump. Big ones - a clearly better (faster) sample, or an error past
# CLOCK_SNAP_THRESHOLD - are applied at once: the very first samples are
# often taken while this peer is stalled loading the map, which makes their
# replies look a full load-time late and the estimate off by a second or
# more, far too much to slew out of 2ms at a time.
const CLOCK_MAX_SLEW := 0.002
const CLOCK_SNAP_THRESHOLD := 0.05
var _clock_offset: float = 0.0
# RTT of the sample _clock_offset currently comes from.
var _clock_offset_rtt: float = INF
var _clock_synced: bool = false
var _clock_samples: Array = [] # [rtt, offset] pairs, newest last
var _clock_ping_elapsed: float = 0.0
var round_trip_time: float = 0.0


# --- Version handshake ------------------------------------------------------
# Host and joiners must run the same build: the network messages change between
# versions (a mismatch used to just glitch or error with no explanation). Right after
# connecting, a joiner says hello with its version; the host answers OK (and only
# then sends the ruleset and roster) or tells it why not and disconnects it. A
# peer that never says hello - a build from before this existed - is dropped too.
# And a joiner whose host never answers (an old host) gives up with a message.
var game_version: String = str(ProjectSettings.get_setting("application/config/version", "0"))
var hello_timeout := 6.0
var _verified: Dictionary = {} # host side: peer ids that passed the check
var _host_confirmed := false # joiner side: the host said OK
# Shown by the menu the next time it opens (the failure can land while a match scene is up).
var menu_notice := ""


func _ready() -> void:
	multiplayer.connected_to_server.connect(_say_hello)
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_reset_clock)
	multiplayer.server_disconnected.connect(_reset_clock)
	var stats_timer := Timer.new()
	stats_timer.wait_time = STATS_UPLOAD_SECONDS
	stats_timer.autostart = true
	stats_timer.timeout.connect(_upload_stats)
	add_child(stats_timer)


# Moves whatever this player's match totals gained since last time into _stats_unsent.
func _absorb_stats() -> void:
	if not is_online():
		return
	var score: Array = peer_scores.get(multiplayer.get_unique_id(), [])
	if score.size() < 4:
		return
	var totals := [int(score[3]), int(score[0]), int(score[1])]
	for i in 3:
		_stats_unsent[i] += maxi(0, totals[i] - _stats_seen[i])
		_stats_seen[i] = totals[i]


# This player's own shots only (see match.gd) - never from a Creative session.
func note_weapon_shot(weapon_name: String, fired: int, hit: int) -> void:
	_note_shots("weapons", weapon_name, fired, hit)


# This player's own mines (see mine_manager.gd): laid, and caught an enemy.
func note_mine(mine_name: String, laid: int, caught: int) -> void:
	_note_shots("mines", mine_name, laid, caught)


# One of this player's plain counts, e.g. "captures" (see match.gd).
func note_counter(counter_name: String, amount: int = 1) -> void:
	if creative_session or counter_name.is_empty() or amount <= 0:
		return
	_counters_unsent[counter_name] = int(_counters_unsent.get(counter_name, 0)) + amount


func _note_shots(field: String, item_name: String, fired: int, hit: int) -> void:
	if creative_session or item_name.is_empty():
		return
	var counts: Array = _shots_unsent[field].get(item_name, [0, 0])
	_shots_unsent[field][item_name] = [counts[0] + fired, counts[1] + hit]


func _upload_stats() -> void:
	_absorb_stats()
	if _stats_in_flight or creative_session or not CreativeApi.logged_in():
		return
	var sending := [0, 0, 0]
	for i in 3:
		sending[i] = mini(_stats_unsent[i], STATS_POST_CAPS[i])
	# A hit can arrive after its shot was already posted, so one post may carry
	# more hits than shots - the site clamps hit <= fired on the running totals.
	var fields := {"score": sending[0], "vanquishes": sending[1], "falls": sending[2]}
	var shots_sending := {}
	for field in _shots_unsent:
		var batch := {}
		for item_name in _shots_unsent[field]:
			var counts: Array = _shots_unsent[field][item_name]
			var fired := mini(counts[0], WEAPON_POST_CAP)
			var hit := mini(counts[1], WEAPON_POST_CAP)
			if fired > 0 or hit > 0:
				batch[item_name] = [fired, hit]
		if not batch.is_empty():
			shots_sending[field] = batch
			fields[field] = JSON.stringify(batch)
	var counters_sending := {}
	for counter_name in _counters_unsent:
		var amount := mini(int(_counters_unsent[counter_name]), COUNTER_POST_CAP)
		if amount > 0:
			counters_sending[counter_name] = amount
	if not counters_sending.is_empty():
		fields["counters"] = JSON.stringify(counters_sending)
	if sending == [0, 0, 0] and shots_sending.is_empty() and counters_sending.is_empty():
		return
	_stats_in_flight = true
	var result := await CreativeApi.request(self, "addUserStats", fields)
	_stats_in_flight = false
	if result.ok:
		for i in 3:
			_stats_unsent[i] -= sending[i]
		for field in shots_sending:
			for item_name in shots_sending[field]:
				var counts: Array = _shots_unsent[field].get(item_name, [0, 0])
				var left := [counts[0] - shots_sending[field][item_name][0], counts[1] - shots_sending[field][item_name][1]]
				if left == [0, 0]:
					_shots_unsent[field].erase(item_name)
				else:
					_shots_unsent[field][item_name] = left
		for counter_name in counters_sending:
			var left := int(_counters_unsent.get(counter_name, 0)) - int(counters_sending[counter_name])
			if left <= 0:
				_counters_unsent.erase(counter_name)
			else:
				_counters_unsent[counter_name] = left
	elif result.body.get("status", "") == "too_soon":
		get_tree().create_timer(STATS_RETRY_SECONDS).timeout.connect(_upload_stats)


# True only while this peer is hosting a live match. multiplayer.is_server()
# errors on every call ("The multiplayer instance isn't currently active") when
# a peer object exists but isn't connected - mid-connect, or a client still
# sitting in the match after the host left - so the status check goes first.
# True while there is a connected multiplayer peer at all (server or client). multiplayer.get_unique_id()
# errors every call when a peer object exists but isn't connected, so per-frame code asks this first.
func is_online() -> bool:
	return multiplayer.has_multiplayer_peer() and multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED


func is_live_server() -> bool:
	if not multiplayer.has_multiplayer_peer():
		return false
	if multiplayer.multiplayer_peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return false
	return multiplayer.is_server()


func _process(delta: float) -> void:
	if not multiplayer.has_multiplayer_peer():
		return
	if multiplayer.multiplayer_peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return
	if multiplayer.is_server():
		return
	_clock_ping_elapsed += delta
	# Ping faster until the first estimate exists, so a fresh joiner is synced
	# well before their map finishes loading.
	var interval := CLOCK_PING_INTERVAL if _clock_synced else 0.1
	if _clock_ping_elapsed >= interval:
		_clock_ping_elapsed = 0.0
		_clock_ping.rpc_id(1, _local_time())


func _local_time() -> float:
	return Time.get_ticks_usec() / 1000000.0


# This peer's best estimate of the server's clock, in seconds. Exact on the
# server itself.
func server_time() -> float:
	return _local_time() + _clock_offset


func is_clock_synced() -> bool:
	return _clock_synced or is_live_server()


func _reset_clock() -> void:
	_clock_offset = 0.0
	_clock_offset_rtt = INF
	_clock_synced = false
	_clock_samples.clear()
	_clock_ping_elapsed = 0.0
	round_trip_time = 0.0


@rpc("any_peer", "call_remote", "unreliable", 4)
func _clock_ping(client_time: float) -> void:
	if not multiplayer.is_server():
		return
	_clock_pong.rpc_id(multiplayer.get_remote_sender_id(), client_time, _local_time())


@rpc("authority", "call_remote", "unreliable", 4)
func _clock_pong(client_time: float, server_clock: float) -> void:
	var now := _local_time()
	var rtt := now - client_time
	if rtt < 0.0:
		return
	# The server read its clock roughly half a round trip ago.
	var offset := server_clock + rtt * 0.5 - now
	_clock_samples.append([rtt, offset])
	if _clock_samples.size() > CLOCK_SAMPLE_WINDOW:
		_clock_samples.pop_front()
	var best: Array = _clock_samples[0]
	for sample in _clock_samples:
		if sample[0] < best[0]:
			best = sample
	round_trip_time = best[0]
	var error: float = best[1] - _clock_offset
	if not _clock_synced or best[0] < _clock_offset_rtt * 0.8 or absf(error) > CLOCK_SNAP_THRESHOLD:
		_clock_offset = best[1]
		_clock_offset_rtt = best[0]
	else:
		_clock_offset += clampf(error, -CLOCK_MAX_SLEW, CLOCK_MAX_SLEW)
		_clock_offset_rtt = best[0]
	# A handful of samples first, so the very first estimate isn't one
	# unlucky slow packet.
	_clock_synced = _clock_samples.size() >= 3


func host_game(game_name: String, map_file_id: int, weapon_paths: Array[String] = [], day_night: bool = true, host_address_override: String = "", host_team: String = "team_red", port: int = DEFAULT_PORT, max_players: int = 20, public_game: bool = false, base_gun_respawn: float = BASE_GUN_RESPAWN_SECONDS, mines: bool = true, mine_paths: Array[String] = [], rockets: bool = true, recon_capture: bool = true, specials: Array[StringName] = [], craft_ids: Array[StringName] = [], bots: int = 0, bot_skill_level: int = 1, drops: int = 0, loot_paths = null, shields: bool = true, armor: bool = true) -> Error:
	peer = ENetMultiplayerPeer.new()
	var err = peer.create_server(port, max_players)
	if err != OK:
		host_failed.emit("Could not open port %d (%s)" % [port, error_string(err)])
		return err
	_enable_compression()
	multiplayer.multiplayer_peer = peer
	is_host = true
	current_map_file_id = map_file_id
	current_map_title = game_name
	spectating = host_team.is_empty()
	peer_teams = {} if spectating else {1: host_team}
	lobby_names = {1: clean_name(UserData.username, 1)}
	allowed_craft_ids = craft_ids
	local_craft_id = allowed_craft_for(local_craft_id)
	peer_crafts = {} if spectating else {1: local_craft_id}
	allowed_weapon_paths = weapon_paths
	day_night_enabled = day_night
	base_gun_respawn_seconds = base_gun_respawn
	mines_enabled = mines
	allowed_mine_paths = mine_paths
	rockets_enabled = rockets
	recon_capture_enabled = recon_capture
	allowed_specials = specials
	bots_per_team = clampi(bots, 0, MAX_BOTS_PER_TEAM)
	bot_skill = bot_skill_level
	loot_level = drops
	allowed_loot = loot_paths
	shields_enabled = shields
	armor_enabled = armor
	# _get_local_ip() just takes whatever address the OS happens to list
	# first, which isn't stable if there's more than one active adapter (a
	# VPN, a virtual bridge, Wi-Fi and Ethernet both up) - that's picked a
	# slow/roundabout route before with nothing showing it happened. Resolved
	# once here, reused for both registration and the feedback message below,
	# so what actually got used is visible instead of a silent guess, and a
	# host can override it directly if it ever picks wrong.
	var host_address = host_address_override.strip_edges()
	if host_address.is_empty() and public_game:
		# Only for public_game - a LAN host has no reason to touch the
		# router, and _get_local_ip()'s private-range address is already the
		# correct thing for anyone joining from the same LAN.
		host_address = _try_forward_port(port)
	if host_address.is_empty():
		host_address = _get_local_ip()
	_register_host(game_name, map_file_id, port, max_players, host_address, _build_manifest(weapon_paths, day_night))
	_start_heartbeat()
	host_started.emit(host_address)
	if not spectating:
		player_registered.emit(1, host_team)
	return OK


func join_game(address: String, port: int, map_file_id: int, map_title: String = "") -> Error:
	peer = ENetMultiplayerPeer.new()
	var err = peer.create_client(address, port)
	if err != OK:
		join_failed.emit("Could not connect to %s:%d (%s)" % [address, port, error_string(err)])
		return err
	_enable_compression()
	multiplayer.multiplayer_peer = peer
	is_host = false
	current_map_file_id = map_file_id
	current_map_title = map_title
	return OK


# Single-player session on a creative level: a loopback server with room for
# one, not listed in the lobby. Same match scene as a hosted game, so what you
# test is exactly what others will play. `editing` enables the builder.
func start_creative_session(level_data: Dictionary, editing: bool, team: String = "team_red", level_id: String = "") -> Error:
	# Loopback only, so the port doesn't matter: take the first free one, which
	# keeps this working next to a real hosted game or another running copy.
	var err := ERR_CANT_CREATE
	for port in range(DEFAULT_PORT, DEFAULT_PORT + 20):
		peer = ENetMultiplayerPeer.new()
		peer.set_bind_ip("127.0.0.1")
		err = peer.create_server(port, 1)
		if err == OK:
			break
	if err != OK:
		host_failed.emit("Could not start a local session (%s)" % error_string(err))
		return err
	multiplayer.multiplayer_peer = peer
	is_host = true
	creative_session = true
	creative_level = level_data
	creative_editing = editing
	# Editing sessions open in test mode (B to start building), so a stray
	# click or key can't change the level before you've looked at it.
	creative_building = false
	creative_level_id = level_id
	current_map_file_id = -1
	current_map_title = str(level_data.get("name", "Creative level"))
	peer_teams = {1: team}
	lobby_names = {1: clean_name(UserData.username, 1)}
	peer_crafts = {1: local_craft_id}
	allowed_craft_ids = []
	allowed_weapon_paths = []
	allowed_mine_paths = []
	allowed_specials = []
	# Fixed daylight while building: a moving sun changes how a level looks
	# from one minute to the next.
	day_night_enabled = false
	bots_per_team = 0
	loot_level = LootManager.DEFAULT_LEVEL
	allowed_loot = null
	shields_enabled = true
	armor_enabled = true
	mines_enabled = true
	rockets_enabled = true
	recon_capture_enabled = true
	host_started.emit("127.0.0.1")
	player_registered.emit(1, team)
	return OK


# Range-coder compression on every ENet packet - cheap CPU-wise and a
# meaningful cut for this game's traffic (lots of small, similar float
# payloads). Has to match on both ends: a build without this can't talk to a
# build with it, so host and joiners need to be on the same version.
func _enable_compression() -> void:
	peer.host.compress(ENetConnection.COMPRESS_RANGE_CODER)


func stop_hosting() -> void:
	if not is_host:
		return
	_absorb_stats()
	_stop_heartbeat()
	if not creative_session:
		_unregister_host()
	if _upnp:
		# Otherwise the mapping just sits on the router until it reboots -
		# harmless but pointless once nobody's listening on this port anymore.
		_upnp.delete_port_mapping(_upnp_port)
		_upnp = null
		_upnp_port = -1
	if multiplayer.multiplayer_peer:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = null
	is_host = false
	spectating = false
	_verified.clear()
	peer_teams.clear()
	map_teams.clear()
	peer_crafts.clear()
	lobby_names.clear()
	allowed_craft_ids.clear()
	peer_names.clear()
	peer_scores.clear()
	bots_per_team = 0
	_stats_seen = [0, 0, 0]


# Covers both sides of leaving a match: unhosts (unregisters from the lobby,
# stops the heartbeat) if we're the host, or just tears down the connection
# if we're a joined client.
func leave_game() -> void:
	# Last of this match's stats, read while still connected, posted once torn down.
	_absorb_stats()
	if is_host:
		stop_hosting()
	elif multiplayer.multiplayer_peer:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	peer_teams.clear()
	map_teams.clear()
	peer_crafts.clear()
	lobby_names.clear()
	allowed_craft_ids.clear()
	peer_names.clear()
	peer_scores.clear()
	_stats_seen = [0, 0, 0]
	_upload_stats()
	current_map_file_id = -1
	current_map_title = ""
	creative_level = {}
	creative_editing = false
	creative_building = false
	creative_level_id = ""
	creative_session = false


func list_open_games() -> void:
	_api_request("list_hosts", {}, func(data): games_listed.emit(data.get("data", [])))


func _on_peer_connected(peer_id: int) -> void:
	if not is_host:
		return
	# Nothing is sent until the peer has said hello with the right version (see _hello). One that never
	# does is an old build - drop it rather than leave it half-connected.
	await get_tree().create_timer(hello_timeout).timeout
	if is_host and not _verified.has(peer_id) and multiplayer.get_peers().has(peer_id):
		multiplayer.multiplayer_peer.disconnect_peer(peer_id)


# Host, once a peer has passed the version check: the one-match-wide ruleset and the roster so far.
func _send_initial_state(peer_id: int) -> void:
	# One match-wide ruleset, not per-peer, so this is a single targeted send
	# rather than the backfill loop below - there's nothing to backfill, the
	# host is the only one who ever sets it.
	_assign_ruleset.rpc_id(peer_id, allowed_weapon_paths, day_night_enabled, mines_enabled, allowed_mine_paths, rockets_enabled, recon_capture_enabled, allowed_specials, allowed_craft_ids, shields_enabled, armor_enabled)
	_sync_map_teams.rpc_id(peer_id, map_teams)
	# Backfill the roster so the newly joined peer sees everyone already
	# assigned before picking their own - no auto-assignment anymore, the new
	# peer isn't in peer_teams at all until request_team() below succeeds, so
	# match.gd never spawns a craft for them until they've actually chosen.
	for existing_id in peer_teams.keys():
		_assign_team.rpc_id(peer_id, existing_id, peer_teams[existing_id], peer_crafts.get(existing_id, CraftCatalog.DEFAULT_ID), lobby_names.get(existing_id, ""))


# Joiner: greet the host the moment we're connected. A host that doesn't know this call (an older
# build) never answers, which is what the timeout below is for.
func _say_hello() -> void:
	_host_confirmed = false
	_hello.rpc_id(1, game_version)
	await get_tree().create_timer(hello_timeout).timeout
	if multiplayer.multiplayer_peer != null and not is_host and not _host_confirmed:
		_version_failed("The host didn't answer - it is probably running an older version than yours (v%s). Ask them to update." % game_version)


@rpc("any_peer", "call_remote", "reliable")
func _hello(version: String) -> void:
	if not is_host:
		return
	var peer_id := multiplayer.get_remote_sender_id()
	if version != game_version:
		_hello_rejected.rpc_id(peer_id, game_version)
		# A moment for the message to arrive first.
		await get_tree().create_timer(0.5).timeout
		if is_host and multiplayer.get_peers().has(peer_id):
			multiplayer.multiplayer_peer.disconnect_peer(peer_id)
		return
	_verified[peer_id] = true
	_hello_ok.rpc_id(peer_id)
	_send_initial_state(peer_id)


@rpc("authority", "call_remote", "reliable")
func _hello_ok() -> void:
	_host_confirmed = true


@rpc("authority", "call_remote", "reliable")
func _hello_rejected(host_version: String) -> void:
	_version_failed("Version mismatch: the host is on v%s and you are on v%s. Update the game so you match." % [host_version, game_version])


# Joiner: tear the connection down and tell the player why.
func _version_failed(message: String) -> void:
	_host_confirmed = false
	leave_game()
	menu_notice = message
	join_failed.emit(message)
	# If a match scene is already up, send them back to the menu, which shows the notice.
	if get_tree().current_scene and get_tree().current_scene.scene_file_path != "res://UI/index.tscn":
		get_tree().paused = false
		get_tree().change_scene_to_file("res://UI/index.tscn")


# Called by a client's own UI once they've picked a color. Not authoritative
# by itself - just forwards the request to the host, which is the only one
# allowed to actually decide (see _request_team below).
func request_team(team: String) -> void:
	_request_team.rpc_id(1, team, local_craft_id, UserData.username)


@rpc("any_peer", "call_local", "reliable")
func _request_team(team: String, craft_id: StringName = CraftCatalog.DEFAULT_ID, username: String = "") -> void:
	if not multiplayer.is_server():
		return
	var requester_id := multiplayer.get_remote_sender_id()
	if requester_id == 0:
		return
	# Nobody plays before the version check.
	if not _verified.has(requester_id):
		_reject_team_request.rpc_id(requester_id, "Version check not finished - try again in a moment.")
		return
	if not TEAM_NAMES.has(team):
		_reject_team_request.rpc_id(requester_id, "Not a real team.")
		return
	if not team_on_map(team):
		_reject_team_request.rpc_id(requester_id, "This arena has no %s base." % team.trim_prefix("team_").capitalize())
		return
	if _team_count(team) >= MAX_PLAYERS_PER_TEAM:
		_reject_team_request.rpc_id(requester_id, "%s is full." % team.trim_prefix("team_").capitalize())
		return
	# A craft the host didn't allow (a stale or tampered request) becomes the first one they did.
	craft_id = allowed_craft_for(craft_id)
	peer_teams[requester_id] = team
	peer_crafts[requester_id] = craft_id
	lobby_names[requester_id] = clean_name(username, requester_id)
	_assign_team.rpc(requester_id, team, craft_id, lobby_names[requester_id])


# player_registered never fires for a rejected request (peer_teams never
# gets touched), so the UI needs its own signal to know to let the player
# pick again instead of just silently doing nothing.
@rpc("authority", "reliable")
func _reject_team_request(reason: String) -> void:
	team_request_rejected.emit(reason)


@rpc("authority", "call_local", "reliable")
func _assign_ruleset(weapon_paths: Array, day_night: bool, mines: bool, mine_paths: Array, rockets: bool, recon_capture: bool, specials: Array, craft_ids: Array = [], shields: bool = true, armor: bool = true) -> void:
	allowed_weapon_paths.assign(weapon_paths)
	day_night_enabled = day_night
	mines_enabled = mines
	allowed_mine_paths.assign(mine_paths)
	rockets_enabled = rockets
	recon_capture_enabled = recon_capture
	allowed_specials.assign(specials)
	allowed_craft_ids.assign(craft_ids)
	shields_enabled = shields
	armor_enabled = armor
	local_craft_id = allowed_craft_for(local_craft_id)
	ruleset_received.emit()


# The crafts this match allows, in catalog order (all of them when the host set no list).
func allowed_crafts() -> Array[CraftDef]:
	var crafts: Array[CraftDef] = []
	for def in CraftCatalog.DEFS:
		if allowed_craft_ids.is_empty() or allowed_craft_ids.has(def.id):
			crafts.append(def)
	if crafts.is_empty(): # a list naming nothing real: never leave a match with no craft
		crafts.append_array(CraftCatalog.DEFS)
	return crafts


# `id` if the match allows it, otherwise the first craft it does.
func allowed_craft_for(id: StringName) -> StringName:
	var crafts := allowed_crafts()
	for def in crafts:
		if def.id == id:
			return id
	return crafts[0].id


# A player-supplied name as it is shown to everyone: one short line, never empty. Client-supplied, so the host cleans it.
func clean_name(username: String, peer_id: int) -> String:
	var display_name := username.replace("\n", " ").replace("\r", " ").strip_edges().left(MAX_NAME_LENGTH)
	return display_name if not display_name.is_empty() else "Player %d" % peer_id


# People on `team`. Bots don't count, so they never keep a player out of a team.
func _team_count(team: String) -> int:
	var count := 0
	for peer_id in peer_teams:
		if peer_teams[peer_id] == team and not is_bot_id(peer_id):
			count += 1
	return count


func is_bot_id(peer_id: int) -> bool:
	return peer_id >= BOT_ID_BASE


# Host only. Adds a bot to the match: it joins `team` in `craft_id` exactly the way a player does (everyone is told,
# and match.gd spawns its craft on the player_registered signal), just with no connection behind it. Returns its id.
func add_bot(team: String, craft_id: StringName, bot_name: String = "") -> int:
	var bot_id := BOT_ID_BASE
	while peer_teams.has(bot_id):
		bot_id += 1
	craft_id = allowed_craft_for(craft_id)
	peer_teams[bot_id] = team
	peer_crafts[bot_id] = craft_id
	lobby_names[bot_id] = bot_name
	_assign_team.rpc(bot_id, team, craft_id, bot_name)
	return bot_id


# A sensible default for the UI to preselect, nothing more - actual
# assignment always goes through request_team()/_request_team(), the only
# thing that ever writes a non-host entry into peer_teams.
func suggest_team() -> String:
	var best_team := ""
	var best_count := 0
	for team in TEAM_NAMES:
		if not team_on_map(team):
			continue
		var count := _team_count(team)
		if best_team.is_empty() or count < best_count:
			best_team = team
			best_count = count
	return best_team if not best_team.is_empty() else TEAM_NAMES[0]


# Whether the host's map has a base for `team` (always true while that isn't known yet - see map_teams).
func team_on_map(team: String) -> bool:
	return map_teams.is_empty() or map_teams.has(team)


# Host, once its map has loaded and before any craft spawns (match.gd::_ready): the teams that map has a base for.
# Anyone already on a team it lacks - the host's own pick from the menu, or a joiner who picked while the map was
# still loading - moves to the emptiest team it does have. Then everyone hears which teams exist.
func set_map_teams(teams: Array[String]) -> void:
	map_teams.assign(teams)
	for peer_id in peer_teams.keys():
		if not team_on_map(peer_teams[peer_id]):
			_assign_team.rpc(peer_id, suggest_team(), peer_crafts.get(peer_id, CraftCatalog.DEFAULT_ID), lobby_names.get(peer_id, ""))
	_sync_map_teams.rpc(map_teams)


@rpc("authority", "call_local", "reliable")
func _sync_map_teams(teams: Array) -> void:
	map_teams.assign(teams)
	map_teams_received.emit()


func _on_peer_disconnected(peer_id: int) -> void:
	_verified.erase(peer_id)
	peer_teams.erase(peer_id)
	peer_crafts.erase(peer_id)
	lobby_names.erase(peer_id)
	player_unregistered.emit(peer_id)


@rpc("authority", "call_local", "reliable")
func _assign_team(peer_id: int, team: String, craft_id: StringName = CraftCatalog.DEFAULT_ID, display_name: String = "") -> void:
	peer_teams[peer_id] = team
	peer_crafts[peer_id] = craft_id
	if not display_name.is_empty():
		lobby_names[peer_id] = display_name
	player_registered.emit(peer_id, team)


# All four teams in one message, values in TEAM_NAMES order - see
# match.gd::_broadcast_juice. A packed float array rather than a Dictionary
# keeps the four team-name strings off the wire entirely.
@rpc("authority", "call_local", "reliable")
func _update_all_team_juice(values: PackedFloat32Array) -> void:
	for i in mini(values.size(), TEAM_NAMES.size()):
		team_juice[TEAM_NAMES[i]] = values[i]
		team_juice_changed.emit(TEAM_NAMES[i], values[i])


func _start_heartbeat() -> void:
	_heartbeat_timer = Timer.new()
	_heartbeat_timer.wait_time = HEARTBEAT_INTERVAL
	_heartbeat_timer.autostart = true
	_heartbeat_timer.timeout.connect(_send_heartbeat)
	add_child(_heartbeat_timer)


func _stop_heartbeat() -> void:
	if _heartbeat_timer:
		_heartbeat_timer.queue_free()
		_heartbeat_timer = null


# Best-effort only, not a fix by itself - the OS can report more than one
# active adapter (VPN, virtual bridge, Wi-Fi and Ethernet both up at once)
# and there's no reliable way to know from here which one another machine on
# the LAN can actually reach fastest. Preferring the conventional private LAN
# ranges, in the order most home/office networks actually use them, at least
# beats picking whatever the OS happens to enumerate first. Overriding this
# entirely (see host_game's host_address_override) is the real fix when it
# still picks wrong.
const _PRIVATE_RANGE_PREFIXES := ["192.168.", "10.", "172.16.", "172.17.", "172.18.", "172.19.", "172.2", "172.30.", "172.31."]

# Best-effort: asks the router to forward `port` (UDP, since that's what
# ENetMultiplayerPeer uses) straight to this machine, so an internet host
# doesn't have to touch their router manually. Returns the router-reported
# public IP on success, "" on any failure - a router with UPnP off/unsupported,
# or an ISP doing CGNAT (no real public IP handed to the router at all), can't
# be helped this way regardless; host_game() just falls back to the LAN
# address and port_forward_failed lets the UI explain why strangers can't
# join. _upnp is kept around (not a local var) so stop_hosting() can remove
# the mapping again instead of leaving it on the router indefinitely.
func _try_forward_port(port: int) -> String:
	_upnp = UPNP.new()
	if _upnp.discover() != UPNP.UPNP_RESULT_SUCCESS:
		port_forward_failed.emit("No UPnP-capable router found on this network")
		_upnp = null
		return ""
	var gateway := _upnp.get_gateway()
	if not gateway or not gateway.is_valid_gateway():
		port_forward_failed.emit("Router found but isn't a valid UPnP gateway")
		_upnp = null
		return ""
	var map_result := _upnp.add_port_mapping(port, port, "Sledge 2", "UDP")
	if map_result != UPNP.UPNP_RESULT_SUCCESS:
		port_forward_failed.emit("Router refused the port mapping (%d)" % map_result)
		_upnp = null
		return ""
	_upnp_port = port
	var external_ip := _upnp.query_external_address()
	if external_ip.is_empty():
		port_forward_failed.emit("Port mapped, but couldn't read the router's public IP")
	return external_ip


func _get_local_ip() -> String:
	var candidates: Array[String] = []
	for addr in IP.get_local_addresses():
		if addr.begins_with("127.") or addr.contains(":"):
			continue
		candidates.append(addr)
	for prefix in _PRIVATE_RANGE_PREFIXES:
		for addr in candidates:
			if addr.begins_with(prefix):
				return addr
	if not candidates.is_empty():
		return candidates[0]
	return "127.0.0.1"


func _register_host(game_name: String, map_file_id: int, port: int, max_players: int, host_address: String, manifest: Dictionary) -> void:
	_api_request("register_host", {
		"hst_game_name": game_name,
		"hst_map_file_id": map_file_id,
		"hst_ip_address": host_address,
		"hst_port": port,
		"hst_max_players": max_players,
		"hst_password_protected": 0,
		# Opaque blob (lobbyAPI.php just stores/returns this string as-is,
		# never parses it) - the point is being able to add fields here later
		# (game mode, ruleset, whatever) without ever touching the DB schema
		# or the PHP again, only this dictionary and whatever reads it in
		# index.gd::_on_games_listed.
		"hst_manifest": JSON.stringify(manifest)
	}, func(_data): pass)


# weapon_paths are WeaponSettings resource paths (see host_game) - resolved
# to their display names here since that's what the join-list actually wants
# to show, not a path nobody joining would recognize.
func _build_manifest(weapon_paths: Array[String], day_night: bool) -> Dictionary:
	var weapon_names: Array[String] = []
	for path in weapon_paths:
		var settings: WeaponSettings = load(path)
		if settings:
			weapon_names.append(settings.weapon_name)
	return {
		"weapons": weapon_names,
		"day_night": day_night
	}


func _send_heartbeat() -> void:
	_api_request("heartbeat", {}, func(_data): pass)


func _unregister_host() -> void:
	_api_request("unregister_host", {}, func(_data): pass)


func _api_request(function_name: String, extra_data: Dictionary, on_success: Callable) -> void:
	var http_request := HTTPRequest.new()
	add_child(http_request)
	var post_data := {
		"user_id": UserData.user_id,
		"username": UserData.username,
		"user_key": UserData.user_key,
		"freshness": UserData.freshness,
		"function": function_name,
		"formidentifier": "alacarte\\game\\lobbyAPI"
	}
	for key in extra_data.keys():
		post_data[key] = extra_data[key]
	var post_data_encoded = Utilities.encode_dict_string(post_data)
	var api_params = {
		"ap": "game",
		"cn": "hme",
		"apikeyid": Creds.apiID,
		"api": "json",
		"vc": Creds.apiKEY
	}
	var full_url = API_URL + "?" + Utilities.encode_dict_string(api_params)
	var headers = ["Content-Type: application/x-www-form-urlencoded"]
	http_request.request_completed.connect(func(_result, response_code, _headers, body):
		http_request.queue_free()
		if response_code != 200:
			api_error.emit("%s failed: server returned %d" % [function_name, response_code])
			return
		var json := JSON.new()
		if json.parse(body.get_string_from_utf8()) != OK:
			api_error.emit("%s failed: bad response from server" % function_name)
			return
		var data = json.get_data()
		# The backend now answers an invalid/expired session with an
		# explicit {"status":"error",...} instead of silently returning
		# nothing (see lobbyAPI.php/gameAPI.php) - this used to call
		# on_success regardless of what was actually in the body, so a
		# heartbeat or register_host rejection was swallowed with zero
		# trace: the hosted_games row would just quietly vanish a few
		# seconds later with nothing anywhere saying why.
		if typeof(data) == TYPE_DICTIONARY and data.get("status") != "success":
			api_error.emit("%s failed: %s" % [function_name, data.get("message", "server rejected the request")])
			return
		on_success.call(data)
	)
	http_request.request(full_url, headers, HTTPClient.METHOD_POST, post_data_encoded)
