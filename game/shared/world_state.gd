# world_state.gd
# 职责：世界状态的纯数据表示（players/enemies/items/lights/mission + 服务端内部几何），
#   以及 serialize()/deserialize()/clone()/validate() 纯字典操作。
# 依赖：res://game/shared/protocol.gd（字段白名单单一来源）。无 Node/SceneTree/Resource。
# 纯函数：是（全 static，输入 Dictionary 不被修改；clone 用 duplicate(true) 深拷贝）。
# 单测：tests/unit/test_step_determinism.gd；tools/ci/schema_validate.py（字段契约门）。
# 注意：colliders/roomSeed 与 item.carriedBy 是服务端内部字段，serialize() 不下发；
#   公共字段严格取自 ArbProtocol.FIELD_STATE。

class_name ArbWorldState

const Protocol = preload("res://game/shared/protocol.gd")

const FIELD_WORLD = ["t", "tick", "serverNow", "phase", "players", "enemies", "items", "lights", "mission", "self", "colliders", "roomSeed"]
const INTERNAL_WORLD_FIELDS = ["colliders", "roomSeed"]
const FIELD_PLAYER = ["id", "x", "y", "angle", "healthBand", "flashlightOn", "carrying", "stance", "armorBand"]
const FIELD_ENEMY = ["id", "x", "y", "alertBand", "dead"]
const FIELD_ITEM = ["id", "x", "y", "surface", "carriedBy"]
const INTERNAL_ITEM_FIELDS = ["carriedBy"]
# Sprint2：玩家速度乘数（负重/浮石等模拟层内部字段；不进公共 payload，serialize 按 FIELD_PLAYER 过滤）。
const INTERNAL_PLAYER_FIELDS = ["speedMult"]
const FIELD_LIGHT = ["id", "x", "y", "angle", "coneDeg", "range", "on", "intensity", "kind"]
const FIELD_MISSION = ["id", "progress", "extractionOpen", "countdown"]
const FIELD_COLLIDER = ["x", "y", "w", "h"]


static func make_world(room_seed: int = 1) -> Dictionary:
	return {
		"t": Protocol.MSG_STATE,
		"tick": 0,
		"serverNow": 0,  # TODO(engineering-lead, T5-S1-NET)：服务端时间由网络层填写；step() 不读取。
		"phase": "prepare",
		"players": {},
		"enemies": {},
		"items": {},
		"lights": {},
		"mission": {
			"id": "",
			"progress": 0.0,
			"extractionOpen": false,
			"countdown": 0.0,
		},
		"colliders": [],  # AABB 占位 {x, y, w, h}；真实墙体线段碰撞见 step.gd TODO。
		"roomSeed": room_seed,
	}


static func make_player(id: String, x: float, y: float) -> Dictionary:
	return {
		"id": id,
		"x": x,
		"y": y,
		"angle": 0.0,
		"healthBand": 2,  # 粗档 0..2，协议不允许精确血量。
		"flashlightOn": false,
		"carrying": [],
		"stance": 0,       # S12：0 行走 / 1 潜行（蹲伏）/ 2 奔跑（协议 v3 公共粗档）
		"armorBand": 0,    # S12：护甲粗档 0 无 / 1 有 / 2 充足（不泄露精确护甲值）
		"speedMult": 1.0,  # 内部字段（INTERNAL_PLAYER_FIELDS），不进网络 payload。
	}


static func make_enemy(id: String, x: float, y: float) -> Dictionary:
	return {"id": id, "x": x, "y": y, "alertBand": 0, "dead": false}  # 粗档，协议不允许 alertValue。


static func make_item(id: String, x: float, y: float, surface: String = "") -> Dictionary:
	return {"id": id, "x": x, "y": y, "surface": surface, "carriedBy": ""}


static func make_light(id: String, x: float, y: float) -> Dictionary:
	return {
		"id": id,
		"x": x,
		"y": y,
		"angle": 0.0,
		"coneDeg": 0.0,  # 0 = 全向；真实值由环境系统下发。
		"range": 120.0,
		"on": false,
		"intensity": 0.0,
		"kind": "fluorescent",
	}


static func make_collider(x: float, y: float, w: float, h: float) -> Dictionary:
	return {"x": x, "y": y, "w": w, "h": h}


static func clone(world: Dictionary) -> Dictionary:
	return world.duplicate(true)


static func serialize(world: Dictionary) -> Dictionary:
	# 只输出协议公共字段；内部字段不进网络包。
	var out: Dictionary = {}
	for field in Protocol.FIELD_STATE:
		if field == "players" or field == "enemies" or field == "items" or field == "lights":
			out[field] = _filter_section(world.get(field, {}), _fields_for_section(field))
		else:
			out[field] = _copy_value(world.get(field, null))
	return out


static func deserialize(data: Dictionary) -> Dictionary:
	# 严格模式：任何未知字段或禁止字段都拒绝（返回空字典），由调用方记审计。
	if not validate(data).is_empty():
		return {}
	var world: Dictionary = make_world(int(data.get("roomSeed", 1)))
	for field in Protocol.FIELD_STATE:
		if field == "players" or field == "enemies" or field == "items" or field == "lights":
			world[field] = _filter_section(data.get(field, {}), _fields_for_section(field))
		else:
			world[field] = _copy_value(data.get(field, null))
	world["colliders"] = _copy_value(data.get("colliders", []))
	return world


static func validate(data: Dictionary) -> Array:
	var errors: Array = []
	for key in data.keys():
		if not (key in FIELD_WORLD):
			errors.append("unknown world field: %s" % str(key))
		if Protocol.is_forbidden_field(str(key)):
			errors.append("forbidden field: %s" % str(key))
	var sections: Dictionary = {
		"players": Protocol.FIELD_PLAYER,
		"enemies": Protocol.FIELD_ENEMY,
		"items": Protocol.FIELD_ITEM,
		"lights": Protocol.FIELD_LIGHT,
	}
	for section_name in sections.keys():
		var allowed: Array = sections[section_name]
		var section: Dictionary = data.get(section_name, {})
		for entity_id in section.keys():
			var entity: Dictionary = section[entity_id]
			for field in entity.keys():
				if Protocol.is_forbidden_field(str(field)):
					errors.append("forbidden field in %s: %s" % [str(section_name), str(field)])
					continue
				if not (field in allowed):
					if section_name == "items" and (field in INTERNAL_ITEM_FIELDS):
						continue
					if section_name == "players" and (field in INTERNAL_PLAYER_FIELDS):
						continue
					errors.append("unknown field in %s: %s" % [str(section_name), str(field)])
	var mission: Dictionary = data.get("mission", {})
	for field in mission.keys():
		if not (field in Protocol.FIELD_MISSION):
			errors.append("unknown mission field: %s" % str(field))
		if Protocol.is_forbidden_field(str(field)):
			errors.append("forbidden mission field: %s" % str(field))
	return errors


static func _fields_for_section(section_name: String) -> Array:
	match section_name:
		"players":
			return Protocol.FIELD_PLAYER
		"enemies":
			return Protocol.FIELD_ENEMY
		"items":
			return Protocol.FIELD_ITEM
		"lights":
			return Protocol.FIELD_LIGHT
		_:
			return []


static func _filter_section(section: Dictionary, allowed: Array) -> Dictionary:
	var out: Dictionary = {}
	for key in section.keys():
		var value: Dictionary = section[key]
		var filtered: Dictionary = {}
		for field in allowed:
			if value.has(field):
				filtered[field] = _copy_value(value[field])
		out[key] = filtered
	return out


static func _copy_value(value):
	if value is Array or value is Dictionary:
		return value.duplicate(true)
	return value
