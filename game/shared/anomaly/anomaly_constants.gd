# anomaly_constants.gd
# 职责：异常规则引擎与定义的共享常量（单位换算、级联/信号上限、脱离区域衰减）。
# 依赖：无。纯常量，无 Node/Time/随机/网络。
# 纯函数：是。
# 单测：tests/integration/anomaly_poc.gd 间接覆盖（断言使用同一常量）。
# 数值说明：全部为 PoC 占位值，待预制作阶段用试玩数据调平（docs/gdd/core-systems.md §2.3）。

extends RefCounted

# 1 米 = 32 世界单位（占位，待与地图 tileset / roomStatic.cellSize 对齐）。
const UNITS_PER_METER: float = 32.0

# PoC 起点：单 tick 最多 64 条信号（docs/architecture/overview.md §5）。
const MAX_SIGNALS_PER_TICK: int = 64

# PoC 起点 8；docs/architecture/overview.md §5 写 maxCascadeDepth 起点 64。
# 两者不一致已在 Handoff 中标注，正式值由产品/技术对齐后写入 overview。
const MAX_CASCADE_DEPTH: int = 8

# GDD §2.2 边缘情况：异常被带出任务区域后默认衰减，出区域 5s 后停止触发。
const OUT_OF_AREA_DECAY_SECONDS: float = 5.0

# 单实例记录缓冲上限（防止长时间运行无限增长；不是玩法数值）。
const MAX_RECORDED_SIGNALS: int = 64
const MAX_PENDING_SOUNDS: int = 32
