extends SceneTree

# Writes res://UI/theme/sledge_theme.tres, the menu's theme, from the palette and shapes below. The theme file
# is generated: change a colour or a size here and run this again rather than editing the .tres by hand.
#
#   godot --headless --path . -s res://UI/theme/build_theme.gd
#
# The look ("Graphite"): flat dark gray panels with hairline edges and slightly rounded corners, and orange for the one
# thing to press and whatever is switched on or chosen. No glow. Shapes are StyleBoxFlat throughout, so there are no
# panel textures; the small icons (ticks, switches, arrows) are drawn here pixel by pixel and stored in the theme.

const OUT_PATH := "res://UI/theme/sledge_theme.tres"
const OUT_UID := "uid://dmlpyqe111b7r"
const FONT_DIR := "res://UI/fonts/"

# The menu's one bright colour. Everything orange in the menus comes from this line: change it, then run this script.
const ACCENT := Color("ffa500")
const RED := Color("e5736d")
const BACKGROUND := Color("15171a")
const PANEL := Color("1d2024")
const FIELD := Color("272b30")
const SELECTED := Color("2b2f35")
const LINE := Color("363b42")
const TEXT := Color("eceef0")
const TEXT_BRIGHT := Color("ffffff")
const TEXT_DIM := Color("a2a9b2")
const TEXT_OFF := Color("6b737d")
const ON_ACCENT := Color("15171a") # text on ACCENT
const CLEAR := Color(0, 0, 0, 0)
const RADIUS := 3
# Sizes: body text, headings of cards, titles of screens. The spacing between cards (24) and the cards' own padding (24)
# are the same everywhere; index.tscn uses the same number between its columns.
const SIZE_BODY := 18
const SIZE_HEADER := 28
const SIZE_TITLE := 40
const PAD := 24

var theme := Theme.new()
var body: Font
var body_semi: Font
var display: Font


func _init() -> void:
	_fonts()
	_labels()
	_buttons()
	_toggles()
	_fields()
	_lists()
	_panels()
	_bars()
	_popups()
	var err := ResourceSaver.save(theme, OUT_PATH)
	# Scenes refer to the theme by this id; a fresh save from a script would otherwise drop it.
	if err == OK:
		ResourceSaver.set_uid(OUT_PATH, ResourceUID.text_to_id(OUT_UID))
	print("Theme saved to %s (%s)" % [OUT_PATH, error_string(err)])
	quit(0 if err == OK else 1)


# --- Fonts ------------------------------------------------------------------------------------------------------

func _fonts() -> void:
	body = load(FONT_DIR + "Barlow-Medium.ttf")
	body_semi = load(FONT_DIR + "Barlow-SemiBold.ttf")
	display = load(FONT_DIR + "BarlowCondensed-SemiBold.ttf")
	theme.default_font = body
	theme.default_font_size = SIZE_BODY


# --- Style boxes ------------------------------------------------------------------------------------------------

# border: one width for all sides, or [left, top, right, bottom]. margin: [left, top, right, bottom].
func _box(bg: Color, border_color: Color = CLEAR, border: Variant = 1, margin: Array = [12, 7, 12, 7], radius: int = RADIUS) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = bg
	style.draw_center = bg.a > 0.0
	style.border_color = border_color
	var widths: Array = border if border is Array else [border, border, border, border]
	style.border_width_left = widths[0]
	style.border_width_top = widths[1]
	style.border_width_right = widths[2]
	style.border_width_bottom = widths[3]
	style.set_corner_radius_all(radius)
	style.content_margin_left = margin[0]
	style.content_margin_top = margin[1]
	style.content_margin_right = margin[2]
	style.content_margin_bottom = margin[3]
	return style


func _empty(margin: Array = [0, 0, 0, 0]) -> StyleBoxEmpty:
	var style := StyleBoxEmpty.new()
	style.content_margin_left = margin[0]
	style.content_margin_top = margin[1]
	style.content_margin_right = margin[2]
	style.content_margin_bottom = margin[3]
	return style


func _styles(type: StringName, styles: Dictionary) -> void:
	for key in styles:
		theme.set_stylebox(key, type, styles[key])


func _colors(type: StringName, colors: Dictionary) -> void:
	for key in colors:
		theme.set_color(key, type, colors[key])


func _constants(type: StringName, constants: Dictionary) -> void:
	for key in constants:
		theme.set_constant(key, type, constants[key])


# --- Icons ------------------------------------------------------------------------------------------------------

# Draws an icon by asking `shade` for the colour at each point, sixteen samples a pixel so edges come out smooth.
func _icon(width: int, height: int, shade: Callable) -> ImageTexture:
	var image := Image.create(width, height, false, Image.FORMAT_RGBA8)
	const SAMPLES := 4
	for y in height:
		for x in width:
			var rgb := Vector3.ZERO
			var alpha := 0.0
			for sy in SAMPLES:
				for sx in SAMPLES:
					var c: Color = shade.call(Vector2(x + (sx + 0.5) / SAMPLES, y + (sy + 0.5) / SAMPLES))
					rgb += Vector3(c.r, c.g, c.b) * c.a
					alpha += c.a
			if alpha > 0.0:
				image.set_pixel(x, y, Color(rgb.x / alpha, rgb.y / alpha, rgb.z / alpha, alpha / (SAMPLES * SAMPLES)))
	return ImageTexture.create_from_image(image)


# How far `p` is outside a rounded rectangle (negative inside).
static func _round_rect(p: Vector2, rect: Rect2, radius: float) -> float:
	var q := (p - rect.get_center()).abs() - rect.size * 0.5 + Vector2(radius, radius)
	return Vector2(maxf(q.x, 0.0), maxf(q.y, 0.0)).length() + minf(maxf(q.x, q.y), 0.0) - radius


static func _near_line(p: Vector2, a: Vector2, b: Vector2, width: float) -> bool:
	return p.distance_to(Geometry2D.get_closest_point_to_segment(p, a, b)) < width * 0.5


# A tick box: an outline when off, filled with a tick in it when on.
func _tick_icon(size: int, color: Color, on: bool) -> ImageTexture:
	var s := float(size)
	return _icon(size, size, func(p: Vector2) -> Color:
		var d := _round_rect(p, Rect2(1, 1, s - 2, s - 2), 3.0)
		if d > 0.0:
			return CLEAR
		if not on:
			return color if d > -1.5 else CLEAR
		if _near_line(p, Vector2(s * 0.27, s * 0.52), Vector2(s * 0.44, s * 0.68), 2.2) or _near_line(p, Vector2(s * 0.44, s * 0.68), Vector2(s * 0.74, s * 0.33), 2.2):
			return ON_ACCENT
		return color)


# The box of a group that is only partly ticked.
func _mixed_icon(size: int, color: Color) -> ImageTexture:
	var s := float(size)
	return _icon(size, size, func(p: Vector2) -> Color:
		var d := _round_rect(p, Rect2(1, 1, s - 2, s - 2), 3.0)
		if d > 0.0:
			return CLEAR
		return color if d > -1.5 or _near_line(p, Vector2(s * 0.3, s * 0.5), Vector2(s * 0.7, s * 0.5), 2.4) else CLEAR)


# The on/off switch: a pill with a knob that sits left (off) or right (on).
func _switch_icon(on: bool, enabled: bool) -> ImageTexture:
	var slot := (ACCENT if on else TEXT_DIM) if enabled else TEXT_OFF
	return _icon(48, 26, func(p: Vector2) -> Color:
		var d := _round_rect(p, Rect2(1, 1, 46, 24), 12.0)
		if d > 0.0:
			return CLEAR
		if p.distance_to(Vector2(35.0 if on else 13.0, 13.0)) < 8.5:
			return ON_ACCENT if on else slot
		return slot if on or d > -1.3 else FIELD)


func _arrow_icon(color: Color) -> ImageTexture:
	return _icon(14, 14, func(p: Vector2) -> Color:
		return color if _near_line(p, Vector2(2.5, 5), Vector2(7, 9.5), 2.0) or _near_line(p, Vector2(7, 9.5), Vector2(11.5, 5), 2.0) else CLEAR)


func _radio_icon(size: int, color: Color, on: bool) -> ImageTexture:
	var half := size * 0.5
	return _icon(size, size, func(p: Vector2) -> Color:
		var d := p.distance_to(Vector2(half, half))
		if d > half - 1.0:
			return CLEAR
		return color if d > half - 2.6 or (on and d < half - 4.5) else CLEAR)


func _knob_icon(size: int, color: Color) -> ImageTexture:
	return _icon(size, size, func(p: Vector2) -> Color:
		return color if p.distance_to(Vector2(size, size) * 0.5) < size * 0.5 - 1.0 else CLEAR)


func _cross_icon(color: Color) -> ImageTexture:
	return _icon(18, 18, func(p: Vector2) -> Color:
		var q := p - Vector2(9, 9)
		return color if absf(absf(q.x) - absf(q.y)) < 1.1 and absf(q.x) < 5.5 else CLEAR)


# --- Labels -----------------------------------------------------------------------------------------------------

func _labels() -> void:
	_colors(&"Label", {"font_color": TEXT})
	_constants(&"Label", {"line_spacing": 2})

	# The heading of a card: "Match setup".
	theme.set_type_variation(&"HeaderLabel", &"Label")
	theme.set_font(&"font", &"HeaderLabel", display)
	theme.set_font_size(&"font_size", &"HeaderLabel", SIZE_HEADER)

	# Big names: the selected map, a screen's title.
	theme.set_type_variation(&"TitleLabel", &"Label")
	theme.set_font(&"font", &"TitleLabel", display)
	theme.set_font_size(&"font_size", &"TitleLabel", SIZE_TITLE)

	# The game's name, small in the top bar and large (its size set in the scene) on the login screen.
	theme.set_type_variation(&"LogoLabel", &"Label")
	var logo := FontVariation.new()
	logo.base_font = load(FONT_DIR + "BarlowCondensed-Bold.ttf")
	logo.spacing_glyph = 1
	theme.set_font(&"font", &"LogoLabel", logo)
	theme.set_font_size(&"font_size", &"LogoLabel", 34)

	theme.set_type_variation(&"StrongLabel", &"Label")
	theme.set_font(&"font", &"StrongLabel", body_semi)

	theme.set_type_variation(&"DimLabel", &"Label")
	theme.set_color(&"font_color", &"DimLabel", TEXT_DIM)

	_colors(&"RichTextLabel", {"default_color": TEXT, "font_selected_color": TEXT_BRIGHT, "selection_color": Color(ACCENT, 0.3)})
	theme.set_font(&"normal_font", &"RichTextLabel", body)
	theme.set_font(&"bold_font", &"RichTextLabel", body_semi)
	var slanted := FontVariation.new()
	slanted.base_font = body
	slanted.variation_transform = Transform2D(Vector2(1, 0), Vector2(0.2, 1), Vector2.ZERO)
	theme.set_font(&"italics_font", &"RichTextLabel", slanted)
	theme.set_constant(&"line_separation", &"RichTextLabel", 4)

	_styles(&"HSeparator", {"separator": _line_style(false)})
	_constants(&"HSeparator", {"separation": 1})
	_styles(&"VSeparator", {"separator": _line_style(true)})
	_constants(&"VSeparator", {"separation": 1})


func _line_style(vertical: bool) -> StyleBoxLine:
	var line := StyleBoxLine.new()
	line.color = LINE
	line.thickness = 1
	line.vertical = vertical
	return line


# --- Buttons ----------------------------------------------------------------------------------------------------

func _buttons() -> void:
	var margin := [20, 8, 20, 8]
	var button_styles := {
		"normal": _box(FIELD, LINE, 1, margin),
		"hover": _box(FIELD.lightened(0.07), TEXT_OFF, 1, margin),
		"pressed": _box(BACKGROUND, ACCENT, 1, margin),
		"hover_pressed": _box(FIELD, ACCENT, 1, margin),
		"disabled": _box(PANEL, LINE, 1, margin),
		"focus": _box(CLEAR, ACCENT, 1, margin),
	}
	var button_colors := {
		"font_color": TEXT,
		"font_hover_color": TEXT_BRIGHT,
		"font_pressed_color": TEXT_BRIGHT,
		"font_hover_pressed_color": TEXT_BRIGHT,
		"font_focus_color": TEXT,
		"font_disabled_color": TEXT_OFF,
		"icon_normal_color": TEXT,
		"icon_hover_color": TEXT_BRIGHT,
		"icon_pressed_color": ACCENT,
		"icon_hover_pressed_color": ACCENT,
		"icon_disabled_color": TEXT_OFF,
	}
	for type in [&"Button", &"MenuButton", &"OptionButton"]:
		_styles(type, button_styles)
		_colors(type, button_colors)
		theme.set_font(&"font", type, body_semi)
		theme.set_font_size(&"font_size", type, SIZE_BODY)
	_constants(&"Button", {"h_separation": 8})
	# A picker is a field, so its text sits closer to the edge than a button's.
	var field_margin := [12, 7, 12, 7]
	for key in button_styles:
		var style: StyleBoxFlat = button_styles[key].duplicate()
		style.content_margin_left = field_margin[0]
		style.content_margin_top = field_margin[1]
		style.content_margin_right = field_margin[2]
		style.content_margin_bottom = field_margin[3]
		theme.set_stylebox(key, &"OptionButton", style)
	theme.set_font(&"font", &"OptionButton", body)
	theme.set_icon(&"arrow", &"OptionButton", _arrow_icon(TEXT_DIM))
	_constants(&"OptionButton", {"arrow_margin": 12, "h_separation": 8, "modulate_arrow": 0})

	# The one action a screen is for: Host, Join, Log in. AccentButton is the same thing at the size of an ordinary
	# button, for the main one in a row (Edit).
	for type in [&"PrimaryButton", &"AccentButton"]:
		theme.set_type_variation(type, &"Button")
		_styles(type, {
			"normal": _box(ACCENT, ACCENT, 1, margin),
			"hover": _box(ACCENT.lightened(0.2), ACCENT.lightened(0.2), 1, margin),
			"pressed": _box(ACCENT.darkened(0.15), ACCENT.darkened(0.15), 1, margin),
			"disabled": _box(FIELD, LINE, 1, margin),
			"focus": _box(CLEAR, TEXT_BRIGHT, 1, margin),
		})
		_colors(type, {
			"font_color": ON_ACCENT,
			"font_hover_color": ON_ACCENT,
			"font_pressed_color": ON_ACCENT,
			"font_focus_color": ON_ACCENT,
			"font_disabled_color": TEXT_OFF,
		})
	theme.set_font_size(&"font_size", &"PrimaryButton", 21)

	# Can't be undone (Delete): an ordinary button until the mouse is on it.
	theme.set_type_variation(&"DangerButton", &"Button")
	_styles(&"DangerButton", {
		"hover": _box(FIELD, RED, 1, margin),
		"pressed": _box(BACKGROUND, RED, 1, margin),
	})
	_colors(&"DangerButton", {"font_hover_color": RED, "font_pressed_color": RED})

	# Quiet buttons for the top bar: just the word.
	theme.set_type_variation(&"GhostButton", &"Button")
	var ghost := _empty([12, 8, 12, 8])
	_styles(&"GhostButton", {"normal": ghost, "hover": ghost, "pressed": ghost, "hover_pressed": ghost, "disabled": ghost, "focus": ghost})
	theme.set_font(&"font", &"GhostButton", body)
	_colors(&"GhostButton", {"font_color": TEXT_DIM, "font_pressed_color": TEXT_BRIGHT, "font_focus_color": TEXT_DIM})

	# The three screens along the top. The line under the chosen one is drawn by index.gd, so it can slide.
	theme.set_type_variation(&"NavButton", &"Button")
	var nav := _empty([0, 0, 0, 0])
	_styles(&"NavButton", {"normal": nav, "hover": nav, "pressed": nav, "hover_pressed": nav, "disabled": nav, "focus": nav})
	theme.set_font_size(&"font_size", &"NavButton", 19)
	_colors(&"NavButton", {"font_color": TEXT_DIM, "font_hover_color": TEXT, "font_focus_color": TEXT_DIM})

	# The line under the chosen one, which slides (see index.gd), and the colour for scripts that need it.
	theme.set_type_variation(&"NavLine", &"Panel")
	_styles(&"NavLine", {"panel": _box(ACCENT, CLEAR, 0, [0, 0, 0, 0], 0)})
	theme.set_color(&"accent", &"Menu", ACCENT)

	# The tabs inside a card (Rules / Loadout / Drops), which carry their own line.
	theme.set_type_variation(&"TabButton", &"NavButton")
	var tab_margin := [0, 8, 0, 8]
	var tab_on := _box(CLEAR, ACCENT, [0, 0, 0, 3], tab_margin, 0)
	var tab_off := _box(CLEAR, CLEAR, [0, 0, 0, 3], tab_margin, 0)
	_styles(&"TabButton", {"normal": tab_off, "hover": tab_off, "pressed": tab_on, "hover_pressed": tab_on, "disabled": tab_off, "focus": _empty(tab_margin)})
	theme.set_font_size(&"font_size", &"TabButton", SIZE_BODY)


# --- Tick boxes and switches ------------------------------------------------------------------------------------

func _toggles() -> void:
	var toggle_colors := {
		"font_color": TEXT,
		"font_hover_color": TEXT_BRIGHT,
		"font_pressed_color": TEXT,
		"font_hover_pressed_color": TEXT_BRIGHT,
		"font_focus_color": TEXT,
		"font_disabled_color": TEXT_OFF,
	}
	var pad := _empty([0, 6, 0, 6])
	for type in [&"CheckBox", &"CheckButton"]:
		_styles(type, {"normal": pad, "pressed": pad, "hover": pad, "hover_pressed": pad, "disabled": pad, "focus": pad})
		_colors(type, toggle_colors)
		_constants(type, {"h_separation": 12})
		theme.set_font(&"font", type, body)

	# check_list.gd borrows these for its rows, and "indeterminate" for a partly ticked group.
	theme.set_icon(&"unchecked", &"CheckBox", _tick_icon(20, TEXT_DIM, false))
	theme.set_icon(&"checked", &"CheckBox", _tick_icon(20, ACCENT, true))
	theme.set_icon(&"unchecked_disabled", &"CheckBox", _tick_icon(20, TEXT_OFF, false))
	theme.set_icon(&"checked_disabled", &"CheckBox", _tick_icon(20, TEXT_OFF, true))
	theme.set_icon(&"indeterminate", &"CheckBox", _mixed_icon(20, ACCENT))

	# A switch, with its label on the left and the switch on the right.
	for mirrored in ["", "_mirrored"]:
		theme.set_icon("checked" + mirrored, &"CheckButton", _switch_icon(true, true))
		theme.set_icon("unchecked" + mirrored, &"CheckButton", _switch_icon(false, true))
		theme.set_icon("checked_disabled" + mirrored, &"CheckButton", _switch_icon(true, false))
		theme.set_icon("unchecked_disabled" + mirrored, &"CheckButton", _switch_icon(false, false))


# --- Text fields ------------------------------------------------------------------------------------------------

func _fields() -> void:
	var margin := [14, 9, 14, 9]
	for type in [&"LineEdit", &"TextEdit"]:
		_styles(type, {
			"normal": _box(FIELD, TEXT_OFF, 1, margin),
			"focus": _box(FIELD, ACCENT, 1, margin),
			"read_only": _box(BACKGROUND, LINE, 1, margin),
		})
		_colors(type, {
			"font_color": TEXT,
			"font_placeholder_color": TEXT_DIM,
			"font_uneditable_color": TEXT_DIM,
			"font_readonly_color": TEXT_DIM,
			"font_selected_color": TEXT_BRIGHT,
			"caret_color": ACCENT,
			"selection_color": Color(ACCENT, 0.35),
		})


# --- Lists ------------------------------------------------------------------------------------------------------

func _lists() -> void:
	var row := [0, 0, 0, 0]
	var selected := _box(SELECTED, CLEAR, 0, row, 0)
	var hovered := _box(Color(SELECTED, 0.5), CLEAR, 0, row, 0)
	var title := _box(CLEAR, LINE, [0, 0, 0, 1], [8, 8, 8, 8], 0)
	var list_colors := {
		"font_color": TEXT,
		"font_hovered_color": TEXT_BRIGHT,
		"font_hovered_dimmed_color": TEXT,
		"font_selected_color": TEXT_BRIGHT,
		"font_hovered_selected_color": TEXT_BRIGHT,
		"font_disabled_color": TEXT_OFF,
		"guide_color": LINE,
		"title_button_color": TEXT_DIM,
		"relationship_line_color": CLEAR,
		"children_hl_line_color": CLEAR,
		"parent_hl_line_color": CLEAR,
	}
	var list_styles := {
		"panel": _empty(),
		"focus": _empty(),
		"selected": selected,
		"selected_focus": selected,
		"hovered": hovered,
		"hovered_dimmed": hovered,
		"hovered_selected": selected,
		"hovered_selected_focus": selected,
		"cursor": _empty(),
		"cursor_unfocused": _empty(),
	}
	for type in [&"Tree", &"ItemList"]:
		_styles(type, list_styles)
		_colors(type, list_colors)
		theme.set_font(&"font", type, body)
	_styles(&"Tree", {"title_button_normal": title, "title_button_hover": title, "title_button_pressed": title})
	_constants(&"Tree", {
		"v_separation": 16,
		"h_separation": 0,
		"inner_item_margin_left": 8,
		"inner_item_margin_right": 8,
		"item_margin": 0,
		"draw_guides": 1,
		"draw_relationship_lines": 0,
	})
	theme.set_font(&"title_button_font", &"Tree", body)
	theme.set_font_size(&"title_button_font_size", &"Tree", 17)
	_constants(&"ItemList", {"v_separation": 16, "h_separation": 8})


# --- Panels -----------------------------------------------------------------------------------------------------

func _panels() -> void:
	# The card.
	_styles(&"PanelContainer", {"panel": _box(PANEL, LINE, 1, [PAD, PAD, PAD, PAD])})
	_styles(&"Panel", {"panel": _box(PANEL, LINE, 1, [0, 0, 0, 0])})

	theme.set_type_variation(&"LoginCard", &"PanelContainer")
	_styles(&"LoginCard", {"panel": _box(PANEL, LINE, 1, [40, 40, 40, 40])})
	# A screen that is not a card itself but has cards in it (Settings, Credits).
	theme.set_type_variation(&"BarePanel", &"PanelContainer")
	_styles(&"BarePanel", {"panel": _empty()})

	# A darker well inside a card: behind a picture.
	theme.set_type_variation(&"InsetPanel", &"Panel")
	_styles(&"InsetPanel", {"panel": _box(Color("05080e"), CLEAR, 0)})

	# The strips along the top and bottom of the screen.
	theme.set_type_variation(&"TopBar", &"PanelContainer")
	_styles(&"TopBar", {"panel": _box(CLEAR, LINE, [0, 0, 0, 1], [40, 0, 28, 0], 0)})
	theme.set_type_variation(&"StatusBar", &"PanelContainer")
	_styles(&"StatusBar", {"panel": _box(CLEAR, LINE, [0, 1, 0, 0], [40, 8, 40, 8], 0)})

	_styles(&"ScrollContainer", {"panel": _empty(), "focus": _empty()})

	# Tabs are only seen on the Settings screen; the three main screens hide theirs and use the top bar.
	for type in [&"TabContainer", &"TabBar"]:
		_styles(type, {
			"tab_selected": _box(CLEAR, ACCENT, [0, 0, 0, 3], [12, 8, 12, 8], 0),
			"tab_hovered": _box(CLEAR, CLEAR, [0, 0, 0, 3], [12, 8, 12, 8], 0),
			"tab_unselected": _box(CLEAR, CLEAR, [0, 0, 0, 3], [12, 8, 12, 8], 0),
			"tab_disabled": _box(CLEAR, CLEAR, [0, 0, 0, 3], [12, 8, 12, 8], 0),
			"tab_focus": _empty(),
		})
		_colors(type, {"font_selected_color": TEXT_BRIGHT, "font_hovered_color": TEXT, "font_unselected_color": TEXT_DIM, "font_disabled_color": TEXT_OFF})
		theme.set_font(&"font", type, body_semi)
		theme.set_font_size(&"font_size", type, SIZE_BODY)
	_styles(&"TabContainer", {"panel": _empty([0, PAD, 0, 0]), "tabbar_background": _box(CLEAR, LINE, [0, 0, 0, 1], [0, 0, 0, 0], 0)})
	_constants(&"TabContainer", {"side_margin": 0})


# --- Scroll bars, sliders, progress -----------------------------------------------------------------------------

func _bars() -> void:
	for type in [&"VScrollBar", &"HScrollBar"]:
		var thin := [4, 0, 4, 0] if type == &"VScrollBar" else [0, 4, 0, 4]
		_styles(type, {
			"scroll": _empty(thin),
			"scroll_focus": _empty(thin),
			"grabber": _box(LINE, CLEAR, 0, thin, 4),
			"grabber_highlight": _box(TEXT_OFF, CLEAR, 0, thin, 4),
			"grabber_pressed": _box(TEXT_DIM, CLEAR, 0, thin, 4),
		})

	var track := [0, 2, 0, 2]
	_styles(&"HSlider", {
		"slider": _box(LINE, CLEAR, 0, track, 2),
		"grabber_area": _box(ACCENT, CLEAR, 0, track, 2),
		"grabber_area_highlight": _box(ACCENT, CLEAR, 0, track, 2),
	})
	theme.set_icon(&"grabber", &"HSlider", _knob_icon(18, TEXT))
	theme.set_icon(&"grabber_highlight", &"HSlider", _knob_icon(18, TEXT_BRIGHT))
	theme.set_icon(&"grabber_disabled", &"HSlider", _knob_icon(18, TEXT_OFF))


# --- Popups, tooltips and dialogs -------------------------------------------------------------------------------

func _popups() -> void:
	var popup_panel := _box(PANEL, TEXT_OFF, 1, [4, 4, 4, 4])
	_styles(&"PopupMenu", {
		"panel": popup_panel,
		"hover": _box(LINE, CLEAR, 0, [0, 0, 0, 0]),
		"separator": _line_style(false),
	})
	_colors(&"PopupMenu", {
		"font_color": TEXT,
		"font_hover_color": TEXT_BRIGHT,
		"font_disabled_color": TEXT_OFF,
		"font_separator_color": TEXT_DIM,
		"font_accelerator_color": TEXT_DIM,
	})
	_constants(&"PopupMenu", {"v_separation": 10, "h_separation": 10, "item_start_padding": 12, "item_end_padding": 16})
	theme.set_font(&"font", &"PopupMenu", body)
	theme.set_icon(&"radio_unchecked", &"PopupMenu", _radio_icon(16, TEXT_DIM, false))
	theme.set_icon(&"radio_checked", &"PopupMenu", _radio_icon(16, ACCENT, true))
	theme.set_icon(&"radio_unchecked_disabled", &"PopupMenu", _radio_icon(16, TEXT_OFF, false))
	theme.set_icon(&"radio_checked_disabled", &"PopupMenu", _radio_icon(16, TEXT_OFF, true))
	theme.set_icon(&"unchecked", &"PopupMenu", _tick_icon(16, TEXT_DIM, false))
	theme.set_icon(&"checked", &"PopupMenu", _tick_icon(16, ACCENT, true))
	_styles(&"PopupPanel", {"panel": popup_panel})

	_styles(&"TooltipPanel", {"panel": _box(FIELD, TEXT_OFF, 1, [14, 10, 14, 10])})
	theme.set_color(&"font_color", &"TooltipLabel", TEXT)
	theme.set_font(&"font", &"TooltipLabel", body)
	theme.set_font_size(&"font_size", &"TooltipLabel", 17)

	# Dialogs (the game draws them inside its own window). The frame is one box behind both the title strip and
	# the body, pushed out past the body by its expand margins; the title strip is the 44 pixels on top.
	const TITLE_HEIGHT := 44
	for key in ["embedded_border", "embedded_unfocused_border"]:
		var frame := _box(PANEL, TEXT_OFF if key == "embedded_border" else LINE, 1, [0, 0, 0, 0])
		frame.expand_margin_left = 8
		frame.expand_margin_right = 8
		frame.expand_margin_bottom = 8
		frame.expand_margin_top = TITLE_HEIGHT
		frame.shadow_color = Color(0, 0, 0, 0.5)
		frame.shadow_size = 24
		theme.set_stylebox(key, &"Window", frame)
	_colors(&"Window", {"title_color": TEXT, "title_outline_modulate": CLEAR})
	_constants(&"Window", {"title_height": TITLE_HEIGHT, "close_h_offset": 22, "close_v_offset": 31, "resize_margin": 6})
	theme.set_font(&"title_font", &"Window", display)
	theme.set_font_size(&"title_font_size", &"Window", 24)
	theme.set_icon(&"close", &"Window", _cross_icon(TEXT_DIM))
	theme.set_icon(&"close_pressed", &"Window", _cross_icon(ACCENT))
	_styles(&"AcceptDialog", {"panel": _box(CLEAR, CLEAR, 0, [16, 16, 16, 16])})
	_constants(&"AcceptDialog", {"buttons_separation": 12, "buttons_min_width": 120, "buttons_min_height": 44})
