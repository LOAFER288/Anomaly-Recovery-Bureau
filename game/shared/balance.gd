# balance.gd
# 职责：灰盒单局（Sprint2）全部可调数值单一事实来源。模拟层（mapgen/env_anomalies/enemy_ai/
#   mission_flow/raid_sim 与异常定义）只读本表，禁止在逻辑文件里散落魔法数字；客户端可读本表
#   （手电电量本地推算显示，不进协议）。
# 依赖：无（纯常量；禁 Node/SceneTree/Time/随机/网络）。
# 纯函数：是。
# 数值来源：docs/gdd/graybox-mvp-spec.md §9.2 可调常量总表（灰盒执行口径），
#   与 §2（流程/任务/倒地救援）、§3（手电/负重/携带）、§4（四异常+两环境异常）、
#   §5（听伥）、§6（地图模块化）逐项对齐；GDD core-systems.md 为上游。
# 单位：长度=世界单位（1m=32u，1 cell=64u=2m）；时间=秒；tick=1/30s。
# 改数值必须同步规范 §9.2 与试玩记录，不在别处留第二套值。

class_name ArbBalance
extends RefCounted

const UNITS_PER_METER: float = 32.0
const CELL_SIZE: float = 64.0

# ---- 时间 / 全局 ----
const PREPARE_S: float = 10.0
const EXTRACTION_OPEN_S: float = 300.0
const EXTRACTION_WINDOW_S: float = 240.0
const SETTLE_PHASE_S: float = 1.0
const SETTLED_HOLD_S: float = 10.0
# S5-1（ADR-011）：服务端异步结算看门狗——单任务超过该秒数仍未返回即降级收尾（<=0 关闭）。基础设施超时，不属 §9.2 玩法数值。
const SETTLE_TIMEOUT_S: float = 10.0
const INTERACT_RADIUS: float = 64.0
const RECOVER_COOLDOWN_TICKS: int = 15
const DROP_COOLDOWN_TICKS: int = 15
const EXTRACT_COOLDOWN_TICKS: int = 60
const OUT_OF_AREA_DECAY_SECONDS: float = 5.0

# ---- 任务 / 结算 ----
const MISSION_TARGET_TOTAL: int = 2
const MISSION_TARGET_CATEGORY_MIN: int = 1
const MISSION_BONUS: int = 20
const ANOMALY_PER_CATEGORY: int = 1
const ANOMALY_TARGET_EXTRA: int = 1
const UNLOCK_BATTERY_PACK_ID: String = "battery_pack"
const UNLOCK_BATTERY_PACK_CONDITION_COUNT: int = 2
const MISSION_ID_PREFIX: String = "m_recover2:"

# ---- 携带 / 负重 ----
const PLAYER_SPEED: float = 120.0
const PLAYER_RADIUS: float = 10.0
const CARRY_CAP_KG: float = 10.0
const CARRY_SLOTS: int = 3
const WEIGHT_SLOW_K: float = 0.35
const FLOAT_SPEED_MULT: float = 1.20
const FLOAT_AURA_RADIUS: float = 64.0
const FLOAT_AURA_WEIGHT_MULT: float = 0.5

# ---- 手电 / 灯 ----
const FLASHLIGHT_BATTERY_INIT: float = 100.0
const FLASHLIGHT_BATTERY_INIT_UNLOCKED: float = 150.0
const FLASHLIGHT_DRAIN_PER_S: float = 0.4
const FLASHLIGHT_BAND_HIGH: float = 50.0
const FLASHLIGHT_BAND_MID: float = 20.0
const FLASHLIGHT_RANGE_BASE: float = 240.0
const FLASHLIGHT_RANGE_FACTOR_HIGH: float = 1.00
const FLASHLIGHT_RANGE_FACTOR_MID: float = 0.80
const FLASHLIGHT_RANGE_FACTOR_LOW: float = 0.55
const FLASHLIGHT_CONE_DEG: float = 90.0
const INPUT_FLAG_TORCH: int = 1
# S12（ADR-022）：姿态输入位（flags 位掩码：bit0 手电 / bit1 潜行 / bit2 奔跑；同时按下潜行优先）
const INPUT_FLAG_CROUCH: int = 2
const INPUT_FLAG_SPRINT: int = 4
const STANCE_WALK: int = 0
const STANCE_CROUCH: int = 1
const STANCE_SPRINT: int = 2
# 移速倍率（相对基础 120u/s，再乘负重/浮石 speedMult）：潜行慢而静、奔跑快而吵
const STANCE_CROUCH_SPEED_MULT: float = 0.55
const STANCE_SPRINT_SPEED_MULT: float = 1.50
# 脚步噪声（按姿态）：潜行 0.10 < ENEMY_HEAR_MIN_INTENSITY 0.15 → 听觉完全听不到；奔跑 0.55（半径≈201u）
const STANCE_CROUCH_STEP_INTERVAL_S: float = 0.70
const STANCE_CROUCH_STEP_INTENSITY: float = 0.10
const STANCE_SPRINT_STEP_INTERVAL_S: float = 0.32
const STANCE_SPRINT_STEP_INTENSITY: float = 0.55
# 听伥视觉对潜行者的探测距离倍率（蹲伏 0.6×）
const STANCE_CROUCH_SIGHT_MULT: float = 0.60
# 近战命中扇形半角（度）：以玩家瞄准方向为中轴 ±70°
const MELEE_ARC_HALF_DEG: float = 70.0
# 敌人（听伥）生命与受击：基础 120；近战 40/75、远程 22/60、投掷 80/120
const ENEMY_HP: int = 120
# 高价值撤离判定：带出异常回收价值合计 ≥ 15（任务目标回声罐 10 + 任一其他 ≥5）计入里程碑次数
const HIGH_VALUE_EXTRACTION_VALUE: int = 15

# ---- 观察者视野（visibility.gd 默认值，不改变既有 band 行为）----
const NEAR_RADIUS: float = 60.0
const AIM_RANGE: float = 160.0
const AIM_CONE_DEG: float = 60.0
const FAR_RADIUS: float = 240.0

const ROOM_LIGHT_RANGE: float = 192.0
const ROOM_LIGHT_INTENSITY: float = 0.7
const LIGHT_INITIAL_ON_PROB: float = 0.7

# ---- 异常物品通用 ----
# mass / signalFootprint / economicValue / cue 均按规范 §3.4 / §4
const ITEM_MASS: Dictionary = {
	"echo_canister": 4.0,
	"hush_doll": 2.0,
	"mirror_moss": 1.5,
	"negative_mass_stone": 0.0,
}
const ITEM_SIGNAL_FOOTPRINT: Dictionary = {
	"echo_canister": 3,
	"hush_doll": 1,
	"mirror_moss": 1,
	"negative_mass_stone": 2,
}
const ITEM_ECONOMIC_VALUE: Dictionary = {
	"echo_canister": 10,
	"hush_doll": 5,
	"mirror_moss": 4,
	"negative_mass_stone": 6,
}
const ITEM_SURFACE: Dictionary = {
	"echo_canister": "brass_canister",
	"hush_doll": "faceless_doll",
	"mirror_moss": "grey_moss",
	"negative_mass_stone": "hover_stone",
}
const ITEM_CUE: Dictionary = {
	"echo_canister": "faint_replay",
	"hush_doll": "muffled",
	"mirror_moss": "wall_reflection",
	"negative_mass_stone": "dust_updraft",
}

# ---- 回声罐（§4.1，ADR-002 复核后 latch 口径）----
const ECHO_RECORD_RADIUS: float = 256.0      # 8m
const ECHO_REPLAY_INTERVAL_S: float = 30.0
const ECHO_REPLAY_FACTOR: float = 0.4
const ECHO_DISTORTION: float = 0.6
const ECHO_DIRECTION_ERROR_BANDS: int = 2
const ECHO_RECORD_BUFFER_MAX: int = 64

# ---- 噤声偶（§4.2）----
const HUSH_RADIUS: float = 160.0             # 5m
const HUSH_NOISE_ATTENUATION: float = 0.1
const HUSH_ABSORB_INTERVAL_S: float = 60.0
const HUSH_RELEASE_MIN_S: float = 5.0
const HUSH_RELEASE_MAX_S: float = 15.0
const HUSH_RELEASE_INTENSITY: float = 1.0
const HUSH_PENDING_MAX: int = 32

# ---- 镜苔（§4.3）----
const MOSS_CHARGE_S: float = 0.5
const MOSS_LINGER_S: float = 2.0
const MOSS_COOLDOWN_S: float = 6.0
const MOSS_FAKE_ANCHOR_MAX: float = 64.0
const MOSS_FAKE_LIGHT_RANGE: float = 160.0
const MOSS_FAKE_LIGHT_INTENSITY: float = 0.6

# ---- 浮石（§4.4）----
const FLOAT_RESONANCE_INTERVAL_S: float = 5.0
const FLOAT_RESONANCE_BASE: float = 0.30
const FLOAT_RESONANCE_RAMP: float = 0.10
const FLOAT_RESONANCE_MAX: float = 0.80

# ---- 连锁停电（§4.5）----
const BLACKOUT_SPREAD_STEP_S: float = 12.0   # = 360 ticks
const BLACKOUT_SPREAD_STEP_TICKS: int = 360
const BLACKOUT_TRIP_NOISE_INTENSITY: float = 0.7
const EMERGENCY_LIGHT_DELAY_S: float = 10.0  # = 300 ticks
const EMERGENCY_LIGHT_DELAY_TICKS: int = 300
const EMERGENCY_LIGHT_RANGE: float = 128.0
const EMERGENCY_LIGHT_INTENSITY: float = 0.6
const BLACKOUT_TRIGGER_ON_WINDOW_OPEN: bool = true
const EXTRACTION_BEACON_RANGE: float = 128.0
const EXTRACTION_BEACON_INTENSITY: float = 0.6

# ---- 回声潮（§4.6）----
const NOISE_TIDE_GAIN: float = 20.0
const NOISE_TIDE_DECAY_PER_S: float = 1.0
const NOISE_TIDE_MIN_INTENSITY: float = 0.3
const NOISE_TIDE_THRESHOLD: float = 100.0
const NOISE_TIDE_MAX: float = 120.0
const NOISE_TIDE_DURATION_S: float = 30.0
const NOISE_TIDE_COOLDOWN_S: float = 60.0
const NOISE_TIDE_AMPLIFY: float = 2.0
const NOISE_TIDE_DISTORTION: float = 0.5
const NOISE_TIDE_REPLAY_COUNT: int = 2
const NOISE_TIDE_REPLAY_DELAY_1_S: float = 0.25
const NOISE_TIDE_REPLAY_DELAY_2_S: float = 0.75
const NOISE_TIDE_REPLAY_DISPLACE: float = 64.0
const NOISE_TIDE_DIR_ERROR_BANDS: int = 2

# ---- 敌意实体「听伥」（§5）----
const ENEMY_COUNT: int = 1
const ENEMY_RADIUS: float = 12.0
const ENEMY_ACTIVATION_DELAY_S: float = 20.0
const ENEMY_SPEED_PATROL: float = 45.0
const ENEMY_SPEED_INVESTIGATE: float = 80.0
const ENEMY_SPEED_CHASE: float = 105.0
const ENEMY_SPEED_SEARCH: float = 60.0
const ENEMY_HEAR_BASE_RADIUS: float = 96.0
const ENEMY_HEAR_GAIN: float = 192.0
const ENEMY_HEAR_MIN_INTENSITY: float = 0.15
const ENEMY_F_ALPHA: float = 0.3
const ENEMY_CARGO_F_PER_KG: float = 0.5
const ENEMY_LIGHT_MULT: float = 1.3
const ENEMY_SIGHT_RANGE: float = 288.0
const ENEMY_CONTACT_RADIUS: float = 48.0
const ENEMY_ATTACK_RADIUS: float = 40.0
const ENEMY_ATTACK_INTERVAL_S: float = 2.5
const ENEMY_ATTACK_NOISE_INTENSITY: float = 0.6
const ENEMY_LOSE_TARGET_S: float = 3.0
const ENEMY_SEARCH_DURATION_S: float = 8.0
const ENEMY_SEARCH_RADIUS: float = 96.0
const ENEMY_INVESTIGATE_TIMEOUT_S: float = 10.0
const ENEMY_ARRIVE_RADIUS: float = 48.0
const ENEMY_PATROL_ROOM_INTERVAL_S: float = 15.0
const ENEMY_ATTRACTION_FALLOFF_M: float = 128.0
const ENEMY_SPAWN_MIN_PLAYER_DIST: float = 384.0
const ENEMY_SPAWN_MIN_EXTRACTION_DIST: float = 256.0
const ENEMY_STEP_INTERVAL_S: float = 0.5
const ENEMY_STEP_NOISE_INTENSITY: float = 0.25

# 刺激基础分（§5.4 诱饵优先级表）；noise 类按 intensity 线性乘权重
const ENEMY_W_CONTACT: float = 1.00
const ENEMY_W_FAKE_LIGHT: float = 0.90
const ENEMY_W_BURST: float = 0.85
const ENEMY_W_PLAYER_SEEN: float = 0.70
const ENEMY_W_REPLAY: float = 1.75          # ×I（满 0.70）
const ENEMY_W_TIDE: float = 0.60            # ×I
const ENEMY_W_TRIP: float = 0.786           # ×I（0.7×= 0.55）
const ENEMY_W_RESONANCE: float = 0.625      # ×I（0.8×= 0.50）
const ENEMY_W_STEP: float = 0.45            # ×I
const ENEMY_W_VOICE: float = 0.45           # ×I
const ENEMY_W_IMPACT: float = 0.70          # ×I
const ENEMY_W_RESCUE: float = 0.50          # ×I
const ENEMY_W_REAL_LIGHT: float = 0.30

# ---- 玩家声音 / 倒地 / 救援（§2.4 / §3.3）----
const STEP_INTERVAL_S: float = 0.5
const STEP_NOISE_INTENSITY: float = 0.25
const VOICE_INTENSITY: float = 0.5
const PLAYER_MAX_HEALTH_BAND: int = 2
const RESCUE_RADIUS: float = 64.0
const RESCUE_HOLD_S: float = 3.0
const RESCUE_GRANT_HEALTH_BAND: int = 1
const RESCUE_INVULN_S: float = 4.0
const RESCUE_NOISE_INTENSITY: float = 0.3

# ---- 地图模块化（§6）----
const ROOM_COUNT_MIN: int = 6
const ROOM_COUNT_MAX: int = 10
# 房间尺寸（格）：(w,h) × CELL_SIZE
const ROOM_SIZE_SMALL: Vector2i = Vector2i(6, 5)      # storage 384×320
const ROOM_SIZE_MEDIUM: Vector2i = Vector2i(8, 6)     # entry/lab/exit 512×384
const ROOM_SIZE_LARGE: Vector2i = Vector2i(10, 8)     # hall/archive 640×512
const CORRIDOR_WIDTH_CELLS: int = 2
const CORRIDOR_MIN_CELLS: int = 2
const CORRIDOR_MAX_CELLS: int = 4
const MIN_EXIT_DISTANCE_HOPS: int = 3
const LAYOUT_BRANCH_P: float = 0.45
const LAYOUT_CHAIN_P: float = 0.25
const LAYOUT_RING_P: float = 0.30
const ROOM_TYPE_WEIGHT_HALL: float = 1.4
const ROOM_TYPE_WEIGHT_LAB: float = 1.0
const ROOM_TYPE_WEIGHT_ARCHIVE: float = 1.0
const ROOM_TYPE_WEIGHT_STORAGE: float = 0.9
const ARCHIVE_COVER_MIN: int = 2
const ARCHIVE_COVER_MAX: int = 4
const EXTRACTION_ZONE_SIZE: float = 128.0
const SPAWN_POINT_COUNT: int = 4
const MAP_ITEM_MARGIN: float = 48.0
const MAP_ITEM_SAME_ROOM_MIN_DIST: float = 96.0
const MAP_ROOM_MAX_ITEMS: int = 2

# ---- 协议/剪影沿用（Sprint1 常量在 silhouette.gd；此处仅记录规范目标值备查）----
const GESTURE_HOLD_TICKS_TARGET: int = 24
const GESTURE_COOLDOWN_TICKS_TARGET: int = 15
const SEEN_SEQ_WINDOW_TARGET: int = 300
