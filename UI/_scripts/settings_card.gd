extends RefCounted
class_name SettingsCard

# The building blocks of the Settings tabs, so they all line up: a card with a heading, and in it one row a setting, the
# name on the left, the control on the right and a line between rows.

const ROW_HEIGHT := 52
const CONTROL_WIDTH := 260


# Returns the column to add rows to.
static func make(parent: Control, heading: String) -> VBoxContainer:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	parent.add_child(card)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 0)
	card.add_child(column)
	var label := Label.new()
	label.theme_type_variation = &"HeaderLabel"
	label.text = heading
	column.add_child(label)
	return column


static func add_row(column: VBoxContainer, label_text: String, control: Control) -> void:
	if column.get_child_count() > 1: # after the heading
		column.add_child(HSeparator.new())
	var row := HBoxContainer.new()
	row.custom_minimum_size.y = ROW_HEIGHT
	column.add_child(row)
	var label := Label.new()
	label.text = label_text
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(label)
	control.focus_mode = Control.FOCUS_NONE
	control.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(control)


# A slider with its value in front of it. Returns [the row's control, the slider, the value label].
static func make_slider(low: float, high: float) -> Array:
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", 16)
	var value := Label.new()
	value.custom_minimum_size.x = 52
	value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	box.add_child(value)
	var slider := HSlider.new()
	slider.min_value = low
	slider.max_value = high
	slider.step = 0.05
	slider.focus_mode = Control.FOCUS_NONE
	slider.custom_minimum_size.x = CONTROL_WIDTH - 68
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	box.add_child(slider)
	return [box, slider, value]


# Under the last card of a tab.
static func add_reset(parent: Control, action: Callable) -> void:
	var reset := Button.new()
	reset.text = "Reset all"
	reset.focus_mode = Control.FOCUS_NONE
	reset.custom_minimum_size.y = 48
	reset.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	reset.pressed.connect(action)
	parent.add_child(reset)
