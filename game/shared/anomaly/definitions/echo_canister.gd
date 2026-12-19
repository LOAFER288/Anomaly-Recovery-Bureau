# echo_canister.gd
# 职责：回声罐（Echo Canister）异常定义与纯函数规则。
#   规则（GDD §2.3 ①，数值为占位待调平）：记录半径 8m 内最近 10s 的声音；
#   冷却 30s 后以失真形式（强度 × (1-0.6) + distortion 字段）在自身位置回放一次 noise Signal；
#   同类实例共享回放冷却（GDD §2.2 边缘情况 1）。
# 依赖：res://game/shared/protocol.gd（TICK_RATE）；不依赖 Node/SceneTree/Time/randi()/网络。
# 纯函数：是（全部 static；状态由 engine 持有并通过 ctx 传入）。
# 单测：tests/integration/anomaly_poc.gd。
# 数值标记：8m / 10s / 30s / 0.6 均为 GDD 占位值。

extends RefCounted

const ArbProtocol = preload("res://game/shared/protocol.gd")

const RECORD_RADIUS_M: float = 8.0
const RECORD_WINDOW_S: float = 10.0
const REPLAY_COOLDOWN_S: float = 30.0
const REPLAY_DISTORTION: float = 0.6
const COOLDOWN_GROUP: String = "echo_canister:replay"


static func display_name() -> String:
	return "回声罐"


static func attributes() -> Dictionary:
	# GDD §2.2 Anomaly.attributes（占位值）
	return {
		"researchValue": 30,
		"economicValue": 5,
		"mass": 4.0,
		"transportRequirement": 1,
		"signalFootprint": 3,
		"fragility": 0.2,
		"containmentRule": "",
	}


static func triggers() -> Array:
	return [
		{"condition": "noiseWithin", "threshold_m": RECORD_RADIUS_M, "cooldown_s": 0.0},
		{"condition": "replay", "threshold_m": RECORD_RADIUS_M, "cooldown_s": REPLAY_COOLDOWN_S},
	]


static func behavior_rules() -> Array:
	return [
		{"if": "signal.type in [noise, voice] and distance(signal, self) <= 8m", "then": "append to 10s recording window"},
		{"if": "replay_timer >= 30s and recorded non-empty and shared cooldown clear", "then": "emit distorted replay noise at self position"},
	]


static func make_state() -> Dictionary:
	return {
		"active": true,
		"in_area": true,
		"out_of_area_time": 0.0,
		"recorded": [],
		"replay_timer": 0.0,
		"replays": 0,
	}


static func modify_signal(_ctx, sig):
	# 回声罐不改变其他信号强度；仅作为记录者。
	return sig


static func on_signal(ctx, sig) -> Array:
	var state: Dictionary = ctx["state"]
	if not bool(state.get("active", true)):
		return []
	var sig_type: String = str(sig.get("type", ""))
	if sig_type != "noise" and sig_type != "voice":
		return []
	var inst: Dictionary = ctx["instance"]
	var radius: float = RECORD_RADIUS_M * float(ctx["units_per_meter"])
	var dist: float = Vector2(
		float(sig.get("x", 0.0)) - float(inst["x"]),
		float(sig.get("y", 0.0)) - float(inst["y"])
	).length()
	if dist > radius:
		return []
	var recorded: Array = state.get("recorded", [])
	recorded.append({
		"tick": int(ctx["tick"]),
		"intensity": float(sig.get("intensity", 0.0)),
		"kind": str(sig.get("kind", "")),
		"type": sig_type,
	})
	_prune(recorded, int(ctx["tick"]))
	state["recorded"] = recorded
	return []


static func on_tick(ctx) -> Array:
	var state: Dictionary = ctx["state"]
	if not bool(state.get("active", true)):
		return []
	state["replay_timer"] = float(state.get("replay_timer", 0.0)) + float(ctx["dt"])
	var recorded: Array = state.get("recorded", [])
	_prune(recorded, int(ctx["tick"]))
	state["recorded"] = recorded
	if float(state["replay_timer"]) < REPLAY_COOLDOWN_S:
		return []
	if recorded.is_empty():
		return []
	var engine = ctx["engine"]
	if float(engine.get_group_cooldown(COOLDOWN_GROUP)) > 0.0:
		return []  # 同类多实例共享冷却：其他实例已在冷却中则不触发
	var source: Dictionary = recorded[recorded.size() - 1]
	var inst: Dictionary = ctx["instance"]
	state["replay_timer"] = 0.0
	state["replays"] = int(state.get("replays", 0)) + 1
	engine.set_group_cooldown(COOLDOWN_GROUP, REPLAY_COOLDOWN_S)
	var replayed_intensity: float = clampf(
		float(source.get("intensity", 0.0)) * (1.0 - REPLAY_DISTORTION), 0.0, 1.0
	)
	return [{
		"type": "noise",
		"origin": str(inst["id"]),
		"x": float(inst["x"]),
		"y": float(inst["y"]),
		"intensity": replayed_intensity,
		"kind": "replay",
		"distortion": REPLAY_DISTORTION,
		"source": "anomaly:echo_canister",
		"tick": int(ctx["tick"]),
	}]


static func _prune(recorded: Array, current_tick: int) -> void:
	var window_ticks: int = int(RECORD_WINDOW_S * float(ArbProtocol.TICK_RATE))
	while recorded.size() > 0 and current_tick - int(recorded[0].get("tick", 0)) > window_ticks:
		recorded.pop_front()
	while recorded.size() > 64:
		recorded.pop_front()
