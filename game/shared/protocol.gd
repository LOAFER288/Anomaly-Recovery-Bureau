# protocol.gd
# 职责：协议单一事实来源 —— 版本号、tick、消息类型、band 枚举、字段白名单、纯数据构造函数。
# 依赖：无。禁止 Node/SceneTree/Resource、Time/OS、randf()/randi()、网络 I/O。
# 纯函数：是（全部 static，只返回新 Dictionary / 值类型）。
# 单测：tests/unit/test_step_determinism.gd（构造输入）、tools/ci/schema_validate.py（契约漂移门）。
# 契约来源：docs/protocol.md §1/§3。字段增删、剪影键变更或消息语义变更必须 +1 PROTOCOL_VERSION，
#   并同步 tools/ci/schema_validate.py 中的硬编码契约副本与 docs/protocol.md。

class_name ArbProtocol

const PROTOCOL_VERSION: int = 3
const SILHOUETTE_REGISTRY_VERSION: int = 1
const TICK_RATE: int = 30
const FIXED_DT: float = 1.0 / 30.0
const SERVER_PEER_ID: int = 1
const MAX_PLAYERS: int = 4
const MAX_ENTITIES: int = 200

# ---- band：服务端每 tick 计算并下发，客户端不得推导 ----
const BAND_HIDDEN: int = 0
const BAND_STUB: int = 1
const BAND_FULL: int = 2

# ---- 消息类型（与 docs/protocol.md §2/§3 一致）----
const MSG_HELLO: String = "hello"
const MSG_ROOM_JOIN: String = "roomJoin"
const MSG_ROOM_CREATE: String = "roomCreate"
const MSG_ROOM_STATIC: String = "roomStatic"
const MSG_INPUT: String = "input"
const MSG_STATE: String = "state"
const MSG_INTENT: String = "intent"
const MSG_ACK: String = "ack"
const MSG_NOISE: String = "noise"
const MSG_ANOMALY_CUE: String = "anomalyCue"
const MSG_LIGHT_CHANGED: String = "lightChanged"
const MSG_VISIBILITY_CHANGED: String = "visibilityChanged"
const MSG_THREAT_CONFIRMED: String = "threatConfirmed"
const MSG_KNOWLEDGE_UNLOCK: String = "knowledgeUnlock"
const MSG_TOPOLOGY_CHANGED: String = "topologyChanged"
const MSG_RECOVERED: String = "recovered"
const MSG_EXTRACTED: String = "extracted"
const MSG_SETTLED: String = "settled"
const MSG_NOTICE: String = "notice"
const MSG_PROFILE: String = "profile"     # S12：按昵称的钱包/已拥有装备（仅发给本人）
const MSG_COMBAT: String = "combat"       # S12：攻击/击杀/爆炸事件（广播）

# ---- 字段白名单（协议契约本体；CI 校验脚本以此为镜像比对）----
const FIELD_INPUT = ["t", "seq", "tick", "moveX", "moveY", "aimX", "aimY", "flags"]
const FIELD_ROOM_STATIC = ["t", "protocolVersion", "roomSeed", "units", "origin", "cellSize", "walls", "blocksSight", "silhouetteRegistryVersion", "tickRate", "rooms", "colliders", "extraction", "size"]
const FIELD_STATE = ["t", "tick", "serverNow", "phase", "players", "enemies", "items", "lights", "mission", "self"]
const FIELD_STUB = ["id", "x", "y", "silhouetteId", "facingBand", "identityMark", "band"]
const FIELD_PLAYER = ["id", "x", "y", "angle", "healthBand", "flashlightOn", "carrying", "stance", "armorBand"]
const FIELD_ENEMY = ["id", "x", "y", "alertBand", "dead"]
const FIELD_ITEM = ["id", "x", "y", "surface"]
const FIELD_LIGHT = ["id", "x", "y", "angle", "coneDeg", "range", "on", "intensity", "kind"]
const FIELD_MISSION = ["id", "progress", "extractionOpen", "countdown"]
const FIELD_L2_OBSERVABLE = ["x", "y", "surface", "cue", "healthBand", "flashlightOn", "alertBand", "carrying", "stance", "armorBand", "dead"]
const FIELD_NOISE = ["t", "id", "tick", "directionBand", "intensity", "kind", "distortion"]
const FIELD_INTENT = ["t", "id", "kind", "seq", "itemId", "zoneId", "gesture", "weapon"]
const FIELD_SELF = ["ammo", "ammoMax", "throws", "throwsMax", "meds", "medsMax", "armor", "armorMax", "melee", "ranged", "throwable", "medkit", "meleeCd", "rangedCd", "throwCd", "healCd"]
const FIELD_ACK = ["t", "id", "ok", "reason", "tick", "extractionId"]
const FIELD_SETTLEMENT = ["extractionId", "sessionId", "missionId", "recovered", "penalties", "total", "durabilityChanges", "serverTime", "unlocks"]
const FIELD_SETTLEMENT_RECOVERED = ["itemId", "value"]
const FIELD_SETTLEMENT_PENALTY = ["reason", "value"]
const INTENT_KINDS = ["recover", "extract", "transfer", "toggleLight", "gesture", "drop", "speak", "attack", "heal", "buy"]
const POSE_IDS = ["pose_stand", "pose_down", "pose_trapped"]
const GESTURE_IDS = ["gesture_stop", "gesture_follow", "gesture_danger", "gesture_ok", "gesture_rescue", "gesture_look"]

# ---- 禁止进入任何公共 schema 的字段（类型 / 精确值泄露面）----
const FORBIDDEN_FIELDS = ["anomalyType", "alertValue", "healthExact", "类型", "血量精确值"]

# ---- 剪影注册表短键（不是实体类型 ID；变更需 +1 PROTOCOL_VERSION）----
const SILHOUETTE_IDS = [
	"pose_stand", "pose_down", "pose_trapped",
	"gesture_stop", "gesture_follow", "gesture_danger",
	"gesture_ok", "gesture_rescue", "gesture_look",
]
const LIGHT_KINDS = ["flashlight", "fluorescent", "emergency"]
const NOISE_KINDS = ["step", "replay", "burst", "resonance", "trip", "tide", "impact", "rescue", "voice"]
const ACK_REASONS = ["outOfRange", "cooldown", "notOwner", "invalidState", "rateLimited"]


static func make_input(
	seq: int,
	tick: int,
	move_x: float,
	move_y: float,
	aim_x: float,
	aim_y: float,
	flags: int
) -> Dictionary:
	# 只构造输入值，不做身份校验；服务端必须用 get_remote_sender_id() 复核发送者。
	return {
		"t": MSG_INPUT,
		"seq": seq,
		"tick": tick,
		"moveX": clampf(move_x, -1.0, 1.0),
		"moveY": clampf(move_y, -1.0, 1.0),
		"aimX": clampf(aim_x, -1.0, 1.0),
		"aimY": clampf(aim_y, -1.0, 1.0),
		"flags": flags,
	}


static func make_silhouette_stub(
	id: String,
	x: float,
	y: float,
	silhouette_id: String,
	facing_band: int,
	identity_mark: int,
	band: int
) -> Dictionary:
	# L1 七个字段，缺一不可。identityMark=0 表示"无徽记"；1|2|3|4 为队友形状徽记。
	# 未知剪影键回退 pose_stand（docs/protocol.md §3.3），不崩、不泄露信息。
	var resolved_id: String = silhouette_id
	if not (silhouette_id in SILHOUETTE_IDS):
		resolved_id = "pose_stand"
	return {
		"id": id,
		"x": x,
		"y": y,
		"silhouetteId": resolved_id,
		"facingBand": clampi(facing_band, 0, 7),
		"identityMark": clampi(identity_mark, 0, 4),
		"band": normalize_band(band),
	}


static func normalize_band(band: int) -> int:
	return clampi(band, BAND_HIDDEN, BAND_FULL)


static func is_valid_band(band: int) -> bool:
	return band >= BAND_HIDDEN and band <= BAND_FULL


static func is_forbidden_field(field: String) -> bool:
	return field in FORBIDDEN_FIELDS


static func make_intent(kind: String, id: int, seq: int, extra: Dictionary = {}) -> Dictionary:
	# 纯数据构造；extra 只允许协议白名单字段（调用方负责）。
	var out: Dictionary = {"t": MSG_INTENT, "id": id, "kind": kind, "seq": seq}
	for key in extra.keys():
		out[key] = extra[key]
	return out


static func make_ack(id: int, ok: bool, tick: int, reason: String = "", extraction_id: String = "") -> Dictionary:
	# 失败回执只给原因码，不泄露隐藏状态；成功回执可带 extractionId。
	var out: Dictionary = {"t": MSG_ACK, "id": id, "ok": ok, "tick": tick}
	if not ok and reason != "":
		out["reason"] = reason
	if extraction_id != "":
		out["extractionId"] = extraction_id
	return out


static func fields_for(message_type: String) -> Array:
	match message_type:
		MSG_INPUT:
			return FIELD_INPUT.duplicate()
		MSG_ROOM_STATIC:
			return FIELD_ROOM_STATIC.duplicate()
		MSG_STATE:
			return FIELD_STATE.duplicate()
		MSG_NOISE:
			return FIELD_NOISE.duplicate()
		_:
			return []
