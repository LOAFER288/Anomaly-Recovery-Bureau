# mission_flow.gd
# 职责：灰盒任务与撤离规则（graybox-mvp-spec.md §2.1–§2.3）：
#   - 任务：mission.id = "m_recover2:<targetCategory>"；完成（结算口径）= 已撤离玩家带出的异常总数 ≥ 2
#     且其中 targetCategory ≥ 1；mission.progress = 当前在线玩家携带中可计入的异常件数（上限 2）。
#   - 时间轴：active 起算 t=300s 开窗（extractionOpen=true，countdown=距关窗）；t=540s 关窗（未撤离=失败）；
#     countdown 语义 = 距下一个任务时间节点（开窗/关窗）的秒数。
#   - 登载协议 extract 校验：窗口开启（invalidState）→ 发起者在区内（outOfRange，沿用 intents 既有顺序）→
#     所有在线玩家都在撤离区（含倒地者被抬走）且 ≥1 人站立（invalidState）→ 单人房自然成立。
#   - 失败条件：关窗未撤离（windowExpired）/ 全队倒地（teamWiped）。
#   - 撤离成功：由 RaidSim 对全体在线玩家同 tick 生成 extractionId 并调用 on_extracted / finalize_extracted。
# 依赖：res://game/shared/balance.gd；无 Node/SceneTree/Time/随机/网络。
# 单测：tests/integration/raid_sim_poc.gd（进度/开窗/登载协议/同 tick 全员撤离/任务完成/关窗失败/团灭）。

class_name ArbMissionFlow
extends RefCounted

const BAL = preload("res://game/shared/balance.gd")

var mission_id: String = ""
var target_category: String = ""
var extraction_rect: Dictionary = {}
var outcome: String = "active"      # active / extracted / failed
var mission_complete: bool = false
var fail_reason: String = ""
var progress: int = 0
var extraction_open: bool = false
var countdown: float = BAL.EXTRACTION_OPEN_S
var open_at: float = BAL.EXTRACTION_OPEN_S   # active 起算开窗秒数（测试可用 opts 覆盖）
var close_at: float = BAL.EXTRACTION_OPEN_S + BAL.EXTRACTION_WINDOW_S
var extracted: Dictionary = {}      # sessionId -> {tick, extractionId, carried:[...]}
var events: Array = []


func _init(map: Dictionary, _item_meta: Dictionary, _room_seed_value: int, opts: Dictionary = {}) -> void:
	target_category = str(map.get("targetCategory", ""))
	mission_id = BAL.MISSION_ID_PREFIX + target_category
	extraction_rect = map.get("extraction", {}).duplicate(true)
	if opts.has("window_open_s"):
		open_at = float(opts["window_open_s"])
	if opts.has("window_close_s"):
		close_at = float(opts["window_close_s"])
	if close_at <= open_at:
		close_at = open_at + BAL.EXTRACTION_WINDOW_S
	countdown = open_at


func window_close_elapsed() -> float:
	return close_at


func update(p_tick: int, active_elapsed: float, players: Dictionary, items: Dictionary, _dt: float) -> void:
	if outcome != "active":
		return
	# ---- 时间轴：开窗 / 倒计时 / 关窗失败 ----
	if active_elapsed < open_at:
		extraction_open = false
		countdown = maxf(0.0, open_at - active_elapsed)
	else:
		if not extraction_open:
			extraction_open = true
			events.append({"tick": p_tick, "event": "extraction_opened"})
		countdown = maxf(0.0, window_close_elapsed() - active_elapsed)
	# ---- 进度：在线玩家携带中可计入件数（上限 2）----
	var carried_count: int = 0
	var pids: Array = players.keys()
	pids.sort()
	for sid_v in pids:
		var p: Dictionary = players[str(sid_v)]
		var carrying: Array = p.get("carrying", [])
		for iid in carrying:
			if items.has(str(iid)):
				carried_count += 1
	progress = mini(carried_count, BAL.MISSION_TARGET_TOTAL)
	if active_elapsed >= window_close_elapsed():
		_fail("windowExpired", p_tick)
		return
	# ---- 团灭：所有在线玩家 healthBand == 0 ----
	if pids.size() > 0:
		var all_down: bool = true
		for sid_v in pids:
			var p: Dictionary = players[str(sid_v)]
			if int(p.get("healthBand", BAL.PLAYER_MAX_HEALTH_BAND)) > 0:
				all_down = false
				break
		if all_down:
			_fail("teamWiped", p_tick)


func inside_extraction(player: Dictionary) -> bool:
	if extraction_rect.is_empty():
		return false
	var px: float = float(player.get("x", 0.0))
	var py: float = float(player.get("y", 0.0))
	var rx: float = float(extraction_rect.get("x", 0.0))
	var ry: float = float(extraction_rect.get("y", 0.0))
	var rw: float = float(extraction_rect.get("w", 0.0))
	var rh: float = float(extraction_rect.get("h", 0.0))
	return px >= rx and px <= rx + rw and py >= ry and py <= ry + rh


func validate_extract(session_id: String, players: Dictionary) -> String:
	# 返回 "" 合法；否则原因码（沿用 intents.gd 原因码集合：outOfRange / invalidState）。
	if outcome != "active":
		return "invalidState"
	if not extraction_open or countdown <= 0.0:
		return "invalidState"
	if not players.has(session_id):
		return "invalidState"
	var pids: Array = players.keys()
	pids.sort()
	# 发起者必须在撤离区内（沿用 intents 既有"在区"判定 → outOfRange）
	if not inside_extraction(players[session_id]):
		return "outOfRange"
	# 登载协议：所有在线玩家都在撤离区内（倒地者也算"在区内"，被抬走）；且 ≥1 人站立
	var any_standing: bool = false
	for sid_v in pids:
		var p: Dictionary = players[str(sid_v)]
		if not inside_extraction(p):
			return "invalidState"
		if int(p.get("healthBand", BAL.PLAYER_MAX_HEALTH_BAND)) > 0:
			any_standing = true
	if not any_standing:
		return "invalidState"
	return ""


func on_extracted(session_id: String, p_tick: int, carried: Array, _item_meta: Dictionary, extraction_id: String) -> void:
	extracted[session_id] = {
		"tick": p_tick, "extractionId": extraction_id, "carried": carried.duplicate(),
	}


func finalize_extracted(p_tick: int, item_meta: Dictionary) -> void:
	# 结算口径：已撤离玩家实际带出的异常总数 ≥2 且 targetCategory ≥1 → 任务完成（未完成也不算失败）
	var total_items: int = 0
	var target_items: int = 0
	var sids: Array = extracted.keys()
	sids.sort()
	for sid_v in sids:
		var rec: Dictionary = extracted[str(sid_v)]
		for iid in rec.get("carried", []):
			var item_id: String = str(iid)
			if not item_meta.has(item_id):
				continue
			total_items += 1
			if str(item_meta[item_id].get("kind", "")) == target_category:
				target_items += 1
	mission_complete = total_items >= BAL.MISSION_TARGET_TOTAL and target_items >= BAL.MISSION_TARGET_CATEGORY_MIN
	outcome = "extracted"
	events.append({"tick": p_tick, "event": "extraction_finalized", "complete": mission_complete})


func fail(reason: String, p_tick: int) -> void:
	_fail(reason, p_tick)


func _fail(reason: String, p_tick: int) -> void:
	if outcome != "active":
		return
	outcome = "failed"
	fail_reason = reason
	events.append({"tick": p_tick, "event": "mission_failed", "reason": reason})


func to_world_dict() -> Dictionary:
	return {
		"id": mission_id,
		"progress": float(progress),
		"extractionOpen": extraction_open,
		"countdown": maxf(0.0, countdown),
	}
