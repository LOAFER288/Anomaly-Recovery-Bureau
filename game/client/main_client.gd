# main_client.gd
# 职责：客户端占位主场景脚本，仅用于让 project.godot 有可加载入口。
# 依赖：无 Node 之外的游戏模块；不引用 server/。
# 纯函数：否（场景脚本，阶段③骨架）。
# 单测：无（占位，非玩法逻辑）。
# TODO(engineering-lead, T5-S1-NET)：接入 Boot/Hub/Raid 场景切换、连接 UI 与输入采样。

extends Node2D

func _ready() -> void:
	print("[ARB][SCAFFOLD] 客户端主场景占位；联机与玩法入口待 T5-S1-NET 接入。")
