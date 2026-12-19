# hush_doll.gd
# 职责：噤声偶（Hush Doll）异常定义与纯函数规则。
#   规则（GDD §2.3 ④，数值为占位待调平）：半径 5m 内所有 noise 强度衰减到 10%；
#   范围内 voice 被完全抑制（不产出/不传播）；每 60s 吸收一段声音，并在之后随机
#   RELEASE_MIN_S..RELEASE_MAX_S 秒一次性释放为高强度 noise（kind="burst"）。
# 依赖：无（不使用全局随机；释放倒计时用 ctx["rng"] 注入的 ArbRng）。
# 纯函数：是（全部 static；状态由 engine 持有并通过 ctx 传入）。
# 单测：tests/integration/anomaly_poc.gd。
# 数值标记：5m / 10% / 60s / 5..15s 均为占位值。

extends RefCounted

const RADIUS_M: float = 5.0
const ATTENUATION: float = 0.1
const ABSORB_INTERVAL_S: float = 60.0
const RELEASE_MIN_S: float = 5.0
const RELEASE_MAX_S: float = 15.0
const RELEASE_INTENSITY: float = 1.0


static func display_name() -> String:
	return "噤声偶"


static func attributes() -> Dictionary:
	# GDD §2.2 Anomaly.attributes（占位值）
	return {
		"researchValue": 25,
		"economicValue": 4,
		"mass": 2.0,
		"transportRequirement": 1,
		"signalFootprint": 1,
		"fragility": 0.1,
		"containmentRule": "keep within 5m silence field",
	}


static func triggers() -> Array:
	return [
		{"condition": "noiseWithin", "threshold_m": RADIUS_M, "cooldown_s": 0.0},
		{"condition": "absorbRelease", "threshold_m": RADIUS_M, "cooldown_s": ABSORB_INTERVAL_S},
	]


static func behavior_rules() -> Array:
	return [
		{"if": "noise within 5m", "then": "intensity *= 0.1"},
		{"if": "voice within 5m", "then": "suppress (drop signal)"},
		{"if": "every 60s and pending sound exists", "then": "absorb one sound, release later at random 5..15s as burst noise"},
	]


static func make_state() -> Dictionary:
	return {
		"active": true,
		"in_area": true,
		"out_of_area_time": 0.0,
		"pending_sounds": [],
		"absorb_timer": 0.0,
		"release_timer": -1.0,
		"absorbed_count": 0,
		"released_count": 0,
		"absorbed_intensity": 0.0,
		"suppressed_voice": 0,
		"attenuated_noise": 0,
	}


static func modify_signal(ctx, sig):
	var state: Dictionary = ctx["state"]
	if not bool(state.get("active", true)):
		return sig
	var inst: Dictionary = ctx["instance"]
	if str(sig.get("origin", "")) == str(inst["id"]):
		return sig  # 自身释放的爆音不再被自己衰减
	var radius: float = RADIUS_M * float(ctx["units_per_meter"])
	var dist: float = Vector2(
		float(sig.get("x", 0.0)) - float(inst["x"]),
		float(sig.get("y", 0.0)) - float(inst["y"])
	).length()
	if dist > radius:
		return sig
	var sig_type: String = str(sig.get("type", ""))
	if sig_type == "voice":
		state["suppressed_voice"] = int(state.get("suppressed_voice", 0)) + 1
		return null  # 范围内语音失效
	if sig_type == "noise":
		state["attenuated_noise"] = int(state.get("attenuated_noise", 0)) + 1
		var modified: Dictionary = sig.duplicate(true)
		modified["intensity"] = float(sig.get("intensity", 0.0)) * ATTENUATION
		modified["hush_attenuated"] = true
		modified["tick"] = int(ctx["tick"])
		return modified
	return sig


static func on_signal(ctx, sig) -> Array:
	var state: Dictionary = ctx["state"]
	if not bool(state.get("active", true)):
		return []
	# 只吸收经过本偶衰减、且确实来自范围内的声音；自身爆音不吸收。
	if not bool(sig.get("hush_attenuated", false)):
		return []
	if str(sig.get("type", "")) != "noise":
		return []
	var pending: Array = state.get("pending_sounds", [])
	pending.append({
		"tick": int(ctx["tick"]),
		"intensity": float(sig.get("intensity", 0.0)),
		"kind": str(sig.get("kind", "")),
	})
	while pending.size() > 32:
		pending.pop_front()
	state["pending_sounds"] = pending
	return []


static func on_tick(ctx) -> Array:
	var state: Dictionary = ctx["state"]
	if not bool(state.get("active", true)):
		return []
	var emitted: Array = []
	# 1) 释放倒计时（到点产生爆音）
	if float(state.get("release_timer", -1.0)) >= 0.0:
		state["release_timer"] = float(state["release_timer"]) - float(ctx["dt"])
		if float(state["release_timer"]) <= 0.0:
			state["release_timer"] = -1.0
			state["released_count"] = int(state.get("released_count", 0)) + 1
			var inst: Dictionary = ctx["instance"]
			emitted.append({
				"type": "noise",
				"origin": str(inst["id"]),
				"x": float(inst["x"]),
				"y": float(inst["y"]),
				"intensity": RELEASE_INTENSITY,
				"kind": "burst",
				"source": "anomaly:hush_doll",
				"tick": int(ctx["tick"]),
			})
	# 2) 吸收计时：每 60s 吸收一段声音并安排随机释放时刻（RNG 注入，确定性可复现）
	state["absorb_timer"] = float(state.get("absorb_timer", 0.0)) + float(ctx["dt"])
	if float(state["absorb_timer"]) >= ABSORB_INTERVAL_S:
		state["absorb_timer"] = float(state["absorb_timer"]) - ABSORB_INTERVAL_S
		var pending: Array = state.get("pending_sounds", [])
		if pending.size() > 0 and float(state.get("release_timer", -1.0)) < 0.0:
			var absorbed: Dictionary = pending.pop_front()
			state["pending_sounds"] = pending
			state["absorbed_count"] = int(state.get("absorbed_count", 0)) + 1
			state["absorbed_intensity"] = float(absorbed.get("intensity", 0.0))
			var rng = ctx["rng"]
			var delay: float = RELEASE_MIN_S + rng.next_float() * (RELEASE_MAX_S - RELEASE_MIN_S)
			state["release_timer"] = delay
	return emitted
