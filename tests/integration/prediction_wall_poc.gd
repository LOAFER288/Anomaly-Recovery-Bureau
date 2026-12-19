# prediction_wall_poc.gd
# 职责：Sprint3 S3-1 接入验证——客户端 prediction.gd 注入 roomStatic.colliders 后，贴墙滑行与
#   负重移速下与权威模拟（ArbRaidSim）逐 tick 和解收敛（含 3 tick 网络延迟）。headless PoC。
# 覆盖：
#   1) 带 colliders 预测：900 tick 撞墙/滑行/换向 + 3 tick 延迟，逐 tick diff < 0.05、hard=0，
#      与权威位置误差 ≤ 延迟上界（移速×延迟×dt + ε）。
#   2) 权威与预测全程不穿墙（圆心到任意 AABB 距离 ≥ PLAYER_RADIUS − ε）。
#   3) 对照：不带 colliders 的同输入预测会穿墙/离开可行走区（证明本测试确实触发了碰撞分支）。
#   4) 负重移速本地重算 speed_mult_for 与服务端口径一致（空手/8kg/持浮石/倒地）。
#   5) 非 active 阶段 reset_to：清未确认队列、清残差、位置回权威。
# 运行：godot --headless --path . -s res://tests/integration/prediction_wall_poc.gd
# 退出码：PASS=0 / FAIL=1（RUNNER 另查 SCRIPT ERROR）。

extends SceneTree

const Sim = preload("res://game/shared/raid_sim.gd")
const Pred = preload("res://game/client/prediction.gd")
const Protocol = preload("res://game/shared/protocol.gd")
const BAL = preload("res://game/shared/balance.gd")

const SEED: int = 20261220
const DT: float = 1.0 / 30.0
const LATENCY: int = 3
const RUN_TICKS: int = 900

var _passed: int = 0
var _failed: int = 0


func _expect(ok: bool, label: String) -> void:
	if ok:
		_passed += 1
		print("[PASS] ", label)
	else:
		_failed += 1
		print("[FAIL] ", label)


func _move_at(tick: int, t0: int) -> Vector2:
	var seg: int = int((tick - t0) / 60) % 4
	match seg:
		0:
			return Vector2(-1.0, -0.15)
		1:
			return Vector2(0.1, -1.0)
		2:
			return Vector2(1.0, 0.35)
		_:
			return Vector2(-0.25, 1.0)


func _penetrates(p: Vector2, colliders: Array, radius: float) -> bool:
	for c in colliders:
		var rx: float = float(c.get("x", 0.0))
		var ry: float = float(c.get("y", 0.0))
		var rw: float = float(c.get("w", 0.0))
		var rh: float = float(c.get("h", 0.0))
		var nearest: Vector2 = Vector2(clampf(p.x, rx, rx + rw), clampf(p.y, ry, ry + rh))
		if p.distance_to(nearest) < radius - 0.05:
			return true
	return false


func _inside_any(p: Vector2, colliders: Array) -> bool:
	for c in colliders:
		var rx: float = float(c.get("x", 0.0))
		var ry: float = float(c.get("y", 0.0))
		var rw: float = float(c.get("w", 0.0))
		var rh: float = float(c.get("h", 0.0))
		if p.x > rx and p.x < rx + rw and p.y > ry and p.y < ry + rh:
			return true
	return false


func _initialize() -> void:
	print("[PREDWALL] START seed=", SEED, " latency=", LATENCY, " ticks=", RUN_TICKS)
	_test_wall_convergence()
	_test_speed_mult()
	_test_reset_to()
	print("[PREDWALL] SUMMARY pass=%d fail=%d" % [_passed, _failed])
	print("[PREDWALL] RESULT %s" % ("PASS" if _failed == 0 else "FAIL"))
	quit(0 if _failed == 0 else 1)


func _test_wall_convergence() -> void:
	var sim = Sim.new(SEED, {})
	var add: Dictionary = sim.add_player("s01")
	_expect(bool(add.get("ok", false)), "sim add_player ok")
	var sid: String = "s01"
	var spawn: Vector2 = Vector2(float(add["x"]), float(add["y"]))
	# 准备阶段（10s）：服务端不消费测试输入，先推到 active。
	var t: int = 0
	while str(sim.phase) != "active" and t < 400:
		t += 1
		sim.step(t, {}, DT)
	_expect(str(sim.phase) == "active", "sim 进入 active tick=%d" % t)
	var colliders: Array = sim.world["colliders"]
	_expect(colliders.size() > 0, "colliders 非空 n=%d" % colliders.size())

	var pred = Pred.new(sid, spawn.x, spawn.y, 1)
	pred.set_colliders(colliders)
	var pred_free = Pred.new(sid, spawn.x, spawn.y, 1)  # 对照：未注入 colliders
	var t0: int = t
	var inflight: Array = []
	var seq: int = 0
	var last_delivered: int = -1
	var max_diff: float = 0.0
	var max_err_late: float = 0.0
	var max_err_server: float = 0.0
	var moved_blocked: bool = false
	var penalty_hits: int = 0
	for i in range(RUN_TICKS):
		t += 1
		var mv: Vector2 = _move_at(t, t0)
		seq += 1
		var inp: Dictionary = Protocol.make_input(seq, t, mv.x, mv.y, 1.0, 0.0, 0)
		pred.apply_input(inp)
		pred_free.apply_input(inp)
		inflight.append({"deliver": t + LATENCY, "msg": inp})
		var deliver_msg: Variant = null
		if inflight.size() > 0 and int(inflight[0]["deliver"]) <= t:
			deliver_msg = inflight.pop_front()["msg"]
			last_delivered = int(deliver_msg["seq"])
		var srv_in: Dictionary = {}
		if deliver_msg != null:
			srv_in[sid] = deliver_msg
		sim.step(t, srv_in, DT)
		var srv_pos: Vector2 = Vector2(
			float(sim.world["players"][sid]["x"]), float(sim.world["players"][sid]["y"])
		)
		var rres: Dictionary = pred.on_authority(t, sim.world["players"], last_delivered)
		var diff: float = float(rres.get("diff", 0.0))
		if i >= LATENCY + 5:
			max_diff = maxf(max_diff, diff)
		if _penetrates(srv_pos, colliders, BAL.PLAYER_RADIUS):
			penalty_hits += 1
		if _penetrates(pred.local_position(), colliders, BAL.PLAYER_RADIUS):
			penalty_hits += 1
		if _penetrates(pred_free.local_position(), colliders, BAL.PLAYER_RADIUS) or _inside_any(pred_free.local_position(), colliders):
			moved_blocked = true
		if i >= LATENCY + 5:
			max_err_server = maxf(max_err_server, srv_pos.distance_to(pred.local_position()))
	_expect(pred.hard_count == 0, "带 colliders 预测 hard_count=0（实际 %d，smooth=%d）" % [pred.hard_count, pred.smooth_count])
	_expect(max_diff < 0.05, "逐 tick 预测误差 diff < 0.05（实际 %.5f）" % max_diff)
	# 预测位置 = 权威位置 + 重放未确认输入（≤LATENCY 步）：上界 = 移速×LATENCY×dt + 浮点余量。
	var err_bound: float = BAL.PLAYER_SPEED * BAL.FLOAT_SPEED_MULT * float(LATENCY) * DT + 0.5
	_expect(max_err_server <= err_bound, "预测-权威位置差 ≤ 延迟上界 %.2f（实际 %.3f）" % [err_bound, max_err_server])
	_expect(penalty_hits == 0, "权威与预测全程不穿墙（违规次数 %d）" % penalty_hits)
	_expect(moved_blocked, "对照组（无 colliders）穿墙/离区，说明碰撞分支被触发")
	var free_final: Vector2 = pred_free.local_position()
	var srv_final: Vector2 = Vector2(
		float(sim.world["players"][sid]["x"]), float(sim.world["players"][sid]["y"])
	)
	var free_dist: float = free_final.distance_to(srv_final)
	_expect(free_dist > 20.0, "对照预测与权威终态显著偏离（%.1f u）" % free_dist)
	print("[PREDWALL] wall_run max_diff=%.5f max_err=%.3f free_final=%s srv_final=%s smooth=%d hard=%d" % [
		max_diff, max_err_server, str(free_final.snapped(Vector2(0.1, 0.1))), str(srv_final.snapped(Vector2(0.1, 0.1))),
		pred.smooth_count, pred.hard_count])


func _test_speed_mult() -> void:
	var sim = Sim.new(SEED, {})
	sim.add_player("s01")
	var t: int = 0
	while str(sim.phase) != "active" and t < 400:
		t += 1
		sim.step(t, {}, DT)
	# 取本局真实的两件回声罐 id（mapgen 命名：item_echo_canister / item_echo_canister_2）
	var can_ids: Array = []
	var iids: Array = sim.world["items"].keys()
	iids.sort()
	for iid_v in iids:
		if str(sim.item_meta[str(iid_v)]["kind"]) == "echo_canister":
			can_ids.append(str(iid_v))
	_expect(can_ids.size() >= 2, "本局至少 2 件回声罐（实际 %d）" % can_ids.size())
	var two_real: Array = [can_ids[0], can_ids[1]]
	var two: float = Pred.speed_mult_for(two_real, 2)
	_expect(absf(two - 0.72) < 0.0001, "8kg 负重移速 ×0.72（实际 %.4f，ids=%s）" % [two, str(two_real)])
	sim.world["players"]["s01"]["carrying"] = two_real.duplicate()
	sim.step(t + 1, {}, DT)
	var srv_mult: float = float(sim.world["players"]["s01"].get("speedMult", -1.0))
	_expect(absf(srv_mult - two) < 0.0001, "与服务端 speedMult 一致（服务端 %.4f vs 本地 %.4f）" % [srv_mult, two])
	# 其它静态用例（pattern 由 id 规则解析，不依赖真实物品存在）
	var empty: float = Pred.speed_mult_for([], 2)
	_expect(absf(empty - 1.0) < 0.0001, "空手移速 ×1.0（实际 %.4f）" % empty)
	var stone: float = Pred.speed_mult_for(["item_negative_mass_stone_01"], 2)
	_expect(absf(stone - BAL.FLOAT_SPEED_MULT) < 0.0001, "持浮石移速 ×1.2（实际 %.4f）" % stone)
	var down: float = Pred.speed_mult_for([], 0)
	_expect(absf(down) < 0.0001, "倒地移速 0（实际 %.4f）" % down)


func _test_reset_to() -> void:
	var pred = Pred.new("s01", 100.0, 100.0, 1)
	pred.set_colliders([])
	for i in range(1, 6):
		pred.apply_input(Protocol.make_input(i, 0, 1.0, 0.0, 1.0, 0.0, 0))
	_expect(pred.pending_count() == 5, "reset 前 pending=5（实际 %d）" % pred.pending_count())
	pred.visual_offset = Vector2(3.0, -2.0)
	pred.reset_to(250.0, 320.0, 3)
	_expect(pred.pending_count() == 2, "reset_to(ack=3) 后仅保留 seq>3 的 2 条（实际 %d）" % pred.pending_count())
	_expect(pred.visual_offset == Vector2.ZERO, "reset_to 清空平滑残差")
	_expect(pred.local_position() == Vector2(250.0, 320.0), "reset_to 位置回权威 (%s)" % str(pred.local_position()))
	pred.reset_to(260.0, 330.0, 5)
	_expect(pred.pending_count() == 0, "reset_to(ack=5) 清空全部未确认输入")
