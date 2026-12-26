extends MarginContainer

# Settings > Video: a drop-down per choice from VideoSettings, plus the 3D render scale. Each change applies at
# once (the menu has no 3D, so watch the window mode and frame limit; the rest shows in a match) and is saved.

var _switches: Dictionary = {}
var _pickers: Dictionary = {} # key -> OptionButton
var _scale_slider: HSlider
var _scale_label: Label


func _ready() -> void:
	for child in get_children():
		child.queue_free()
	var page := VBoxContainer.new()
	page.add_theme_constant_override("separation", 24)
	add_child(page)
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 24)
	page.add_child(columns)

	var display := SettingsCard.make(columns, "Display")
	_picker(display, "window_mode", "Window mode", VideoSettings.WINDOW_MODES)
	_picker(display, "vsync", "Vertical sync", VideoSettings.VSYNC_MODES)
	_picker(display, "fps_limit", "Frame rate limit", VideoSettings.FPS_LIMITS)
	var parts := SettingsCard.make_slider(0.5, 1.0)
	_scale_slider = parts[1]
	_scale_label = parts[2]
	_scale_slider.value_changed.connect(func(v: float) -> void: VideoSettings.set_value("render_scale", v))
	SettingsCard.add_row(display, "3D render scale", parts[0])

	var quality := SettingsCard.make(columns, "Quality")
	_picker(quality, "msaa", "Anti-aliasing (MSAA)", VideoSettings.MSAA_MODES)
	_picker(quality, "screen_aa", "Anti-aliasing (screen space)", VideoSettings.SCREEN_AA_MODES)
	_picker(quality, "shadow_size", "Shadow resolution", VideoSettings.SHADOW_SIZES)
	_picker(quality, "shadow_softness", "Shadow edges", VideoSettings.SHADOW_SOFTNESS)
	_picker(quality, "sky_updates", "Sky updates", VideoSettings.SKY_MODES)
	_switch(quality, "lights", "Light sources")
	_switch(quality, "hover_effect", "Hover pad effect")
	_switch(quality, "gi", "Global illumination")
	_switch(quality, "volumetric_fog", "Volumetric fog")
	_switch(quality, "glow", "Glow")
	SettingsCard.add_reset(page, VideoSettings.reset_all)

	VideoSettings.changed.connect(_refresh)
	_refresh()


func _picker(card: VBoxContainer, key: String, label_text: String, options: Array) -> void:
	var picker := OptionButton.new()
	picker.custom_minimum_size.x = SettingsCard.CONTROL_WIDTH
	for option in options:
		picker.add_item(option[0])
	picker.item_selected.connect(func(index: int) -> void: VideoSettings.set_value(key, index))
	SettingsCard.add_row(card, label_text, picker)
	_pickers[key] = picker


# A VideoSettings.ON_OFF setting: 0 is off, 1 is on.
func _switch(card: VBoxContainer, key: String, label_text: String) -> void:
	var switch := CheckButton.new()
	switch.toggled.connect(func(on: bool) -> void: VideoSettings.set_value(key, int(on)))
	SettingsCard.add_row(card, label_text, switch)
	_switches[key] = switch


func _refresh() -> void:
	for key in _pickers:
		(_pickers[key] as OptionButton).select(int(VideoSettings.values[key]))
	for key in _switches:
		(_switches[key] as CheckButton).set_pressed_no_signal(int(VideoSettings.values[key]) == 1)
	_scale_slider.set_value_no_signal(float(VideoSettings.values.render_scale))
	_scale_label.text = "%d%%" % roundi(float(VideoSettings.values.render_scale) * 100.0)


func _exit_tree() -> void:
	if VideoSettings.changed.is_connected(_refresh):
		VideoSettings.changed.disconnect(_refresh)
