class_name RideUI
extends CanvasLayer

const OFFER_TITLE_TEXT: String = "زبون على الرصيف"
const OFFER_MESSAGE_TEXT: String = "عايز أوصل قدام، بـ 20 جنيه"
const RIDE_BUTTON_TEXT: String = "اركب (20 جنيه)"
const HAGGLE_BUTTON_TEXT: String = "فاصل (25 جنيه)"
const LEAVE_BUTTON_TEXT: String = "سيبه وامشي"
const DISTANCE_TEXT_FORMAT: String = "فاضل %d متر"
const RESULT_TITLE_TEXT: String = "وصلنا بالسلامة!"
const RESULT_FARE_TEXT_FORMAT: String = "كسبت %d جنيه"
const REPLAY_BUTTON_TEXT: String = "العب تاني"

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
var _result_overlay: Control
var _distance_hud: Control
var _distance_label: Label
var _ride_button: TouchActionButton
var _haggle_button: TouchActionButton
var _leave_button: TouchActionButton
var _result_fare_label: Label
var _replay_button: TouchActionButton
var _wait_ring: Node3D


func _ready() -> void:
	_resolve_nodes()
	_configure_static_ui()
	_connect_signals()
	if _ride_manager != null:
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

	if _ride_manager != null and not _ride_manager.passenger_path.is_empty():
		var passenger := _ride_manager.get_node_or_null(_ride_manager.passenger_path) as Node3D
		if passenger != null:
			_wait_ring = passenger.get_node_or_null("WaitRing") as Node3D


func _configure_static_ui() -> void:
	if _distance_hud != null:
		_distance_hud.layout_direction = Control.LAYOUT_DIRECTION_RTL
	if _distance_label != null:
		_distance_label.text_direction = Control.TEXT_DIRECTION_AUTO
	if _result_fare_label != null:
		_result_fare_label.text_direction = Control.TEXT_DIRECTION_AUTO

	var offer_card: Control = null
	if _offer_overlay != null:
		offer_card = _offer_overlay.get_node_or_null("OfferCard") as Control
	if offer_card != null:
		offer_card.layout_direction = Control.LAYOUT_DIRECTION_RTL
		_apply_optional_label(offer_card, "OfferTitle", OFFER_TITLE_TEXT)
		_apply_optional_label(offer_card, "OfferMessage", OFFER_MESSAGE_TEXT)

	var result_card: Control = null
	if _result_overlay != null:
		result_card = _result_overlay.get_node_or_null("ResultCard") as Control
	if result_card != null:
		result_card.layout_direction = Control.LAYOUT_DIRECTION_RTL
		_apply_optional_label(result_card, "ResultTitle", RESULT_TITLE_TEXT)

	_apply_button_text(_ride_button, RIDE_BUTTON_TEXT)
	_apply_button_text(_haggle_button, HAGGLE_BUTTON_TEXT)
	_apply_button_text(_leave_button, LEAVE_BUTTON_TEXT)
	_apply_button_text(_replay_button, REPLAY_BUTTON_TEXT)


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
		_replay_button.activated.connect(_ride_manager.request_replay)

	_ride_manager.phase_changed.connect(_on_phase_changed)
	_ride_manager.distance_updated.connect(_on_distance_updated)
	_ride_manager.ride_completed.connect(_on_ride_completed)


func _on_phase_changed(phase: RideManager.Phase) -> void:
	_apply_phase(phase)


func _on_distance_updated(distance_meters: float) -> void:
	if _distance_label == null:
		return
	var meters := maxi(0, int(roundf(distance_meters)))
	_distance_label.text = DISTANCE_TEXT_FORMAT % meters


func _on_ride_completed(fare_earned: int) -> void:
	if _result_fare_label == null:
		return
	_result_fare_label.text = RESULT_FARE_TEXT_FORMAT % fare_earned


func _apply_phase(phase: RideManager.Phase) -> void:
	var show_offer := phase == RideManager.Phase.OFFER_OPEN
	var show_distance := phase == RideManager.Phase.RIDE_ACTIVE
	var show_result := phase == RideManager.Phase.RIDE_RESULT

	if _offer_overlay != null:
		_offer_overlay.visible = show_offer
	if _distance_hud != null:
		_distance_hud.visible = show_distance
	if _result_overlay != null:
		_result_overlay.visible = show_result

	if _ride_button != null:
		_ride_button.set_enabled(show_offer)
	if _haggle_button != null:
		_haggle_button.set_enabled(show_offer)
	if _leave_button != null:
		_leave_button.set_enabled(show_offer)
	if _replay_button != null:
		_replay_button.set_enabled(show_result)

	if _wait_ring != null:
		_wait_ring.visible = (
			phase == RideManager.Phase.WAITING_FOR_PICKUP
			or phase == RideManager.Phase.PICKUP_LOCKOUT
		)

	if show_distance and _ride_manager != null:
		_on_distance_updated(roundf(_ride_manager.get_distance_remaining()))
	if show_result and _ride_manager != null:
		_on_ride_completed(_ride_manager.fare_earned)


func _apply_button_text(button: TouchActionButton, text: String) -> void:
	if button == null:
		return
	button.button_text = text
	var label := button.get_node_or_null("Label") as Label
	if label != null:
		label.text = text
		label.text_direction = Control.TEXT_DIRECTION_AUTO


func _apply_optional_label(parent: Node, node_name: String, text: String) -> void:
	var label := parent.get_node_or_null(node_name) as Label
	if label != null:
		label.text = text
		label.text_direction = Control.TEXT_DIRECTION_AUTO
