# intents.gd
# 职责：服务端意图校验模块（recover / extract）。统一校验链、原因码、幂等/速率/冷却状态。
# 依赖：res://game/shared/protocol.gd、res://game/shared/visibility.gd（复用 compute_band 做视线/可见性）。
# 纯函数：否（持有每会话的 seq/冷却/速率状态）；不读客户端自称身份，session 由网络层传入。
# 单测：tests/integration/run_intent_settle_poc.sh（真实服务端 + 2 客户端 + sqlite 断言）。
# 原因码只允许：outOfRange / cooldown / notOwner / invalidState / rateLimited（protocol.ACK_REASONS）。
# 防泄露口径：
#   - 物品不存在 与 物品在 L0（不可见）统一返回 outOfRange，不区分，避免存在性 oracle。
#   - 不可见物品也不返回 notOwner（所有权只在可见时评估）。
# TODO(engineering-lead, T5-S2-INTENT)：transfer / toggleLight / gesture 意图未实现，返回 invalidState。

extends RefCounted

const ArbProtocol = preload("res://game/shared/protocol.gd")
const ArbVisibility = preload("res://game/shared/visibility.gd")

const INTERACT_RADIUS: float = 64.0  # 2m × 32 世界单位/米（占位，待与地图对齐）
const RECOVER_COOLDOWN_TICKS: int = 15
const EXTRACT_COOLDOWN_TICKS: int = 60
const MAX_INTENTS_PER_TICK: int = 1
const EXTRACTION_ZONES: Dictionary = {
	"z1": {"x": 60.0, "y": -60.0, "w": 80.0, "h": 120.0},
}

var _seen_seqs: Dictionary = {}
var _intents_this_tick: Dictionary = {}
var _cooldown_until: Dictionary = {}
var _tick: int = 0


func begin_tick(tick: int) -> void:
	_tick = tick
	_intents_this_tick.clear()


func process(intent: Dictionary, session: String, world: Dictionary, phase: String, walls: Array) -> Dictionary:
	# 返回 {ok, reason, kind, itemId/zoneId}
	var kind: String = str(intent.get("kind", ""))
	var seq: int = int(intent.get("seq", -1))
	var intent_id: int = int(intent.get("id", -1))
	if intent_id < 0 or seq < 0 or not (kind in ArbProtocol.INTENT_KINDS):
		return _fail("invalidState")
	if kind != "recover" and kind != "extract":
		return _fail("invalidState")  # transfer/toggleLight/gesture 未实现

	# 幂等（seq 去重）与速率（每会话每 tick 至多 1 条意图）：重复 seq 统一按 rateLimited 处理。
	if not _seen_seqs.has(session):
		_seen_seqs[session] = {}
	if _seen_seqs[session].has(seq):
		return _fail("rateLimited")
	_seen_seqs[session][seq] = true
	var count: int = int(_intents_this_tick.get(session, 0))
	if count >= MAX_INTENTS_PER_TICK:
		return _fail("rateLimited")
	_intents_this_tick[session] = count + 1

	# 状态机：只有 phase=active 允许关键操作。
	if phase != "active":
		return _fail("invalidState")
	if not world.get("players", {}).has(session):
		return _fail("invalidState")
	var player: Dictionary = world["players"][session]

	if kind == "recover":
		return _recover(intent, session, player, world, walls)
	return _extract(intent, session, player)


func _recover(intent: Dictionary, session: String, player: Dictionary, world: Dictionary, walls: Array) -> Dictionary:
	var item_id: String = str(intent.get("itemId", ""))
	if item_id == "":
		return _fail("invalidState")
	var cooldown_key: String = session + ":recover"
	var items: Dictionary = world.get("items", {})
	# 存在性 → 可见性 → 所有权 → 距离（先于冷却判断，避免冷却掩盖具体非法原因；
	# 不存在 与 不可见 返回同一原因码，不泄露 L0 物品是否存在）。
	if not items.has(item_id):
		return _fail("outOfRange")
	var item: Dictionary = items[item_id]
	var observer: Dictionary = _observer_from_player(player)
	var band: int = ArbVisibility.compute_band(observer, item, walls, [])
	if band == ArbProtocol.BAND_HIDDEN:
		return _fail("outOfRange")
	var carrier: String = str(item.get("carriedBy", ""))
	if carrier != "" and carrier != session:
		return _fail("notOwner")
	if carrier == session:
		return _fail("invalidState")  # 已在携带中
	var dist: float = Vector2(
		float(player.get("x", 0.0)) - float(item.get("x", 0.0)),
		float(player.get("y", 0.0)) - float(item.get("y", 0.0))
	).length()
	if dist > INTERACT_RADIUS:
		return _fail("outOfRange")
	if _tick < int(_cooldown_until.get(cooldown_key, -1)):
		return _fail("cooldown")
	# 通过：服务端权威更新（入包）
	item["carriedBy"] = session
	items[item_id] = item
	world["items"] = items
	var carrying: Array = player.get("carrying", [])
	if not (item_id in carrying):
		carrying.append(item_id)
	player["carrying"] = carrying
	world["players"][session] = player
	_cooldown_until[cooldown_key] = _tick + RECOVER_COOLDOWN_TICKS
	return {"ok": true, "reason": "", "kind": "recover", "itemId": item_id}


func _extract(intent: Dictionary, session: String, player: Dictionary) -> Dictionary:
	var zone_id: String = str(intent.get("zoneId", ""))
	if not EXTRACTION_ZONES.has(zone_id):
		return _fail("invalidState")
	var cooldown_key: String = session + ":extract"
	var zone: Dictionary = EXTRACTION_ZONES[zone_id]
	var px: float = float(player.get("x", 0.0))
	var py: float = float(player.get("y", 0.0))
	var inside: bool = px >= float(zone["x"]) and px <= float(zone["x"]) + float(zone["w"]) \
		and py >= float(zone["y"]) and py <= float(zone["y"]) + float(zone["h"])
	if not inside:
		return _fail("outOfRange")
	if _tick < int(_cooldown_until.get(cooldown_key, -1)):
		return _fail("cooldown")
	_cooldown_until[cooldown_key] = _tick + EXTRACT_COOLDOWN_TICKS
	return {"ok": true, "reason": "", "kind": "extract", "zoneId": zone_id}


func _observer_from_player(player: Dictionary) -> Dictionary:
	return {
		"id": str(player.get("id", "")),
		"x": float(player.get("x", 0.0)), "y": float(player.get("y", 0.0)),
		"angle": float(player.get("angle", 0.0)),
		"nearRadius": 60.0, "farRadius": 240.0,
		"aimRange": 160.0, "aimConeDeg": 60.0,
		"flashlightOn": bool(player.get("flashlightOn", false)),
		"flashlightRange": 240.0, "flashlightConeDeg": 90.0,
	}


func _fail(reason: String) -> Dictionary:
	return {"ok": false, "reason": reason, "kind": "", "itemId": "", "zoneId": ""}
