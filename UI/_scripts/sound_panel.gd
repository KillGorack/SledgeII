extends MarginContainer

# Settings > Sound: overall volume and mute-in-background, from AudioSettings. Applies at once, so drag the
# slider while the menu music plays to hear it.

var _slider: HSlider
var _value_label: Label
var _mute_check: CheckButton


func _ready() -> void:
	for child in get_children():
		child.queue_free()
	var page := VBoxContainer.new()
	page.add_theme_constant_override("separation", 24)
	add_child(page)
	var card := SettingsCard.make(page, "Volume")
	var parts := SettingsCard.make_slider(0.0, 1.0)
	_slider = parts[1]
	_value_label = parts[2]
	_slider.value_changed.connect(func(v: float) -> void: AudioSettings.set_value("master", v))
	SettingsCard.add_row(card, "Master volume", parts[0])
	_mute_check = CheckButton.new()
	_mute_check.toggled.connect(func(on: bool) -> void: AudioSettings.set_value("mute_in_background", on))
	SettingsCard.add_row(card, "Mute when the game is in the background", _mute_check)
	SettingsCard.add_reset(page, AudioSettings.reset_all)

	AudioSettings.changed.connect(_refresh)
	_refresh()


func _refresh() -> void:
	_slider.set_value_no_signal(float(AudioSettings.values.master))
	_value_label.text = "%d%%" % roundi(float(AudioSettings.values.master) * 100.0)
	_mute_check.set_pressed_no_signal(bool(AudioSettings.values.mute_in_background))


func _exit_tree() -> void:
	if AudioSettings.changed.is_connected(_refresh):
		AudioSettings.changed.disconnect(_refresh)
