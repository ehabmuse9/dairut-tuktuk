class_name RideUI
extends CanvasLayer

const OFFER_TITLE_TEXT: String = "زبون على الرصيف"
const OFFER_MESSAGE_FORMAT: String = "عايز أوصل قدام، بـ %d جنيه\nمحاولة فصال واحدة وممكن يرفض (%d%% قبول)"
const OFFER_REFUSED_MESSAGE_FORMAT: String = "الزبون رفض الزيادة، العرض ثابت على %d جنيه"
const RIDE_BUTTON_FORMAT: String = "اركب (%d جنيه)"
const HAGGLE_BUTTON_FORMAT: String = "فاصل على %d جنيه؟ (%d%%)"
const HAGGLE_SPENT_BUTTON_TEXT: String = "تمت المحاولة"
const LEAVE_BUTTON_TEXT: String = "سيبه وامشي"
const SHIFT_TIME_FORMAT: String = "%02d:%02d"
const HUD_SHIFT_ONLY_FORMAT: String = "وقت الشفت %s"
const HUD_DISTANCE_AND_TIME_FORMAT: String = "فاضل %d متر | %s"
const RESULT_TITLE_TEXT: String = "وصلنا بالسلامة!"
const RESULT_FARE_FORMAT: String = "كسبت %d جنيه\nإجمالي الشفت: %d جنيه | المشاوير: %d"
const NEXT_RIDE_BUTTON_TEXT: String = "المشوار اللي بعده"
const SHIFT_RESULT_TITLE_TEXT: String = "انتهى الشفت!"
const SHIFT_OUTCOME_EARNED_TEXT: String = "النتيجة: شفت ناجح"
const SHIFT_OUTCOME_EMPTY_TEXT: String = "النتيجة: مفيش مشاوير مكتملة"
const SHIFT_RESULT_SUMMARY_FORMAT: String = "إجمالي الأجرة: %d جنيه\nالمشاوير المكتملة: %d\nمفاوضات مرفوضة: %d\nمتروكة: %d | ملغاة: %d\n%s"
const RESTART_SHIFT_BUTTON_TEXT: String = "ابدأ شفت جديد"

@export var ride_manager_path: NodePath
@export var offer_overlay_path: NodePath
@export var result_overlay_path: NodePath
@export var distance_hud_path: NodePath
@export var distance_label_path: NodePath
@export var ride_button_path: NodePath
@export var haggle_button_path: NodePath
@export var leave_button_path: NodePath
@export var result_fare_label_path: NodePath
@export var replay_button_path: NodePath

var _ride_manager: RideManager
var _offer_overlay: Control
var _offer_title_label: Label
var _offer_message_label: Label
var _result_overlay: Control
var _result_title_label: Label
var _distance_hud: Control
var _distance_label: Label
var _ride_button: TouchActionButton
var _haggle_button: TouchActionButton
var _leave_button: TouchActionButton
var _result_fare_label: Label
var _replay_button: TouchActionButton
var _wait_ring: Node3D
var _last_distance_meters: int = 0
var _last_shift_seconds_remaining: float = 0.0


func _ready() -> void:
	_resolve_nodes()
	_configure_static_ui()
	_connect_signals()
	if _ride_manager != null:
		_last_shift_seconds_remaining = _ride_manager.shift_remaining
		_apply_phase(_ride_manager.trip_phase)
	else:
		_apply_phase(RideManager.Phase.WAITING_FOR_PICKUP)


func _resolve_nodes() -> void:
	_ride_manager = get_node_or_null(ride_manager_path) as RideManager
	_offer_overlay = get_node_or_null(offer_overlay_path) as Control
	_result_overlay = get_node_or_null(result_overlay_path) as Control
	_distance_hud = get_node_or_null(distance_hud_path) as Control
	_distance_label = get_node_or_null(distance_label_path) as Label
	_ride_button = get_node_or_null(ride_button_path) as TouchActionButton
	_haggle_button = get_node_or_null(haggle_button_path) as TouchActionButton
	_leave_button = get_node_or_null(leave_button_path) as TouchActionButton
	_result_fare_label = get_node_or_null(result_fare_label_path) as Label
	_replay_button = get_node_or_null(replay_button_path) as TouchActionButton

	if _offer_overlay != null:
		var offer_card: Control = _offer_overlay.get_node_or_null("OfferCard") as Control
		if offer_card != null:
			_offer_title_label = offer_card.get_node_or_null("OfferTitle") as Label
			_offer_message_label = offer_card.get_node_or_null("OfferMessage") as Label

	if _result_overlay != null:
		var result_card: Control = _result_overlay.get_node_or_null("ResultCard") as Control
		if result_card != null:
			_result_title_label = result_card.get_node_or_null("ResultTitle") as Label

	if _ride_manager == null:
		push_error("RideUI: RideManager not found at '%s'" % ride_manager_path)
	if _offer_overlay == null:
		push_error("RideUI: offer overlay Control not found at '%s'" % offer_overlay_path)
	if _result_overlay == null:
		push_error("RideUI: result overlay Control not found at '%s'" % result_overlay_path)
	if _distance_hud == null:
		push_error("RideUI: distance HUD Control not found at '%s'" % distance_hud_path)
	if _distance_label == null:
		push_error("RideUI: distance Label not found at '%s'" % distance_label_path)
	if _ride_button == null:
		push_error("RideUI: ride TouchActionButton not found at '%s'" % ride_button_path)
	if _haggle_button == null:
		push_error("RideUI: haggle TouchActionButton not found at '%s'" % haggle_button_path)
	if _leave_button == null:
		push_error("RideUI: leave TouchActionButton not found at '%s'" % leave_button_path)
	if _result_fare_label == null:
		push_error("RideUI: result fare Label not found at '%s'" % result_fare_label_path)
	if _replay_button == null:
		push_error("RideUI: replay TouchActionButton not found at '%s'" % replay_button_path)
	if _offer_overlay != null:
		if _offer_title_label == null:
			push_error("RideUI: OfferTitle Label not found at '%s/OfferCard/OfferTitle'" % offer_overlay_path)
		if _offer_message_label == null:
			push_error("RideUI: OfferMessage Label not found at '%s/OfferCard/OfferMessage'" % offer_overlay_path)
	if _result_overlay != null:
		if _result_title_label == null:
			push_error("RideUI: ResultTitle Label not found at '%s/ResultCard/ResultTitle'" % result_overlay_path)

	if _ride_manager != null and not _ride_manager.passenger_path.is_empty():
		var passenger: Node3D = _ride_manager.get_node_or_null(_ride_manager.passenger_path) as Node3D
		if passenger != null:
			_wait_ring = passenger.get_node_or_null("WaitRing") as Node3D


func _configure_static_ui() -> void:
	if _distance_hud != null:
		_distance_hud.layout_direction = Control.LAYOUT_DIRECTION_RTL
	if _distance_label != null:
		_distance_label.text_direction = Control.TEXT_DIRECTION_AUTO
	if _result_fare_label != null:
		_result_fare_label.text_direction = Control.TEXT_DIRECTION_AUTO

	if _offer_overlay != null:
		var offer_card: Control = _offer_overlay.get_node_or_null("OfferCard") as Control
		if offer_card != null:
			offer_card.layout_direction = Control.LAYOUT_DIRECTION_RTL
	if _offer_title_label != null:
		_offer_title_label.text = OFFER_TITLE_TEXT
		_offer_title_label.text_direction = Control.TEXT_DIRECTION_AUTO
	if _offer_message_label != null:
		_offer_message_label.text_direction = Control.TEXT_DIRECTION_AUTO

	if _result_overlay != null:
		var result_card: Control = _result_overlay.get_node_or_null("ResultCard") as Control
		if result_card != null:
			result_card.layout_direction = Control.LAYOUT_DIRECTION_RTL
	if _result_title_label != null:
		_result_title_label.text = RESULT_TITLE_TEXT
		_result_title_label.text_direction = Control.TEXT_DIRECTION_AUTO

	var base_fare: int = 20
	var haggle_fare: int = 25
	if _ride_manager != null:
		base_fare = _ride_manager.base_fare
		haggle_fare = _ride_manager.haggle_fare

	_apply_button_text(_ride_button, RIDE_BUTTON_FORMAT % base_fare)
	_apply_button_text(_haggle_button, HAGGLE_BUTTON_FORMAT % [haggle_fare, _get_haggle_chance_percent()])
	_apply_button_text(_leave_button, LEAVE_BUTTON_TEXT)
	_apply_button_text(_replay_button, NEXT_RIDE_BUTTON_TEXT)


func _connect_signals() -> void:
	if _ride_manager == null:
		return

	if _ride_button != null:
		_ride_button.activated.connect(_ride_manager.request_accept_ride)
	if _haggle_button != null:
		_haggle_button.activated.connect(_ride_manager.request_haggle)
	if _leave_button != null:
		_leave_button.activated.connect(_ride_manager.request_leave)
	if _replay_button != null:
		_replay_button.activated.connect(_on_replay_button_activated)

	_ride_manager.phase_changed.connect(_on_phase_changed)
	_ride_manager.distance_updated.connect(_on_distance_updated)
	_ride_manager.ride_completed.connect(_on_ride_completed)
	_ride_manager.haggle_resolved.connect(_on_haggle_resolved)
	_ride_manager.shift_time_updated.connect(_on_shift_time_updated)
	_ride_manager.shift_ended.connect(_on_shift_ended)


func _on_replay_button_activated() -> void:
	if _ride_manager == null:
		return
	if _ride_manager.trip_phase == RideManager.Phase.SHIFT_RESULT:
		_ride_manager.request_restart_shift()
	else:
		_ride_manager.request_next_ride()


func _on_phase_changed(phase: RideManager.Phase) -> void:
	_apply_phase(phase)


func _on_distance_updated(distance_meters: float) -> void:
	_last_distance_meters = maxi(0, int(roundf(distance_meters)))
	_update_hud_label()


func _on_shift_time_updated(seconds_remaining: float) -> void:
	_last_shift_seconds_remaining = maxf(0.0, seconds_remaining)
	_update_hud_label()
	if (
		seconds_remaining <= 0.0
		and _ride_manager != null
		and _ride_manager.trip_phase == RideManager.Phase.RIDE_RESULT
		and _replay_button != null
	):
		_apply_button_text(_replay_button, RESTART_SHIFT_BUTTON_TEXT)


func _on_haggle_resolved(accepted: bool) -> void:
	if _ride_manager != null and _ride_manager.trip_phase == RideManager.Phase.OFFER_OPEN:
		_update_offer_panel()
	if not accepted:
		_apply_refusal_message()


func _on_ride_completed(fare_earned: int) -> void:
	_update_ride_result_card(fare_earned)


func _on_shift_ended(total_fare: int, rides_completed: int) -> void:
	_update_shift_result_card(total_fare, rides_completed)


func _apply_phase(phase: RideManager.Phase) -> void:
	var show_offer: bool = phase == RideManager.Phase.OFFER_OPEN
	var show_hud: bool = phase != RideManager.Phase.SHIFT_RESULT
	var show_ride_result: bool = phase == RideManager.Phase.RIDE_RESULT
	var show_shift_result: bool = phase == RideManager.Phase.SHIFT_RESULT
	var show_result: bool = show_ride_result or show_shift_result
	var ride_result_ends_shift: bool = (
		show_ride_result
		and _ride_manager != null
		and _ride_manager.shift_remaining <= 0.0
	)

	if _offer_overlay != null:
		_offer_overlay.visible = show_offer
	if _distance_hud != null:
		_distance_hud.visible = show_hud
	if _result_overlay != null:
		_result_overlay.visible = show_result

	if _ride_button != null:
		_ride_button.set_enabled(show_offer)
	if _leave_button != null:
		_leave_button.set_enabled(show_offer)
	if _haggle_button != null:
		var haggle_available: bool = show_offer
		if _ride_manager != null and _ride_manager.haggle_attempted:
			haggle_available = false
		_haggle_button.set_enabled(haggle_available)
	if _replay_button != null:
		_replay_button.set_enabled(show_ride_result or show_shift_result)
		if show_shift_result or ride_result_ends_shift:
			_apply_button_text(_replay_button, RESTART_SHIFT_BUTTON_TEXT)
		else:
			_apply_button_text(_replay_button, NEXT_RIDE_BUTTON_TEXT)

	if _wait_ring != null:
		_wait_ring.visible = (
			phase == RideManager.Phase.WAITING_FOR_PICKUP
			or phase == RideManager.Phase.PICKUP_LOCKOUT
		)

	if _ride_manager != null:
		_last_shift_seconds_remaining = _ride_manager.shift_remaining
		if phase == RideManager.Phase.RIDE_ACTIVE:
			_last_distance_meters = maxi(0, int(roundf(_ride_manager.get_distance_remaining())))

	if show_offer:
		_update_offer_panel()
	if show_hud:
		_update_hud_label()
	if show_ride_result and _ride_manager != null:
		_update_ride_result_card(_ride_manager.fare_earned)
	if show_shift_result and _ride_manager != null:
		_update_shift_result_card(_ride_manager.shift_total_fare, _ride_manager.completed_rides)


func _update_offer_panel() -> void:
	if _ride_manager == null:
		return

	_apply_button_text(_ride_button, RIDE_BUTTON_FORMAT % _ride_manager.base_fare)
	_apply_button_text(_leave_button, LEAVE_BUTTON_TEXT)

	if _ride_manager.haggle_attempted:
		_apply_button_text(_haggle_button, HAGGLE_SPENT_BUTTON_TEXT)
		if _haggle_button != null:
			_haggle_button.set_enabled(false)
	else:
		_apply_button_text(
			_haggle_button,
			HAGGLE_BUTTON_FORMAT % [_ride_manager.haggle_fare, _get_haggle_chance_percent()]
		)
		if _haggle_button != null:
			_haggle_button.set_enabled(_ride_manager.trip_phase == RideManager.Phase.OFFER_OPEN)

	if _offer_message_label != null:
		if _ride_manager.haggle_refused:
			_apply_refusal_message()
		else:
			_offer_message_label.text = OFFER_MESSAGE_FORMAT % [
				_ride_manager.base_fare,
				_get_haggle_chance_percent(),
			]


func _apply_refusal_message() -> void:
	if _offer_message_label == null:
		return
	var base_fare: int = 20
	if _ride_manager != null:
		if not _ride_manager.offer_message.is_empty():
			_offer_message_label.text = _ride_manager.offer_message
			return
		base_fare = _ride_manager.base_fare
	_offer_message_label.text = OFFER_REFUSED_MESSAGE_FORMAT % base_fare


func _get_haggle_chance_percent() -> int:
	var chance: float = 0.6
	if _ride_manager != null:
		chance = _ride_manager.haggle_accept_chance
	return int(roundf(clampf(chance, 0.0, 1.0) * 100.0))


func _update_hud_label() -> void:
	if _distance_label == null:
		return

	var time_text: String = _format_shift_time(_last_shift_seconds_remaining)
	if _ride_manager != null and _ride_manager.trip_phase == RideManager.Phase.RIDE_ACTIVE:
		_distance_label.text = HUD_DISTANCE_AND_TIME_FORMAT % [_last_distance_meters, time_text]
	else:
		_distance_label.text = HUD_SHIFT_ONLY_FORMAT % time_text


func _update_ride_result_card(fare_earned: int) -> void:
	if _result_title_label != null:
		_result_title_label.text = RESULT_TITLE_TEXT

	if _result_fare_label != null:
		var total_fare: int = fare_earned
		var rides: int = 1
		if _ride_manager != null:
			total_fare = _ride_manager.shift_total_fare
			rides = _ride_manager.completed_rides
		_result_fare_label.text = RESULT_FARE_FORMAT % [fare_earned, total_fare, rides]


func _update_shift_result_card(total_fare: int, rides_completed: int) -> void:
	if _result_title_label != null:
		_result_title_label.text = SHIFT_RESULT_TITLE_TEXT

	if _result_fare_label != null:
		var refused: int = 0
		var abandoned: int = 0
		var voided: int = 0
		if _ride_manager != null:
			refused = _ride_manager.refused_haggles
			abandoned = _ride_manager.abandoned_offers
			voided = _ride_manager.voided_in_flight
		var outcome_text: String = SHIFT_OUTCOME_EMPTY_TEXT
		if rides_completed > 0:
			outcome_text = SHIFT_OUTCOME_EARNED_TEXT
		_result_fare_label.text = SHIFT_RESULT_SUMMARY_FORMAT % [
			total_fare,
			rides_completed,
			refused,
			abandoned,
			voided,
			outcome_text,
		]


func _format_shift_time(seconds_remaining: float) -> String:
	var total_seconds: int = maxi(0, ceili(seconds_remaining))
	var minutes: int = total_seconds / 60
	var seconds: int = total_seconds % 60
	return SHIFT_TIME_FORMAT % [minutes, seconds]


func _apply_button_text(button: TouchActionButton, text: String) -> void:
	if button == null:
		return
	button.button_text = text
	var label: Label = button.get_node_or_null("Label") as Label
	if label != null:
		label.text = text
		label.text_direction = Control.TEXT_DIRECTION_AUTO