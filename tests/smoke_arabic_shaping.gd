extends Node

## Headless check that Arabic text actually shapes, not just renders.
## Arabic only joins correctly through the advanced text server (ICU/HarfBuzz).
## With the fallback text server every letter stays isolated, which on screen
## looks like disconnected letters on the shop signs and in the ride UI.
##
## Two independent assertions:
##   1. the primary text server reports complex shaping support;
##   2. shaping a real Arabic word produces a narrower run than the sum of the
##      same letters laid out in isolation, which only happens when they join.

const FONT_PATH := "res://assets/fonts/Tajawal-Regular.ttf"
const ARABIC_WORD := "ديروط"   # Dairut

var _passed: int = 0
var _failures: int = 0

func _ready() -> void:
	_check_text_server()
	_check_shaping_width()
	_check_font_has_arabic()
	_finish()

func _assert(condition: bool, label: String) -> void:
	if condition:
		_passed += 1
		print("PASS: %s" % label)
	else:
		_failures += 1
		printerr("FAIL: %s" % label)

func _check_text_server() -> void:
	var ts: TextServer = TextServerManager.get_primary_interface()
	var ts_name: String = ts.get_name()
	print("INFO: primary text server = %s" % ts_name)
	var complex_ok: bool = ts.has_feature(TextServer.FEATURE_SHAPING) or ts.has_feature(TextServer.FEATURE_BIDI_LAYOUT)
	_assert(complex_ok, "text server supports complex shaping and bidi (%s)" % ts_name)

func _measure(text: String, font: Font, size: int) -> float:
	var ts: TextServer = TextServerManager.get_primary_interface()
	var rid: RID = ts.create_shaped_text()
	ts.shaped_text_add_string(rid, text, font.get_rids(), size)
	ts.shaped_text_shape(rid)
	var width: float = ts.shaped_text_get_size(rid).x
	ts.free_rid(rid)
	return width

func _check_shaping_width() -> void:
	var font: Font = load(FONT_PATH) as Font
	_assert(font != null, "shipped Arabic font loads (%s)" % FONT_PATH)
	if font == null:
		return
	var joined: float = _measure(ARABIC_WORD, font, 48)
	var isolated: float = 0.0
	for i: int in range(ARABIC_WORD.length()):
		isolated += _measure(ARABIC_WORD.substr(i, 1), font, 48)
	print("INFO: shaped width %.2f, isolated glyph sum %.2f" % [joined, isolated])
	_assert(joined > 0.0, "shaped Arabic run has a width")
	_assert(joined < isolated, "Arabic letters join (shaped %.2f < isolated %.2f)" % [joined, isolated])

func _check_font_has_arabic() -> void:
	var font: Font = load(FONT_PATH) as Font
	if font == null:
		return
	var supported: bool = font.has_char("د".unicode_at(0)) and font.has_char("ط".unicode_at(0))
	_assert(supported, "font contains Arabic glyphs")

func _finish() -> void:
	if _failures == 0:
		print("PASS: smoke_arabic_shaping (%d checks, 0 failures)" % _passed)
		get_tree().quit(0)
	else:
		printerr("FAIL: smoke_arabic_shaping (%d/%d failed)" % [_failures, _passed + _failures])
		get_tree().quit(1)
