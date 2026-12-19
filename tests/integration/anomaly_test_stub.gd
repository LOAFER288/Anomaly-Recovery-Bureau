# anomaly_test_stub.gd
# 职责：测试桩异常定义（不进正式注册表）。用于验证级联深度上限、每 tick 信号上限与「只加定义即可扩展」。
# 依赖：无。不依赖 Node/Time/随机/网络。
# 纯函数：是（全部 static）。
# 单测：tests/integration/anomaly_poc.gd。
# 模式（由定义字典 stub_mode 指定）：
#   "cascade"：on_signal 每次产出一条新信号 → 触发无限级联直到被 bus 深度上限截断。
#   "burst"  ：on_tick 在 tick==1 产出 burst_count 条信号 → 触发每 tick 信号数上限截断。

extends RefCounted


static func make_state() -> Dictionary:
	return {"emitted": 0, "ticks": 0}


static func modify_signal(_ctx, sig):
	return sig


static func on_signal(ctx, sig) -> Array:
	if str(ctx["def"].get("stub_mode", "cascade")) != "cascade":
		return []
	var state: Dictionary = ctx["state"]
	state["emitted"] = int(state.get("emitted", 0)) + 1
	return [{
		"type": "noise",
		"origin": str(ctx["instance"]["id"]),
		"x": float(sig.get("x", 0.0)),
		"y": float(sig.get("y", 0.0)),
		"intensity": float(sig.get("intensity", 0.5)),
		"kind": "stub_cascade",
	}]


static func on_tick(ctx) -> Array:
	var state: Dictionary = ctx["state"]
	state["ticks"] = int(state.get("ticks", 0)) + 1
	if str(ctx["def"].get("stub_mode", "cascade")) != "burst":
		return []
	if int(ctx.get("tick", -1)) != 1:
		return []
	var count: int = int(ctx["def"].get("burst_count", 100))
	var out: Array = []
	for i in range(count):
		out.append({
			"type": "noise", "origin": str(ctx["instance"]["id"]),
			"x": 0.0, "y": 0.0, "intensity": 0.5, "kind": "stub_burst",
		})
	return out
