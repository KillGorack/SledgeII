extends Control

# Hud_InGame/Chat. "/" (start_chat) opens it, Enter sends+closes, Esc
# (ui_cancel, a Godot default, not overridden in this project) cancels+closes.
# is_open is the single thing movement.gd/weapon_node.gd/radar_controller.gd
# check to stop reading gameplay input while typing - a focused LineEdit only
# blocks _unhandled_input, it does NOT stop Input.get_action_strength()/
# is_action_pressed() polling reads, which is how all three of those read
# input every physics frame. One shared flag beats every gameplay script
# re-deriving "is some Control focused" itself.
#
# Sends via match.gd's _send_chat_message/_broadcast_chat_message RPCs -
# this script never talks to other peers directly, same reasoning as
# hud_controller.gd/radar_controller.gd going through the "match" group
# node rather than each other.
@onready var line_edit: LineEdit = $Margin/VBox/LineEdit
@onready var text_log: RichTextLabel = $Margin/VBox/TextEdit
@onready var _match_node: Node = get_tree().get_first_node_in_group("match")

var is_open: bool = false

# The HUD listens, to come fully back if F7 had hidden it.
signal opened


func _ready() -> void:
	# Same trick as hud_controller.gd/radar_controller.gd - only the locally-
	# owned craft's chat should be interactive at all. Not hiding self here -
	# Hud_InGame (hud_controller.gd) already hides the whole HUD, this Chat
	# node included, for every non-owning peer's copy.
	# This node's own authority, like radar_controller.gd - NOT the craft's. A bot's craft belongs to the host, so
	# checking the craft left every bot's hidden chat listening on the host: the chat key opened one of THEIRS
	# (it takes the key first), never the player's own, and the host could not chat while bots were in the match.
	if not is_multiplayer_authority():
		set_process_unhandled_input(false)
		return
	# The log (text_log) stays visible at all times - only the input line
	# toggles with is_open, so recent chat is readable without having to be
	# actively typing.
	line_edit.visible = false
	line_edit.text_submitted.connect(_on_submitted)
	# Losing focus (a click elsewhere, another window taking focus) used to leave the chat "open" with nothing
	# to type into: gameplay input stayed frozen and the chat key did nothing, because it only opens a closed chat.
	line_edit.focus_exited.connect(_on_focus_lost)


func _unhandled_input(event: InputEvent) -> void:
	if not is_open:
		if event.is_action_pressed("start_chat"):
			_open()
			get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("ui_cancel"):
		_close()
		get_viewport().set_input_as_handled()


func _open() -> void:
	is_open = true
	opened.emit()
	line_edit.visible = true
	line_edit.grab_focus()
	# The same press can still be on its way to the box, so focus it again once this frame is done.
	line_edit.grab_focus.call_deferred()


func _on_focus_lost() -> void:
	if is_open:
		_close()


func _close() -> void:
	is_open = false
	line_edit.visible = false
	line_edit.text = ""
	line_edit.release_focus()


func _on_submitted(text: String) -> void:
	var trimmed := text.strip_edges()
	if trimmed != "" and _match_node:
		_match_node._send_chat_message.rpc_id(1, UserData.username, trimmed)
	_close()


# Called by match.gd::_broadcast_chat_message - public since that's a
# different script driving this one, same shape as radar_controller.gd's
# _color_for reading recon.captured_color from outside its own class.
# The line arrives as finished BBCode (team-colored names, escaped text) -
# the server builds it, see match.gd::_colored_name.
func receive_line(line: String) -> void:
	text_log.append_text(line + "\n")
