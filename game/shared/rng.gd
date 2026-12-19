# rng.gd
# 职责：seeded 确定性 PRNG（32 位 LCG），为服务端模拟与客户端预测提供同一随机源。
# 依赖：无。不触碰 Time/OS/randf()/randi()，不进世界状态、不进网络复制字段。
# 纯函数：实例方法会推进自身 state（显式注入对象），不读任何全局可变状态。
# 单测：tests/unit/test_rng.gd（同种子序列、fork 独立性）。
# 说明：extends RefCounted 只是本地状态容器，不是 Node/SceneTree/Resource；
#   绝不能作为 MultiplayerSynchronizer 的复制属性（Godot 不支持 Object 属性同步）。

class_name ArbRng
extends RefCounted

const MUL: int = 1664525
const INC: int = 1013904223
const MASK: int = 0xFFFFFFFF
const FALLBACK_SEED: int = 0x9E3779B9
const FLOAT_DIVISOR: float = 4294967296.0

var state: int

func _init(seed_value: int = 1) -> void:
	state = _normalize_seed(seed_value)


static func _normalize_seed(value: int) -> int:
	var s: int = value & MASK
	if s == 0:
		s = FALLBACK_SEED
	return s


func _advance() -> int:
	# 乘法最大约 1.66e6 * 4.29e9 ≈ 7.1e15，远小于 64 位有符号上限，无溢出歧义。
	state = (state * MUL + INC) & MASK
	return state


func next_int() -> int:
	# 取高 24 位，避开 LCG 低位周期性。
	return _advance() >> 8


func next_float() -> float:
	return float(_advance()) / FLOAT_DIVISOR


func next_int_range(min_value: int, max_value: int) -> int:
	if max_value <= min_value:
		return min_value
	var span: int = max_value - min_value + 1
	return min_value + (next_int() % span)


func fork() -> ArbRng:
	# 派生独立子流：消耗父流一次 _advance() 作为子种子（与预测/回放保持确定性）。
	# 子流之间的 next_* 互不影响；父流后续序列也不受子流消费影响。
	var child_seed: int = _advance()
	return ArbRng.new(child_seed)
