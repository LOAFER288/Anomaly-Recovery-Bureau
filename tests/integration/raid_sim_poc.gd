# raid_sim_poc.gd
# 职责：Sprint2 共享模拟层（ArbRaidSim）纯 headless 集成测试（PASS → exit 0 / FAIL → exit 1）。
# 口径：docs/gdd/graybox-mvp-spec.md（§2 流程/撤离/救援、§3 手电/负重/携带、§4 异常+环境、§5 听伥、§6 地图、§9.2 常量）。
# 覆盖：地图确定性/房型/连通/物理可达/投放约束；手电电量与档位射程；负重公式/槽位/浮石；浮石共振序列与清零；
#   镜苔蓄能/余辉/冷却/假光源(参与 band 与诱敌, P6 对外映射 fluorescent)；回声罐 latch 回放诱敌；
#   噤声偶衰减/voice drop/爆音诱敌；连锁停电跳数/应急灯/不恢复/band 降级与应急灯恢复；
#   回声潮 N/触发/放大/延迟重播/豁免/冷却；听伥 investigate→chase→攻击 2 击倒地→掉落到脚下→3s 救援→无敌/rescue 声；
#   任务进度/300s 开窗/登载协议同 tick 全员撤离/任务完成判定/关窗失败/团灭；L0/L1/L2 payload 与噪声事件契约；
#   同种子同输入签名一致；世界状态过 schema。
# 运行：godot --headless --path . -s res://tests/integration/raid_sim_poc.gd

extends SceneTree

const Sim = preload("res://game/shared/raid_sim.gd")
const MapGen = preload("res://game/shared/mapgen.gd")
const BAL = preload("res://game/shared/balance.gd")
const Protocol = preload("res://game/shared/protocol.gd")
const WorldState = preload("res://game/shared/world_state.gd")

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
	print("[RAIDSIM] START seed=", SEED)
	_test_map_generation()
	_test_determinism()
	_test_prepare_and_window()
	_test_flashlight()
	_test_weight_and_carry()
	_test_float_stone()
	_test_float_stone_resonance()
	_test_mirror_moss()
	_test_moss_enemy()
	_test_enemy_no_light_pin()
	_test_echo_canister_replay()
	_test_hush_doll()
	_test_blackout()
	_test_visibility_payload()
	_test_mission_and_extraction()
	_test_enemy_combat_and_revive()
	_test_echo_tide()
	print("[RAIDSIM] SUMMARY passed=", _passed, " failed=", _failed)
	print("[RAIDSIM] RESULT ", "PASS" if _failed == 0 else "FAIL")
	quit(0 if _failed == 0 else 1)


# =========================================================================
# 辅助
# =========================================================================

func _inp(sid: String, mx: float = 0.0, my: float = 0.0, ax: float = 0.0, ay: float = 1.0, flags: int = 0) -> Dictionary:
	return {sid: {"t": "input", "seq": 1, "tick": 0, "moveX": mx, "moveY": my, "aimX": ax, "aimY": ay, "flags": flags}}


func _activate(sim, at_raid_time: float = -1.0) -> int:
	# 跳到 prepare 末尾并执行一次 step（进入 active）
	if at_raid_time >= 0.0:
		sim.raid_time = at_raid_time
	else:
		sim.raid_time = BAL.PREPARE_S - 0.001
	sim.step(0, {}, DT)
	return 1


func _place(sim, sid: String, pos: Vector2) -> void:
	var p: Dictionary = sim.world["players"][sid]
	p["x"] = pos.x
	p["y"] = pos.y
	sim.world["players"][sid] = p
	sim.prev_positions[sid] = pos


func _place_enemy(sim, idx: int, pos: Vector2) -> void:
	var a = sim.enemies[idx]
	a.x = pos.x
	a.y = pos.y
	a.home_x = pos.x
	a.home_y = pos.y
	a.anchor_x = pos.x
	a.anchor_y = pos.y
	a.goal_x = pos.x
	a.goal_y = pos.y
	a.state = "patrol"
	a.chase_target = ""
	a.patrol_timer = BAL.ENEMY_PATROL_ROOM_INTERVAL_S
	a.state_timer = 0.0
	sim.enemy_prev_positions[a.id] = pos
	sim.enemy_step_timer[a.id] = 0.0


func _room_by_kind(sim, kind: String) -> Dictionary:
	for r in sim.map["rooms"]:
		if str(r["kind"]) == kind:
			return r
	return {}


func _room_center(room: Dictionary) -> Vector2:
	return Vector2(float(room["x"]) + float(room["w"]) * 0.5, float(room["y"]) + float(room["h"]) * 0.5)


func _item_ids(sim, kind: String) -> Array:
	var out: Array = []
	var ids: Array = sim.world["items"].keys()
	ids.sort()
	for iid_v in ids:
		var iid: String = str(iid_v)
		if str(sim.item_meta[iid]["kind"]) == kind:
			out.append(iid)
	return out


func _first_item(sim, kind: String) -> String:
	var ids: Array = _item_ids(sim, kind)
	return str(ids[0]) if ids.size() > 0 else ""


func _item_pos(sim, iid: String) -> Vector2:
	var it: Dictionary = sim.world["items"][iid]
	return Vector2(float(it["x"]), float(it["y"]))


func _park_item(sim, iid: String, pos: Vector2) -> void:
	if sim.world["items"].has(iid):
		var it: Dictionary = sim.world["items"][iid]
		it["x"] = pos.x
		it["y"] = pos.y
		sim.world["items"][iid] = it
	if sim.anomaly_engine.instances.has(iid):
		sim.anomaly_engine.set_instance_position(iid, pos.x, pos.y)


func _room_of_point(sim_or_map, pos: Vector2) -> String:
	if sim_or_map is Object:
		return MapGen.room_at(sim_or_map.get("map"), pos.x, pos.y)
	return MapGen.room_at(sim_or_map, pos.x, pos.y)


func _is_free(sim, pos: Vector2, radius: float = 14.0) -> bool:
	if MapGen.room_at(sim.map, pos.x, pos.y) == "":
		return false
	for c in sim.world["colliders"]:
		var cx: float = float(c["x"])
		var cy: float = float(c["y"])
		var cw: float = float(c["w"])
		var ch: float = float(c["h"])
		if pos.x >= cx - radius and pos.x <= cx + cw + radius and pos.y >= cy - radius and pos.y <= cy + ch + radius:
			return false
	return true


func _find_point(sim, room: Dictionary, origin: Vector2, dmin: float, dmax: float, los_to: Array = [], avoid: Array = [], avoid_min: float = 0.0) -> Vector2:
	var rx: float = float(room["x"])
	var ry: float = float(room["y"])
	var rw: float = float(room["w"])
	var rh: float = float(room["h"])
	var walls: Array = sim._wall_lines
	var y: float = ry + 56.0
	while y <= ry + rh - 56.0:
		var x: float = rx + 56.0
		while x <= rx + rw - 56.0:
			var p := Vector2(x, y)
			var ok: bool = true
			if not _is_free(sim, p, 16.0):
				ok = false
			if ok:
				var d: float = p.distance_to(origin)
				if d < dmin or d > dmax:
					ok = false
			if ok:
				for lt_v in los_to:
					var lt: Vector2 = lt_v
					if not MapGen.line_clear(p.x, p.y, lt.x, lt.y, walls):
						ok = false
						break
			if ok and avoid.size() > 0 and avoid_min > 0.0:
				for av_v in avoid:
					var av: Vector2 = av_v
					if p.distance_to(av) < avoid_min:
						ok = false
						break
			if ok:
				return p
			x += 32.0
		y += 32.0
	return Vector2(-99999.0, -99999.0)


func _find_room_point_anywhere(sim, room: Dictionary, dmin_from: Vector2, dmax: float) -> Vector2:
	var c: Vector2 = _room_center(room)
	var p: Vector2 = _find_point(sim, room, c, 0.0, 9999.0, [], [dmin_from], dmin_from.distance_to(c))
	if p.x > -90000.0 and p.distance_to(dmin_from) >= dmin_from.distance_to(c) * 0.0:
		# 优先选离 dmin_from 足够远的点
		var q: Vector2 = _find_point(sim, room, dmin_from, 100.0, dmax, [], [], 0.0)
		if q.x > -90000.0:
			return q
		return p
	return c


func _step_n(sim, t_start: int, count: int, inputs: Dictionary) -> int:
	var t: int = t_start
	for i in range(count):
		sim.step(t, inputs, DT)
		t += 1
	return t


func _noise_kind_in_tick(sim, kind: String) -> Array:
	var out: Array = []
	for ev in sim.noise_events_this_tick():
		if str(ev["kind"]) == kind:
			out.append(ev)
	return out


# =========================================================================
# 1. 地图生成
# =========================================================================

func _test_map_generation() -> void:
	var m: Dictionary = MapGen.generate(SEED)
	var m2: Dictionary = MapGen.generate(SEED)
	var m_other: Dictionary = MapGen.generate(SEED + 1)
	_expect(str(m) == str(m2), "地图确定性：同 roomSeed 两次生成逐字段一致")
	_expect(str(m) != str(m_other), "地图确定性：不同 roomSeed 生成不同地图")

	var rooms: Array = m["rooms"]
	_expect(rooms.size() >= 6 and rooms.size() <= 10, "房间数 6–10（实际 %d）" % rooms.size())

	var kind_counts: Dictionary = {}
	for r in rooms:
		var k: String = str(r["kind"])
		kind_counts[k] = int(kind_counts.get(k, 0)) + 1
	var skeleton_ok: bool = int(kind_counts.get("entry", 0)) == 1 and int(kind_counts.get("exit", 0)) == 1 \
		and int(kind_counts.get("storage", 0)) >= 1 \
		and (int(kind_counts.get("lab", 0)) + int(kind_counts.get("archive", 0))) >= 1
	_expect(skeleton_ok, "房型：恰 1 entry + 1 exit，≥1 storage，≥1 lab/archive（%s）" % str(kind_counts.keys()))

	# 连通 & 出口 ≥3 跳
	var graph: Dictionary = m["room_graph"]
	var hops: Dictionary = {"r0": 0}
	var queue: Array = ["r0"]
	var head: int = 0
	while head < queue.size():
		var cur: String = str(queue[head])
		head += 1
		for nb in graph.get(cur, []):
			if not hops.has(str(nb)):
				hops[str(nb)] = int(hops[cur]) + 1
				queue.append(str(nb))
	var exit_id: String = ""
	for r in rooms:
		if str(r["kind"]) == "exit":
			exit_id = str(r["id"])
	_expect(hops.size() == rooms.size() and int(hops.get(exit_id, -1)) >= BAL.MIN_EXIT_DISTANCE_HOPS,
		"房间邻接连通且 exit 距 entry ≥3 跳（hops=%d/%d）" % [hops.size(), int(hops.get(exit_id, -1))])

	# 房间不重叠且间隔 ≥1 格；走廊 2 格宽 2–4 格长
	var overlap: bool = false
	for i in range(rooms.size()):
		for j in range(i + 1, rooms.size()):
			var a: Dictionary = rooms[i]
			var b: Dictionary = rooms[j]
			var ax: float = float(a["x"]) - BAL.CELL_SIZE
			var ay: float = float(a["y"]) - BAL.CELL_SIZE
			if ax < float(b["x"]) + float(b["w"]) and float(b["x"]) < float(a["x"]) + float(a["w"]) + BAL.CELL_SIZE \
					and ay < float(b["y"]) + float(b["h"]) and float(b["y"]) < float(a["y"]) + float(a["h"]) + BAL.CELL_SIZE:
				overlap = true
	_expect(not overlap, "房间互不重叠且间隔 ≥1 格")
	var corridors: Array = m["corridors"]
	var corr_ok: bool = corridors.size() >= rooms.size() - 1
	for c in corridors:
		var wcell: float = float(c["w"]) / BAL.CELL_SIZE
		var hcell: float = float(c["h"]) / BAL.CELL_SIZE
		var long_cell: float = maxf(wcell, hcell)
		var short_cell: float = minf(wcell, hcell)
		if absf(short_cell - float(BAL.CORRIDOR_WIDTH_CELLS)) > 0.01 or long_cell < float(BAL.CORRIDOR_MIN_CELLS) - 0.01 or long_cell > float(BAL.CORRIDOR_MAX_CELLS) + 0.01:
			corr_ok = false
	_expect(corr_ok, "走廊 %d 条：2 格宽 × 2–4 格长" % corridors.size())

	# 物品投放约束
	var items: Array = m["item_spawns"]
	var ik: Dictionary = {}
	for it in items:
		ik[str(it["kind"])] = int(ik.get(str(it["kind"]), 0)) + 1
	var target: String = str(m["targetCategory"])
	var count_ok: bool = items.size() == 5 and target in MapGen.ANOMALY_KINDS
	for k in MapGen.ANOMALY_KINDS:
		var expected: int = 2 if k == target else 1
		if int(ik.get(k, 0)) != expected:
			count_ok = false
	_expect(count_ok, "5 件异常：4 类各 1 + targetCategory(%s) 额外 1（%s）" % [target, str(ik)])
	var items_ok: bool = true
	var per_room: Dictionary = {}
	var moss_anchor_ok: bool = true
	for it in items:
		var pos := Vector2(float(it["x"]), float(it["y"]))
		var rid: String = _room_of_point(m, pos)
		var room_d: Dictionary = MapGen.room_info(m, rid)
		if room_d.is_empty() or str(room_d["kind"]) == "entry" or str(room_d["kind"]) == "exit":
			items_ok = false
		if pos.x < float(room_d["x"]) + 48.0 - 0.1 or pos.x > float(room_d["x"]) + float(room_d["w"]) - 48.0 + 0.1 \
				or pos.y < float(room_d["y"]) + 48.0 - 0.1 or pos.y > float(room_d["y"]) + float(room_d["h"]) - 48.0 + 0.1:
			items_ok = false
		per_room[rid] = int(per_room.get(rid, 0)) + 1
		if int(per_room[rid]) > BAL.MAP_ROOM_MAX_ITEMS:
			items_ok = false
		if str(it["kind"]) == "mirror_moss":
			if not it.has("fakeAnchor"):
				moss_anchor_ok = false
			else:
				var fa: Dictionary = it["fakeAnchor"]
				var ap := Vector2(float(fa["x"]), float(fa["y"]))
				if ap.distance_to(pos) > BAL.MOSS_FAKE_ANCHOR_MAX + 0.01 or _room_of_point(m, ap) != rid:
					moss_anchor_ok = false
	for it in items:
		for jt in items:
			if it["id"] == jt["id"]:
				continue
			if _room_of_point(m, Vector2(float(it["x"]), float(it["y"]))) == _room_of_point(m, Vector2(float(jt["x"]), float(jt["y"]))):
				if Vector2(float(it["x"]), float(it["y"])).distance_to(Vector2(float(jt["x"]), float(jt["y"]))) < BAL.MAP_ITEM_SAME_ROOM_MIN_DIST - 0.1:
					items_ok = false
	_expect(items_ok, "物品投放：不在 entry/exit、距房边 ≥48u、每房 ≤2、同房相距 ≥96u")
	_expect(moss_anchor_ok, "镜苔 fakeAnchor 同房且距苔 ≤64u")

	# 灯：storage 无灯；entry/exit 灯 on
	var lights_ok: bool = true
	var light_rooms: Dictionary = {}
	for rl in m["room_lights"]:
		light_rooms[str(rl["roomId"])] = bool(rl["on"])
	for r in rooms:
		var k: String = str(r["kind"])
		var rid: String = str(r["id"])
		if k == "storage" and light_rooms.has(rid):
			lights_ok = false
		if (k == "entry" or k == "exit") and not bool(light_rooms.get(rid, false)):
			lights_ok = false
	_expect(lights_ok, "房间灯：storage 无灯，entry/exit 常亮")

	# 物理可达（栅格 BFS，玩家半径 10，步长 16）：spawn → 所有房中心 / 全部物品 / 撤离中心
	var targets: Array = []
	targets.append({"name": "extraction_center", "pos": _room_center(MapGen.room_info(m, exit_id))})
	for r in rooms:
		targets.append({"name": "room_%s" % str(r["id"]), "pos": _room_center(r)})
	for it in items:
		targets.append({"name": "item_%s" % str(it["id"]), "pos": Vector2(float(it["x"]), float(it["y"]))})
	var reach: Array = _raster_reachable(m, Vector2(float(m["spawn"]["x"]), float(m["spawn"]["y"])), targets)
	var all_reach: bool = true
	var unreachable: Array = []
	for i in range(reach.size()):
		if not bool(reach[i]):
			all_reach = false
			unreachable.append(str(targets[i]["name"]))
	_expect(all_reach, "物理可达：spawn→全部房间中心/5 件物品/撤离中心（不可达：%s）" % str(unreachable))
	_expect(m.has("enemy_spawn") and m.has("origin_room") and int(m["spawn_points"].size()) == 4,
		"地图元数据：enemy_spawn / origin_room / 4 出生点")


func _raster_reachable(map: Dictionary, start: Vector2, targets: Array) -> Array:
	var step: float = 16.0
	var radius: float = BAL.PLAYER_RADIUS
	var size: Dictionary = map["size"]
	var ix0: int = int(floor(float(size["min_x"]) / step)) - 1
	var iy0: int = int(floor(float(size["min_y"]) / step)) - 1
	var ix1: int = int(ceil(float(size["max_x"]) / step)) + 1
	var iy1: int = int(ceil(float(size["max_y"]) / step)) + 1
	var colliders: Array = map["colliders"]
	var walk_cache: Dictionary = {}
	var visited: Dictionary = {}
	var start_cell := Vector2i(int(round(start.x / step)), int(round(start.y / step)))
	visited[start_cell] = true
	var queue: Array = [start_cell]
	var head: int = 0
	var visited_points: Array = [Vector2(start_cell.x * step, start_cell.y * step)]
	var dirs: Array = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	while head < queue.size():
		var cur: Vector2i = queue[head]
		head += 1
		for d in dirs:
			var nxt: Vector2i = cur + d
			if nxt.x < ix0 or nxt.x > ix1 or nxt.y < iy0 or nxt.y > iy1:
				continue
			if visited.has(nxt):
				continue
			if not walk_cache.has(nxt):
				var p := Vector2(float(nxt.x) * step, float(nxt.y) * step)
				var ok: bool = MapGen.room_at(map, p.x, p.y) != ""
				if ok:
					for c in colliders:
						var cx: float = float(c["x"])
						var cy: float = float(c["y"])
						if p.x >= cx - radius and p.x <= cx + float(c["w"]) + radius and p.y >= cy - radius and p.y <= cy + float(c["h"]) + radius:
							ok = false
							break
				walk_cache[nxt] = ok
			if not bool(walk_cache[nxt]):
				continue
			visited[nxt] = true
			queue.append(nxt)
			visited_points.append(Vector2(float(nxt.x) * step, float(nxt.y) * step))
	var out: Array = []
	for t in targets:
		var tp: Vector2 = t["pos"]
		var best: float = INF
		for vp_v in visited_points:
			var vp: Vector2 = vp_v
			var d: float = vp.distance_to(tp)
			if d < best:
				best = d
			if best <= 24.0:
				break
		out.append(best <= 24.0)
	return out


# =========================================================================
# 2. 确定性
# =========================================================================

func _run_scenario(seed_v: int) -> Array:
	var sim = Sim.new(seed_v)
	sim.add_player("s_01")
	sim.add_player("s_02")
	_activate(sim, BAL.PREPARE_S + BAL.ENEMY_ACTIVATION_DELAY_S + 0.01)
	var t: int = 1
	for i in range(90):
		var inputs: Dictionary = {}
		var mx: float = 1.0 if ((i / 10) % 2 == 0) else -1.0
		inputs["s_01"] = {"t": "input", "seq": i, "tick": t, "moveX": mx, "moveY": 0.0, "aimX": 1.0, "aimY": 0.0, "flags": 1 if i >= 5 else 0}
		inputs["s_02"] = {"t": "input", "seq": i, "tick": t, "moveX": 0.0, "moveY": 1.0 if (i % 20 < 10) else -1.0, "aimX": 0.0, "aimY": 1.0, "flags": 0}
		if i == 30:
			sim.speak("s_01")
		if i == 45:
			sim.trigger_blackout(str(sim.map["origin_room"]))
		sim.step(t, inputs, DT)
		t += 1
	return [sim.world_signature(), Sim._stable(sim.timeline_log).sha256_text(), str(sim.map)]


func _test_determinism() -> void:
	var a: Array = _run_scenario(SEED)
	var b: Array = _run_scenario(SEED)
	var c: Array = _run_scenario(SEED + 7)
	_expect(a[0] == b[0] and a[1] == b[1], "确定性：同种子同输入两次运行 world_signature 与事件日志一致（%s）" % str(a[0]).substr(0, 12))
	_expect(a[0] != c[0] and a[2] != c[2], "确定性：不同种子产生不同地图与签名")

	var sim = Sim.new(SEED)
	sim.add_player("s_01")
	_activate(sim)
	sim.step(1, {}, DT)
	var errors: Array = WorldState.validate(sim.world)
	_expect(errors.is_empty(), "world_state.validate 通过（0 错误，内部字段不破坏协议；err=%s）" % str(errors))
	var ser: Dictionary = WorldState.serialize(sim.world)
	var keys_ok: bool = ser.size() == Protocol.FIELD_STATE.size()
	for f in Protocol.FIELD_STATE:
		if not ser.has(f):
			keys_ok = false
	_expect(keys_ok, "world_state.serialize 仅输出 FIELD_STATE 公共字段")


# =========================================================================
# 3. prepare / 窗口 / 首跳闸
# =========================================================================

func _test_prepare_and_window() -> void:
	var sim = Sim.new(SEED)
	var add: Dictionary = sim.add_player("s_01")
	_expect(bool(add["ok"]) and int(add["identityMark"]) == 1 and sim.phase == "prepare", "add_player：分配出生点与 identityMark=1，初始 phase=prepare")
	var pos: Vector2 = Vector2(float(add["x"]), float(add["y"]))
	_place(sim, "s_01", pos)
	var r0: Dictionary = sim.recover("s_01", _first_item(sim, "echo_canister"))
	_expect(not bool(r0["ok"]) and str(r0["reason"]) == "invalidState", "prepare 阶段禁止 recover（invalidState）")
	var t: int = 1
	# prepare 内 step 300 tick 左右（实际由 raid_time 驱动）
	for i in range(310):
		sim.step(t, _inp("s_01", 0, 0, 0, 1, 0), DT)
		t += 1
		if sim.phase == "active":
			break
	_expect(sim.phase == "active", "prepare 10s 后自动进入 active（当前 %s）" % sim.phase)
	_expect(sim.mission.outcome == "active", "mission outcome 初始 active")
	var mw: Dictionary = sim.world["mission"]
	_expect(str(mw["id"]) == BAL.MISSION_ID_PREFIX + str(sim.map["targetCategory"]) and not bool(mw["extractionOpen"]) and float(mw["countdown"]) > 280.0,
		"mission.id=m_recover2:<target>，窗口未开，countdown≈距开窗（%s, cd=%.1f）" % [str(mw["id"]), float(mw["countdown"])])
	var beacon0: Dictionary = sim.lights.get("beacon_exit", {})
	_expect(not bool(beacon0.get("on", true)), "开窗前撤离信标应急灯 off")
	# 跳到开窗
	sim.raid_time = BAL.PREPARE_S + BAL.EXTRACTION_OPEN_S - 0.001
	sim.step(t, _inp("s_01", 0, 0, 0, 1, 0), DT)
	t += 1
	mw = sim.world["mission"]
	var open_ok: bool = bool(mw["extractionOpen"]) and float(mw["countdown"]) > 239.0 and float(mw["countdown"]) <= 240.0
	_expect(open_ok, "t=300s 开窗：extractionOpen=true，countdown≈240 距关窗（%.2f）" % float(mw["countdown"]))
	var beacon: Dictionary = sim.lights.get("beacon_exit", {})
	_expect(bool(beacon.get("on", false)) and str(beacon.get("kind", "")) == "emergency" and absf(float(beacon.get("range", 0.0)) - BAL.EXTRACTION_BEACON_RANGE) < 0.01,
		"开窗同时点亮撤离信标应急灯（emergency/128u）")
	var origin: String = str(sim.map["origin_room"])
	var origin_kind: String = str(MapGen.room_info(sim.map, origin).get("kind", ""))
	_expect(sim.env.blackout_active and sim.env.origin_room == origin and sim.env.is_room_off(origin) and origin_kind != "entry" and origin_kind != "exit",
		"开窗即首跳闸：origin_room=%s（%s 房）同 tick 断电" % [origin, origin_kind])
	var has_window_ev: bool = false
	for e in sim.timeline_log:
		if str(e.get("event", "")) == "window_open":
			has_window_ev = true
	_expect(has_window_ev, "timeline_log 记录 window_open")


# =========================================================================
# 4. 手电：电量 / 档位射程 / flags 状态式
# =========================================================================

func _test_flashlight() -> void:
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.add_player("s_01")
	var t: int = _activate(sim)
	# 关灯不耗电
	t = _step_n(sim, t, 30, _inp("s_01", 0, 0, 0, 1, 0))
	_expect(absf(float(sim.player_battery["s_01"]) - BAL.FLASHLIGHT_BATTERY_INIT) < 0.01, "手电关闭不耗电（%.2f）" % float(sim.player_battery["s_01"]))
	# 开灯 1s：耗电 0.4
	t = _step_n(sim, t, 30, _inp("s_01", 0, 0, 0, 1, 1))
	var bat: float = float(sim.player_battery["s_01"])
	var p: Dictionary = sim.world["players"]["s_01"]
	_expect(bool(p["flashlightOn"]) and absf((BAL.FLASHLIGHT_BATTERY_INIT - bat) - 0.4) < 0.02,
		"flags bit0 状态式开灯：1s 耗电 0.4（%.2f → %.2f）" % [BAL.FLASHLIGHT_BATTERY_INIT, bat])
	var fl: Dictionary = sim.lights["fl_s_01"]
	_expect(bool(fl["on"]) and absf(float(fl["range"]) - 240.0) < 0.1 and str(fl["kind"]) == "flashlight",
		"高电量档射程 240u（kind=flashlight）")
	# 档位射程：中 192 / 低 132 / 空 0
	sim.player_battery["s_01"] = 49.9
	sim.step(t, _inp("s_01", 0, 0, 0, 1, 1), DT)
	t += 1
	_expect(absf(float(sim.lights["fl_s_01"]["range"]) - 192.0) < 0.1, "中电量档（<50）射程 192u")
	sim.player_battery["s_01"] = 19.9
	sim.step(t, _inp("s_01", 0, 0, 0, 1, 1), DT)
	t += 1
	_expect(absf(float(sim.lights["fl_s_01"]["range"]) - 132.0) < 0.1, "低电量档（<20）射程 132u")
	sim.player_battery["s_01"] = 0.005
	sim.step(t, _inp("s_01", 0, 0, 0, 1, 1), DT)
	t += 1
	var fl_dead: Dictionary = sim.lights["fl_s_01"]
	var p_dead: Dictionary = sim.world["players"]["s_01"]
	_expect(not bool(p_dead["flashlightOn"]) and not bool(fl_dead["on"]) and absf(float(fl_dead["range"])) < 0.01,
		"电量耗尽强制关灯（on=false, range=0）")
	# 低档射程影响 band：storage 无灯房，观察者高电量 FULL → 低电量（132<150）仅 L1
	var storage: Dictionary = _room_by_kind(sim, "storage")
	var c: Vector2 = _room_center(storage)
	sim.add_player("s_02")
	_place(sim, "s_01", c + Vector2(-75.0, 0.0))
	_place(sim, "s_02", c + Vector2(75.0, 0.0))
	sim.player_battery["s_01"] = 100.0
	var aim_inputs: Dictionary = {
		"s_01": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": 1.0, "aimY": 0.0, "flags": 1},
		"s_02": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": -1.0, "aimY": 0.0, "flags": 0},
	}
	sim.step(t, aim_inputs, DT)
	t += 1
	var band_high: int = sim.band_for("s_01", "player", "s_02")
	sim.player_battery["s_01"] = 10.0
	sim.step(t, aim_inputs, DT)
	t += 1
	var band_low: int = sim.band_for("s_01", "player", "s_02")
	_expect(band_high == Protocol.BAND_FULL and band_low == Protocol.BAND_STUB,
		"电量档影响 compute_band：高电量 150u→L2(%d)，低电量射程132u→仅 L1(%d)" % [band_high, band_low])


# =========================================================================
# 5. 负重 / 槽位 / 浮石移速
# =========================================================================

func _test_weight_and_carry() -> void:
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.add_player("s_01")
	var t: int = _activate(sim)
	var echo_id: String = _first_item(sim, "echo_canister")
	var hush_id: String = _first_item(sim, "hush_doll")
	var moss_id: String = _first_item(sim, "mirror_moss")
	var stone_id: String = _first_item(sim, "negative_mass_stone")
	_place(sim, "s_01", _item_pos(sim, echo_id))
	var r1: Dictionary = sim.recover("s_01", echo_id)
	_expect(bool(r1["ok"]), "recover 回声罐成功")
	sim.step(t, _inp("s_01"), DT)
	t += 1
	var sm: float = float(sim.world["players"]["s_01"]["speedMult"])
	_expect(absf(sm - 0.86) < 0.001, "负重 4kg(回聲罐) → speedMult=0.86（实际 %.4f）" % sm)
	# 实际位移 = 120×0.86×dt
	var px0: float = float(sim.world["players"]["s_01"]["x"])
	sim.step(t, _inp("s_01", 1.0, 0.0, 1.0, 0.0, 0), DT)
	t += 1
	var moved: float = float(sim.world["players"]["s_01"]["x"]) - px0
	_expect(absf(moved - 120.0 * 0.86 * DT) < 0.02, "带 1 回声罐单 tick 位移 %.3f = 120×0.86×dt（%.3f）" % [moved, 120.0 * 0.86 * DT])
	# 再加噤声偶 6kg → 0.79
	_place(sim, "s_01", _item_pos(sim, hush_id))
	var r2: Dictionary = sim.recover("s_01", hush_id)
	sim.step(t, _inp("s_01"), DT)
	t += 1
	var sm2: float = float(sim.world["players"]["s_01"]["speedMult"])
	_expect(bool(r2["ok"]) and absf(sm2 - 0.79) < 0.001, "回声罐+噤声偶 6kg → 0.79（实际 %.4f）" % sm2)
	# 第 3 槽：镜苔 1.5kg → 7.5kg → 0.7375
	_place(sim, "s_01", _item_pos(sim, moss_id))
	var r3: Dictionary = sim.recover("s_01", moss_id)
	sim.step(t, _inp("s_01"), DT)
	t += 1
	var sm3: float = float(sim.world["players"]["s_01"]["speedMult"])
	_expect(bool(r3["ok"]) and absf(sm3 - (1.0 - 0.35 * 7.5 / 10.0)) < 0.001, "3 件 7.5kg → %.4f（实际 %.4f）" % [1.0 - 0.35 * 7.5 / 10.0, sm3])
	# 第 4 件：槽位满 → invalidState
	_place(sim, "s_01", _item_pos(sim, stone_id))
	var r4: Dictionary = sim.recover("s_01", stone_id)
	_expect(not bool(r4["ok"]) and str(r4["reason"]) == "invalidState", "第 4 件 recover 超槽位 → invalidState")
	# drop：落点在脚下、carriedBy 清空、不发声
	var before_pos: Vector2 = Vector2(float(sim.world["players"]["s_01"]["x"]), float(sim.world["players"]["s_01"]["y"]))
	var dr: Dictionary = sim.drop_item("s_01", moss_id)
	var it: Dictionary = sim.world["items"][moss_id]
	var drop_pos: Vector2 = Vector2(float(it["x"]), float(it["y"]))
	_expect(bool(dr["ok"]) and str(it["carriedBy"]) == "" and drop_pos.distance_to(before_pos) < 0.5, "drop：物品落在玩家脚下且 carriedBy 清空")
	sim.step(t, _inp("s_01"), DT)
	t += 1
	_expect(_noise_kind_in_tick(sim, "device").is_empty() and sim.noise_events_this_tick().is_empty(), "drop 不发声（本 tick 无噪声事件）")
	# 非持有者 drop → notOwner
	var dr2: Dictionary = sim.drop_item("s_01", moss_id)
	_expect(not bool(dr2["ok"]) and str(dr2["reason"]) == "notOwner", "drop 非本人持有物 → notOwner")


func _test_float_stone() -> void:
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.add_player("s_01")
	var t: int = _activate(sim)
	var stone_id: String = _first_item(sim, "negative_mass_stone")
	_place(sim, "s_01", _item_pos(sim, stone_id))
	var r: Dictionary = sim.recover("s_01", stone_id)
	sim.step(t, _inp("s_01"), DT)
	t += 1
	var sm: float = float(sim.world["players"]["s_01"]["speedMult"])
	_expect(bool(r["ok"]) and absf(sm - 1.2) < 0.001, "浮石：携带者移速 ×1.20（speedMult=%.4f）" % sm)
	var px0: float = float(sim.world["players"]["s_01"]["x"])
	sim.step(t, _inp("s_01", 1.0, 0.0, 1.0, 0.0, 0), DT)
	t += 1
	var moved: float = float(sim.world["players"]["s_01"]["x"]) - px0
	_expect(absf(moved - 120.0 * 1.2 * DT) < 0.02, "持浮石单 tick 位移 %.3f = 120×1.2×dt" % moved)

	# 静置光环：浮石落地，2m 内玩家抱 6kg 时 W_eff=3 → speedMult=1-0.35*0.3=0.895
	var sim2 = Sim.new(SEED, {"enemy_count": 0})
	sim2.add_player("s_01")
	var t2: int = _activate(sim2)
	var echo_id: String = _first_item(sim2, "echo_canister")
	var hush_id: String = _first_item(sim2, "hush_doll")
	var stone2: String = _first_item(sim2, "negative_mass_stone")
	_place(sim2, "s_01", _item_pos(sim2, echo_id))
	sim2.recover("s_01", echo_id)
	_place(sim2, "s_01", _item_pos(sim2, hush_id))
	sim2.recover("s_01", hush_id)
	# 站在静置浮石 40u 内（向房间中心方向）
	var stone_pos: Vector2 = _item_pos(sim2, stone2)
	var stone_room: Dictionary = MapGen.room_info(sim2.map, _room_of_point(sim2.map, stone_pos))
	var to_center: Vector2 = _room_center(stone_room) - stone_pos
	var near_pt: Vector2 = stone_pos + to_center.normalized() * 40.0
	_place(sim2, "s_01", near_pt)
	sim2.step(t2, _inp("s_01"), DT)
	t2 += 1
	var sm_aura: float = float(sim2.world["players"]["s_01"]["speedMult"])
	_expect(absf(sm_aura - (1.0 - 0.35 * 3.0 / 10.0)) < 0.001, "静置浮石 64u 内：6kg→W_eff=3 → speedMult=0.895（实际 %.4f）" % sm_aura)
	var far_pt: Vector2 = _find_point(sim2, stone_room, stone_pos, 90.0, 400.0)
	if far_pt.x < -90000.0:
		far_pt = _room_center(stone_room)
	_place(sim2, "s_01", far_pt)
	sim2.step(t2, _inp("s_01"), DT)
	t2 += 1
	var sm_far: float = float(sim2.world["players"]["s_01"]["speedMult"])
	_expect(absf(sm_far - 0.79) < 0.001, "离开 64u 光环：6kg → 0.79（实际 %.4f）" % sm_far)


# =========================================================================
# 6. 浮石共振（序列 / 间隔 / 上限 / 清零）
# =========================================================================

# =========================================================================
# 7. 镜苔
# =========================================================================

func _test_mirror_moss() -> void:
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.add_player("s_01")
	sim.add_player("s_02")
	var t: int = _activate(sim)
	var moss_id: String = _first_item(sim, "mirror_moss")
	var moss_pos: Vector2 = _item_pos(sim, moss_id)
	var moss_room: Dictionary = MapGen.room_info(sim.map, _room_of_point(sim.map, moss_pos))
	var moss_rid: String = str(moss_room["id"])
	# 暗房：关掉该房荧光灯（用权威表 fixture；避免依赖随机初态）
	for lid in sim.lights.keys():
		if str(lid).begins_with("light_") and str(lid) == "light_%s" % moss_rid:
			sim.lights[lid]["on"] = false
			sim.lights[lid]["intensity"] = 0.0
	var anchor: Vector2 = sim.item_meta[moss_id]["fake_anchor"]
	var fake_id: String = "fake_" + moss_id
	# 玩家照苔点（同房 LOS）
	var p_pt: Vector2 = _find_point(sim, moss_room, moss_pos, 90.0, 150.0, [moss_pos])
	if p_pt.x < -90000.0:
		p_pt = _room_center(moss_room)
	_place(sim, "s_01", p_pt)
	var dir_to_moss: Vector2 = (moss_pos - p_pt).normalized()
	# 观察者 s_02 远处、背向、关灯（黑房）
	var obs_pt: Vector2 = _find_point(sim, moss_room, moss_pos, 90.0, 170.0, [moss_pos])
	if obs_pt.x < -90000.0:
		obs_pt = _room_center(moss_room)
	_place(sim, "s_02", obs_pt)
	var obs_away: Vector2 = (obs_pt - moss_pos).normalized()
	var aim_moss: Dictionary = {
		"s_01": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": dir_to_moss.x, "aimY": dir_to_moss.y, "flags": 0},
		"s_02": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": obs_away.x, "aimY": obs_away.y, "flags": 0},
	}
	# 关灯不蓄能
	t = _step_n(sim, t, 20, aim_moss)
	_expect(not sim.lights.has(fake_id), "镜苔：暗处无真实光照不点亮")
	var band_before: int = sim.band_for("s_02", "item", moss_id)
	# 开灯照苔
	aim_moss["s_01"]["flags"] = 1
	t = _step_n(sim, t, 14, aim_moss)
	var early_on: bool = sim.lights.has(fake_id)
	t = _step_n(sim, t, 2, aim_moss)
	var fl: Dictionary = sim.lights.get(fake_id, {})
	var anchor_ok: bool = not fl.is_empty() and absf(float(fl.get("x", 0.0)) - anchor.x) < 0.01 and absf(float(fl.get("y", 0.0)) - anchor.y) < 0.01
	_expect(not early_on and bool(fl.get("on", false)), "镜苔：0.5s 蓄能后点亮假光源（14 tick 未亮→16 tick 亮）")
	_expect(anchor_ok and str(fl.get("kind", "")) == "fake" and absf(float(fl.get("range", 0.0)) - 160.0) < 0.01 and absf(float(fl.get("intensity", 0.0)) - 0.6) < 0.01,
		"假光源：fakeAnchor 位置、kind=fake(内部)、range=160、intensity=0.6")
	var band_after: int = sim.band_for("s_02", "item", moss_id)
	_expect(band_before == Protocol.BAND_HIDDEN and band_after == Protocol.BAND_STUB,
		"假光源参与 compute_band：观察者 %d → %d（L1）" % [band_before, band_after])
	var payload: Dictionary = sim.payload_for("s_02")
	var pay_has_fake_kind: bool = false
	var mapped_ok: bool = false
	for lid in payload["lights"].keys():
		var l: Dictionary = payload["lights"][lid]
		if str(l["kind"]) == "fake":
			pay_has_fake_kind = true
		if str(lid) == "light_" + moss_id:
			mapped_ok = str(l["kind"]) == "fluorescent"
	_expect(not pay_has_fake_kind and mapped_ok, "P6：payload 假光源对外 kind 映射 fluorescent，不暴露 fake")
	var engine_state: Dictionary = sim.anomaly_engine.get_instance_state(moss_id)
	_expect(bool(engine_state.get("on", false)) and int(engine_state.get("activation_count", 0)) == 1,
		"镜苔状态 on=true / activation_count=1")
	var cue_found: bool = false
	for e in sim.anomaly_engine.signal_log:
		if str(e.get("type", "")) == "lightChange" and str(e.get("kind", "")) == "moss_fake":
			cue_found = true
	_expect(cue_found, "镜苔点亮产出可观察 lightChange(kind=moss_fake) 信号")
	# 断光 → 余辉 2s（60 tick）后熄灭
	aim_moss["s_01"]["flags"] = 0
	aim_moss["s_01"]["aimX"] = -dir_to_moss.x
	aim_moss["s_01"]["aimY"] = -dir_to_moss.y
	t = _step_n(sim, t, 56, aim_moss)
	var still_on_56: bool = sim.lights.has(fake_id)
	t = _step_n(sim, t, 8, aim_moss)
	var off_after: bool = not sim.lights.has(fake_id)
	_expect(still_on_56 and off_after, "镜苔：断光后 2s 余辉再熄灭（56 tick 仍亮，64 tick 已灭）")
	# 冷却 6s 内不再点亮
	aim_moss["s_01"]["flags"] = 1
	aim_moss["s_01"]["aimX"] = dir_to_moss.x
	aim_moss["s_01"]["aimY"] = dir_to_moss.y
	t = _step_n(sim, t, 40, aim_moss)
	_expect(not sim.lights.has(fake_id), "镜苔：熄灭后 6s 冷却内再照不点亮")
	# 冷却结束 + 蓄能 0.5s 后再次点亮
	t = _step_n(sim, t, 175, aim_moss)
	_expect(sim.lights.has(fake_id), "镜苔：冷却结束后再次受照可重新点亮（activation_count=%d）" % int(sim.anomaly_engine.get_instance_state(moss_id).get("activation_count", 0)))
	# 被携带 → 强制熄灭
	_place(sim, "s_01", moss_pos)
	var rec: Dictionary = sim.recover("s_01", moss_id)
	sim.step(t, aim_moss, DT)
	t += 1
	_expect(bool(rec["ok"]) and not sim.lights.has(fake_id), "镜苔被携带 → 强制熄灭")


# =========================================================================
# 8. 镜苔假光诱敌
# =========================================================================

func _test_moss_enemy() -> void:
	var sim = Sim.new(SEED)
	sim.add_player("s_01")
	var t: int = _activate(sim, BAL.PREPARE_S + BAL.ENEMY_ACTIVATION_DELAY_S + 0.01)
	var moss_id: String = _first_item(sim, "mirror_moss")
	var moss_pos: Vector2 = _item_pos(sim, moss_id)
	var moss_room: Dictionary = MapGen.room_info(sim.map, _room_of_point(sim.map, moss_pos))
	var moss_rid: String = str(moss_room["id"])
	# 暗房（关该房荧光灯 + 关房间里可能照到苔的灯）
	for lid in sim.lights.keys():
		if str(lid) == "light_%s" % moss_rid or str(lid) == "beacon_exit":
			sim.lights[lid]["on"] = false
			sim.lights[lid]["intensity"] = 0.0
	var anchor: Vector2 = sim.item_meta[moss_id]["fake_anchor"]
	var p_pt: Vector2 = _find_point(sim, moss_room, moss_pos, 90.0, 140.0, [moss_pos])
	if p_pt.x < -90000.0:
		p_pt = _room_center(moss_room)
	_place(sim, "s_01", p_pt)
	var dir_to_moss: Vector2 = (moss_pos - p_pt).normalized()
	# 敌人：靠近 fakeAnchor（40..90）且距玩家 ≥120，且到 anchor/玩家均无遮挡
	var e_pt: Vector2 = _find_point(sim, moss_room, anchor, 35.0, 95.0, [anchor, p_pt], [p_pt], 120.0)
	if e_pt.x < -90000.0:
		e_pt = _room_center(moss_room)
	_place_enemy(sim, 0, e_pt)
	var inputs: Dictionary = {
		"s_01": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": dir_to_moss.x, "aimY": dir_to_moss.y, "flags": 1},
	}
	var fake_id: String = "fake_" + moss_id
	for i in range(17):
		sim.step(t, inputs, DT)
		t += 1
	var agent = sim.enemies[0]
	var hist: Array = agent.state_history
	var saw_chase: bool = false
	var saw_investigate_after: bool = false
	for h in hist:
		var s: String = str(h["state"])
		if s == "chase":
			saw_chase = true
		if s == "investigate" and saw_chase:
			saw_investigate_after = true
	var goal_ok: bool = Vector2(agent.goal_x, agent.goal_y).distance_to(anchor) < 3.0
	_expect(sim.lights.has(fake_id), "镜苔诱敌场景：假光源已点亮")
	_expect(saw_investigate_after and agent.state == "investigate",
		"听伥被假光源反超：chase→investigate（历史=%s）" % _state_list(hist))
	_expect(goal_ok and agent.last_stimulus_kind == "fake_light",
		"听伥调查目标=假光源 fakeAnchor（goal 距 %.2f, kind=%s）" % [Vector2(agent.goal_x, agent.goal_y).distance_to(anchor), agent.last_stimulus_kind])
	_expect(agent.alert_band() == 1 and int(sim.world["enemies"][agent.id]["alertBand"]) == 1, "investigate 时 alertBand=1 且写入 world.enemies")


func _test_enemy_no_light_pin() -> void:
	# S8-1（ADR-016）：听伥出生点常与房间荧光灯重合（真实灯 0.30 刺激）。修复前：激活即 investigate（目标=自身位置，
	#   到达 0u）→ search（清空刺激记忆）→ 同一灯立刻再触发 investigate → 逐 tick 振荡、永不出生点。
	#   修复后：到达即 search 并记住 pursued_key，同一静态刺激不再重复触发；search 8s → patrol 离开。
	var sim = Sim.new(1, {"enemy_count": 1})
	sim.add_player("s_01")
	var t: int = _activate(sim, BAL.PREPARE_S + BAL.ENEMY_ACTIVATION_DELAY_S + 0.01)
	var agent = sim.enemies[0]
	var p0 := Vector2(agent.x, agent.y)
	var first: Array = []
	for i in range(8):
		sim.step(t, {}, DT)
		t += 1
		first.append(str(agent.state))
	var toggles: int = 0
	for i in range(1, first.size()):
		if first[i] != first[i - 1]:
			toggles += 1
	for i in range(352):
		sim.step(t, {}, DT)
		t += 1
	var moved: float = Vector2(agent.x, agent.y).distance_to(p0)
	var hist: Array = agent.state_history
	_expect(toggles <= 2, "听伥对静态房间灯不再逐 tick 抖振（前 8 tick 切换 %d 次：%s）" % [toggles, ",".join(PackedStringArray(first))])
	_expect(hist.size() <= 8 and moved > 80.0,
		"听伥调查/搜索完出生点的灯后转 patrol 离开（历史 %d 条=%s，12s 位移 %.0f）" % [hist.size(), _state_list(hist), moved])


func _state_list(hist: Array) -> String:
	var out: Array = []
	for h in hist:
		out.append(str(h["state"]))
	return ",".join(out)


# =========================================================================
# 9. 回声罐回放诱敌（latch）
# =========================================================================

func _test_echo_canister_replay() -> void:
	var sim = Sim.new(SEED)
	var t: int = _activate(sim, BAL.PREPARE_S + BAL.ENEMY_ACTIVATION_DELAY_S + 0.01)
	var echo_id: String = _first_item(sim, "echo_canister")
	var echo_pos: Vector2 = _item_pos(sim, echo_id)
	var room: Dictionary = MapGen.room_info(sim.map, _room_of_point(sim.map, echo_pos))
	# 把噤声偶挪远，避免衰减回放（同房可能 <5m）
	var hush_id: String = _first_item(sim, "hush_doll")
	var far_room: Dictionary = sim.map["rooms"][0]
	_park_item(sim, hush_id, _room_center(far_room))
	# 敌人放在罐子附近（同房 LOS）
	var e_pt: Vector2 = _find_point(sim, room, echo_pos, 35.0, 80.0, [echo_pos])
	if e_pt.x < -90000.0:
		e_pt = _room_center(room)
	_place_enemy(sim, 0, e_pt)
	# fixture：罐子 latch 记录 1.0，计时推到 30s 门槛（时间压缩；产生路径由 anomaly_poc 覆盖）
	var st: Dictionary = sim.anomaly_engine.get_instance_state(echo_id)
	st["recorded_latest"] = {"tick": t, "intensity": 1.0, "kind": "step", "type": "noise"}
	st["replay_timer"] = BAL.ECHO_REPLAY_INTERVAL_S - 0.01
	sim.step(t, {}, DT)
	t += 1
	var replays: Array = _noise_kind_in_tick(sim, "replay")
	var replay_ok: bool = replays.size() == 1 and absf(float(replays[0]["intensity"]) - 0.4) < 0.001 and absf(float(replays[0]["distortion"]) - 0.6) < 0.001
	_expect(replay_ok, "回声罐：latch 回放 1 条 noise(replay, 强度 0.4, 失真 0.6)（%d 条）" % replays.size())
	var keys: Array = replays[0].keys() if replays.size() > 0 else []
	keys.sort()
	var expected: Array = Protocol.FIELD_NOISE.duplicate()
	expected.sort()
	_expect(keys == expected, "回声罐回放事件：仅 FIELD_NOISE 七字段、无身份/坐标（%s）" % str(keys))
	var cleared: bool = (sim.anomaly_engine.get_instance_state(echo_id).get("recorded_latest", {}) as Dictionary).is_empty()
	_expect(cleared and int(sim.anomaly_engine.get_instance_state(echo_id).get("replays", 0)) == 1, "回声罐：回放后 latch 消费清空、replays=1")
	var agent = sim.enemies[0]
	_expect(agent.state == "investigate" and Vector2(agent.goal_x, agent.goal_y).distance_to(echo_pos) < 3.0,
		"回声罐回放吸引听伥：investigate 目标≈罐位置（dist=%.2f, kind=%s）" % [Vector2(agent.goal_x, agent.goal_y).distance_to(echo_pos), agent.last_stimulus_kind])


# =========================================================================
# 10. 噤声偶：衰减 / voice drop / 爆音 / 爆音诱敌
# =========================================================================

func _test_hush_doll() -> void:
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.add_player("s_01")
	var t: int = _activate(sim)
	var hush_id: String = _first_item(sim, "hush_doll")
	var hush_pos: Vector2 = _item_pos(sim, hush_id)
	var room: Dictionary = MapGen.room_info(sim.map, _room_of_point(sim.map, hush_pos))
	# 关该房灯（避免 VOICE/N 无关干扰；也避免后续不需要的可见性）
	for lid in sim.lights.keys():
		if str(lid) == "light_%s" % str(room["id"]):
			sim.lights[lid]["on"] = false
			sim.lights[lid]["intensity"] = 0.0
	# 玩家位于 5m 内（100u）
	var p_pt: Vector2 = _find_point(sim, room, hush_pos, 80.0, 130.0, [])
	if p_pt.x < -90000.0:
		p_pt = _room_center(room)
	_place(sim, "s_01", p_pt)
	# 1) 范围内移动 → 步噪被衰减到 0.1
	var max_step_int: float = -1.0
	var saw_step: bool = false
	var t0: int = t
	for i in range(60):
		var mx: float = 1.0 if (i / 8) % 2 == 0 else -1.0
		sim.step(t, _inp("s_01", mx, 0.0, 1.0, 0.0, 0), DT)
		for ev in sim.noise_events_this_tick():
			if str(ev["kind"]) == "step":
				saw_step = true
				if float(ev["intensity"]) > max_step_int:
					max_step_int = float(ev["intensity"])
		t += 1
	_expect(saw_step and absf(max_step_int - BAL.STEP_NOISE_INTENSITY * BAL.HUSH_NOISE_ATTENUATION) < 0.001,
		"噤声偶：5m 内 step(0.25) 衰减 ×0.1 → 0.025（实际 %.3f）" % max_step_int)
	# 2) 范围内 voice 整条 drop（无 voice 事件、N 不增）
	var n_before: float = float(sim.env.noise_energy)
	sim.speak("s_01")
	sim.step(t, _inp("s_01"), DT)
	t += 1
	var voice_pub: bool = false
	for ev in sim.noise_events_this_tick():
		if str(ev["kind"]) == "voice":
			voice_pub = true
	var hush_state: Dictionary = sim.anomaly_engine.get_instance_state(hush_id)
	_expect(not voice_pub and int(hush_state.get("suppressed_voice", 0)) >= 1 and absf(float(sim.env.noise_energy) - n_before) < 0.01,
		"噤声偶：范围内 voice 整条 drop（无公开事件、suppressed_voice=%d）" % int(hush_state.get("suppressed_voice", 0)))
	# 3) 等 60s 吸收 + 5..15s 随机延迟释放爆音
	var burst_tick: int = -1
	var burst_int: float = -1.0
	var burst_origin: String = ""
	var guard: int = 0
	while t < t0 + 2600 and guard < 3000:
		guard += 1
		sim.step(t, _inp("s_01"), DT)
		for ev in sim.noise_events_this_tick():
			if str(ev["kind"]) == "burst":
				burst_tick = t
				burst_int = float(ev["intensity"])
		for full in sim._noise_full_this_tick:
			if str(full.get("kind", "")) == "burst":
				burst_origin = str(full.get("origin", ""))
		t += 1
		if burst_tick >= 0:
			break
	var hush_state2: Dictionary = sim.anomaly_engine.get_instance_state(hush_id)
	_expect(burst_tick >= 0 and absf(burst_int - 1.0) < 0.001 and burst_origin == hush_id,
		"噤声偶：60s 吸收后延迟 5..15s 释放爆音 noise(burst,1.0,origin=偶)（tick=%d, %.2f, %s）" % [burst_tick, burst_int, burst_origin])
	var delta_s: float = float(burst_tick - t0) * DT
	_expect(delta_s >= 65.0 - 0.2 and delta_s <= 75.5, "噤声偶爆音时刻在 65..75s（实际 %.1fs）" % delta_s)
	_expect(int(hush_state2.get("absorbed_count", 0)) >= 1 and int(hush_state2.get("released_count", 0)) >= 1, "噤声偶 absorbed/released 计数 ≥1")

	# 4) 爆音诱敌：fresh sim，fixture 把释放倒计时置近 0
	var sim2 = Sim.new(SEED)
	var t2: int = _activate(sim2, BAL.PREPARE_S + BAL.ENEMY_ACTIVATION_DELAY_S + 0.01)
	var hush2: String = _first_item(sim2, "hush_doll")
	var hpos: Vector2 = _item_pos(sim2, hush2)
	var room2: Dictionary = MapGen.room_info(sim2.map, _room_of_point(sim2.map, hpos))
	for lid in sim2.lights.keys():
		if str(lid) == "light_%s" % str(room2["id"]):
			sim2.lights[lid]["on"] = false
			sim2.lights[lid]["intensity"] = 0.0
	var e_pt: Vector2 = _find_point(sim2, room2, hpos, 60.0, 150.0, [hpos])
	if e_pt.x < -90000.0:
		e_pt = _room_center(room2)
	_place_enemy(sim2, 0, e_pt)
	var st2: Dictionary = sim2.anomaly_engine.get_instance_state(hush2)
	st2["release_timer"] = 0.01
	sim2.step(t2, {}, DT)
	t2 += 1
	var burst_events: Array = _noise_kind_in_tick(sim2, "burst")
	var agent2 = sim2.enemies[0]
	_expect(burst_events.size() >= 1 and float(burst_events[0]["intensity"]) >= 0.999, "爆音诱敌场景：本 tick 产出 burst(1.0) noise 事件")
	_expect(agent2.state == "investigate" and Vector2(agent2.goal_x, agent2.goal_y).distance_to(hpos) < 3.0,
		"听伥被爆音吸引：investigate 目标≈噤声偶位置（dist=%.2f, kind=%s）" % [Vector2(agent2.goal_x, agent2.goal_y).distance_to(hpos), agent2.last_stimulus_kind])


# =========================================================================
# 11. 连锁停电
# =========================================================================

func _test_blackout() -> void:
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.add_player("s_01")
	sim.add_player("s_02")
	var t: int = _activate(sim)
	var entry_room: Dictionary = _room_by_kind(sim, "entry")
	var exit_room: Dictionary = _room_by_kind(sim, "exit")
	_expect(not sim.trigger_blackout(str(entry_room["id"])) and not sim.trigger_blackout(str(exit_room["id"])),
		"连锁停电：entry/exit 房拒绝触发")
	# 选一个有荧光灯的中等房间作为手测跳闸起点（强制其灯亮，避免依赖随机初态）
	var target_room: Dictionary = {}
	for r in sim.map["rooms"]:
		var k: String = str(r["kind"])
		if k == "entry" or k == "exit" or k == "storage":
			continue
		target_room = r
		break
	var target_rid: String = str(target_room["id"])
	var target_light: String = "light_%s" % target_rid
	sim.lights[target_light]["on"] = true
	sim.lights[target_light]["intensity"] = BAL.ROOM_LIGHT_INTENSITY
	var c: Vector2 = _room_center(target_room)
	_place(sim, "s_01", c + Vector2(-45.0, 0.0))
	_place(sim, "s_02", c + Vector2(45.0, 0.0))
	var face_away: Dictionary = {
		"s_01": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": -1.0, "aimY": 0.0, "flags": 0},
		"s_02": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": 1.0, "aimY": 0.0, "flags": 0},
	}
	sim.step(t, face_away, DT)
	t += 1
	var band_lit: int = sim.band_for("s_01", "player", "s_02")
	var triggered: bool = sim.trigger_blackout(target_rid)
	sim.step(t, face_away, DT)
	t += 1
	var band_dark: int = sim.band_for("s_01", "player", "s_02")
	_expect(triggered and sim.env.is_room_off(target_rid) and not bool(sim.lights[target_light]["on"]) and not sim.env.is_room_off(str(entry_room["id"])),
		"连锁停电：origin 房同 tick 熄灭且只灭该房（entry 不受影响）")
	_expect(band_lit == Protocol.BAND_STUB and band_dark == Protocol.BAND_HIDDEN,
		"灯灭导致 band 降级：房间灯亮 L1(%d) → 断电后 L0(%d)" % [band_lit, band_dark])
	# 跳闸产出 powerOff + noise(0.7, trip)
	var power_off_found: bool = false
	var trip_found: bool = false
	for e in sim.anomaly_engine.signal_log:
		if str(e.get("type", "")) == "powerOff" and str(e.get("origin", "")) == target_rid:
			power_off_found = true
		if str(e.get("type", "")) == "noise" and str(e.get("kind", "")) == "trip" and str(e.get("origin", "")) == target_rid \
				and absf(float(e.get("intensity", 0.0)) - BAL.BLACKOUT_TRIP_NOISE_INTENSITY) < 0.001:
			trip_found = true
	_expect(power_off_found and trip_found, "连锁停电：跳闸产出 powerOff + noise(0.7, kind=trip)")
	# 应急灯：origin 断电 10s 后亮（128u/0.6/emergency）→ band 回升 L1
	var g_em: int = 0
	while g_em < 340 and not sim.lights.has("emergency_%s" % target_rid):
		sim.step(t, face_away, DT)
		t += 1
		g_em += 1
	var em: Dictionary = sim.lights.get("emergency_%s" % target_rid, {})
	var em_delay: float = float(sim.env.emergency_on.get(target_rid, 0.0)) - sim.env.trip_time_for(target_rid)
	_expect(not em.is_empty() and str(em.get("kind", "")) == "emergency" and absf(float(em.get("range", 0.0)) - 128.0) < 0.01 \
		and absf(float(em.get("intensity", 0.0)) - 0.6) < 0.01 and absf(em_delay - 10.0) < 0.08,
		"连锁停电：断电 10s 后应急灯（kind=emergency,128u,0.6；Δt=%.2fs）" % em_delay)
	var band_em: int = sim.band_for("s_01", "player", "s_02")
	_expect(band_em == Protocol.BAND_STUB, "应急灯成为权威光源 → 房间内 band 回升 L1（%d）" % band_em)
	# 跳数 k=1 的房间在 trigger+12s 断电
	var graph: Dictionary = sim.map["room_graph"]
	var hops: Dictionary = {target_rid: 0}
	var q: Array = [target_rid]
	var head: int = 0
	while head < q.size():
		var cur: String = str(q[head])
		head += 1
		for nb in graph.get(cur, []):
			if not hops.has(str(nb)):
				hops[str(nb)] = int(hops[cur]) + 1
				q.append(str(nb))
	var hop1_room: String = ""
	for rid in hops.keys():
		if int(hops[rid]) == 1 and hop1_room == "":
			hop1_room = str(rid)
	_expect(hop1_room != "", "地图存在距手测起点 1 跳的房间")
	if hop1_room != "":
		var g1: int = 0
		while g1 < 120 and not sim.env.is_room_off(hop1_room):
			sim.step(t, face_away, DT)
			t += 1
			g1 += 1
		var dt_hop1: float = sim.env.trip_time_for(hop1_room) - sim.env.trip_time_for(target_rid)
		_expect(sim.env.is_room_off(hop1_room) and absf(dt_hop1 - BAL.BLACKOUT_SPREAD_STEP_S) < 0.08,
			"连锁停电：1 跳房间在 trigger+12s 断电（Δt=%.2fs）" % dt_hop1)
	# 不恢复：额外 20s 后原房仍断电、应急灯常亮
	t = _step_n(sim, t, 600, face_away)
	_expect(sim.env.is_room_off(target_rid) and not bool(sim.lights[target_light]["on"]) and sim.lights.has("emergency_%s" % target_rid),
		"连锁停电：不恢复（额外 20s 后房间仍断电、应急灯常亮）")


func origin_room_dict(sim, origin: String) -> Dictionary:
	for r in sim.map["rooms"]:
		if str(r["id"]) == origin:
			return r
	return {}


# =========================================================================
# 12. 可见性 / payload / 噪声事件契约
# =========================================================================

func _test_visibility_payload() -> void:
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.add_player("s_01")
	sim.add_player("s_02")
	var t: int = _activate(sim)
	var entry_room: Dictionary = _room_by_kind(sim, "entry")
	var c: Vector2 = _room_center(entry_room)
	_place(sim, "s_01", c + Vector2(-80.0, 0.0))
	_place(sim, "s_02", c + Vector2(20.0, 0.0))
	var inputs: Dictionary = {
		"s_01": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": -1.0, "aimY": 0.0, "flags": 0},
		"s_02": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": 1.0, "aimY": 0.0, "flags": 0},
	}
	# s_01 aims away (-X); s_02 at +100 X, > near 60, room light on → L1 stub
	sim.step(t, inputs, DT)
	t += 1
	var band_l1: int = sim.band_for("s_01", "player", "s_02")
	var pay: Dictionary = sim.payload_for("s_01")
	var view: Dictionary = pay["players"].get("s_02", {})
	var stub_keys: Array = Protocol.FIELD_STUB.duplicate()
	stub_keys.sort()
	var view_keys: Array = view.keys()
	view_keys.sort()
	_expect(band_l1 == Protocol.BAND_STUB and view_keys == stub_keys and int(view.get("band", -1)) == 1,
		"L1：只能拿到 stub 七字段（%s）" % str(view_keys))
	var self_view: Dictionary = pay["players"].get("s_01", {})
	var self_ok: bool = int(self_view.get("band", -1)) == 2 and self_view.has("carrying") and self_view.has("flashlightOn") and self_view.has("surface")
	_expect(self_ok, "自身实体恒 L2：stub + L2 可观察字段")
	# L0：s_02 移到远处另一房间中心（墙挡/超远）→ payload 不含
	var far_pt: Vector2 = Vector2.ZERO
	var far_d: float = 0.0
	for r in sim.map["rooms"]:
		if str(r["id"]) == str(entry_room["id"]):
			continue
		var rc: Vector2 = _room_center(r)
		var d: float = rc.distance_to(c + Vector2(-80.0, 0.0))
		if d > far_d:
			far_d = d
			far_pt = rc
	_place(sim, "s_02", far_pt)
	sim.step(t, inputs, DT)
	t += 1
	var band_l0: int = sim.band_for("s_01", "player", "s_02")
	var pay0: Dictionary = sim.payload_for("s_01")
	_expect(band_l0 == Protocol.BAND_HIDDEN and not pay0["players"].has("s_02"), "L0：实体不进入 payload（不下发）")
	# 手电锥照到 → L2
	_place(sim, "s_02", c + Vector2(20.0, 0.0))
	var aim_on: Dictionary = {
		"s_01": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": 1.0, "aimY": 0.0, "flags": 1},
		"s_02": {"t": "input", "seq": 1, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": 1.0, "aimY": 0.0, "flags": 0},
	}
	sim.step(t, aim_on, DT)
	t += 1
	var band_full: int = sim.band_for("s_01", "player", "s_02")
	var view_full: Dictionary = sim.payload_for("s_01")["players"].get("s_02", {})
	_expect(band_full == Protocol.BAND_FULL and view_full.has("carrying") and view_full.has("flashlightOn") and int(view_full.get("band", -1)) == 2,
		"L2：手电锥内拿到 stub + 完整可观察字段")
	# 噪声事件：STRUCT 七字段 & 无身份；移动产生 step 噪声
	var move_inputs: Dictionary = {
		"s_01": {"t": "input", "seq": 2, "tick": t, "moveX": 1.0, "moveY": 0.0, "aimX": 1.0, "aimY": 0.0, "flags": 0},
		"s_02": {"t": "input", "seq": 2, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": 1.0, "aimY": 0.0, "flags": 0},
	}
	var found_noise: Array = []
	for i in range(20):
		sim.step(t, move_inputs, DT)
		t += 1
		var evs: Array = sim.noise_events_this_tick()
		if evs.size() > 0:
			found_noise = evs
			break
	var noise_ok: bool = found_noise.size() > 0
	var noise_keys: Array = Protocol.FIELD_NOISE.duplicate()
	noise_keys.sort()
	for ev in found_noise:
		var kk: Array = ev.keys()
		kk.sort()
		if kk != noise_keys or ev.has("origin") or ev.has("x") or ev.has("y") or ev.has("source"):
			noise_ok = false
		if int(ev.get("directionBand", -1)) < 0 or int(ev.get("directionBand", 99)) > 7:
			noise_ok = false
	_expect(noise_ok, "噪声事件：仅 FIELD_NOISE 七字段、无身份/坐标（%s）" % str(noise_keys))
	var pay_noises: Array = sim.payload_for("s_01")["noises"]
	_expect(pay_noises.size() > 0, "payload_for 含本 tick 噪声事件（仅声学属性）")
	# payload lights：kind 仅 flashlight/fluorescent/emergency
	var kinds_ok: bool = true
	for lid in sim.payload_for("s_01")["lights"].keys():
		var l: Dictionary = sim.payload_for("s_01")["lights"][lid]
		if not (str(l["kind"]) in Protocol.LIGHT_KINDS):
			kinds_ok = false
	_expect(kinds_ok, "payload lights kind ∈ {flashlight,fluorescent,emergency}（P6）")


# =========================================================================
# 13. 任务 / 登载协议撤离
# =========================================================================

func _extract_center(sim) -> Vector2:
	var ex: Dictionary = sim.map["extraction"]
	return Vector2(float(ex["x"]) + float(ex["w"]) * 0.5, float(ex["y"]) + float(ex["h"]) * 0.5)


func _test_mission_and_extraction() -> void:
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.add_player("s_01")
	sim.add_player("s_02")
	var t: int = _activate(sim)
	var target_cat: String = str(sim.map["targetCategory"])
	var ex_c: Vector2 = _extract_center(sim)
	# 窗口未开：即便在撤离区内 extract → invalidState
	_place(sim, "s_01", ex_c + Vector2(-10.0, 0.0))
	_place(sim, "s_02", ex_c + Vector2(10.0, 0.0))
	var early: Dictionary = sim.extract("s_01")
	_expect(not bool(early["ok"]) and str(early["reason"]) == "invalidState", "窗口未开 extract → invalidState")
	# 开窗
	sim.raid_time = BAL.PREPARE_S + BAL.EXTRACTION_OPEN_S - 0.001
	sim.step(t, {}, DT)
	t += 1
	# 仍在区内：登载协议 —— s_02 在区外 → invalidState；sender 区外 → outOfRange
	_place(sim, "s_02", _room_center(_room_by_kind(sim, "entry")) + Vector2(200.0, 0.0))
	var lv1: Dictionary = sim.extract("s_01")
	_expect(not bool(lv1["ok"]) and str(lv1["reason"]) == "invalidState",
		"登载协议：有在线玩家在区外 → invalidState（%s）" % str(lv1.get("reason", "")))
	_place(sim, "s_01", _room_center(_room_by_kind(sim, "entry")) + Vector2(-200.0, 0.0))
	_place(sim, "s_02", ex_c)
	var lv2: Dictionary = sim.extract("s_01")
	_expect(not bool(lv2["ok"]) and str(lv2["reason"]) == "outOfRange", "发起者在区外 → outOfRange（沿用 intents 顺序，%s）" % str(lv2.get("reason", "")))
	# 进度：p1 携带 targetCategory 1 件 + 另一件（非 target）→ progress 2 → 上限 2
	var target_item: String = _first_item(sim, target_cat)
	_place(sim, "s_01", _item_pos(sim, target_item))
	var rA: Dictionary = sim.recover("s_01", target_item)
	sim.step(t, _inp("s_01"), DT)
	t += 1
	var p1_progress: int = int(sim.world["mission"]["progress"])
	var other_kind: String = ""
	for k in MapGen.ANOMALY_KINDS:
		if str(k) != target_cat:
			other_kind = str(k)
			break
	var other_item: String = _first_item(sim, other_kind)
	_place(sim, "s_01", _item_pos(sim, other_item))
	var rB: Dictionary = sim.recover("s_01", other_item)
	sim.step(t, _inp("s_01"), DT)
	t += 1
	var p2_progress: int = int(sim.world["mission"]["progress"])
	_expect(bool(rA["ok"]) and p1_progress == 1 and bool(rB["ok"]) and p2_progress == 2,
		"mission.progress = 在线玩家携带中件数（1→2, 实际 %d→%d）" % [p1_progress, p2_progress])
	# drop one → progress 回退
	sim.drop_item("s_01", other_item)
	sim.step(t, _inp("s_01"), DT)
	t += 1
	var p3_progress: int = int(sim.world["mission"]["progress"])
	_expect(p3_progress == 1, "放下后 progress 回退（%d）" % p3_progress)
	# 重新带上第二件，然后全员进区 → 登载协议通过：同 tick 全员撤离
	_place(sim, "s_01", _item_pos(sim, other_item))
	sim.recover("s_01", other_item)
	_place(sim, "s_01", ex_c + Vector2(-12.0, 0.0))
	_place(sim, "s_02", ex_c + Vector2(12.0, 0.0))
	var ext: Dictionary = sim.extract("s_01")
	var xid_ok: bool = str(ext.get("extractionId", "")).begins_with("x_s_01_") and str(ext.get("extractionId", "")).ends_with("_1")
	var ids: Dictionary = ext.get("extractionIds", {})
	_expect(bool(ext["ok"]) and xid_ok and int(ids.size()) == 2 and ids.has("s_01") and ids.has("s_02"),
		"登载协议：全员在区内同 tick 全员撤离（ids=%s）" % str(ids.keys()))
	_expect(sim.world["players"].is_empty() and sim.phase == "extracting", "撤离后世界无在线玩家，phase=extracting")
	_expect(sim.mission.outcome == "extracted" and sim.mission.mission_complete and int(sim.mission.extracted.size()) == 2,
		"任务完成判定：带出 ≥2 且含 targetCategory≥1 → mission_complete=true")
	var remaining_items: int = sim.world["items"].size()
	var carried_removed: bool = (not sim.world["items"].has(target_item)) and (not sim.world["items"].has(other_item))
	_expect(remaining_items == 3 and carried_removed, "撤离携带物移出世界（剩余 %d 件，携带的 2 件已移除）" % remaining_items)
	# extracting 1s → settled
	t = _step_n(sim, t, 32, {})
	_expect(sim.phase == "settled" and str(sim.world["phase"]) == "settled", "extracting 1s 后进入 settled")

	# 关窗失败（未撤离）
	var sim2 = Sim.new(SEED, {"enemy_count": 0})
	sim2.add_player("s_01")
	var t2: int = _activate(sim2)
	_place(sim2, "s_01", _extract_center(sim2))
	sim2.raid_time = BAL.PREPARE_S + BAL.EXTRACTION_OPEN_S + BAL.EXTRACTION_WINDOW_S - 0.001
	sim2.step(t2, _inp("s_01"), DT)
	t2 += 1
	_expect(sim2.mission.outcome == "failed" and sim2.mission.fail_reason == "windowExpired" and sim2.phase == "extracting",
		"t=540s 关窗未撤离 → failed(windowExpired)（先于 extract 生效：%s）" % str(sim2.mission.fail_reason))
	var after_fail: Dictionary = sim2.extract("s_01")
	_expect(not bool(after_fail["ok"]) and str(after_fail["reason"]) == "invalidState", "失败后 extract → invalidState")

	# 团灭失败
	var sim3 = Sim.new(SEED, {"enemy_count": 0})
	sim3.add_player("s_01")
	sim3.add_player("s_02")
	var t3: int = _activate(sim3)
	sim3.world["players"]["s_01"]["healthBand"] = 1
	sim3.world["players"]["s_02"]["healthBand"] = 0
	sim3.step(t3, {}, DT)
	t3 += 1
	var not_yet_fail: bool = sim3.mission.outcome == "active"
	sim3.world["players"]["s_01"]["healthBand"] = 0
	sim3.step(t3, {}, DT)
	t3 += 1
	_expect(not_yet_fail and sim3.mission.outcome == "failed" and sim3.mission.fail_reason == "teamWiped",
		"全队倒地 → failed(teamWiped)（仅全员 healthBand=0 才判）")

	# 撤离但任务未完成（带出 <2 件）→ 不算失败，mission_complete=false
	var sim4 = Sim.new(SEED, {"enemy_count": 0})
	sim4.add_player("s_01")
	var t4: int = _activate(sim4)
	sim4.raid_time = BAL.PREPARE_S + BAL.EXTRACTION_OPEN_S - 0.001
	sim4.step(t4, {}, DT)
	t4 += 1
	var one_item: String = _first_item(sim4, str(sim4.map["targetCategory"]))
	_place(sim4, "s_01", _item_pos(sim4, one_item))
	sim4.recover("s_01", one_item)
	_place(sim4, "s_01", _extract_center(sim4))
	var ext4: Dictionary = sim4.extract("s_01")
	_expect(bool(ext4["ok"]) and sim4.mission.outcome == "extracted" and not sim4.mission.mission_complete,
		"单人房例外可撤离；带出 1 件 → outcome=extracted 但 mission_complete=false（不算失败）")


# =========================================================================
# 14. 听伥战斗 / 倒地掉落 / 救援
# =========================================================================

func _test_enemy_combat_and_revive() -> void:
	var sim = Sim.new(SEED)
	sim.add_player("s_01")
	sim.add_player("s_02")
	var t: int = _activate(sim, BAL.PREPARE_S + BAL.ENEMY_ACTIVATION_DELAY_S + 0.01)
	var storage: Dictionary = _room_by_kind(sim, "storage")
	var c: Vector2 = _room_center(storage)
	# 给 p1 携带一件异常（验证倒地掉落）
	var echo_id: String = _first_item(sim, "echo_canister")
	_place(sim, "s_01", _item_pos(sim, echo_id))
	var rec: Dictionary = sim.recover("s_01", echo_id)
	# storage 无灯（暗房）：p1 灯关 → 不会被 "看见"；靠脚步(0.25→R_hear=144) 被听到
	_place(sim, "s_01", c + Vector2(-60.0, 0.0))
	_place(sim, "s_02", c + Vector2(150.0, 110.0))
	_place_enemy(sim, 0, c + Vector2(60.0, 0.0))
	var agent = sim.enemies[0]
	var bands_seen: Dictionary = {}
	var p1_down_tick: int = -1
	var first_hit_tick: int = -1
	var second_hit_tick: int = -1
	var impact_seen: bool = false
	var p1_health_after_first: int = -1
	var guard: int = 0
	while t < 900 and guard < 950 and p1_down_tick < 0:
		guard += 1
		var my: float = 1.0 if ((guard / 8) % 2 == 0) else -1.0
		var inputs: Dictionary = {
			"s_01": {"t": "input", "seq": guard, "tick": t, "moveX": 0.0, "moveY": my, "aimX": 0.0, "aimY": 1.0, "flags": 0},
			"s_02": {"t": "input", "seq": guard, "tick": t, "moveX": 0.0, "moveY": 0.0, "aimX": 0.0, "aimY": 1.0, "flags": 0},
		}
		sim.step(t, inputs, DT)
		bands_seen[int(sim.world["enemies"][agent.id]["alertBand"])] = true
		for ev in sim.noise_events_this_tick():
			if str(ev["kind"]) == "impact" and absf(float(ev["intensity"]) - 0.6) < 0.001:
				impact_seen = true
		if first_hit_tick < 0 and int(sim.world["players"]["s_01"]["healthBand"]) == 1:
			first_hit_tick = t
			p1_health_after_first = 1
		if first_hit_tick >= 0 and int(sim.world["players"]["s_01"]["healthBand"]) <= 0:
			p1_down_tick = t
			second_hit_tick = t
		t += 1
	var hist: Array = agent.state_history
	var states: Array = []
	for h in hist:
		states.append(str(h["state"]))
	var idx_inv: int = states.find("investigate")
	var idx_chase: int = states.find("chase")
	_expect(bool(rec["ok"]) and int(sim.world["players"]["s_01"]["healthBand"]) == 0 and p1_down_tick >= 0,
		"听伥攻击 2 击倒地（healthBand 2→1→0，tick=%d）" % p1_down_tick)
	_expect(idx_inv >= 0 and idx_chase > idx_inv, "状态机：investigate(听到脚步)→chase（历史=%s）" % _state_list(hist))
	_expect(bands_seen.has(0) and bands_seen.has(1) and bands_seen.has(2), "alertBand 三档均出现（%s）" % str(bands_seen.keys()))
	_expect(impact_seen and sim.threat_events.size() >= 2, "命中产出 impact noise(0.6) 与 threatConfirmed 事件（%d 次）" % sim.threat_events.size())
	var atk_gap: float = float(second_hit_tick - first_hit_tick) * DT
	_expect(absf(atk_gap - BAL.ENEMY_ATTACK_INTERVAL_S) < 0.12, "攻击间隔 2.5s（Δt=%.2fs）" % atk_gap)
	# 倒地：掉落全部携带物到脚下、手电强制灭、速度 0
	var p1: Dictionary = sim.world["players"]["s_01"]
	var echo_it: Dictionary = sim.world["items"][echo_id]
	var drop_ok: bool = str(echo_it["carriedBy"]) == "" and Vector2(float(echo_it["x"]), float(echo_it["y"])).distance_to(Vector2(float(p1["x"]), float(p1["y"]))) < 0.5
	_expect(drop_ok and (p1["carrying"] as Array).is_empty() and not bool(p1["flashlightOn"]),
		"倒地：全部携带物掉在脚下、carrying 清空、手电强制灭")
	# pose_down 剪影 + L1/L2 检查：p2 传送到 p1 附近 20u（先移走敌人远点，避免干扰）
	var p1_pos: Vector2 = Vector2(float(p1["x"]), float(p1["y"]))
	_place(sim, "s_02", p1_pos + Vector2(20.0, 0.0))
	sim.step(t, {}, DT)
	t += 1
	var pay2: Dictionary = sim.payload_for("s_02")
	var p1_view: Dictionary = pay2["players"].get("s_01", {})
	_expect(str(p1_view.get("silhouetteId", "")) == "pose_down" and (p1_view.get("carrying", [1]) as Array).is_empty() and int(p1_view.get("healthBand", -1)) == 0,
		"倒地剪影：payload silhouetteId=pose_down，carrying=[]，healthBand=0")
	# 移走敌人（fixture），在 p2 距 p1 60u（> 接触 48，≤ 救援 64）持续 3s 救起
	var far_room: Dictionary = _room_by_kind(sim, "entry")
	_place_enemy(sim, 0, _room_center(far_room))
	_place(sim, "s_02", p1_pos + Vector2(60.0, 0.0))
	var revive_tick: int = -1
	var rescue_noise_seen: bool = false
	var revive_start: int = t
	var g2: int = 0
	while g2 < 160 and revive_tick < 0:
		g2 += 1
		sim.step(t, _inp("s_02"), DT)
		for ev in sim.noise_events_this_tick():
			if str(ev["kind"]) == "rescue" and absf(float(ev["intensity"]) - 0.3) < 0.001:
				rescue_noise_seen = true
		if int(sim.world["players"]["s_01"]["healthBand"]) > 0:
			revive_tick = t
		t += 1
	# 救起后 1-2 tick 内检查 rescue 声（pending 下一 tick 进入通道）
	for i in range(2):
		sim.step(t, _inp("s_02"), DT)
		t += 1
		for ev in sim.noise_events_this_tick():
			if str(ev["kind"]) == "rescue" and absf(float(ev["intensity"]) - 0.3) < 0.001:
				rescue_noise_seen = true
	var revive_delay: float = float(revive_tick - revive_start) * DT
	_expect(revive_tick >= 0 and absf(revive_delay - BAL.RESCUE_HOLD_S) < 0.12,
		"救援：64u 内持续 3s 救起（Δt=%.2fs）" % revive_delay)
	var p1_after: Dictionary = sim.world["players"]["s_01"]
	_expect(int(p1_after["healthBand"]) == 1 and rescue_noise_seen and float(sim.invuln_timer.get("s_01", 0.0)) > 3.4,
		"救起结果：healthBand=1、rescue noise(0.3)、4s 无敌（invuln=%.2f）" % float(sim.invuln_timer.get("s_01", 0.0)))
	# 救援中断：重置后离开 64u 清零（另测：进度清零逻辑由距离条件保证；此处验证离开不救起）
	sim.world["players"]["s_01"]["healthBand"] = 0
	sim.rescue_progress["s_01"] = 0.0
	sim.step(t, _inp("s_02"), DT)
	t += 1
	sim.rescue_progress["s_01"] = 0.0
	_place(sim, "s_02", p1_pos + Vector2(120.0, 0.0))
	var g3: int = 0
	while g3 < 110:
		sim.step(t, _inp("s_02"), DT)
		g3 += 1
		t += 1
	_expect(int(sim.world["players"]["s_01"]["healthBand"]) == 0, "救援中断：离开 64u 后进度清零不救起")


# =========================================================================
# 15. 回声潮
# =========================================================================

func _test_echo_tide() -> void:
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.add_player("s_01")
	var t: int = _activate(sim)
	var start_pt: Vector2 = Vector2(float(sim.world["players"]["s_01"]["x"]), float(sim.world["players"]["s_01"]["y"]))
	# 11 条 voice(0.5)：每条 N += 0.5×20=10 → 110 ≥ 100 触发
	for i in range(11):
		sim.speak("s_01")
	sim.step(t, _inp("s_01"), DT)
	t += 1
	_expect(sim.env.tide_active and int(sim.env.tide_triggers) == 1, "回声潮：11 条 voice(0.5) 累积 N≥100 触发（triggers=%d）" % int(sim.env.tide_triggers))
	var n_frozen: float = float(sim.env.noise_energy)
	_expect(n_frozen >= 100.0, "回声潮：触发时 N≥100（N=%.1f）" % n_frozen)
	# 潮期间注入 1 条 voice(0.5) → 放大 ×2=1.0、distortion 0.5、+0.25s/+0.75s 各 1 条 tide 重播（偏 64u）
	sim.speak("s_01")
	var tick_inject: int = t
	sim.step(t, _inp("s_01"), DT)
	t += 1
	var amplified_ok: bool = false
	for full in sim._noise_full_this_tick:
		if str(full.get("type", "")) == "voice" and absf(float(full.get("intensity", 0.0)) - 1.0) < 0.001 and absf(float(full.get("distortion", 0.0)) - 0.5) < 0.001:
			amplified_ok = true
	_expect(amplified_ok, "回声潮：潮期间信号放大 ×2（0.5→1.0）、distortion +0.5")
	var tide_events: Array = []
	var tide_deltas: Array = []
	var tide_positions_ok: Array = []
	for i in range(40):
		sim.step(t, _inp("s_01"), DT)
		for ev in sim.noise_events_this_tick():
			if str(ev["kind"]) == "tide":
				tide_events.append(ev)
				tide_deltas.append(t - tick_inject)
		for full in sim._noise_full_this_tick:
			if str(full.get("kind", "")) == "tide":
				var d: float = Vector2(float(full["x"]), float(full["y"])).distance_to(start_pt)
				tide_positions_ok.append(absf(d - BAL.NOISE_TIDE_REPLAY_DISPLACE) < 0.5)
		t += 1
	var delta_ok: bool = tide_events.size() == 2 and absf(float(tide_deltas[0]) - 7.5) < 2.0 and absf(float(tide_deltas[1]) - 22.5) < 2.0
	_expect(tide_events.size() == 2 and delta_ok,
		"回声潮：每条信号额外重播 2 条 kind=tide（+0.25s/+0.75s，实际 ticks=%s）" % str(tide_deltas))
	var intensity_ok: bool = tide_events.size() == 2 and absf(float(tide_events[0]["intensity"]) - 1.0) < 0.001 and absf(float(tide_events[0]["distortion"]) - 0.5) < 0.001
	_expect(intensity_ok, "潮重播：intensity=min(1,原×2)=1.0、distortion=0.5")
	var pos_ok: bool = tide_positions_ok.size() == 2 and bool(tide_positions_ok[0]) and bool(tide_positions_ok[1])
	_expect(pos_ok, "潮重播位置：原位置 + 随机方向偏移 64u（两次独立）")
	var keys_ok: bool = true
	var noise_keys: Array = Protocol.FIELD_NOISE.duplicate()
	noise_keys.sort()
	for ev in tide_events:
		var kk: Array = ev.keys()
		kk.sort()
		if kk != noise_keys:
			keys_ok = false
	_expect(keys_ok, "潮重播公开事件仅 FIELD_NOISE 七字段")
	# 潮期间 N 冻结：再等 5s，N 不变
	var n_after_5s: float = float(sim.env.noise_energy)
	var t_hold: int = t
	for i in range(150):
		sim.step(t, _inp("s_01"), DT)
		t += 1
	_expect(absf(float(sim.env.noise_energy) - n_frozen) < 0.001 and sim.env.tide_active, "回声潮：潮期间 N 冻结（%.1f == %.1f）" % [float(sim.env.noise_energy), n_frozen])
	# 30s 结束：active=false, N=0, cooldown≈60
	var end_tick: int = -1
	var guard: int = 0
	while guard < 1200 and end_tick < 0:
		guard += 1
		sim.step(t, _inp("s_01"), DT)
		if not sim.env.tide_active:
			end_tick = t
		t += 1
	var dur: float = float(end_tick - tick_inject + 1) * DT
	_expect(end_tick >= 0 and absf(float(sim.env.noise_energy)) < 0.001 and float(sim.env.tide_cooldown) > 55.0 and dur > 28.0 and dur < 33.0,
		"回声潮：约 30s 后结束（%.1fs），N=0，进入 60s 冷却（%.1f）" % [dur, float(sim.env.tide_cooldown)])
	# 冷却内：大量声音不累积/不触发
	for i in range(11):
		sim.speak("s_01")
	sim.step(t, _inp("s_01"), DT)
	t += 1
	_expect(float(sim.env.noise_energy) < 0.001 and int(sim.env.tide_triggers) == 1 and not sim.env.tide_active,
		"回声潮冷却：N 恒 0、冷却内不触发（N=%.2f, triggers=%d）" % [float(sim.env.noise_energy), int(sim.env.tide_triggers)])
	# 冷却结束（夹具压缩剩余冷却）后可再次触发
	sim.env.tide_cooldown = 0.001
	sim.step(t, _inp("s_01"), DT)
	t += 1
	for i in range(11):
		sim.speak("s_01")
	sim.step(t, _inp("s_01"), DT)
	t += 1
	_expect(sim.env.tide_active and int(sim.env.tide_triggers) == 2, "回声潮：冷却结束后可再次触发（triggers=%d）" % int(sim.env.tide_triggers))


func _test_float_stone_resonance() -> void:
	var sim = Sim.new(SEED, {"enemy_count": 0})
	sim.add_player("s_01")
	var t: int = _activate(sim)
	var stone_id: String = _first_item(sim, "negative_mass_stone")
	var stone_pos: Vector2 = _item_pos(sim, stone_id)
	# 把可能同房 5m 内的噤声偶挪远（避免共振被衰减）
	var hush_id: String = _first_item(sim, "hush_doll")
	var far_room: Dictionary = _room_by_kind(sim, "entry")
	_park_item(sim, hush_id, _room_center(far_room))
	_place(sim, "s_01", stone_pos)
	var rec: Dictionary = sim.recover("s_01", stone_id)
	var emissions: Array = []  # [{tick, intensity}]
	var t_rel: int = t
	var guard: int = 0
	while guard < 1100 and t < t_rel + 1600:
		guard += 1
		sim.step(t, _inp("s_01"), DT)
		for ev in sim.noise_events_this_tick():
			if str(ev["kind"]) == "resonance":
				emissions.append({"tick": t, "intensity": float(ev["intensity"])})
		t += 1
		if emissions.size() >= 6:
			break
	var seq_ok: bool = bool(rec["ok"]) and emissions.size() >= 6
	var expect_seq: Array = [0.30, 0.40, 0.50, 0.60, 0.70, 0.80]
	if seq_ok:
		for i in range(6):
			if absf(float(emissions[i]["intensity"]) - float(expect_seq[i])) > 0.001:
				seq_ok = false
	var interval_ok: bool = emissions.size() >= 2
	if interval_ok:
		for i in range(1, mini(emissions.size(), 6)):
			var gap: float = float(int(emissions[i]["tick"]) - int(emissions[i - 1]["tick"])) * DT
			if absf(gap - 5.0) > 0.1:
				interval_ok = false
	_expect(seq_ok, "浮石共振序列：每 5s 0.30/0.40/0.50/0.60/0.70/0.80（实际 %s）" % _intensity_list(emissions))
	_expect(interval_ok, "浮石共振间隔 5s")
	# 放下 → 重新携带 → 序列从 0.30 重置
	sim.drop_item("s_01", stone_id)
	sim.step(t, _inp("s_01"), DT)
	t += 1
	sim.recover("s_01", stone_id)
	var reset_em: Array = []
	var g2: int = 0
	while g2 < 200:
		g2 += 1
		sim.step(t, _inp("s_01"), DT)
		for ev in sim.noise_events_this_tick():
			if str(ev["kind"]) == "resonance":
				reset_em.append(float(ev["intensity"]))
		t += 1
		if reset_em.size() >= 1:
			break
	_expect(reset_em.size() >= 1 and absf(float(reset_em[0]) - 0.30) < 0.001, "浮石放下重拿：共振从 0.30 重新开始（%.2f）" % (float(reset_em[0]) if reset_em.size() > 0 else -1.0))


func _intensity_list(emissions: Array) -> String:
	var out: Array = []
	for e in emissions:
		out.append("%.2f" % float(e["intensity"]))
	return ",".join(out)
