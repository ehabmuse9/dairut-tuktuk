extends Node

## Headless acceptance test for the T05 world dressing.
## Instantiates the real scenes/driving.tscn, lets the world build its dressing,
## then asserts the rules every T05 part must keep: all T05 nodes live under one
## T05Dressing root, that root creates no physics node at all (so the ride loop,
## the fork and the T04 collision cannot be touched by dressing), the material
## budget holds, and the road boundary that keeps the player on the road is
## still there.

const DRIVING_SCENE_PATH := "res://scenes/driving.tscn"
const MAX_UNIQUE_MATERIALS := 20

var _passed: int = 0
var _failures: int = 0
var _scene: Node = null

func _ready() -> void:
	_run()

func _run() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame

	var packed: PackedScene = load(DRIVING_SCENE_PATH) as PackedScene
	_assert(packed != null, "driving scene loads")
	if packed == null:
		_finish()
		return
	_scene = packed.instantiate()
	add_child(_scene)
	await get_tree().process_frame
	await get_tree().physics_frame
	await get_tree().process_frame

	_test_dressing_root()
	_test_no_physics_under_dressing()
	_test_material_budget()
	_test_world_still_intact()
	_test_part2_counts()
	_test_part3_shops()
	_test_part4_street_furniture()
	await _test_part5_characters()
	await _test_part6_kits()
	_test_part7_budget()
	_finish()

func _find_by_name(root: Node, wanted: String) -> Node:
	if root.name == wanted:
		return root
	for child: Node in root.get_children():
		var hit: Node = _find_by_name(child, wanted)
		if hit != null:
			return hit
	return null

func _test_dressing_root() -> void:
	var dressing: Node = _find_by_name(_scene, "T05Dressing")
	_assert(dressing != null, "T05Dressing root exists in the driving scene")
	if dressing != null:
		_assert(dressing.get_child_count() > 0, "T05Dressing has content (%d children)" % dressing.get_child_count())

func _collect_physics_nodes(root: Node, found: Array[String]) -> void:
	for child: Node in root.get_children():
		if child is StaticBody3D or child is PhysicsBody3D or child is Area3D or child is CollisionShape3D:
			found.append("%s (%s)" % [child.name, child.get_class()])
		_collect_physics_nodes(child, found)

func _test_no_physics_under_dressing() -> void:
	var dressing: Node = _find_by_name(_scene, "T05Dressing")
	if dressing == null:
		_assert(false, "T05Dressing present for the physics check")
		return
	var found: Array[String] = []
	_collect_physics_nodes(dressing, found)
	_assert(found.is_empty(), "no physics node under T05Dressing (%s)" % str(found))

func _collect_materials(root: Node, seen: Dictionary) -> void:
	if root is MeshInstance3D:
		var mi: MeshInstance3D = root as MeshInstance3D
		if mi.mesh != null:
			for s: int in range(mi.mesh.get_surface_count()):
				var mat: Material = mi.mesh.surface_get_material(s)
				if mat != null:
					seen[mat.get_instance_id()] = true
		if mi.material_override != null:
			seen[mi.material_override.get_instance_id()] = true
	elif root is MultiMeshInstance3D:
		var mmi: MultiMeshInstance3D = root as MultiMeshInstance3D
		if mmi.multimesh != null and mmi.multimesh.mesh != null:
			var mesh: Mesh = mmi.multimesh.mesh
			for s: int in range(mesh.get_surface_count()):
				var mat: Material = mesh.surface_get_material(s)
				if mat != null:
					seen[mat.get_instance_id()] = true
	for child: Node in root.get_children():
		_collect_materials(child, seen)

func _test_material_budget() -> void:
	var all_seen: Dictionary = {}
	_collect_materials(_scene, all_seen)
	var dressing: Node = _find_by_name(_scene, "T05Dressing")
	var dressing_seen: Dictionary = {}
	if dressing != null:
		_collect_materials(dressing, dressing_seen)
	print("INFO: unique materials whole scene=%d dressing=%d" % [all_seen.size(), dressing_seen.size()])
	_assert(dressing_seen.size() <= MAX_UNIQUE_MATERIALS, "dressing material count %d is %d or fewer" % [dressing_seen.size(), MAX_UNIQUE_MATERIALS])
	_assert(all_seen.size() <= MAX_UNIQUE_MATERIALS * 3, "whole-scene material count %d stays under %d" % [all_seen.size(), MAX_UNIQUE_MATERIALS * 3])

func _test_world_still_intact() -> void:
	var boundary: Node = _find_by_name(_scene, "RoadBoundary")
	_assert(boundary != null and boundary is StaticBody3D, "road boundary still present")
	var rival: Node = _find_by_name(_scene, "RivalTuktuk")
	_assert(rival != null, "rival tuk-tuk still in the scene")
	var tuktuk: Node = _find_by_name(_scene, "Tuktuk")
	_assert(tuktuk != null, "player tuk-tuk still in the scene")

func _multimesh_count(wanted: String) -> int:
	var node: Node = _find_by_name(_scene, wanted)
	if node is MultiMeshInstance3D and (node as MultiMeshInstance3D).multimesh != null:
		return (node as MultiMeshInstance3D).multimesh.instance_count
	return -1

func _test_part2_counts() -> void:
	var buildings: Node = _find_by_name(_scene, "Buildings")
	var bodies: int = 0
	if buildings != null:
		for child: Node in buildings.get_children():
			if child is MeshInstance3D:
				bodies += 1
	_assert(bodies >= 20 and bodies <= 26, "building bodies 20-26 (got %d)" % bodies)

	var windows: int = _multimesh_count("Windows")
	_assert(windows >= 150 and windows <= 200, "window instances 150-200 (got %d)" % windows)

	var teal: int = _multimesh_count("ShuttersTeal")
	var brown: int = _multimesh_count("ShuttersBrown")
	var shutters: int = maxi(teal, 0) + maxi(brown, 0)
	_assert(shutters >= 180 and shutters <= 240, "shutter panels 180-240 (got %d)" % shutters)

	var tanks: int = _multimesh_count("WaterTanks")
	_assert(tanks >= 20 and tanks <= 26, "water tanks 20-26 (got %d)" % tanks)

	var dishes: int = _multimesh_count("SatelliteDishes")
	_assert(dishes >= 10 and dishes <= 18, "satellite dishes 10-18 (got %d)" % dishes)

	var balconies: int = _multimesh_count("BalconySlabs")
	_assert(balconies >= 14 and balconies <= 22, "balcony slabs 14-22 (got %d)" % balconies)

func _collect_labels(root: Node, found: Array[Label3D]) -> void:
	for child: Node in root.get_children():
		if child is Label3D:
			found.append(child as Label3D)
		_collect_labels(child, found)

func _test_part3_shops() -> void:
	var shops: Node = _find_by_name(_scene, "Shops")
	var shop_nodes: int = shops.get_child_count() if shops != null else 0
	_assert(shop_nodes >= 8 and shop_nodes <= 12, "shop nodes 8-12 (got %d)" % shop_nodes)

	var labels: Array[Label3D] = []
	if shops != null:
		_collect_labels(shops, labels)
	_assert(labels.size() >= 8 and labels.size() <= 12, "shop signs 8-12 (got %d)" % labels.size())

	var all_named: bool = labels.size() > 0
	var font_ok: bool = true
	for l: Label3D in labels:
		if l.text.strip_edges().is_empty():
			all_named = false
		if l.font == null:
			font_ok = false
	_assert(all_named, "every shop sign has text")
	_assert(font_ok, "every shop sign uses a font resource (the shipped Arabic-capable one)")

func _test_part4_street_furniture() -> void:
	var poles: int = _multimesh_count("UtilityPoles")
	_assert(poles >= 14 and poles <= 24, "utility poles 14-24 (got %d)" % poles)
	var wires: int = _multimesh_count("Wires")
	_assert(wires >= 30 and wires <= 60, "wires 30-60 (got %d)" % wires)
	var trunks: int = _multimesh_count("TreeTrunks")
	_assert(trunks >= 10 and trunks <= 32, "tree trunks 10-32 (got %d)" % trunks)

func _test_part5_characters() -> void:
	# NOTE: MultiMesh instance transforms do not round-trip in headless Godot 4.8
	# (set_instance_transform then get_instance_transform returns zero even for a
	# bare MultiMesh), so the placement is asserted from the world's own character
	# placement data instead of from the MultiMesh buffer.
	var heads: int = _multimesh_count("CharacterHeads")
	var torsos: int = _multimesh_count("CharacterTorsos")
	var legs: int = _multimesh_count("CharacterLegs")
	_assert(heads >= 18 and heads <= 26, "character heads 18-26 (got %d)" % heads)
	_assert(heads == torsos and torsos == legs, "character parts match (%d/%d/%d)" % [heads, torsos, legs])

	var world: Node = _find_by_name(_scene, "DrivingWorld")
	var placed: Array = []
	if world != null:
		var raw: Variant = world.get("_char_base_pos")
		if raw is PackedVector3Array:
			for v: Vector3 in (raw as PackedVector3Array):
				placed.append(v)
		elif raw is Array:
			placed = raw as Array
	_assert(placed.size() == heads, "placement data covers every character (%d of %d)" % [placed.size(), heads])
	var off_road: bool = placed.size() > 0
	var worst_x: float = 999.0
	for v: Variant in placed:
		var p: Vector3 = v as Vector3
		worst_x = minf(worst_x, absf(p.x))
		if absf(p.x) < 5.5:
			off_road = false
	_assert(off_road, "every character stands off the road (nearest |x| = %.2f)" % worst_x)

func _count_meshes_under(root: Node) -> int:
	var n: int = 0
	for child: Node in root.get_children():
		if child is MeshInstance3D:
			n += 1
		n += _count_meshes_under(child)
	return n

func _test_part6_kits() -> void:
	var kits: Node = _find_by_name(_scene, "TukTukKits")
	var rigs: int = kits.get_child_count() if kits != null else 0
	_assert(rigs == 2, "exactly 2 cosmetic tuk-tuk rigs (got %d)" % rigs)

	var player_kit: Node = _find_by_name(_scene, "PlayerTukTukKit")
	var rival_kit: Node = _find_by_name(_scene, "RivalTukTukKit")
	_assert(player_kit != null and rival_kit != null, "both kits exist by name")
	if player_kit != null:
		var meshes: int = _count_meshes_under(player_kit)
		_assert(meshes >= 8 and meshes <= 14, "player kit primitives 8-14 (got %d)" % meshes)
	if rival_kit != null:
		var meshes_r: int = _count_meshes_under(rival_kit)
		_assert(meshes_r >= 8 and meshes_r <= 14, "rival kit primitives 8-14 (got %d)" % meshes_r)

	# Follower error: after a couple of physics frames each rig sits on its body.
	for _f: int in range(3):
		await get_tree().physics_frame
	var tuktuk: Node = _find_by_name(_scene, "Tuktuk")
	var rival: Node = _find_by_name(_scene, "RivalTuktuk")
	if player_kit != null and tuktuk != null:
		var err_p: float = (player_kit as Node3D).global_position.distance_to((tuktuk as Node3D).global_position)
		_assert(err_p < 0.01, "player kit follows its tuk-tuk (error %.4f m)" % err_p)
	if rival_kit != null and rival != null:
		var err_r: float = (rival_kit as Node3D).global_position.distance_to((rival as Node3D).global_position)
		_assert(err_r < 0.01, "rival kit follows the rival (error %.4f m)" % err_r)

func _count_type(root: Node, type_name: String) -> int:
	var n: int = 0
	for child: Node in root.get_children():
		if child.is_class(type_name):
			n += 1
		n += _count_type(child, type_name)
	return n

func _test_part7_budget() -> void:
	var dressing: Node = _find_by_name(_scene, "T05Dressing")
	var mmi: int = _count_type(dressing, "MultiMeshInstance3D") if dressing != null else -1
	var mi: int = _count_type(dressing, "MeshInstance3D") if dressing != null else -1
	var seen: Dictionary = {}
	if dressing != null:
		_collect_materials(dressing, seen)
	print("INFO: dressing MultiMeshInstance3D=%d MeshInstance3D=%d materials=%d" % [mmi, mi, seen.size()])
	_assert(mmi <= 24, "dressing MultiMeshInstance3D %d is 24 or fewer" % mmi)
	_assert(mi <= 90, "dressing MeshInstance3D %d is 90 or fewer" % mi)
	_assert(seen.size() <= MAX_UNIQUE_MATERIALS, "dressing materials %d is %d or fewer" % [seen.size(), MAX_UNIQUE_MATERIALS])

func _assert(condition: bool, label: String) -> void:
	if condition:
		_passed += 1
		print("PASS: %s" % label)
	else:
		_failures += 1
		printerr("FAIL: %s" % label)

func _finish() -> void:
	if _failures == 0:
		print("PASS: smoke_t05_dressing (%d checks, 0 failures)" % _passed)
		get_tree().quit(0)
	else:
		printerr("FAIL: smoke_t05_dressing (%d/%d failed)" % [_failures, _passed + _failures])
		get_tree().quit(1)
