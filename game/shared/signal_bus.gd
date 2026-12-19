# signal_bus.gd
# 职责：纯确定性 SignalBus。每 tick 有界接收信号、按级联深度分层、稳定排序、超限截断计数。
# 依赖：无（仅 GDScript 内建类型）。禁止 Node/SceneTree/Time/OS/randi()/网络 I/O。
# 纯函数：是（只读写自身显式状态；不使用全局随机或全局时钟；逐 tick 显式 begin_tick）。
# 单测：tests/integration/anomaly_poc.gd（每 tick 上限、级联深度上限、稳定排序、确定性签名）。
# 契约来源：docs/architecture/overview.md §5、docs/gdd/core-systems.md §2.2 边缘情况。
# 说明：本文件不处理玩法规则，只负责信号传输的有界性与顺序；规则在 anomaly_engine.gd。

extends RefCounted

const TYPE_NOISE: String = "noise"
const TYPE_VOICE: String = "voice"
const TYPE_LIGHT_CHANGE: String = "lightChange"
const TYPE_POWER_OFF: String = "powerOff"
const TYPE_ITEM_MOVED: String = "itemMoved"
const TYPE_PLAYER_PANIC: String = "playerPanic"
const TYPE_DOOR_STATE: String = "doorState"

const DEFAULT_MAX_SIGNALS_PER_TICK: int = 64
const DEFAULT_MAX_CASCADE_DEPTH: int = 8

var max_signals_per_tick: int = DEFAULT_MAX_SIGNALS_PER_TICK
var max_cascade_depth: int = DEFAULT_MAX_CASCADE_DEPTH
var current_tick: int = -1

var _queues: Array = []
var _seq: int = 0
var _accepted_this_tick: int = 0

# 统计（用于断言与告警，不参与规则）
var accepted_total: int = 0
var truncated_limit: int = 0
var truncated_depth: int = 0
var dropped_invalid: int = 0
var max_depth_seen: int = -1


func _init(p_max_signals_per_tick: int = DEFAULT_MAX_SIGNALS_PER_TICK, p_max_cascade_depth: int = DEFAULT_MAX_CASCADE_DEPTH) -> void:
	max_signals_per_tick = p_max_signals_per_tick
	max_cascade_depth = p_max_cascade_depth
	_reset_queues()


static func make_signal(type: String, origin: String, x: float, y: float, intensity: float, kind: String = "") -> Dictionary:
	# 纯数据构造；额外字段（distortion/source 等）由调用方补充。
	return {
		"type": type, "origin": origin, "x": x, "y": y,
		"intensity": clampf(intensity, 0.0, 1.0), "kind": kind,
		"depth": 0, "seq": 0,
	}


func begin_tick(tick: int) -> void:
	# 每 tick 开头调用一次：清空队列、重置本 tick 计数；累计统计跨 tick 保留。
	current_tick = tick
	_accepted_this_tick = 0
	_seq = 0
	_reset_queues()


func ensure_tick(tick: int) -> void:
	if current_tick != tick:
		begin_tick(tick)


func push(sig: Dictionary, depth: int = 0) -> bool:
	# 超限/非法一律返回 false 并计数，不抛错、不递归。
	if not _valid(sig):
		dropped_invalid += 1
		return false
	if depth < 0 or depth > max_cascade_depth:
		truncated_depth += 1
		return false
	if _accepted_this_tick >= max_signals_per_tick:
		truncated_limit += 1
		return false
	var stored: Dictionary = sig.duplicate(true)
	stored["depth"] = depth
	stored["seq"] = _seq
	_seq += 1
	if not stored.has("tick"):
		stored["tick"] = current_tick
	_queues[depth].append(stored)
	_accepted_this_tick += 1
	accepted_total += 1
	if depth > max_depth_seen:
		max_depth_seen = depth
	return true


func pop_layer(depth: int) -> Array:
	# 取出并清空某一层；按 seq 稳定排序（不依赖 Dictionary 迭代顺序）。
	if depth < 0 or depth >= _queues.size():
		return []
	var layer: Array = _queues[depth]
	_queues[depth] = []
	layer.sort_custom(func(a, b): return int(a.get("seq", 0)) < int(b.get("seq", 0)))
	return layer


func layer_size(depth: int) -> int:
	if depth < 0 or depth >= _queues.size():
		return 0
	return _queues[depth].size()


func pending_total() -> int:
	var total: int = 0
	for q in _queues:
		total += q.size()
	return total


func stats() -> Dictionary:
	return {
		"max_signals_per_tick": max_signals_per_tick,
		"max_cascade_depth": max_cascade_depth,
		"accepted_total": accepted_total,
		"truncated_limit": truncated_limit,
		"truncated_depth": truncated_depth,
		"dropped_invalid": dropped_invalid,
		"max_depth_seen": max_depth_seen,
	}


func _reset_queues() -> void:
	_queues = []
	for i in range(max_cascade_depth + 1):
		_queues.append([])


static func _valid(sig: Dictionary) -> bool:
	if not sig.has("type") or not sig.has("origin"):
		return false
	if not (sig["type"] is String) or not (sig["origin"] is String):
		return false
	if str(sig["type"]) == "" or str(sig["origin"]) == "":
		return false
	if sig.has("intensity") and not (sig["intensity"] is float or sig["intensity"] is int):
		return false
	return true
