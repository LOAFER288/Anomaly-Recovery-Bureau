# anomaly_poc.gd
# 职责：异常规则引擎 PoC 的 headless 集成测试（不用 gdUnit4，纯 GDScript 断言，PASS→exit 0 / FAIL→exit 1）。
# 覆盖：SignalBus 上限与稳定排序、级联有界、回声罐记录/回放、噤声偶衰减/抑声/吸收释放、
#   同类共享冷却、脱离区域衰减、确定性签名、注册表可扩展。
# 依赖：game/shared/signal_bus.gd、game/shared/anomaly/**、tests/integration/anomaly_test_stub.gd。
# 纯函数：否（测试驱动，但被测对象为确定性模块）。
# 运行：godot --headless --path . -s res://tests/integration/anomaly_poc.gd

extends SceneTree

const SignalBus = preload("res://game/shared/signal_bus.gd")
const AnomalyEngine = preload("res://game/shared/anomaly/anomaly_engine.gd")
const Registry = preload("res://game/shared/anomaly/definitions/registry.gd")
const Constants = preload("res://game/shared/anomaly/anomaly_constants.gd")
const ArbRng = preload("res://game/shared/rng.gd")
const Stub = preload("res://tests/integration/anomaly_test_stub.gd")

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


func _new_bus():
	return SignalBus.new(Constants.MAX_SIGNALS_PER_TICK, Constants.MAX_CASCADE_DEPTH)


func _tick_with(engine, bus, tick: int, rng, signals: Array = []) -> void:
	bus.begin_tick(tick)
	for s in signals:
		bus.push(s, 0)
	engine.step(bus, tick, DT, rng)


func _stub_definition(mode: String, burst_count: int = 100) -> Dictionary:
	return {
		"id": "stub_" + mode,
		"name": "测试桩-" + mode,
		"category": "test",
		"attributes": {},
		"triggers": [],
		"behavior_rules": [],
		"stub_mode": mode,
		"burst_count": burst_count,
		"decay_out_of_area_seconds": Constants.OUT_OF_AREA_DECAY_SECONDS,
		"make_state": Callable(Stub, "make_state"),
		"modify_signal": Callable(Stub, "modify_signal"),
		"on_signal": Callable(Stub, "on_signal"),
		"on_tick": Callable(Stub, "on_tick"),
	}


func _initialize() -> void:
	print("[ANOMALY] START scope=PoC definitions=", Registry.definition_ids())
	_test_registry_data()
	_test_signal_bus_limits()
	_test_cascade_bounded()
	_test_tick_signal_limit()
	_test_echo_canister()
	_test_hush_doll()
	_test_shared_cooldown()
	_test_out_of_area_decay()
	_test_determinism()
	_test_extensibility()
	print("[ANOMALY] SUMMARY passed=", _passed, " failed=", _failed)
	print("[ANOMALY] RESULT ", "PASS" if _failed == 0 else "FAIL")
	quit(0 if _failed == 0 else 1)


func _test_registry_data() -> void:
	var defs: Array = Registry.all_definitions()
	# Sprint2 最小适配：注册表新增 mirror_moss / negative_mass_stone（4 定义），断言同步为完整列表（未削弱）。
	_expect(defs.size() == 4 and Registry.definition_ids() == [
		"echo_canister", "hush_doll", "mirror_moss", "negative_mass_stone"
	], "注册表包含 4 个异常定义（echo_canister / hush_doll / mirror_moss / negative_mass_stone）")
	var ok_data: bool = true
	for d in defs:
		for key in ["id", "name", "category", "attributes", "triggers", "behavior_rules", "make_state", "on_signal", "on_tick"]:
			if not d.has(key):
				ok_data = false
		var attrs: Dictionary = d["attributes"]
		if not attrs.has("researchValue") or not attrs.has("signalFootprint"):
			ok_data = false
	_expect(ok_data, "定义包含 GDD §2.2 的 attributes/triggers/behaviorRules 与回调")


func _test_signal_bus_limits() -> void:
	var bus = _new_bus()
	bus.begin_tick(1)
	var accepted: int = 0
	for i in range(70):
		if bus.push(SignalBus.make_signal("noise", "p", 0.0, 0.0, 0.5, "step"), 0):
			accepted += 1
	var layer: Array = bus.pop_layer(0)
	var ordered: bool = true
	for i in range(layer.size()):
		if int(layer[i]["seq"]) != i:
			ordered = false
	_expect(accepted == 64 and bus.truncated_limit == 6 and layer.size() == 64,
		"SignalBus 每 tick 上限 64：接受 64、截断 6（实际 %d/%d）" % [accepted, bus.truncated_limit])
	_expect(ordered, "SignalBus 同 tick 内按 seq 稳定排序")


func _test_cascade_bounded() -> void:
	var defs: Array = [_stub_definition("cascade")]
	var engine = AnomalyEngine.new(defs)
	engine.add_instance("stub1", "stub_cascade", 0.0, 0.0)
	var bus = _new_bus()
	var rng = ArbRng.new(1)
	_tick_with(engine, bus, 1, rng, [SignalBus.make_signal("noise", "env", 0.0, 0.0, 0.5, "step")])
	var depths: Array = []
	for e in engine.signal_log:
		depths.append(int(e.get("depth", -1)))
	_expect(engine.signal_log.size() == Constants.MAX_CASCADE_DEPTH + 1,
		"级联有界：处理层数 = maxCascadeDepth+1（实际 %d 条）" % engine.signal_log.size())
	_expect(bus.max_depth_seen == Constants.MAX_CASCADE_DEPTH and bus.truncated_depth >= 1,
		"级联有界：max_depth_seen=%d 被截断 %d 次，无无限递归" % [bus.max_depth_seen, bus.truncated_depth])
	_expect(not depths.has(Constants.MAX_CASCADE_DEPTH + 1), "级联有界：日志中不存在超过上限的深度")


func _test_tick_signal_limit() -> void:
	var defs: Array = [_stub_definition("burst", 100)]
	var engine = AnomalyEngine.new(defs)
	engine.add_instance("burst1", "stub_burst", 0.0, 0.0)
	var bus = _new_bus()
	_tick_with(engine, bus, 1, ArbRng.new(2))
	_expect(bus.accepted_total == 64 and bus.truncated_limit == 36,
		"每 tick 信号上限：100 条中接受 64、截断 36（实际 %d/%d）" % [bus.accepted_total, bus.truncated_limit])
	_expect(engine.signal_log.size() == 64, "每 tick 上限截断后只处理 64 条（实际 %d）" % engine.signal_log.size())


func _test_echo_canister() -> void:
	var engine = AnomalyEngine.new(Registry.all_definitions())
	engine.add_instance("echo1", "echo_canister", 0.0, 0.0)
	var bus = _new_bus()
	var rng = ArbRng.new(11)
	for t in range(1, 21):
		_tick_with(engine, bus, t, rng, [SignalBus.make_signal("noise", "player", 10.0, 0.0, 1.0, "step")])
	var latest20: Dictionary = engine.get_instance_state("echo1").get("recorded_latest", {})
	# 400u > 8m(256u)：不记录、latch 保留
	_tick_with(engine, bus, 21, rng, [SignalBus.make_signal("noise", "far", 400.0, 0.0, 0.5, "step")])
	var latest21: Dictionary = engine.get_instance_state("echo1").get("recorded_latest", {})
	_expect(int(latest20.get("tick", -1)) == 20 and absf(float(latest20.get("intensity", 0.0)) - 1.0) < 0.001,
		"回声罐 latch：8m 内记录最近一条（tick=%d intensity=%.2f）" % [int(latest20.get("tick", -1)), float(latest20.get("intensity", 0.0))])
	_expect(int(latest21.get("tick", -1)) == 20 and str(latest21.get("kind", "")) == "step",
		"回声罐 latch：400u 外信号不记录、latch 保留 tick=%d" % int(latest21.get("tick", -1)))
	for t in range(22, 931):
		_tick_with(engine, bus, t, rng, [])
	var st30: Dictionary = engine.get_instance_state("echo1")
	var replay_entries: Array = []
	for e in engine.signal_log:
		if str(e.get("type", "")) == "noise" and str(e.get("kind", "")) == "replay":
			replay_entries.append(e)
	_expect(int(st30.get("replays", 0)) == 1 and replay_entries.size() == 1,
		"回声罐：30s 到点回放一次并消费 latch（replays=%d, log=%d）" % [int(st30.get("replays", 0)), replay_entries.size()])
	if replay_entries.size() > 0:
		var r: Dictionary = replay_entries[0]
		_expect(str(r["type"]) == "noise" and str(r["origin"]) == "echo1" and absf(float(r["intensity"]) - 0.4) < 0.001 and absf(float(r.get("distortion", 0.0)) - 0.6) < 0.001,
			"回声罐：回放 noise/origin=echo1/强度 0.4/失真 0.6（实际 %.4f/%.2f）" % [float(r["intensity"]), float(r.get("distortion", 0.0))])
		_expect(absf(float(r["x"])) < 0.001 and absf(float(r["y"])) < 0.001, "回声罐：回放位置在自身位置(0,0)")
	_expect((engine.get_instance_state("echo1").get("recorded_latest", {}) as Dictionary).is_empty(), "回声罐：回放后 latch 清空（消费）")
	for t in range(931, 1831):
		_tick_with(engine, bus, t, rng, [])
	_expect(int(engine.get_instance_state("echo1").get("replays", 0)) == 1,
		"回声罐：latch 清空后 30s 无新声不回放（replays=%d）" % int(engine.get_instance_state("echo1").get("replays", 0)))


func _test_hush_doll() -> void:
	var engine = AnomalyEngine.new(Registry.all_definitions())
	engine.add_instance("hush1", "hush_doll", 0.0, 0.0)
	var bus = _new_bus()
	var rng = ArbRng.new(2026)
	for t in range(1, 2401):
		var sigs: Array = [SignalBus.make_signal("noise", "player", 10.0, 0.0, 1.0, "step")]
		if t == 10:
			sigs.append(SignalBus.make_signal("voice", "player", 10.0, 0.0, 1.0, "talk"))
		if t == 11:
			sigs.append(SignalBus.make_signal("noise", "far", 400.0, 0.0, 1.0, "step"))
		_tick_with(engine, bus, t, rng, sigs)
	var st: Dictionary = engine.get_instance_state("hush1")
	var first_noise: float = -1.0
	var outside_noise: float = -1.0
	var voice_logged: bool = false
	var burst_entries: Array = []
	for e in engine.signal_log:
		var tp: String = str(e.get("type", ""))
		if tp == "voice":
			voice_logged = true
		if tp == "noise" and str(e.get("origin", "")) == "player" and first_noise < 0.0:
			first_noise = float(e.get("intensity", -1.0))
		if tp == "noise" and str(e.get("origin", "")) == "far":
			outside_noise = float(e.get("intensity", -1.0))
		if str(e.get("kind", "")) == "burst":
			burst_entries.append(e)
	_expect(abs(first_noise - 0.1) < 0.001, "噤声偶：范围内 noise 强度衰减到 0.1（实际 %.4f）" % first_noise)
	_expect(abs(outside_noise - 1.0) < 0.001, "噤声偶：范围外 noise 不受影响（实际 %.4f）" % outside_noise)
	_expect(not voice_logged and int(st.get("suppressed_voice", 0)) == 1,
		"噤声偶：范围内 voice 被抑制（suppressed_voice=%d）" % int(st.get("suppressed_voice", 0)))
	_expect(int(st.get("absorbed_count", 0)) >= 1 and int(st.get("released_count", 0)) >= 1 and burst_entries.size() >= 1,
		"噤声偶：60s 吸收一段声音并在随机延迟后释放爆音（absorbed=%d released=%d）" % [int(st.get("absorbed_count", 0)), int(st.get("released_count", 0))])
	if burst_entries.size() > 0:
		var b: Dictionary = burst_entries[0]
		_expect(str(b["origin"]) == "hush1" and str(b["type"]) == "noise" and abs(float(b["intensity"]) - 1.0) < 0.001,
			"噤声偶：爆音为 noise/origin=hush1/强度 1.0（实际 %.4f）" % float(b["intensity"]))


func _test_shared_cooldown() -> void:
	var engine = AnomalyEngine.new(Registry.all_definitions())
	engine.add_instance("c1", "echo_canister", 0.0, 0.0)
	engine.add_instance("c2", "echo_canister", 400.0, 0.0)
	var bus = _new_bus()
	var rng = ArbRng.new(33)
	for t in range(1, 901):
		# t=900 是 c1 回放 tick：c1 位置不再喂声（latch 在回放后为空），只喂 c2 侧
		var sigs: Array = [SignalBus.make_signal("noise", "p", 400.0, 0.0, 1.0, "step")]
		if t < 900:
			sigs.append(SignalBus.make_signal("noise", "p", 0.0, 0.0, 1.0, "step"))
		_tick_with(engine, bus, t, rng, sigs)
	var replays_after_30s: Array = []
	for e in engine.signal_log:
		if str(e.get("kind", "")) == "replay":
			replays_after_30s.append(str(e.get("origin", "")))
	_expect(replays_after_30s.size() == 1 and replays_after_30s[0] == "c1",
		"共享冷却：30s 到点只有首个实例 c1 回放（实际 %s）" % str(replays_after_30s))
	_expect(engine.get_group_cooldown("echo_canister:replay") > 0.0,
		"共享冷却：触发后冷却组进入冷却（剩余 %.2fs）" % engine.get_group_cooldown("echo_canister:replay"))
	for t in range(901, 1801):
		# c1 不再有新声音（10s 窗口后记录清空）；只给 c2 喂声
		_tick_with(engine, bus, t, rng, [SignalBus.make_signal("noise", "p", 400.0, 0.0, 1.0, "step")])
	var replay_origins: Array = []
	for e in engine.signal_log:
		if str(e.get("kind", "")) == "replay":
			replay_origins.append(str(e.get("origin", "")))
	_expect(replay_origins == ["c1", "c2"], "共享冷却：第二个 30s 轮到 c2，不重复刷 c1（实际 %s）" % str(replay_origins))


func _test_out_of_area_decay() -> void:
	var engine = AnomalyEngine.new(Registry.all_definitions())
	engine.set_active_area(-100.0, -100.0, 200.0, 200.0)
	engine.add_instance("echo1", "echo_canister", 0.0, 0.0)
	var bus = _new_bus()
	var rng = ArbRng.new(44)
	for t in range(1, 21):
		_tick_with(engine, bus, t, rng, [SignalBus.make_signal("noise", "p", 0.0, 0.0, 1.0, "step")])
	engine.set_instance_position("echo1", 1000.0, 0.0)
	for t in range(21, 181):
		_tick_with(engine, bus, t, rng, [SignalBus.make_signal("noise", "p", 1000.0, 0.0, 1.0, "step")])
	# 脱离 5s 宽限（150 tick）后进入 active=false：以 tick=180 的 latch 为冻结基准
	var st: Dictionary = engine.get_instance_state("echo1")
	var active_after_out: bool = bool(st.get("active", true))
	var rec_tick_frozen: int = int(st.get("recorded_latest", {}).get("tick", -1))
	for t in range(181, 201):
		_tick_with(engine, bus, t, rng, [SignalBus.make_signal("noise", "p", 1000.0, 0.0, 1.0, "step")])
	var rec_tick_still: int = int(engine.get_instance_state("echo1").get("recorded_latest", {}).get("tick", -1))
	_expect(not active_after_out, "脱离区域 5s 后停止触发（active=false）")
	_expect(rec_tick_still == rec_tick_frozen and rec_tick_frozen > 20 and rec_tick_frozen < 181,
		"脱离区域 5s 宽限后不再记录声音（recorded tick %d == %d）" % [rec_tick_still, rec_tick_frozen])
	engine.set_instance_position("echo1", 0.0, 0.0)
	_tick_with(engine, bus, 201, rng, [SignalBus.make_signal("noise", "p", 0.0, 0.0, 1.0, "step")])
	var st_back: Dictionary = engine.get_instance_state("echo1")
	var rec_tick_back: int = int(st_back.get("recorded_latest", {}).get("tick", -1))
	_expect(bool(st_back.get("active", false)) and rec_tick_back == 201,
		"回到区域后恢复触发与记录（active=%s recorded_tick=%d）" % [str(st_back.get("active", false)), rec_tick_back])


func _run_scenario(seed_value: int, variant: int = 0) -> Array:
	var engine = AnomalyEngine.new(Registry.all_definitions())
	engine.add_instance("echo1", "echo_canister", -200.0, 0.0)
	engine.add_instance("hush1", "hush_doll", 200.0, 0.0)
	var bus = _new_bus()
	var rng = ArbRng.new(seed_value)
	for t in range(1, 401):
		var sigs: Array = [
			SignalBus.make_signal("noise", "p1", -190.0, 0.0, 0.8, "step"),
			SignalBus.make_signal("noise", "p2", 210.0, 0.0, 0.9, "step"),
		]
		if t % 10 == 0:
			sigs.append(SignalBus.make_signal("voice", "p2", 205.0, 0.0, 1.0, "talk"))
		if t % 25 == 0:
			sigs.append(SignalBus.make_signal("lightChange", "lamp", 0.0, 0.0, 0.5, "flicker"))
		if variant == 1 and t == 50:
			sigs.append(SignalBus.make_signal("noise", "extra", -200.0, 0.0, 0.5, "step"))
		_tick_with(engine, bus, t, rng, sigs)
	return [engine.log_signature(), engine.state_signature(), bus.accepted_total, bus.truncated_limit, bus.truncated_depth]


func _test_determinism() -> void:
	var a: Array = _run_scenario(12345, 0)
	var b: Array = _run_scenario(12345, 0)
	var c: Array = _run_scenario(12345, 1)
	_expect(a[0] == b[0] and a[1] == b[1] and a[2] == b[2] and a[3] == b[3],
		"确定性：同种子同输入两次运行信号日志与状态签名完全一致（log=%s）" % str(a[0]).substr(0, 12))
	_expect(a[0] != c[0] or a[1] != c[1], "确定性：不同种子/输入序列产生不同结果（非恒等常量）")


func _test_extensibility() -> void:
	var defs: Array = Registry.all_definitions()
	defs.append(_stub_definition("cascade"))
	var engine = AnomalyEngine.new(defs)
	_expect(engine.definitions.has("stub_cascade"), "可扩展：引擎无需修改即可注册新定义 stub_cascade")
	engine.add_instance("stub1", "stub_cascade", 5000.0, 5000.0)
	var bus = _new_bus()
	var rng = ArbRng.new(55)
	_tick_with(engine, bus, 1, rng, [SignalBus.make_signal("noise", "env", 5000.0, 5000.0, 0.5, "step")])
	var saw_stub: bool = false
	for e in engine.signal_log:
		if str(e.get("kind", "")) == "stub_cascade" and str(e.get("origin", "")) == "stub1":
			saw_stub = true
	_expect(saw_stub and int(engine.get_instance_state("stub1").get("emitted", 0)) >= 1,
		"可扩展：新定义的回调被引擎正确调用（stub emitted=%d）" % int(engine.get_instance_state("stub1").get("emitted", 0)))
