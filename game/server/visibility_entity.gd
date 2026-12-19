# visibility_entity.gd
# 职责：可见性 PoC 实体，挂 L1Sync（stub 七字段）/ L2Sync（完整可观察字段）双同步器。
# 依赖：仅 Godot 多人原语；不引用 game/shared/**（band 由服务端 PoC 计算后下发）。
# 纯函数：否（Node 场景组件，仅 PoC 使用）。
# 单测：tests/integration/visibility_poc_client.gd 断言其复制字段。
# 注意：replication_config 用 REPLICATION_MODE_ALWAYS，确保 spawn 后的字段持续同步，
#   便于逐窗口抓包对比；public_visibility=false + VISIBILITY_PROCESS_NONE 由服务端显式控制。

extends Node2D

const L1_PROPS = ["id", "stub_x", "stub_y", "silhouette_id", "facing_band", "identity_mark", "band"]
const L2_PROPS = ["x", "y", "surface", "cue", "health_band", "flashlight_on", "alert_band", "carrying"]

@export var id: String = ""
@export var stub_x: float = 0.0
@export var stub_y: float = 0.0
@export var silhouette_id: String = "pose_stand"
@export var facing_band: int = 0
@export var identity_mark: int = 0
@export var band: int = 0

@export var x: float = 0.0
@export var y: float = 0.0
@export var surface: String = ""
@export var cue: String = ""
@export var health_band: int = 0
@export var flashlight_on: bool = false
@export var alert_band: int = 0
@export var carrying: Array = []

var l1_sync: MultiplayerSynchronizer
var l2_sync: MultiplayerSynchronizer

func _ready() -> void:
	l1_sync = _make_sync("L1Sync", L1_PROPS)
	l2_sync = _make_sync("L2Sync", L2_PROPS)
	add_child(l1_sync)
	add_child(l2_sync)


func _make_sync(sync_name: String, props: Array) -> MultiplayerSynchronizer:
	var sync := MultiplayerSynchronizer.new()
	sync.name = sync_name
	sync.public_visibility = false
	sync.visibility_update_mode = MultiplayerSynchronizer.VISIBILITY_PROCESS_NONE
	sync.root_path = NodePath("..")  # 同步器是实体子节点，root 即实体本身。
	var config := SceneReplicationConfig.new()
	for prop in props:
		var path := NodePath(".:" + str(prop))
		config.add_property(path)
		config.property_set_replication_mode(path, SceneReplicationConfig.REPLICATION_MODE_ALWAYS)
	sync.replication_config = config
	return sync
