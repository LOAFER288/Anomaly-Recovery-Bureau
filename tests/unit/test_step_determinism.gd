# test_step_determinism.gd
# 职责：验证 step() 同输入确定性、不修改入参、移动积分与碰撞边界。
# 依赖：res://game/shared/{world_state,step,rng,protocol}.gd；gdUnit4 v6.2.3 GdUnitTestSuite。
# 纯函数：否（测试套件，被测 step() 为纯函数）。
# 单测：本文件即单测；证据路径 tests/unit/test_step_determinism.gd。
# 框架：gdUnit4 v6.2.3（基类 GdUnitTestSuite；4.8 stable 兼容性待实测，见 K4）。
# 覆盖：同输入序列两次 step() 逐字段一致；移动积分与 AABB 碰撞占位生效。
# 只使用 assert_int / assert_bool / assert_str 基础断言。

extends GdUnitTestSuite

const ArbWorld = preload("res://game/shared/world_state.gd")
const ArbStep = preload("res://game/shared/step.gd")
const ArbRng = preload("res://game/shared/rng.gd")
const Protocol = preload("res://game/shared/protocol.gd")


func _make_world() -> Dictionary:
	var world: Dictionary = ArbWorld.make_world(4242)
	world["players"]["s_01"] = ArbWorld.make_player("s_01", 10.0, 10.0)
	world["players"]["s_02"] = ArbWorld.make_player("s_02", 100.0, 10.0)
	world["colliders"] = [ArbWorld.make_collider(60.0, 0.0, 20.0, 40.0)]
	return world


func _signature(world: Dictionary) -> String:
	var parts: Array = []
	parts.append("tick=%d" % int(world.get("tick", 0)))
	var ids: Array = world.get("players", {}).keys()
	ids.sort()
	for pid in ids:
		var player: Dictionary = world["players"][pid]
		parts.append(
			"%s:x=%.6f,y=%.6f,a=%.6f" % [
				str(pid),
				float(player.get("x", 0.0)),
				float(player.get("y", 0.0)),
				float(player.get("angle", 0.0)),
			]
		)
	return "|".join(parts)


func test_identical_input_sequence_yields_identical_world() -> void:
	var w1: Dictionary = _make_world()
	var w2: Dictionary = _make_world()
	var rng1 := ArbRng.new(99)
	var rng2 := ArbRng.new(99)
	for tick in range(30):
		var move_x: float = float((tick % 5) - 2) / 2.0
		var move_y: float = float((tick % 3) - 1)
		var input1: Dictionary = Protocol.make_input(tick, tick, move_x, move_y, 1.0, 0.0, 0)
		var input2: Dictionary = Protocol.make_input(tick, tick, move_x, move_y, 1.0, 0.0, 0)
		var inputs1: Dictionary = {"s_01": input1, "s_02": input2}
		var inputs2: Dictionary = {"s_01": input1.duplicate(true), "s_02": input2.duplicate(true)}
		w1 = ArbStep.step(w1, inputs1, Protocol.FIXED_DT, rng1)
		w2 = ArbStep.step(w2, inputs2, Protocol.FIXED_DT, rng2)
	assert_str(_signature(w1)).is_equal(_signature(w2))


func test_step_does_not_mutate_input_world() -> void:
	var original: Dictionary = _make_world()
	var before: String = _signature(original)
	var next: Dictionary = ArbStep.step(original, {}, Protocol.FIXED_DT, ArbRng.new(1))
	assert_str(_signature(original)).is_equal(before)
	assert_int(int(next.get("tick", 0))).is_equal(1)


func test_step_integrates_movement_and_respects_collider() -> void:
	var world: Dictionary = _make_world()
	var input: Dictionary = Protocol.make_input(1, 0, 1.0, 0.0, 1.0, 0.0, 0)
	for i in range(20):
		world = ArbStep.step(world, {"s_01": input}, Protocol.FIXED_DT, ArbRng.new(1))
	var x: float = float(world["players"]["s_01"]["x"])
	# 起点 10，速度 120，dt=1/30；碰撞体 x=60..80、半径 10 → 停在 x≈50。
	assert_bool(x > 40.0).is_true()
	assert_bool(abs(x - 50.0) < 0.001).is_true()
