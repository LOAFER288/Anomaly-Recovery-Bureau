# tide_secondary_poc.gd
# 职责：S4-1 回声潮「二次放大」实测——异常引擎内部产出（on_tick 噪声：浮石共振/噤声偶爆音/回声罐回放）
#   在潮期间经 emit_filter 与原始噪声走同一变换：强度×2（上限 1.0）、失真 +0.5、方向偏 ±2 档，
#   并排程 +0.25s/+0.75s 两条 kind=tide 重播（位置=原位置+64u）；阈值 <0.3 与 tide_replay 豁免；
#   同种子确定性。对照：无潮时浮石共振仍为 0.30 且不产出 tide 重播。
# 运行：godot --headless --path . -s res://tests/integration/tide_secondary_poc.gd
extends SceneTree

const Sim = preload("res://game/shared/raid_sim.gd")
const MapGen = preload("res://game/shared/mapgen.gd")
const BAL = preload("res://game/shared/balance.gd")

const SEED: int = 20261220
const DT: float = 1.0 / 30.0

var _passed: int = 0
var _failed: int = 0


func _expect(ok: bool, label: String) -> void:
	if ok:
		_passed += 1
		print("[PASS] ", label)
	else:
		_failed += 1
		print("[FAIL] ", label)


func _initialize() -> void:
	print("[TIDE2] START seed=", SEED)
	var ctl: Dictionary = _run_stone(SEED, false, 40)
	_expect(ctl["found"] and absf(float(ctl["res"]["intensity"]) - BAL.FLOAT_RESONANCE_BASE) < 0.001 and ctl["replays"].size() == 0,
		"对照（无潮）：浮石共振 intensity=%.2f，不产生 tide 重播（重播 %d 条）" % [float(ctl["res"]["intensity"]), ctl["replays"].size()])
	var tid: Dictionary = _run_stone(SEED, true, 40)
	var res: Dictionary = tid["res"]
	_expect(tid["found"] and absf(float(res["intensity"]) - BAL.FLOAT_RESONANCE_BASE * BAL.NOISE_TIDE_AMPLIFY) < 0.001,
		"二次放大：潮期间浮石共振 0.30 → ×2=%.2f（实际 %.3f）" % [BAL.FLOAT_RESONANCE_BASE * BAL.NOISE_TIDE_AMPLIFY, float(res["intensity"])])
	var dir: int = int(res.get("dir_offset", 0))
	_expect(absf(float(res.get("distortion", 0.0)) - BAL.NOISE_TIDE_DISTORTION) < 0.001 and absi(dir) <= BAL.NOISE_TIDE_DIR_ERROR_BANDS,
		"二次放大：失真 +0.5（实际 %.2f）、方向偏移 ±%d 档（实际 %d）" % [float(res.get("distortion", 0.0)), BAL.NOISE_TIDE_DIR_ERROR_BANDS, dir])
	var reps: Array = tid["replays"]
	_expect(reps.size() == 2, "二次放大：额外排程 2 条 kind=tide 重播（实际 %d 条）" % reps.size())
	var timing_ok: bool = false
	if reps.size() == 2:
		var d0: int = int(reps[0]["tick"]) - int(tid["emit_tick"])
		var d1: int = int(reps[1]["tick"]) - int(tid["emit_tick"])
		# 0.25s=7.5 tick → 第 8 或 9 tick；0.75s=22.5 tick → 第 23 或 24 tick（含 ±1 调度容差）
		timing_ok = d0 >= 7 and d0 <= 9 and d1 >= 22 and d1 <= 24
		_expect(timing_ok, "重播时点：+0.25s/+0.75s（实测 tick 差 %d / %d）" % [d0, d1])
	else:
		_expect(false, "重播时点：条数不足")
	var fields_ok: bool = reps.size() == 2
	var pos_ok: bool = reps.size() == 2
	for rp in reps:
		if str(rp.get("kind", "")) != "tide" or not bool(rp.get("tide_replay", false)) \
				or absf(float(rp.get("intensity", 0.0)) - 0.6) > 0.001 \
				or absf(float(rp.get("distortion", 0.0)) - BAL.NOISE_TIDE_DISTORTION) > 0.001 \
				or str(rp.get("origin", "")) != str(res.get("origin", "")):
			fields_ok = false
		var p0: Vector2 = Vector2(float(res.get("x", 0.0)), float(res.get("y", 0.0)))
		var p1: Vector2 = Vector2(float(rp.get("x", 0.0)), float(rp.get("y", 0.0)))
		if absf(p0.distance_to(p1) - BAL.NOISE_TIDE_REPLAY_DISPLACE) > 0.5:
			pos_ok = false
	_expect(fields_ok, "重播字段：kind=tide / tide_replay=true / intensity=0.6 / distortion=0.5 / origin 保留")
	_expect(pos_ok, "重播位置：原位置 + 随机方向偏移 64u（两条各自独立）")

	# ---- 阈值 / 豁免 / 上限（直接走同一变换，不推进 tick）----
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.env.tide_active = true
	sim.env.tide_remaining = 30.0
	var env = sim.env
	var n0: int = env.pending_replays.size()
	var low: Dictionary = env.apply_tide_to_emission({"type": "noise", "origin": "x", "x": 10.0, "y": 20.0, "intensity": 0.2, "kind": "replay"})
	_expect(absf(float(low["intensity"]) - 0.2) < 0.001 and not low.has("tide_amplified") and env.pending_replays.size() == n0,
		"阈值：intensity < 0.3 不放大、不排程重播")
	var rep: Dictionary = env.apply_tide_to_emission({"type": "noise", "origin": "x", "x": 10.0, "y": 20.0, "intensity": 0.8, "kind": "tide", "tide_replay": true})
	_expect(absf(float(rep["intensity"]) - 0.8) < 0.001 and not rep.has("tide_amplified") and env.pending_replays.size() == n0,
		"豁免：tide_replay=true 不再放大、不再排程（防递归）")
	var burst: Dictionary = env.apply_tide_to_emission({"type": "noise", "origin": "hush_01", "x": 30.0, "y": 40.0, "intensity": 1.0, "kind": "burst"})
	var new_rep: Array = env.pending_replays.slice(n0)
	_expect(absf(float(burst["intensity"]) - 1.0) < 0.001 and absf(float(burst.get("distortion", 0.0)) - 0.5) < 0.001 \
			and bool(burst.get("tide_amplified", false)) and new_rep.size() == 2 \
			and absf(float(new_rep[0]["intensity"]) - 1.0) < 0.001 and absf(float(new_rep[1]["intensity"]) - 1.0) < 0.001,
		"上限：爆音 1.0×2 截断为 1.0、失真 +0.5，排程 2 条 intensity=1.0 重播")

	# ---- 确定性：同种子同输入两次运行签名一致 ----
	var a: Dictionary = _run_stone(SEED, true, 40)
	var b: Dictionary = _run_stone(SEED, true, 40)
	_expect(str(a["signature"]) == str(b["signature"]) and a["signature"].size() > 0,
		"确定性：同种子两次运行重播序列完全一致（%d 条签名项）" % a["signature"].size())
	print("[TIDE2] SUMMARY passed=", _passed, " failed=", _failed)
	print("[TIDE2] RESULT ", "PASS" if _failed == 0 else "FAIL")
	quit(0 if _failed == 0 else 1)


func _inp(sid: String) -> Dictionary:
	return {sid: {"t": "input", "seq": 1, "tick": 0, "moveX": 0.0, "moveY": 0.0, "aimX": 1.0, "aimY": 0.0, "flags": 0}}


func _run_stone(p_seed: int, with_tide: bool, ticks_after: int) -> Dictionary:
	var sim = Sim.new(p_seed, {"enemy_count": 0})
	sim.add_player("s_01")
	sim.raid_time = BAL.PREPARE_S - 0.001
	var t: int = 0
	sim.step(t, {}, DT)
	t += 1
	# 噤声偶挪到入口房中心（远离浮石，避免 5m 内 ×0.1 衰减干扰）
	var hush_id: String = ""
	var stone_id: String = ""
	var ids: Array = sim.world["items"].keys()
	ids.sort()
	for iid_v in ids:
		var iid: String = str(iid_v)
		var kind: String = str(sim.item_meta[iid]["kind"])
		if kind == "hush_doll" and hush_id == "":
			hush_id = iid
		elif kind == "negative_mass_stone" and stone_id == "":
			stone_id = iid
	if hush_id != "":
		var entry: Dictionary = {}
		for r in sim.map["rooms"]:
			if str(r["kind"]) == "entry":
				entry = r
		var hp: Vector2 = Vector2(float(entry["x"]) + float(entry["w"]) * 0.5, float(entry["y"]) + float(entry["h"]) * 0.5)
		var hit: Dictionary = sim.world["items"][hush_id]
		hit["x"] = hp.x
		hit["y"] = hp.y
		sim.world["items"][hush_id] = hit
		if sim.anomaly_engine.instances.has(hush_id):
			sim.anomaly_engine.set_instance_position(hush_id, hp.x, hp.y)
	var stone_pos: Vector2 = Vector2(float(sim.world["items"][stone_id]["x"]), float(sim.world["items"][stone_id]["y"]))
	var p: Dictionary = sim.world["players"]["s_01"]
	p["x"] = stone_pos.x
	p["y"] = stone_pos.y
	sim.world["players"]["s_01"] = p
	sim.prev_positions["s_01"] = stone_pos
	var rec: Dictionary = sim.recover("s_01", stone_id)
	if not bool(rec.get("ok", false)):
		return {"found": false, "res": {}, "replays": [], "emit_tick": -1, "signature": []}
	if with_tide:
		sim.env.tide_active = true
		sim.env.tide_remaining = 30.0
	var res: Dictionary = {}
	var emit_tick: int = -1
	# 浮石每 5s 共振一次（150 tick），首次在携带 5s 后
	var guard: int = 0
	while guard < 260 and emit_tick < 0:
		guard += 1
		sim.step(t, _inp("s_01"), DT)
		for full in sim._noise_full_this_tick:
			if str(full.get("origin", "")) == stone_id and str(full.get("kind", "")) == "resonance" and not bool(full.get("tide_replay", false)):
				res = full.duplicate(true)
				emit_tick = t
				break
		t += 1
	var replays: Array = []
	var signature: Array = []
	for i in range(ticks_after):
		sim.step(t, _inp("s_01"), DT)
		for full in sim._noise_full_this_tick:
			if str(full.get("kind", "")) == "tide":
				var rp: Dictionary = full.duplicate(true)
				rp["tick"] = t
				replays.append(rp)
				signature.append("%d|%s|%.4f|%.2f|%.2f|%.2f" % [t, str(rp.get("origin", "")), float(rp.get("intensity", 0.0)), float(rp.get("x", 0.0)), float(rp.get("y", 0.0)), float(rp.get("distortion", 0.0))])
		t += 1
	return {"found": emit_tick >= 0, "res": res, "replays": replays, "emit_tick": emit_tick, "signature": signature}
