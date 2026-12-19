# test_visibility.gd
# 职责：验证 compute_band() 的距离/视线/灯状态/手电锥/携带物基本判定。
# 依赖：res://game/shared/{visibility,protocol}.gd；gdUnit4 v6.2.3 GdUnitTestSuite。
# 纯函数：否（测试套件，被测 compute_band() 为纯函数）。
# 单测：本文件即单测；证据路径 tests/unit/test_visibility.gd。
# 框架：gdUnit4 v6.2.3（基类 GdUnitTestSuite；4.8 stable 兼容性待实测，见 K4）。
# 覆盖：band 纯函数基本判定（近距 / 远距 / 墙遮挡 / 灯状态 / 手电锥 / 携带物）。
# 只使用 assert_int / assert_bool 基础断言。

extends GdUnitTestSuite

const ArbVisibility = preload("res://game/shared/visibility.gd")
const Protocol = preload("res://game/shared/protocol.gd")


func _observer() -> Dictionary:
	return {
		"id": "s_01",
		"x": 0.0,
		"y": 0.0,
		"angle": 0.0,
		"nearRadius": 60.0,
		"farRadius": 240.0,
		"aimRange": 160.0,
		"aimConeDeg": 60.0,
		"flashlightOn": false,
		"flashlightRange": 240.0,
		"flashlightConeDeg": 90.0,
	}


func _entity(x: float, y: float) -> Dictionary:
	return {"id": "e_1", "x": x, "y": y}


func test_near_entity_is_band2() -> void:
	assert_int(
		ArbVisibility.compute_band(_observer(), _entity(30.0, 0.0), [], [])
	).is_equal(Protocol.BAND_FULL)


func test_beyond_far_radius_is_band0() -> void:
	assert_int(
		ArbVisibility.compute_band(_observer(), _entity(300.0, 0.0), [], [])
	).is_equal(Protocol.BAND_HIDDEN)


func test_aim_cone_entity_is_band1() -> void:
	assert_int(
		ArbVisibility.compute_band(_observer(), _entity(120.0, 0.0), [], [])
	).is_equal(Protocol.BAND_STUB)


func test_wall_blocks_line_of_sight() -> void:
	var walls: Array = [[40.0, -50.0, 40.0, 50.0]]
	assert_int(
		ArbVisibility.compute_band(_observer(), _entity(60.0, 0.0), walls, [])
	).is_equal(Protocol.BAND_HIDDEN)


func test_flashlight_core_is_band2_and_off_falls_back_to_band1() -> void:
	var observer: Dictionary = _observer()
	observer["flashlightOn"] = false
	assert_int(
		ArbVisibility.compute_band(observer, _entity(150.0, 0.0), [], [])
	).is_equal(Protocol.BAND_STUB)
	observer["flashlightOn"] = true
	assert_int(
		ArbVisibility.compute_band(observer, _entity(150.0, 0.0), [], [])
	).is_equal(Protocol.BAND_FULL)


func test_authoritative_light_can_reveal_band1() -> void:
	var observer: Dictionary = _observer()
	observer["aimConeDeg"] = 10.0  # 实体在观察锥之外，纯靠权威光源照亮。
	var lights: Array = [{
		"id": "l_1", "x": 120.0, "y": 120.0, "angle": 0.0,
		"coneDeg": 0.0, "range": 40.0, "on": true, "intensity": 1.0, "kind": "fake",
	}]
	assert_int(
		ArbVisibility.compute_band(observer, _entity(120.0, 120.0), [], lights)
	).is_equal(Protocol.BAND_STUB)


func test_light_off_does_not_reveal_band1() -> void:
	var observer: Dictionary = _observer()
	observer["aimConeDeg"] = 10.0
	var lights: Array = [{
		"id": "l_1", "x": 120.0, "y": 120.0, "angle": 0.0,
		"coneDeg": 0.0, "range": 40.0, "on": false, "intensity": 0.0, "kind": "fake",
	}]
	assert_int(
		ArbVisibility.compute_band(observer, _entity(120.0, 120.0), [], lights)
	).is_equal(Protocol.BAND_HIDDEN)


func test_carried_entity_is_always_band2() -> void:
	var entity: Dictionary = _entity(300.0, 300.0)
	entity["carriedBy"] = "s_01"
	assert_int(
		ArbVisibility.compute_band(_observer(), entity, [], [])
	).is_equal(Protocol.BAND_FULL)
