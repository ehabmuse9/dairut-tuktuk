extends SceneTree

## Renders scenes/driving.tscn to PNGs at 1280x720 and 2340x1080 so HUD label
## spacing and Tajawal legibility can be inspected visually.
## Usage:
##   godot --path . --script tools/capture_hud.gd -- <out_dir>

const DRIVING_SCENE_PATH := "res://scenes/driving.tscn"
const SETTLE_FRAMES := 8

var _started: bool = false

func _process(_delta: float) -> bool:
	if not _started:
		_started = true
		_run()
	return false

func _run() -> void:
	var out_dir: String = _resolve_output_dir()
	var mk_err: Error = DirAccess.make_dir_recursive_absolute(out_dir)
	if mk_err != OK and mk_err != ERR_ALREADY_EXISTS:
		push_error("capture_hud: failed to create output dir '%s' (err=%d)" % [out_dir, mk_err])
		quit(1)
		return

	var packed: PackedScene = load(DRIVING_SCENE_PATH) as PackedScene
	if packed == null:
		push_error("capture_hud: failed to load %s" % DRIVING_SCENE_PATH)
		quit(1)
		return

	var scene_root: Node = packed.instantiate()
	root.add_child(scene_root)
	current_scene = scene_root

	await _wait_frames(SETTLE_FRAMES)

	var ride_manager: Node = scene_root.find_child("RideManager", true, false)
	var route_controller: Node = scene_root.find_child("RouteController", true, false)
	var route_ui: Node = scene_root.find_child("RouteUI", true, false)
	var distance_hud: Control = scene_root.find_child("DistanceHUD", true, false) as Control
	var player: Node3D = _find_player(scene_root, ride_manager)

	if ride_manager == null:
		push_error("capture_hud: RideManager not found in %s" % DRIVING_SCENE_PATH)
		quit(1)
		return

	var phase_active: int = _resolve_phase_active(ride_manager)

	# Keep player before RouteUI.FORK_PROMPT_CUTOFF_Z (-105.0) so prompt shows.
	if player != null and player.global_position.z <= -105.0:
		player.global_position = Vector3(player.global_position.x, player.global_position.y, -40.0)

	# Force RIDE_ACTIVE via property + phase_changed signal.
	ride_manager.set("trip_phase", phase_active)
	if ride_manager.has_signal("phase_changed"):
		ride_manager.emit_signal("phase_changed", phase_active)

	if distance_hud != null and not distance_hud.visible:
		distance_hud.visible = true

	if route_ui != null and route_ui.has_method("refresh_ui"):
		route_ui.call("refresh_ui")

	await _wait_frames(SETTLE_FRAMES)

	var ok: bool = true

	# Capture 1: 1280x720 before fork (distance HUD + route prompt).
	ok = (await _capture_size(Vector2i(1280, 720), out_dir.path_join("hud_1280x720_before_fork.png"))) and ok
	_log_label_rects(scene_root, "1280x720_before_fork")

	# Capture 2: 2340x1080 before fork (distance HUD + route prompt).
	ok = (await _capture_size(Vector2i(2340, 1080), out_dir.path_join("hud_2340x1080_before_fork.png"))) and ok
	_log_label_rects(scene_root, "2340x1080_before_fork")

	# Lock route so SelectedRouteLabel is visible.
	_force_route_locked(route_controller, route_ui)
	await _wait_frames(SETTLE_FRAMES)

	# Capture 3: 1280x720 with route locked (distance HUD + selected route label).
	ok = (await _capture_size(Vector2i(1280, 720), out_dir.path_join("hud_1280x720_route_locked.png"))) and ok
	_log_label_rects(scene_root, "1280x720_route_locked")

	quit(0 if ok else 1)

func _capture_size(size: Vector2i, abs_file_path: String) -> bool:
	root.mode = Window.MODE_WINDOWED
	DisplayServer.window_set_size(size)
	root.size = size
	await _wait_frames(SETTLE_FRAMES)

	var tex: Texture2D = root.get_texture()
	if tex == null:
		push_error("capture_hud: root viewport texture is null (do not run with --headless)")
		return false

	var img: Image = tex.get_image()
	if img == null or img.is_empty():
		push_error("capture_hud: captured image is empty (do not run with --headless)")
		return false

	var err: Error = img.save_png(abs_file_path)
	if err != OK:
		push_error("capture_hud: save_png failed for '%s' (err=%d)" % [abs_file_path, err])
		return false

	print(abs_file_path)
	return true

func _force_route_locked(route_controller: Node, route_ui: Node) -> void:
	var direct_id: int = 1
	if route_controller != null:
		var script: Script = route_controller.get_script() as Script
		if script != null:
			var constants: Dictionary = script.get_script_constant_map()
			if constants.has("Route") and constants["Route"] is Dictionary:
				var route_enum: Dictionary = constants["Route"] as Dictionary
				if route_enum.has("DIRECT"):
					direct_id = int(route_enum["DIRECT"])
		if route_controller.has_method("lock_route"):
			route_controller.call("lock_route", direct_id)
		else:
			route_controller.set("is_route_locked", true)
			route_controller.set("selected_route", direct_id)
			if route_controller.has_signal("route_locked"):
				route_controller.emit_signal("route_locked", direct_id)
	if route_ui != null and route_ui.has_method("refresh_ui"):
		route_ui.call("refresh_ui")

func _resolve_phase_active(ride_manager: Node) -> int:
	var script: Script = ride_manager.get_script() as Script
	if script != null:
		var constants: Dictionary = script.get_script_constant_map()
		if constants.has("Phase") and constants["Phase"] is Dictionary:
			var phase_enum: Dictionary = constants["Phase"] as Dictionary
			if phase_enum.has("RIDE_ACTIVE"):
				return int(phase_enum["RIDE_ACTIVE"])
	return 3

func _find_player(scene_root: Node, ride_manager: Node) -> Node3D:
	if ride_manager != null:
		var tp_val: Variant = ride_manager.get("tuktuk_path")
		if tp_val is NodePath and not (tp_val as NodePath).is_empty():
			var from_rm: Node3D = ride_manager.get_node_or_null(tp_val as NodePath) as Node3D
			if from_rm != null:
				return from_rm
	for candidate: String in ["Tuktuk", "Player", "TuktukBody"]:
		var found: Node3D = scene_root.find_child(candidate, true, false) as Node3D
		if found != null:
			return found
	return null

func _log_label_rects(scene_root: Node, tag: String) -> void:
	for node_name: String in ["DistanceHUD", "RoutePromptLabel", "SelectedRouteLabel", "RivalOutcomeLabel"]:
		var ctrl: Control = scene_root.find_child(node_name, true, false) as Control
		if ctrl == null:
			continue
		var r: Rect2 = ctrl.get_global_rect()
		print("[%s] %s visible=%s rect=%s" % [tag, node_name, str(ctrl.visible), str(r)])

func _wait_frames(count: int) -> void:
	for _i: int in range(count):
		await process_frame
	await RenderingServer.frame_post_draw

func _resolve_output_dir() -> String:
	var user_args: PackedStringArray = OS.get_cmdline_user_args()
	var raw_dir: String = user_args[0] if user_args.size() > 0 else "user://hud_captures"
	if raw_dir.begins_with("user://") or raw_dir.begins_with("res://"):
		return ProjectSettings.globalize_path(raw_dir)
	if raw_dir.is_absolute_path():
		return raw_dir
	return ProjectSettings.globalize_path("res://").path_join(raw_dir).simplify_path()
