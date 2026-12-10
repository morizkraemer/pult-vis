class_name UI
extends RefCounted
## Colours, theme and small widget helpers for the editor (dark, like Pult).

const BG := Color("#101215")
const PANEL := Color("#16191d")
const BAR := Color("#1a1d22")
const FIELD := Color("#0f1114")
const BTN := Color("#22262c")
const BTN_ON := Color("#2d323a")
const LINE := Color("#2a2e35")
const EDGE := Color("#3a3f48")
const TEXT := Color("#d8dde5")
const DIM := Color("#8a93a0")
const YELLOW := Color("#e8c547")
const RED := Color("#e85a5a")
const GREEN := Color("#4cc38a")
const BLUE := Color("#5b9be8")
const SEL_ROW := Color("#2a2716")

const TOUCH := 40   # min button height (px)


static func box(bg: Color, border := Color(0, 0, 0, 0), radius := 6, pad := 8) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.set_corner_radius_all(radius)
	if border.a > 0.0:
		s.border_color = border
		s.set_border_width_all(1)
	s.content_margin_left = pad
	s.content_margin_right = pad
	s.content_margin_top = 4
	s.content_margin_bottom = 4
	return s


static func make_theme() -> Theme:
	var t := Theme.new()
	t.default_font_size = 13
	t.set_color("font_color", "Label", TEXT)
	for cls in ["Button", "OptionButton", "CheckButton", "MenuButton"]:
		t.set_stylebox("normal", cls, box(BTN, EDGE))
		t.set_stylebox("hover", cls, box(BTN_ON, EDGE))
		t.set_stylebox("pressed", cls, box(BTN_ON, YELLOW))
		t.set_stylebox("hover_pressed", cls, box(BTN_ON, YELLOW))
		t.set_stylebox("focus", cls, StyleBoxEmpty.new())
		t.set_stylebox("disabled", cls, box(Color("#1c1f24"), LINE))
		t.set_color("font_color", cls, TEXT)
		t.set_color("font_pressed_color", cls, Color.WHITE)
		t.set_color("font_hover_color", cls, Color.WHITE)
		t.set_color("font_hover_pressed_color", cls, Color.WHITE)
		t.set_color("font_disabled_color", cls, Color("#5c636e"))
	for cls in ["LineEdit", "SpinBox"]:
		t.set_stylebox("normal", cls, box(FIELD, EDGE, 5))
		t.set_stylebox("focus", cls, box(FIELD, YELLOW, 5))
		t.set_stylebox("read_only", cls, box(FIELD, LINE, 5))
		t.set_color("font_color", cls, TEXT)
		t.set_color("font_placeholder_color", cls, Color("#6a727e"))
	t.set_stylebox("panel", "Panel", box(PANEL, Color(0, 0, 0, 0), 0))
	t.set_stylebox("panel", "PanelContainer", box(PANEL, Color(0, 0, 0, 0), 0))
	t.set_stylebox("panel", "Tree", box(PANEL, Color(0, 0, 0, 0), 0, 0))
	t.set_stylebox("focus", "Tree", StyleBoxEmpty.new())
	t.set_stylebox("selected", "Tree", box(SEL_ROW, Color(0, 0, 0, 0), 0))
	t.set_stylebox("selected_focus", "Tree", box(SEL_ROW, Color(0, 0, 0, 0), 0))
	t.set_stylebox("cursor", "Tree", StyleBoxEmpty.new())
	t.set_stylebox("cursor_unfocused", "Tree", StyleBoxEmpty.new())
	t.set_color("font_color", "Tree", TEXT)
	t.set_color("font_selected_color", "Tree", Color.WHITE)
	t.set_color("guide_color", "Tree", Color(0, 0, 0, 0))
	t.set_constant("v_separation", "Tree", 8)
	t.set_constant("item_margin", "Tree", 14)
	t.set_stylebox("title_button_normal", "Tree", box(PANEL, Color(0, 0, 0, 0), 0))
	t.set_color("title_button_color", "Tree", DIM)
	t.set_stylebox("slider", "HSlider", box(BTN_ON, Color(0, 0, 0, 0), 3, 0))
	t.set_stylebox("grabber_area", "HSlider", box(DIM, Color(0, 0, 0, 0), 3, 0))
	t.set_stylebox("grabber_area_highlight", "HSlider", box(TEXT, Color(0, 0, 0, 0), 3, 0))
	t.set_stylebox("panel", "PopupMenu", box(BAR, EDGE, 6))
	t.set_color("font_color", "PopupMenu", TEXT)
	t.set_stylebox("panel", "TooltipPanel", box(BAR, EDGE, 4))
	return t


static func button(text: String, cb: Callable = Callable(), toggle := false, min_w := 0) -> Button:
	var b := Button.new()
	b.text = text
	b.toggle_mode = toggle
	b.custom_minimum_size = Vector2(min_w, TOUCH)
	b.focus_mode = Control.FOCUS_NONE
	if cb.is_valid():
		if toggle:
			b.toggled.connect(func(_on): cb.call())
		else:
			b.pressed.connect(cb)
	return b


static func label(text: String, color := TEXT, size := 13) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", color)
	l.add_theme_font_size_override("font_size", size)
	return l


static func caps(text: String) -> Label:
	return label(text.to_upper(), DIM, 11)


static func panel(bg: Color, border := Color(0, 0, 0, 0), radius := 0, pad := 0) -> PanelContainer:
	var p := PanelContainer.new()
	var s := box(bg, border, radius, pad)
	s.content_margin_top = pad
	s.content_margin_bottom = pad
	p.add_theme_stylebox_override("panel", s)
	return p


static func hbox(sep := 6) -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", sep)
	return h


static func vbox(sep := 6) -> VBoxContainer:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", sep)
	return v


static func spacer() -> Control:
	var c := Control.new()
	c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return c


## Segmented control: returns the HBox; `on_pick(value)` gets the chosen value.
static func segmented(options: Array, current, on_pick: Callable) -> HBoxContainer:
	var h := hbox(0)
	var group := ButtonGroup.new()
	for o in options:
		var b := button(String(o[1]), Callable(), true)
		b.button_group = group
		b.button_pressed = o[0] == current
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var v = o[0]
		b.pressed.connect(func(): on_pick.call(v))
		h.add_child(b)
	return h


## Number field showing "mixed" when `value` is null. `on_set(float)`.
static func num_field(prefix: String, value, on_set: Callable, color := DIM, fmt := "%.2f") -> LineEdit:
	var e := LineEdit.new()
	e.custom_minimum_size = Vector2(0, 34)
	e.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	e.placeholder_text = prefix + " mixed"
	e.text = (fmt % value) if value != null else ""
	e.select_all_on_focus = true
	e.tooltip_text = prefix
	var lab := label(prefix, color, 12)
	lab.position = Vector2(7, 8)
	lab.mouse_filter = Control.MOUSE_FILTER_IGNORE
	e.add_child(lab)
	e.add_theme_constant_override("minimum_character_width", 3)
	var st := box(FIELD, EDGE, 5)
	st.content_margin_left = 8 + prefix.length() * 9
	e.add_theme_stylebox_override("normal", st)
	var orig := [e.text]
	var apply := func(_t = null):
		var t := e.text.strip_edges()
		if t != orig[0] and t.is_valid_float():
			orig[0] = t
			on_set.call(float(t))
		elif t != orig[0]:
			e.text = orig[0]  # not a number: back to the value
	e.text_submitted.connect(func(t):
		apply.call(t)
		e.release_focus())
	e.focus_exited.connect(apply)
	return e

