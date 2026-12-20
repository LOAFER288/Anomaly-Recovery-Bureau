# equipment.gd
# 职责（S12，ADR-022）：进局装备与补给商店目录的单一事实来源（纯数据 + 纯函数；无 Node/SceneTree/Time/随机/网络）。
#   槽位：armor（护甲）/ melee（近战）/ ranged（远程）/ throwable（投掷）/ medkit（医疗）。
#   - 新兵装 STARTER_GEAR：首次按昵称读档时由 settle.py 自动入库（GDScript 为唯一目录来源，列表随请求传入旁路）；
#   - 高价值撤离里程碑 MILESTONES：profile_economy.high_value_extractions 达标后由 settle.py 免费发放；
#   - 其余装备在局内补给商店（B）用货币购买；同一槽位自动装备已拥有最高阶（tier）的一件。
# 依赖：无。被 raid_sim / raid_room_server / game_client / game_hud / settle 调用方引用。
# 纯函数：是（全部 static，只读常量）。
class_name ArbEquipment

const SLOTS: Array = ["armor", "melee", "ranged", "throwable", "medkit"]

const STARTER_GEAR: Array = [
	"armor_padded", "melee_pipe", "ranged_nailgun", "throwable_bottle", "medkit_small",
]

# 高价值撤离次数（按昵称累计）→ 免费发放的里程碑装备（与 ADR-022 一致）
const MILESTONES: Array = [
	{"count": 1, "gear": "throwable_canister"},
	{"count": 2, "gear": "medkit_large"},
	{"count": 3, "gear": "armor_heavy"},
	{"count": 4, "gear": "ranged_shotgun"},
]

# 商店/背包展示顺序（同时是确定性遍历顺序）
const ORDER: Array = [
	"armor_padded", "armor_heavy",
	"melee_pipe", "melee_axe",
	"ranged_nailgun", "ranged_shotgun",
	"throwable_bottle", "throwable_canister",
	"medkit_small", "medkit_large",
]

const CATALOG: Dictionary = {
	"armor_padded": {
		"slot": "armor", "name": "新兵布甲", "tier": 1, "price": 0,
		"armor": 2, "desc": "吸收 2 次受击（新手装）",
	},
	"armor_heavy": {
		"slot": "armor", "name": "防暴背心", "tier": 2, "price": 120,
		"armor": 4, "desc": "吸收 4 次受击",
	},
	"melee_pipe": {
		"slot": "melee", "name": "铁管", "tier": 1, "price": 0,
		"damage": 40, "range": 56.0, "cd": 0.55, "noise": 0.30,
		"desc": "近战 40 伤害 · 范围 56",
	},
	"melee_axe": {
		"slot": "melee", "name": "消防斧", "tier": 2, "price": 90,
		"damage": 75, "range": 64.0, "cd": 0.85, "noise": 0.45,
		"desc": "近战 75 伤害 · 范围 64",
	},
	"ranged_nailgun": {
		"slot": "ranged", "name": "钉枪", "tier": 1, "price": 0,
		"damage": 22, "range": 340.0, "cd": 0.35, "ammo": 6, "noise": 0.85,
		"desc": "远程 22 伤害 · 6 发 · 射程 340",
	},
	"ranged_shotgun": {
		"slot": "ranged", "name": "双管霰弹枪", "tier": 2, "price": 140,
		"damage": 60, "range": 240.0, "cd": 0.75, "ammo": 4, "noise": 0.95,
		"desc": "远程 60 伤害 · 4 发 · 射程 240",
	},
	"throwable_bottle": {
		"slot": "throwable", "name": "燃烧瓶", "tier": 1, "price": 0,
		"damage": 80, "radius": 96.0, "count": 2, "range": 220.0, "noise": 0.95, "cd": 0.90,
		"desc": "投掷范围 80 伤害 · 2 个 · 射程 220",
	},
	"throwable_canister": {
		"slot": "throwable", "name": "雷管罐", "tier": 2, "price": 80,
		"damage": 120, "radius": 120.0, "count": 3, "range": 240.0, "noise": 1.0, "cd": 0.90,
		"desc": "投掷范围 120 伤害 · 3 个 · 射程 240",
	},
	"medkit_small": {
		"slot": "medkit", "name": "绷带", "tier": 1, "price": 0,
		"heal": 1, "count": 1, "cd": 0.80,
		"desc": "回 1 档血 · 1 次",
	},
	"medkit_large": {
		"slot": "medkit", "name": "急救包", "tier": 2, "price": 70,
		"heal": 1, "count": 2, "cd": 0.80,
		"desc": "回 1 档血 · 2 次",
	},
}


static func has_gear(gear_id: String) -> bool:
	return CATALOG.has(gear_id)


static func gear(gear_id: String) -> Dictionary:
	return CATALOG.get(gear_id, {})


static func gear_name(gear_id: String) -> String:
	return str(CATALOG.get(gear_id, {}).get("name", gear_id))


static func best_loadout(owned: Array) -> Dictionary:
	# 按槽位自动选已拥有最高 tier（同 tier 取 ORDER 靠前者）；未拥有该槽位任何装备 → ""。
	var out: Dictionary = {}
	for slot in SLOTS:
		out[slot] = ""
		var best_tier: int = 0
		for gid_v in ORDER:
			var gid: String = str(gid_v)
			if not owned.has(gid):
				continue
			var def: Dictionary = CATALOG.get(gid, {})
			if str(def.get("slot", "")) != slot:
				continue
			var tier: int = int(def.get("tier", 0))
			if tier > best_tier:
				best_tier = tier
				out[slot] = gid
	return out


static func milestones_for_sidecar() -> Array:
	# settle.py 期望的纯数组结构（避免把 GDScript 类型细节带进旁路 JSON）
	var out: Array = []
	for m_v in MILESTONES:
		var m: Dictionary = m_v
		out.append({"count": int(m.get("count", 0)), "gear": str(m.get("gear", ""))})
	return out
