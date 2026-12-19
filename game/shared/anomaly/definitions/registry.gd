# registry.gd
# 职责：异常定义注册表。引擎只通过本表发现异常；新增异常 = 新增定义文件 + 在本文件加一行，
#   不需要改 anomaly_engine.gd。
# 依赖：echo_canister.gd、hush_doll.gd、mirror_moss.gd、negative_mass_stone.gd、
#   anomaly_constants.gd。无 Node/Time/随机/网络。
# 纯函数：是（all_definitions() 每次返回新 Dictionary 列表）。
# 单测：tests/integration/anomaly_poc.gd（含可扩展性断言：注册表追加定义即可运行）、
#   tests/integration/raid_sim_poc.gd（4 异常在模拟层联动）。
# Sprint2：新增 mirror_moss / negative_mass_stone（Sprint1 的 echo_canister / hush_doll 行为不变）。

extends RefCounted

const EchoCanister = preload("res://game/shared/anomaly/definitions/echo_canister.gd")
const HushDoll = preload("res://game/shared/anomaly/definitions/hush_doll.gd")
const MirrorMoss = preload("res://game/shared/anomaly/definitions/mirror_moss.gd")
const NegativeMassStone = preload("res://game/shared/anomaly/definitions/negative_mass_stone.gd")
const Constants = preload("res://game/shared/anomaly/anomaly_constants.gd")


static func all_definitions() -> Array:
	return [_echo_canister(), _hush_doll(), _mirror_moss(), _negative_mass_stone()]


static func definition_ids() -> Array:
	var ids: Array = []
	for d in all_definitions():
		ids.append(str(d["id"]))
	return ids


static func _echo_canister() -> Dictionary:
	return {
		"id": "echo_canister",
		"name": EchoCanister.display_name(),
		"category": "acoustic",
		"attributes": EchoCanister.attributes(),
		"triggers": EchoCanister.triggers(),
		"behavior_rules": EchoCanister.behavior_rules(),
		"cooldown_group": EchoCanister.COOLDOWN_GROUP,
		"decay_out_of_area_seconds": Constants.OUT_OF_AREA_DECAY_SECONDS,
		"make_state": Callable(EchoCanister, "make_state"),
		"modify_signal": Callable(EchoCanister, "modify_signal"),
		"on_signal": Callable(EchoCanister, "on_signal"),
		"on_tick": Callable(EchoCanister, "on_tick"),
	}


static func _hush_doll() -> Dictionary:
	return {
		"id": "hush_doll",
		"name": HushDoll.display_name(),
		"category": "acoustic",
		"attributes": HushDoll.attributes(),
		"triggers": HushDoll.triggers(),
		"behavior_rules": HushDoll.behavior_rules(),
		"decay_out_of_area_seconds": Constants.OUT_OF_AREA_DECAY_SECONDS,
		"make_state": Callable(HushDoll, "make_state"),
		"modify_signal": Callable(HushDoll, "modify_signal"),
		"on_signal": Callable(HushDoll, "on_signal"),
		"on_tick": Callable(HushDoll, "on_tick"),
	}


static func _mirror_moss() -> Dictionary:
	return {
		"id": "mirror_moss",
		"name": MirrorMoss.display_name(),
		"category": "light",
		"attributes": MirrorMoss.attributes(),
		"triggers": MirrorMoss.triggers(),
		"behavior_rules": MirrorMoss.behavior_rules(),
		"cooldown_group": MirrorMoss.COOLDOWN_GROUP,
		"decay_out_of_area_seconds": Constants.OUT_OF_AREA_DECAY_SECONDS,
		"make_state": Callable(MirrorMoss, "make_state"),
		"modify_signal": Callable(MirrorMoss, "modify_signal"),
		"on_signal": Callable(MirrorMoss, "on_signal"),
		"on_tick": Callable(MirrorMoss, "on_tick"),
	}


static func _negative_mass_stone() -> Dictionary:
	return {
		"id": "negative_mass_stone",
		"name": NegativeMassStone.display_name(),
		"category": "gravity",
		"attributes": NegativeMassStone.attributes(),
		"triggers": NegativeMassStone.triggers(),
		"behavior_rules": NegativeMassStone.behavior_rules(),
		"decay_out_of_area_seconds": Constants.OUT_OF_AREA_DECAY_SECONDS,
		"make_state": Callable(NegativeMassStone, "make_state"),
		"modify_signal": Callable(NegativeMassStone, "modify_signal"),
		"on_signal": Callable(NegativeMassStone, "on_signal"),
		"on_tick": Callable(NegativeMassStone, "on_tick"),
	}
