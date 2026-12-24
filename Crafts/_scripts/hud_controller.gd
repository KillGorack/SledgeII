extends Control

const PLAYER_LIST := preload("res://Crafts/_scripts/player_list.gd")
const KEY_HELP := preload("res://Crafts/_scripts/key_help.gd")
const BOOST_BAR := preload("res://Crafts/_scripts/boost_bar.gd")
const TARGET_SELECTOR := preload("res://Crafts/_scripts/target_selector.gd")
# Full-screen card shown while your own craft is destroyed (the respawn delay).
const DEMISE_SCREEN := preload("res://UI/backgrounds/demise_screen.png")
# Fades in, so the start of your own explosion still shows; gone on respawn.
const DEMISE_FADE_IN := 0.6

# Sibling nodes on the same craft, not children of this HUD.
@onready var health_node: Node3D = get_node("../health_node")
@onready var weapon_node: Node3D = get_node("../weapon_node")
@onready var movement_node: Node3D = get_node("../movement_node")
@onready var power_node: Node3D = get_node("../power_node")
# Bottom readouts: primary weapon on the left (count + icon), specials (mines,
# Controller) on the right. The icons swap when you change weapon / special.
@onready var primary_count_label: Label = $Weapon
@onready var special_count_label: Label = $Weapon2
@onready var primary_icon: TextureRect = $P_ICON
@onready var special_icon: TextureRect = $S_ICON
@onready var fps_label: Label = $FPS
@onready var arena_label: Label = $Arena
@onready var speedometer: Control = $Speedometer
@onready var health_rings: Control = $HealthRings
@onready var resourcemeter: Control = $Resourcemeter
@onready var team_juice_bar: Control = $Bezel/TeamJuiceBar

# Team juice isn't per-craft (see match.gd/network_manager.gd) - "the
# match" is the one place that knows JUICE_CAPACITY, so this is looked up
# once rather than duplicating that number here to go stale if it's ever
# retuned.
var _match_node: Node = null

# Cached so the labels are only rebuilt on an actual change, not every frame -
# this runs once per visible craft per frame otherwise, for values that mostly
# sit still between hits.
var _last_shields: float = -1.0
var _last_armor: float = -1.0
var _last_life: float = -1.0
var _last_weapon_index: int = -1
var _last_special_index: int = -1

var _demise_screen: TextureRect
var _demise_tween: Tween

# F7 (hud_toggle) cycles: full HUD -> reticle only -> nothing -> full. Hidden by alpha, not visible, so the
# parts that show / hide themselves (specials readout, boost bar, juice bezel) keep doing so underneath.
# The F1 / F4 panels and the death card are never hidden by it; the chat goes with the rest (made for captures),
# and opening it brings the full HUD back.
enum HudMode { FULL, RETICLE_ONLY, NONE }
var _hud_mode := HudMode.FULL
var _never_hidden: Array[Node] = []


func _ready() -> void:
	# This Control is never explicitly excluded from the recursive
	# set_multiplayer_authority() call in match.gd::_spawn_craft, so its own
	# authority already matches the craft's owning peer - same trick
	# movement.gd uses (_hide_own_body) to tell "is this actually my craft".
	# Every other peer's copy of this same scene just stays hidden forever.
	if not is_multiplayer_authority():
		visible = false
		set_process(false)
		set_process_unhandled_input(false)
		return
	_match_node = get_tree().get_first_node_in_group("match")
	arena_label.text = NetworkManager.current_map_title
	var player_list = PLAYER_LIST.new()
	add_child(player_list)
	_never_hidden.append(player_list)
	add_child(TARGET_SELECTOR.new())
	var boost_bar = BOOST_BAR.new()
	boost_bar.weapon_node = weapon_node
	add_child(boost_bar)
	# Only in a match: the builder's test mode has its own F1 card.
	if _match_node:
		var key_help = KEY_HELP.new()
		add_child(key_help)
		_never_hidden.append(key_help)
		_add_help_hint()
	# Juice is only spent on recon captures, so with capture off the bar (and
	# the Bezel frame that holds nothing else) has nothing to say. The ruleset
	# reaches joiners on connect, well before their craft and HUD exist.
	if not NetworkManager.recon_capture_enabled:
		team_juice_bar.get_parent().visible = false
	NetworkManager.team_juice_changed.connect(_on_team_juice_changed)
	_update_team_juice_bar()
	_build_demise_screen()
	_never_hidden.append(_demise_screen)
	var chat := get_node_or_null("Chat")
	if chat:
		chat.opened.connect(_on_chat_opened)
	for icon in [primary_icon, special_icon]:
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	# The specials readout below replaces MineCounter's own icon + count.
	var mine_counter := get_node_or_null("MineCounter")
	if mine_counter:
		mine_counter.set_process(false)
		mine_counter.visible = false


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("hud_toggle"):
		_hud_mode = (_hud_mode + 1) % HudMode.size() as HudMode
		_apply_hud_mode()
		get_viewport().set_input_as_handled()


func _on_chat_opened() -> void:
	if _hud_mode != HudMode.FULL:
		_hud_mode = HudMode.FULL
		_apply_hud_mode()


func _apply_hud_mode() -> void:
	for child in get_children():
		if child in _never_hidden or not child is CanvasItem:
			continue
		var shown := _hud_mode == HudMode.FULL or (_hud_mode == HudMode.RETICLE_ONLY and child.name == "Reticle")
		child.modulate.a = 1.0 if shown else 0.0


# A faint reminder in the top-right corner that F1 opens the key reference.
func _add_help_hint() -> void:
	var hint := Label.new()
	hint.text = "F1  Controls"
	hint.self_modulate = Color(1.0, 1.0, 1.0, 0.55)
	hint.add_theme_font_size_override("font_size", 12)
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hint.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	hint.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	hint.offset_right = -10.0
	hint.offset_top = 6.0
	add_child(hint)


# A full-view card drawn just BEHIND the chat, so the chat (and the kill feed that says who got you) stays readable
# through the whole death screen. Controls draw in tree order, so it goes in right before the Chat node: the card
# covers the HUD up to there and the chat is on top of it. (It used to sit on its own CanvasLayer above everything,
# which nothing can be drawn over.)
func _build_demise_screen() -> void:
	_demise_screen = TextureRect.new()
	_demise_screen.texture = DEMISE_SCREEN
	_demise_screen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_demise_screen.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_demise_screen.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_demise_screen.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_demise_screen.visible = false
	add_child(_demise_screen)
	var chat := get_node_or_null("Chat")
	if chat != null:
		move_child(_demise_screen, chat.get_index())


# Polled rather than signalled: health_node flips _is_destroyed on every peer
# (destroy_self / respawn_at), and this runs every frame on the owner anyway.
func _update_demise_screen() -> void:
	var destroyed: bool = health_node._is_destroyed
	if destroyed == _demise_screen.visible:
		return
	if _demise_tween:
		_demise_tween.kill()
	_demise_screen.visible = destroyed
	if destroyed:
		_demise_screen.modulate.a = 0.0
		_demise_tween = create_tween()
		_demise_tween.tween_property(_demise_screen, "modulate:a", 1.0, DEMISE_FADE_IN)


func _process(_delta: float) -> void:
	_update_demise_screen()
	_update_health()
	_update_weapon()
	_update_ammo()
	_update_specials()
	# No change-detection cache here like the two above - speed is basically
	# always changing while driving, so there'd be nothing to skip most frames.
	speedometer.set_speed_ratio(movement_node.get_speed_ratio())
	resourcemeter.set_resource_ratio(power_node.get_power_ratio())
	# The needle this whole lighting/light-count pass is trying to move -
	# Engine.get_frames_per_second() is the engine's own already-computed
	# rolling average, not something worth recomputing by hand here.
	# Second line: takedowns/wrecks and bounty. The bounty is read live (see
	# match.gd::get_my_bounty), the F4 list only refreshes it on events.
	# Third: score, which (unlike bounty) is never lost.
	var score: Array = NetworkManager.peer_scores.get(multiplayer.get_unique_id(), [0, 0, 0, 0]) if NetworkManager.is_online() else [0, 0, 0, 0]
	var bounty := int(_match_node.get_my_bounty()) if _match_node else 0
	# Clients also see their ping: the round trip to the host (the clock sync's best recent sample, see
	# NetworkManager.round_trip_time). Meaningless on the host, so it isn't shown there.
	var ping := ""
	if NetworkManager.is_online() and not multiplayer.is_server() and NetworkManager.is_clock_synced():
		ping = "  Ping: %d ms" % roundi(NetworkManager.round_trip_time * 1000.0)
	fps_label.text = "FPS: %d%s\n%d/%d %d\nScore: %d" % [Engine.get_frames_per_second(), ping, score[0], score[1], bounty, score[3] if score.size() > 3 else 0]
func _on_team_juice_changed(team: String, _amount: float) -> void:
	if team == weapon_node.team:
		_update_team_juice_bar()


func _update_team_juice_bar() -> void:
	if _match_node == null:
		return
	var amount: float = NetworkManager.team_juice.get(weapon_node.team, 0.0)
	team_juice_bar.set_juice_ratio(amount / _match_node.JUICE_CAPACITY)


func _update_health() -> void:
	if health_node.shields == _last_shields and health_node.armor == _last_armor and health_node.life == _last_life:
		return
	_last_shields = health_node.shields
	_last_armor = health_node.armor
	_last_life = health_node.life
	health_rings.update_ratios(
		_ratio(health_node.shields, health_node._shields_max),
		_ratio(health_node.armor, health_node._armor_max),
		_ratio(health_node.life, health_node._life_max),
		# A killing blow leaves a pool below zero, which the readout would read as "no value": show 0 instead.
		maxf(health_node.shields, 0.0),
		maxf(health_node.armor, 0.0),
		maxf(health_node.life, 0.0),
	)


func _ratio(current: float, max_value: float) -> float:
	return current / max_value if max_value > 0.0 else 0.0


func _update_weapon() -> void:
	var index = weapon_node.current_weapon_index
	if index == _last_weapon_index:
		return
	_last_weapon_index = index
	var settings: WeaponSettings = weapon_node.weapon_settings[index] if index >= 0 and index < weapon_node.weapon_settings.size() else null
	primary_icon.texture = settings.weapon_icon if settings else null
	# Icons come in white/grayscale; the weapon's own colour tints them.
	primary_icon.self_modulate = settings.projectile_color if settings else Color.WHITE


# No change-detection cache like _update_weapon()'s - unlike the weapon
# name, this changes on every shot fired, not just on switching weapons, so
# there'd be nothing to skip most of the time. Three states, same
# power-vs-ammo distinction request_fire() itself uses (power_consumption >
# 0.0 means this weapon spends power_node's shared pool, not per-weapon
# ammo): energy weapons show current/max power (rounded - the HUD doesn't
# need fractional power), ammo weapons show current/max count, and
# projectile_count_capacity == 0 (request_fire()'s own "unlimited" sentinel)
# skips the ratio entirely.
func _update_ammo() -> void:
	var index = weapon_node.current_weapon_index
	if index < 0 or index >= weapon_node.weapon_settings.size():
		return
	var settings: WeaponSettings = weapon_node.weapon_settings[index]
	if settings == null:
		return
	if settings.power_consumption > 0.0:
		var capacity: float = power_node.stats.power_capacity if power_node.stats else 0.0
		primary_count_label.text = "%d / %d" % [roundi(power_node.current_power), roundi(capacity)]
	elif settings.projectile_count_capacity == 0:
		primary_count_label.text = "Unlimited"
	else:
		# Bounds-checked, not a plain index - on a freshly-joined client the
		# replicated Array may not have arrived yet (starts empty, unlike the
		# old Dictionary's safe .get() fallback), so this still needs a
		# fallback for that brief window before the first sync lands.
		var remaining: int = weapon_node._ammo_remaining[index] if index < weapon_node._ammo_remaining.size() else settings.projectile_count_actual
		primary_count_label.text = "%d / %d" % [remaining, settings.projectile_count_capacity]


# Selected special's icon and count: a mine shows "left / max", the Controller
# "guns at base / guns". Hidden when the host allowed no specials.
func _update_specials() -> void:
	var special = weapon_node.current_special()
	var shown: bool = special != null and _match_node != null and NetworkManager.is_online()
	special_icon.visible = shown
	special_count_label.visible = shown
	if not shown:
		return
	if weapon_node.current_special_index != _last_special_index:
		_last_special_index = weapon_node.current_special_index
		if special is MineSettings:
			special_icon.texture = special.mine_icon
			special_icon.self_modulate = special.mine_color
		else:
			special_icon.texture = SpecialCatalog.icon(special)
			special_icon.self_modulate = ReconStation.render_color_for_team(weapon_node.team)
	if special is MineSettings:
		special_count_label.text = "%d / %d" % [_match_node.mines.mines_left(multiplayer.get_unique_id(), special.max_count), special.max_count]
	elif special == SpecialCatalog.CONTROLLER:
		var guns: GunController = _match_node.gun_control
		special_count_label.text = "%d / %d" % [guns.guns_at_base(weapon_node.team), guns.gun_count(weapon_node.team)]
