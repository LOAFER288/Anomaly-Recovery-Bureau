# test_rng.gd
# 职责：验证 seeded RNG 的确定性与 fork 子流独立性。
# 依赖：res://game/shared/rng.gd；gdUnit4 v6.2.3 GdUnitTestSuite（4.8 兼容性待实测）。
# 纯函数：否（测试套件，但被测对象为确定性组件）。
# 单测：本文件即单测；tools/ci/schema_validate.py 不覆盖测试代码。
# 框架：gdUnit4 v6.2.3（基类 GdUnitTestSuite；4.8 stable 兼容性待实测，见 K4）。
# 覆盖：同种子同序列、不同种子分叉、fork 子流独立且确定。
# 只使用 assert_int / assert_bool 基础断言，避免未实测的 fluent API。

extends GdUnitTestSuite

const ArbRng = preload("res://game/shared/rng.gd")


func test_same_seed_produces_identical_int_sequence() -> void:
	var a := ArbRng.new(12345)
	var b := ArbRng.new(12345)
	for i in range(16):
		assert_int(a.next_int()).is_equal(b.next_int())


func test_same_seed_produces_identical_float_sequence() -> void:
	var a := ArbRng.new(987654321)
	var b := ArbRng.new(987654321)
	for i in range(16):
		var fa: float = a.next_float()
		var fb: float = b.next_float()
		assert_bool(abs(fa - fb) < 0.0000001).is_true()
		assert_bool(fa >= 0.0 and fa < 1.0).is_true()


func test_different_seed_diverges() -> void:
	var a := ArbRng.new(1)
	var b := ArbRng.new(2)
	var differs: bool = false
	for i in range(16):
		if a.next_int() != b.next_int():
			differs = true
	assert_bool(differs).is_true()


func test_fork_children_are_independent_and_deterministic() -> void:
	var p1 := ArbRng.new(777)
	var p2 := ArbRng.new(777)
	var c1 := p1.fork()
	var c2 := p2.fork()

	var c1_sequence: Array = []
	for i in range(8):
		c1_sequence.append(c1.next_int())
	for i in range(8):
		assert_int(c2.next_int()).is_equal(c1_sequence[i])

	# 子流消费不影响父流；父流之间仍保持同种子同序列。
	for i in range(4):
		assert_int(p1.next_int()).is_equal(p2.next_int())


func test_fork_advances_parent_state() -> void:
	var p := ArbRng.new(777)
	var first := p.fork()
	var second := p.fork()
	assert_bool(first.next_int() != second.next_int()).is_true()
