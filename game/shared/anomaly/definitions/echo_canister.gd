# echo_canister.gd
# 职责：回声罐（Echo Canister）异常定义与纯函数规则（graybox-mvp-spec.md §4.1 / ADR-002 复核后口径）。
#   规则（latch 保持式）：记录半径 8m（256u）内、经过全部修改链后的最近一条 noise/voice 信号
#   （recorded_latest 单槽；取消 10s 滚动清窗）；每 30s 到点、且同类共享冷却组空闲时，
#   以失真形式回放并**消费清空**：intensity = clamp(原强度×0.4, 0, 1)，kind="replay"，
#   distortion=0.6，position = 罐自身位置（被携带时=持有者位置）；共享冷却被占时记录保留、下一 tick 再试。
#   多个同类实例共享 30s 冷却组，按实例 id 字典序轮流（全局每 30s 至多 1 次回放）。
# 依赖：res://game/shared/balance.gd；不依赖 Node/SceneTree/Time/randi()/网络。
# 纯函数：是（全部 static；状态由 engine 持有并通过 ctx 传入）。
# 单测：tests/integration/anomaly_poc.gd、tests/integration/raid_sim_poc.gd。

extends RefCounted

const BAL = preload("res://game/shared/balance.gd")

const COOLDOWN_GROUP: String = "echo_canister:replay"


static func display_name() -> String:
	return "回声罐"


static func attributes() -> Dictionary:
	# 规范 §3.4 / §9.2 最终值
	return {
		"researchValue": 30,
		"economicValue": 10,
		"mass": 4.0,
		"transportRequirement": 1,
		"signalFootprint": 3,
		"fragility": 0.2,
		"containmentRule": "",
	}


static func triggers() -> Array:
	return [
		{"condition": "noiseWithin", "threshold_m": BAL.ECHO_RECORD_RADIUS / BAL.UNITS_PER_METER, "cooldown_s": 0.0},
		{"condition": "replay", "threshold_m": 0.0, "cooldown_s": BAL.ECHO_REPLAY_INTERVAL_S},
	]


static func behavior_rules() -> Array:
	return [
		{"if": "final signal type in [noise, voice] and dist(signal, self) <= 8m", "then": "latch latest into recorded_latest (single slot)"},
		{"if": "replay_timer >= 30s and recorded_latest non-empty and shared cooldown group clear",
			"then": "emit noise(kind=replay, intensity=orig*0.4, distortion=0.6) at self position and consume recorded_latest"},
		{"if": "shared cooldown group busy", "then": "keep recorded_latest and retry next tick"},
	]


static func make_state() -> Dictionary:
	return {
		"active": true,
		"in_area": true,
		"out_of_area_time": 0.0,
		"recorded_latest": {},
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
	if str(sig.get("origin", "")) == str(inst["id"]):
		return []  # 不记录自身回放（避免自激回放链）；其它罐可记录它
	var radius: float = BAL.ECHO_RECORD_RADIUS
	var dist: float = Vector2(
		float(sig.get("x", 0.0)) - float(inst["x"]),
		float(sig.get("y", 0.0)) - float(inst["y"])
	).length()
	if dist > radius:
		return []
	# latch：只保留最近一条（经过修改链后的最终强度）
	state["recorded_latest"] = {
		"tick": int(ctx["tick"]),
		"intensity": float(sig.get("intensity", 0.0)),
		"kind": str(sig.get("kind", "")),
		"type": sig_type,
	}
	return []


static func on_tick(ctx) -> Array:
	var state: Dictionary = ctx["state"]
	if not bool(state.get("active", true)):
		return []
	var dt: float = float(ctx["dt"])
	state["replay_timer"] = float(state.get("replay_timer", 0.0)) + dt
	if float(state["replay_timer"]) < BAL.ECHO_REPLAY_INTERVAL_S:
		return []
	var latest_v = state.get("recorded_latest", {})
	if not (latest_v is Dictionary):
		return []
	var latest: Dictionary = latest_v
	if latest.is_empty():
		return []
	var engine = ctx["engine"]
	if float(engine.get_group_cooldown(COOLDOWN_GROUP)) > 0.0:
		return []  # 共享冷却被占：记录保留，下一 tick 再试
	var inst: Dictionary = ctx["instance"]
	var replayed_intensity: float = clampf(
		float(latest.get("intensity", 0.0)) * BAL.ECHO_REPLAY_FACTOR, 0.0, 1.0
	)
	state["replay_timer"] = 0.0
	state["replays"] = int(state.get("replays", 0)) + 1
	state["recorded_latest"] = {}
	engine.set_group_cooldown(COOLDOWN_GROUP, BAL.ECHO_REPLAY_INTERVAL_S)
	return [{
		"type": "noise",
		"origin": str(inst["id"]),
		"x": float(inst["x"]),
		"y": float(inst["y"]),
		"intensity": replayed_intensity,
		"kind": "replay",
		"distortion": BAL.ECHO_DISTORTION,
		"source": "anomaly:echo_canister",
		"tick": int(ctx["tick"]),
	}]
