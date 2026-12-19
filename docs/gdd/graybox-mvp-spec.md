# 《异常回收局》灰盒单局规格（MVP 灰盒 · Sprint2 可玩版本）

> 版本：v0.1 ｜ 作者：文策渊（设计负责人）｜ 状态：待主理人收口（工程可直接落 `balance.gd`）
> 前置：`docs/gdd/core-systems.md`（GDD v0.1）、`docs/concept.md`、`docs/DECISIONS.md`（ADR-002）、`docs/protocol.md`、`docs/architecture/overview.md`
> 适用范围：Sprint2「进图 → 搜索 → 回收 → 撤离 → 结算」灰盒单局。数值为**灰盒起点值**，阶段④试玩调平。
> 约定：`1 m = 32 世界单位`（`UNITS_PER_METER=32`）、`1 cell = 64 单位 = 2 m`、`tick = 1/30 s`、坐标 `+X 右 / +Y 下`。`1 s = 30 ticks`。
> 凡与 GDD 的差异、需协议增量的地方均列在 §10，**不改 GDD 原文**，由主理人收口。

---

## 1. 灰盒单局目标与范围

### 1.1 一句话目标

在灰盒画质下验证 GDD §6.1 的五件事：**多人同世界 · 探索—回收—撤离闭环 · 异常改变决策 · 合作有意义 · 紧张与重复价值**。

### 1.2 单局参数

| 项 | 灰盒取值 | 说明 |
|---|---|---|
| 人数 | 1–4 | 同一房间；`MAX_PLAYERS=4`（现有） |
| 单局目标时长 | **6–9.5 分钟**（硬上限 10 分钟） | `prepare 10s` + `active` 至 `t=540s`（9:00 关窗）+ 结算 ≤11s；打得顺 6–7 分钟结束 |
| 撤离窗口 | `t=300s`（5:00）开启，持续 `240s`，`t=540s`（9:00）关闭 | 关窗即失败（见 §2.3） |
| 房间数 | 6–10 | 模块化随机拼接（§6） |
| 异常物品 | 4 类共 **5 件**：4 类各 1 件 + `targetCategory` 额外 +1 件（即 `count(c) = 1 + (c==targetCategory ? 1 : 0)`；target 为回声罐时回声罐 2 件，否则回声罐 1 件） | 4 类每类 ≥1 |
| 环境异常 | 2 种：连锁停电、回声潮 | 全局各 1 个实例 |
| 敌意实体 | 1 种 × **1 只** | 「听伥」（§5） |
| 撤离点 | 1 个（`zoneId="z1"`，位于 exit 房中心） | 4m×4m = 128×128 单位 |
| 任务 | 1 种：`m_recover2:<targetCategory>` | 带出 ≥2 件异常且其中 ≥1 件为指定类别（§2.2） |

### 1.3 In-Scope（灰盒必做）

- 进图/准备 → 探索 → 回收/放下 → 撤离 → 结算 的完整 phase 状态机（§2）。
- 移动、朝向、手电开关与电量、负重移速、携带槽/上限（§3）。
- 4 类异常物品：回声罐、噤声偶、镜苔、浮石（§4.1–4.4）。
- 2 个环境异常：连锁停电、回声潮（§4.5–4.6）。
- 1 种敌意实体「听伥」：感知/状态机/诱饵优先级/攻击/alertBand（§5）。
- 模块化地图：6–10 房间随机拼接、房间类型与固定元素、异常/敌人/停电起点分发（§6）。
- 倒地/被困/**救援**的最小闭环、团灭失败（§2.4）。
- 结算 + 1 个一次性成长钩子（§7）。
- 沿用现有契约：三档可见性 `band`（L0/L1/L2）、灯状态权威、`silhouetteId` 7 键姿态 + 6 手势、`identityMark`、跨 StateView 声音事件通道、SignalBus 上限 64 / 级联深度 8。

### 1.4 Out-of-Scope（灰盒明确不做）

- **明确不在灰盒**：忆液、共生机件、空间漂移、敌意共鸣、组合规则（synergies / conflicts 与"冲突优先"）。
- GDD §4 的完整公式系统：危险升级阶段 `Stage`（1–5 级）、边际风险 `ΔR`、撤离窗口 `W = W0 − β·Stage`（灰盒窗口固定 240s）。
- 双人运输（`transportRequirement=2`）：灰盒 4 类异常全部 1 人可拾取；"被迫合作"改由「登载协议=全员在撤离区」+ 倒地/救援 + 噤声偶失声承担（见 §10 差异项）。
- 门 / 门禁 / `toggleLight` 意图 / 关房间灯：灰盒无门（走廊为开口），房间灯只由连锁停电改变。
- 玩家间交易/转移（`transfer`）、对讲机/语音形式（D8）、装备/电池道具、背包界面、基地/成长树、图鉴/知识解锁、多撤离点、普通物资与线索物（灰盒不投放任何普通战利品，线索只来自异常 L2 `cue` 字段、声音事件与光照）。
- 玩家武器/战斗（敌意实体不可被攻击）、`pose_trapped`（空间漂移不在灰盒，仅保留契约键）、`itemMoved` / `playerPanic` / `doorState` 信号（保留类型，无产生者）。
- 服务端重连宽限的完整实现（沿用协议 30s 宽限的语义，灰盒只定义其对撤离/结算的判定，见 §2.3 边缘情况）。

### 1.5 灰盒简化原则

1. 一套数值全部集中在 `game/shared/balance.gd`（建议 `class_name ArbBalance`，纯常量、无 Node），客户端可用于**手电电量本地显示推算**（见 §3.1）。
2. 所有随机来自 `roomSeed` 或服务端注入 `ArbRng`，同种子同输入可复现。
3. 不改任何已实测通过的契约；确需增量处（如 `drop` 意图）逐条列在 §10。

---

## 2. 单局流程与状态机

### 2.1 状态机

```
prepare(10s) ──► active ──┬─► extracting(≈1s) ──► settled(10s) ──► 结束/下一局
                          │      ▲
                          └──────┘（关窗 / 全员撤离 / 全员倒地）
```

| 当前 phase | 触发条件 | 下一 phase | 服务端动作 |
|---|---|---|---|
| `prepare` | `t ≥ PREPARE_S = 10s`（tick 300） | `active` | 解锁异常/环境/AI；`mission.extractionOpen=false`；`countdown = 300 − elapsed`；玩家只允许移动/开关手电（`intents.gd` 现状：非 `active` 拒绝意图，保留） |
| `active` | 经过 `EXTRACTION_OPEN_S = 300s` | `active`（窗口开启） | `mission.extractionOpen=true`；`countdown = 240 → 0`；撤离信标应急灯 `on=true`（`kind=emergency`，红，全向，`range=128u`）；连锁停电首跳闸（§4.5） |
| `active` | `t ≥ 540s`（`EXTRACTION_OPEN_S + EXTRACTION_WINDOW_S`） | `extracting` | 关窗；所有仍在线的未撤离玩家标记 `failed`；计算结算 |
| `active` | 全部在线玩家已撤离（含 1 人房） | `extracting` | 计算结算（任务完成判定按已撤离者携带物） |
| `active` | 所有在线玩家 `healthBand == 0`（同 tick 判定） | `extracting` | 团灭：全员 `failed`；计算结算 |
| `extracting` | 经过 `SETTLE_PHASE_S = 1.0s` 且结算记录已幂等落账 | `settled` | 对每个在线会话 `rpc_id` 发 `settled{payload: SettlementSummary}`；离线会话只落账 |
| `settled` | 经过 `SETTLED_HOLD_S = 10s` | 结束 | 房间回到大厅/关闭；世界重置（新 `roomSeed` 或按主理人决定复用） |

- `mission.countdown` 语义：**距下一个任务时间节点的秒数**——`active` 且窗口未开时 = 距开启；窗口开启后 = 距关闭。客户端显示 `mm:ss`，`≤30s` 时红色/音频提示；`extractionOpen=true/false` 决定信标态。
- 撤离点位置与状态是公共信息（入口即展示任务简报；窗口未开时信标灯灭，可提前踩点但不能撤离）。
- 撤离**只能在窗口开启后进行**：提前完成也不得撤离（保留"账本"压力）；打得快就等窗开。

### 2.2 任务定义

| 字段 | 值 |
|---|---|
| `mission.id` | `"m_recover2:<targetCategory>"`，`targetCategory ∈ {echo_canister, mirror_moss, negative_mass_stone, hush_doll}`，由 `roomSeed` 均匀选 1 类 |
| 完成条件（队伍级） | 已撤离玩家**实际带出的异常物品总数 ≥ 2**，且其中 **`targetCategory` ≥ 1 件** |
| `mission.progress` | 当前在线玩家携带中、可计入"总数"的异常件数，上限 2（HUD 显示 `progress/2`；被放下/掉落即回退） |
| 任务奖励 | 完成后每名已撤离玩家 `+MISSION_BONUS = 20` |
| 失败条件 | 关窗时未撤离、全队倒地、断线超过宽限（按玩家判 failed）；任务未完成但仍撤离 → 不算失败，只是无奖励 |

- 目标类别在开局简报中告知（HUD 文本由 `mission.id` 解析；`mission.id` 字符串形状是灰盒的权宜编码，见 §10）。
- 所有 4 类异常都计入"总数 2"且都有经济价值；只有 `targetCategory` 计入指定项。

### 2.3 撤离意图与「登载协议」

- `intent.kind="extract", zoneId="z1"`，沿用 `intents.gd` 的校验链（身份 → seq 去重 → 每 tick ≤1 条 → `phase=="active"` → 在区内 → 冷却 60 ticks）。
- **新增校验（在区判定之后）**：
  1. `mission.extractionOpen == true`，否则 `invalidState`；
  2. **登载协议（灰盒强制协作闸门）**：**所有在线玩家都在撤离区内**（含倒地在区内的玩家 = 被队友抬走），且其中 ≥1 人 `healthBand > 0`；否则 `invalidState`。
  3. 单人房（在线人数 = 1）：条件 2 对其恒成立（站进区内即可撤离）。
- 通过后：服务端对**所有在线玩家**同时生成 `extractionId`（`"x_<sessionId>_<tick>_1"`），逐个 `ack{ok:true, extractionId}`、发 `extracted`；`phase → extracting`；`players` 中的撤离实体移出世界（其携带物从世界移除并进入结算）。
- 边缘情况：
  - **有玩家在区外**：任何人的 extract 都 `invalidState`（不暴露是谁/在哪；全体成员本就只能靠语音/手势协调——这是"登载协议"的合作语义）。
  - **有玩家倒地且在区外**：其不能移动 → 必须先被救起走到撤离区；这强制"先救再撤"的决策。
  - **有玩家倒地但已在区内**：算"在区内"，被抬走；倒地者不能主动发 extract，但会被别人的成功撤离一并带走。
  - **断线宽限中的玩家**：宽限期内不算"在线玩家"（不卡登载协议、不被撤离带走）；宽限超时按 failed 单独结算。重连后恢复为在线。
  - **撤离意图重复发送**：同 `seq`/同 `requestId` 重放返回缓存 ack（同一 `extractionId`），不二次结算（幂等，见 §7）。

### 2.4 倒地 / 救援

`healthBand` 语义（粗档，协议禁止精确血量）：`2=健康`、`1=受创`、`0=倒地`。

| 规则 | 灰盒取值 |
|---|---|
| 落地伤害 | 听伥命中 1 次：`healthBand −1`（2→1 或 1→0）；攻击间隔 2.5s |
| 倒地触发 | `healthBand` 变 0 → `pose_down`（服务端权威写 `silhouetteId=pose_down`） |
| 倒地时自动动作 | **掉落全部携带异常**到脚下（`carriedBy=""`，从 `carrying` 移除；物品进入"游离态"照常运行——符合 GDD §2.2 边缘 2）；手电强制 `off`；姿态写 `down`（引擎自动清空手势） |
| 倒地玩家可做 | 仍可语音（受噤声偶抑制）；不可移动、不可 `recover`/`drop`/`extract`/手势/开灯 |
| 倒地玩家不再被攻击 | 是：倒地者不产生脚步/voice 目标刺激、手电灭；听伥丢失目标后进入 `search`，给救援留窗口 |
| 救援条件 | 任一 `healthBand>0` 的玩家**持续**位于倒地者 `RESCUE_RADIUS=64u`（2m）内（不需视线） |
| 救援时长 | `RESCUE_HOLD_S = 3.0s`（90 ticks；服务端按 tick 累加） |
| 救援中断 | 救援者离开半径 / 救援者倒地 / 目标发生变化 → 进度**立即清零**（无衰减，简化） |
| 多名救援者 | 进度不叠加（只计"距该倒地者最近的一名站立玩家"是否在半径内） |
| 救起结果 | 目标 `healthBand=1`、`pose_stand`；获得 `RESCUE_INVULN_S=4.0s` 保护（此期间 `healthBand` 不会降到 1 以下）；在目标位置发 `noise`：`intensity=0.3, kind="rescue"`（`RESCUE_NOISE_INTENSITY`，救援出声，可引敌）；结算 `penalties` 不扣分 |
| 团灭 | 所有在线玩家 `healthBand==0` → 立即 `failed`，`phase → extracting` |
| 死亡惩罚（灰盒） | 取 D6 建议默认「**仅损失本局收益**」：failed 玩家本局携带物/任务奖励全部为 0，不损失跨局资产；`penalties` 只记录 `lost_cargo` 的参考价值，不扣 `total` |

**可自动化断言**：2 人房，A 在撤离区内、B 在区外 → A 发 `extract` 返回 `invalidState`；B 走进区 → A 再发返回 `ok:true` 且两人同 tick 生成 `extracted`。倒地测试：A 被命中 2 次 → `healthBand=0`、`silhouetteId=pose_down`、携带物全部掉在 A 脚下；B 在 64u 内持续 90 tick → A `healthBand=1`、`pose_stand`，并发出一条 `kind=rescue` 的 noise(0.3)。

---

## 3. 手电 / 电力 / 负重 / 携带（最小规则）

### 3.1 手电与电量

| 项 | 值 | 说明 |
|---|---|---|
| 初始电量 | `FLASHLIGHT_BATTERY_INIT = 100`（解锁后 150，见 §7.4） | 单位：电量点（≈%） |
| 开启耗电 | `FLASHLIGHT_DRAIN_PER_S = 0.4` /s（开启时） | 连续开 250s 耗尽（解锁后 375s）；关闭不耗电 |
| 开关方式 | 输入 `flags` 的 bit0 `INPUT_FLAG_TORCH`（`flags & 1`）= "期望开灯"，**状态式**而非 toggle 边沿（抗丢包） | 服务端权威：期望开且电量>0 → `on=true`；电量=0 → 强制 `on=false`；期望关 → `on=false` |
| 电量档 `batteryBand` | `3=高`（≥50）｜`2=中`（20–49.99）｜`1=低`（0.01–19.99）｜`0=空`（0） | 阈值 `FLASHLIGHT_BAND_HIGH=50`、`_MID=20` |
| 光锥射程（权威 `range`） | 高 240u（7.5m ×1.00）｜中 192u（×0.80）｜低 132u（×0.55）｜空 = 0（不可开） | `FLASHLIGHT_RANGE_BASE=240`，系数 `1.0/0.80/0.55/0` |
| 光锥角 | `FLASHLIGHT_CONE_DEG = 90°` | 不受电量影响 |
| 没电后还能看清吗 | 手电 `on=false`、`range=0`；仍有**近距 L2**（`nearRadius=60u≈1.9m`）与**朝向窄锥 L1**（`aimRange=160u`，锥 60°） | 见 `visibility.gd` 默认值：`nearRadius 60 / farRadius 240 / aimRange 160 / aimCone 60°` |
| band 变化 | 电量档影响服务端 `compute_band` 的 `flashlightRange`：中档 192u；低档 132u 已短于 `aimRange=160u` → 低档时 132–160u 只剩 L1；空档等同关灯 | 客户端不得自行推 band，只消费服务端 `band` |
| 电量显示 | **不进协议**（`FIELD_PLAYER` 只有 `flashlightOn`）；客户端用同一份 `ArbBalance` 常量按权威 `flashlightOn` 变化本地推算显示（纯表现，无玩法权威） | 见 §10 说明 |
| 倒地 | 强制 `on=false`，电量冻结 | — |
| 受伤是否影响手电 | 否（受创档仍可正常使用） | — |

- 可访问性闪烁相位永不进玩法（沿用契约）：手电/应急灯的视觉脉动由客户端 `tick + lightId` 确定性生成，不作为任何输入。
- **电量档位下的 `compute_band` 仍是服务端函数**，客户端只渲染。
- 权威光源列表 `lights`（`kind ∈ flashlight|fluorescent|emergency|fake`）每 tick 下发；`fluorescent/emergency` 覆盖区只给 **L1 剪影**（`compute_band` 现状），**L2 只来自自身近距、手电锥、队友手电共享锥（同 `compute_band` 逻辑）**。

### 3.2 房间灯 / 电力（灰盒最小）

- 每个有灯具的房间 1 盏 `fluorescent`：`coneDeg=0`（全向）、`range=192u`（6m）、`intensity=0.7`、`kind="fluorescent"`。
- 初始开关：`entry` 与 `exit` 房常亮；其余房间由 `roomSeed` 以 `LIGHT_INITIAL_ON_PROB = 0.7` 决定；`storage` 房无灯。
- 灰盒**不做**区域电力预算/电量转移；房间灯的唯一变化源是连锁停电（§4.5）。`toggleLight` 意图不实现。
- 灯 `on/off` 是服务端权威（参与 `compute_band`、听伥感知、镜苔触发）；可访问性只改视觉振幅。

### 3.3 负重与移速

```
W_raw = Σ mass_i                                  # 携带异常质量之和 [kg]
W_eff = W_raw × (0.5 if 站在任一静置浮石 64u 内 else 1.0)   # 负重系数，仅影响移速
v     = 120 × (1 − 0.35 × clamp(W_eff, 0, 10) / 10) × (1.20 if 携带浮石 else 1.0)
        （倒地 / 无法行动：v = 0）
```

| 常量 | 值 | 单位 |
|---|---|---|
| `PLAYER_SPEED`（现有） | 120 | 单位/s（=3.75 m/s） |
| `CARRY_CAP_KG` | 10.0 | kg |
| `CARRY_SLOTS` | 3 | 件 |
| `WEIGHT_SLOW_K` | 0.35 | 满负重减速比例（≤35%） |
| `FLOAT_SPEED_MULT` | 1.20 | 携带浮石乘数 |
| `FLOAT_AURA_RADIUS` | 64（2m） | 静置浮石光环半径 |
| `FLOAT_AURA_WEIGHT_MULT` | 0.5 | 光环内 `W_eff` 乘数（只作用于移速，不扩容量） |

速度速查（供试玩核对；另：带镜苔 1.5kg → 113.7、带噤声偶 2kg → 111.6、带镜苔+噤声偶 3.5kg → 105.3）：

| 情形 | W_raw (kg) | 移速 (单位/s) |
|---|---|---|
| 空手 | 0 | 120 |
| 1 回声罐 | 4 | 103.2 |
| 回声罐 + 噤声偶 | 6 | 94.8 |
| 2 回声罐 | 8 | 86.4 |
| 3 件：回声罐+回声罐+噤声偶 | 10（满载） | 78 |
| 3 件：回声罐+噤声偶+镜苔 | 7.5 | 88.5 |
| 单持浮石（浮石 mass=0） | 0 | 144 |
| 浮石 + 1 回声罐 | 4 | 123.8 |
| 站在静置浮石光环内、携带 2 回声罐（W_eff=4） | 8 | 103.2 |

### 3.4 携带、回收（recover）、放下（drop）

- **携带语义**：`recover` 成功 = 物品挂在持有者身上（`carriedBy=session`，加入 `player.carrying`），**物品始终在持有者 StateView 内（恒 L2）**（现有契约）；**不立即结算**，只在撤离时按"实际带出的物品"结算。被携带的异常**照常运行**，位置中心随持有者移动（回声罐回放点/噤声偶 5m 半径/浮石共振都以持有者位置为准；镜苔被携带时不触发，见 §4.3）。
- **回收校验**（在现有 `intents.gd` 链上追加）：物品存在且 `band≠0`（现有）→ `carriedBy==""` 或本人 → `carrying.size() < CARRY_SLOTS` → `W_raw + mass ≤ CARRY_CAP_KG` → 冷却 `RECOVER_COOLDOWN_TICKS=15`（0.5s，现有）。超槽/超重返回 `invalidState`（不新增原因码）。
- **放下 `drop`（新增意图）**：`intent.kind="drop", itemId=...`；校验：`phase==active`、物品 `carriedBy==session`；通过后 `carriedBy=""`、物品落在玩家脚下（`x,y=player 位置`）、从 `carrying` 移除、冷却 `DROP_COOLDOWN_TICKS=15`。同 `seq` 去重/每 tick ≤1 条沿用现有意图框架。任何人（含自己）可再 `recover`。
- 掉落后物品运行在所落位置；被拾取后再跟随新持有者。
- **容量检查用 `W_raw`**（浮石光环只影响移速，不影响能不能拿）。
- 物品 `mass` / `economicValue` / `signalFootprint`（`s_i`）：

| 异常（def_id） | mass (kg) | economicValue | signalFootprint `s_i` | transportRequirement |
|---|---|---|---|---|
| 回声罐 `echo_canister` | 4.0 | 10 | 3 | 1 |
| 噤声偶 `hush_doll` | 2.0 | 5 | 1 | 1 |
| 镜苔 `mirror_moss` | 1.5 | 4 | 1 | 1 |
| 浮石 `negative_mass_stone` | 0.0 | 6 | 2 | 1 |

- 最大值校验：3 槽上限下单人最多带 3 件；3 件可达的最大 `W_raw = 10kg`（回声罐 4 + 回声罐 4 + 噤声偶 2 = 满容；或回声罐×2+镜苔 9.5）；任一组合下"槽位满"与"重量到 10"都会使下一次 `recover` 返回 `invalidState`。

**可自动化断言**：携带 2 件回声罐（8kg）时 `speed=86.4`；在其 64u 内放下浮石后 `speed=103.2`；塞满 3 槽后第 4 次 `recover` 返回 `invalidState`；`drop` 后物品坐标=玩家坐标且 `carriedBy=""`。

---

## 4. 四异常 + 两环境异常 灰盒规则表

通用约定：
- 异常定义在服务端；**真实规则永不下发**，客户端只收 `band` 可见的物品 L2 字段 `surface/cue`、`noise` 声音事件（只带声学属性）、`lightChanged` 事件。
- SignalBus 每 tick 上限 64、级联深度上限 8（现有）；信号在 `modify_signal` 链（按实例 id 字典序）处理后才做 `on_signal` 记录/吸收——**回声罐记录、噤声偶吸收的都是"衰减后的最终强度"**。
- 异常被带出 `active_area` 5s（`OUT_OF_AREA_DECAY_SECONDS=5.0`）→ `active=false`，回到区域立即恢复；灰盒 `active_area` = 整张地图，此条在正常游玩中不触发（保留用于单测）。
- 每件异常的 `surface/cue`（L2 才下发，公开给能看清它的客户端）：回声罐 `surface="brass_canister"`, `cue="faint_replay"`；噤声偶 `surface="faceless_doll"`, `cue="muffled"`；镜苔 `surface="grey_moss"`, `cue="wall_reflection"`；浮石 `surface="hover_stone"`, `cue="dust_updraft"`。

### 4.1 回声罐（Echo Canister）— ADR-002 复核后的最终口径

> ADR-002 复核：①回放强度/失真 **采用+澄清**（强度×0.4；失真只改呈现，不改类型、不减 AI 响应）；②录音窗 **修改**：由"最近 10s 滚动窗"改为**保持式（latch）**——回放"最近一次录到的声音"，取消 10s 清窗；③共享冷却 **采用**；⑤（不涉及）；⑥ **采用**。

| 项 | 最终值 |
|---|---|
| 录音半径 | `ECHO_RECORD_RADIUS = 8m`（256u），以罐子位置为中心（被携带时=持有者位置） |
| 记录对象 | 经过全部修改链后、位置落在半径内的 `type ∈ {noise, voice}` 信号；只保留**最近一条**（latch），缓冲上限 64 条（仅调试保留，实际取最后一条） |
| 录音窗 | **自上次回放以来**（取消 `RECORD_WINDOW_S=10`）；不再因"距回放 >10s"而清空 |
| 回放周期 | `ECHO_REPLAY_INTERVAL = 30s`；到点时若已录到声音且**共享冷却组**空闲 → 回放最近一条并**消费清空**（置空）；若共享冷却被占 → 不回放、记录**保留**，下一 tick 再试，直到共享冷却结束 |
| 共享冷却组 | `echo_canister:replay`，`30s`；多罐并存时按实例 id 字典序第一个到期者先回放，其余顺延到后续周期（`30s` 内全局至多 1 次回放） |
| 回放强度 | `intensity = clamp(原强度 × ECHO_REPLAY_FACTOR, 0, 1)`，`ECHO_REPLAY_FACTOR = 0.4` |
| 失真 | `distortion = ECHO_DISTORTION = 0.6`；**只改呈现**：①强度打折；②声音事件的 `directionBand` 随机偏移 ±2 档（`ECHO_DIRECTION_ERROR_BANDS=2`）；③音色/字幕失真。**不改信号类型**（回放一律 `type="noise"`，`kind="replay"`，不恢复成 voice）；**不减免听伥响应**（AI 仍按真实坐标/强度听） |
| 回放位置 | 罐子自身位置（被携带时 = 持有者当前位置） |
| 产出信号 | `{type:"noise", origin:<罐实例id>, x,y, intensity=上式, kind:"replay", distortion:0.6}`（depth 0） |
| 服务端状态 | `{active, in_area, out_of_area_time, recorded_latest:{tick,intensity,kind,type}|null, replay_timer, replays}` |
| 线索 | 靠近听到几秒前的话被失真重放（`cue="faint_replay"`）；回放声走 `noise` 事件通道、带失真，**不携带异常身份** |

- 交互：回放会被噤声偶（5m 内）衰减到 10%（因为走修改链）；能被另一个回声罐记录（它只记最近一条）；回放强度 ≥0.3 时会累积回声潮 `N`；听伥按 `replay` 权重处理（§5）；跳闸声（0.7）可被录到 → 回放为 0.28 的 noise。
- 边缘情况：满强度原声回放 = 0.4（不会满强度）；原声为 voice 仍回放为 noise；被携带时录到持有者自己的脚步（0.25 → 回放 0.1，低于潮阈值/听伥阈值 0.15，基本无效）；罐子倒地掉落 → 记录保留、回放点变落点。

**可自动化断言**：t=1s 在罐 8m 内注入 `noise(1.0)` → t=30s 产出恰好 1 条 `noise(kind=replay, intensity=0.40, distortion=0.6, origin=罐id)`；t=60s 无新声 → 无回放（记录已消费）；两个罐相距 400u 时 30s 内全局仅 1 条回放，60s 内两罐各 1 条。

### 4.2 噤声偶（Hush Doll）— ADR-002 复核后的最终口径

> ADR-002 复核：③延迟窗口/强度 **采用**；⑤ voice 处理 **采用"整条 drop"** 并澄清语义；⑥ 采用。

| 项 | 最终值 |
|---|---|
| 半径 | `HUSH_RADIUS = 5m`（160u），中心 = 布偶位置（被携带时=持有者） |
| 范围语义 | **按声源位置**判定：信号 `(x,y)`（= 发声者位置）在 5m 内才被处理；不是按听者位置 |
| noise 处理 | 范围内 `noise` 的 `intensity ×= HUSH_NOISE_ATTENUATION (0.1)`；自身爆音豁免（origin==自身） |
| voice 处理 | 范围内的 `voice` **整条 drop**（不产出/不传播，范围内外谁都收不到）。语义 = "范围内的人发不出声"，不是"范围内外听不见" |
| 吸收 | 每 `HUSH_ABSORB_INTERVAL_S = 60s`：若"自上次吸收以来"有**被本偶衰减过**的 noise（待吸收队列 FIFO，上限 32）→ 取队首"吸收"并排程释放；若队列空 → 本次跳过，60s 后再试 |
| 释放延迟 | `HUSH_RELEASE_MIN_S=5 .. HUSH_RELEASE_MAX_S=15` 秒，由服务端注入 RNG 均匀取值 |
| 释放信号 | `{type:"noise", origin:<偶实例id>, x,y=偶位置, intensity=HUSH_RELEASE_INTENSITY=1.0, kind:"burst"}`；**不被自己衰减、不被自己再吸收** |
| 线索 | 无五官布偶；范围内说话发不出去（HUD 静音标记）、周围环境声被压低（`cue="muffled"`） |
| 服务端状态 | 现有 `{active, in_area, out_of_area_time, pending_sounds[], absorb_timer, release_timer, absorbed_count, released_count, absorbed_intensity, suppressed_voice, attenuated_noise}` |
| 携带时 | 持偶者本人永远在自己的 5m 内 → **持偶者不能发声**（voice 被 drop），其脚步/交互 noise 也被压到 10%；这就是"静音罩"的代价 |

- 交互：爆音强度 1.0 → 回声潮 `N += 20`、听伥按 `burst` 权重 0.85（能抢走追击，见 §5.4）、可被回声罐记录（8m 内）；被衰减的 noise 若强度 <0.3 不计入 `N`、<0.15 听伥听不到；爆音不被自身衰减（但若在另一个布偶范围内会被那个布偶衰减——灰盒只有 1 件噤声偶，直接豁免）。
- 边缘情况：倒地掉落 → 布偶留在落点继续工作；不同时存在两个释放倒计时（释放中不再吸收，Guard：`release_timer>=0` 不吸收）；`pending_sounds` 满 32 丢最旧。

**可自动化断言**：范围内 `noise(1.0)` → 产出 `intensity≈0.10`；范围内 `voice` → 信号日志无该信号且 `suppressed_voice+1`；60s 到点后有 pending → 5..15s 后（同种子同值）产出 1 条 `kind="burst", intensity=1.0`；爆音自身不被再衰减。

### 4.3 镜苔（Mirror Moss）

| 项 | 最终值 |
|---|---|
| 触发条件 | 一盏**真实的、开着的光**（`kind ∈ {flashlight, fluorescent, emergency}`，不含 `fake`）照到镜苔中心：光在射程/锥内、且光位→苔的线段不被墙挡。手电用其**当前电量档射程**（§3.1）；房间灯为全向 192u |
| 蓄能 | 连续被照 `MOSS_CHARGE_S = 0.5s`（15 ticks）→ 点亮假光源；期间混入 fake 光/断光会重置蓄能 |
| 假光源位置 | 物品生成时由地图生成器写入 `fakeAnchor`：距镜苔 ≤ `MOSS_FAKE_ANCHOR_MAX = 2m`（64u）的一个世界点（贴墙/相邻墙位，位于同一房间内、不穿墙）；被携带时**不触发**（物品位置≠苔的固定点位，视为未安装） |
| 假光源参数 | `kind="fake"`，全向（`coneDeg=0`），`range=MOSS_FAKE_LIGHT_RANGE=160u`（5m），`intensity=MOSS_FAKE_LIGHT_INTENSITY=0.6`，`on=true`；`lightId="fake_<镜苔实例id>"` 注册进权威 `lights` 列表 |
| 持续 | 保持点亮直到"照它的真实光移开/熄灭"；断光后**余辉** `MOSS_LINGER_S = 2.0s` 再熄灭（吸收网络抖动） |
| 冷却 | 熄灭后 `MOSS_COOLDOWN_S = 6.0s` 内不再被点亮 |
| 对 band | 假光源是权威光源：覆盖范围内（若无遮挡）给实体 **L1**（与荧光灯同规则，`compute_band` 的权威光分支）；**不提供 L2** |
| 对听伥 | 假光源是光刺激，基础分 **0.90**（最高；见 §5.4）：能把正在追击的实体引走（GDD："追踪光源的敌意实体优先追假光源"） |
| 对灯系数 L | 假光源**不算**"真实灯"，不触发 `L=1.3`；假光源不触发别的镜苔（防级联） |
| 产出 SignalBus | `lightChange`（假光源 on/off，`kind:"moss_fake"`，位置=fakeAnchor）；**不产生 noise**，不影响涟漪 N |
| 线索 | 墙角灰白苔状物；被手电照到时，相邻墙面出现第二道光斑/第二道影子（`cue="wall_reflection"`）；假光本身出现在 `lights` 里，客户端只能看到"多了一盏光"，不知来源 |
| 服务端状态 | `{active, in_area, out_of_area_time, lit_time, on, linger_timer, cooldown_timer, fake_light_id, fakeAnchor:{x,y}}` |
| 与停电交互 | 若仅靠房间荧光灯触发，该房停电后光源消失 → 走余辉后假光熄灭（非组合规则，只是"触发条件不满足"）；手电仍照着则继续亮 |

- 边缘情况：多盏真实光同时照 → 仍只有一个假光源（按该苔的 `fakeAnchor`）；被携带 → 强制 `on=false` 且冷却照走；镜苔在黑暗中 = 闲置；假光源没有 owner/不产生声。

**可自动化断言**：手电照苔 15 tick 后权威 `lights` 出现 `fake_<id>`（`kind=fake, range=160, intensity=0.6`，坐标=fakeAnchor）；移开手电后 60 tick 熄灭；3 秒内再照不重新点亮（冷却 6s）；用 fake 光反照另一个镜苔不触发。

### 4.4 浮石（Negative-Mass Stone）

| 项 | 最终值 |
|---|---|
| 形态 | 常态悬浮 5cm（表现）；逻辑上 is `negative_mass_stone` |
| 携带时 | 持有者移速 `× FLOAT_SPEED_MULT = 1.20`（乘在 §3.3 公式最外层）；mass=0（不占重量但仍占 1 槽） |
| 共振 | 携带状态下每 `FLOAT_RESONANCE_INTERVAL_S = 5s` 发 1 条 `noise`：`intensity = clamp(FLOAT_RESONANCE_BASE + FLOAT_RESONANCE_RAMP × n, 0, FLOAT_RESONANCE_MAX)`，`n = 0,1,2,…` 本次连续携带期间已发出的次数；`BASE=0.30`，`RAMP=0.10`，`MAX=0.80`；`kind="resonance"`；位置=持有者位置；origin=浮石实例 id |
| 共振序列 | n=0→0.30（第 5s）、n=1→0.40（10s）、n=2→0.50（15s）、n=3→0.60（20s）、n=4→0.70（25s）、n≥5→0.80（30s+） |
| 重置 | 被放下 / 掉落 / 换手 → 计时与 `n` 立即清零，5s 后从 0.30 重新开始 |
| 静置光环 | **放在地面**时：任一玩家中心在 64u（2m）内 → 其 `W_eff = W_raw × FLOAT_AURA_WEIGHT_MULT (0.5)`（只影响移速公式，不扩容量）；对光环内所有玩家生效（含放置者若站在旁边）；只有 1 块，不叠加 |
| 对听伥 | 共振是声刺激，按 `resonance` 权重（0.625×intensity，满值 0.50） |
| 对回声潮 | 共振计入 N：n=0 → +6，满 0.8 → +16（每 5s 一次，见 §4.6）——**长时间携带是回声潮的主要推手** |
| 产出 SignalBus | `noise(kind="resonance")`；放下期间无任何信号 |
| 线索 | 悬浮 + 灰尘上飘（`cue="dust_updraft"`）+ 低频共振声（每 5s，方向可听） |
| 服务端状态 | `{active, in_area, out_of_area_time, carrier, carry_timer, resonance_n}` |
| 边缘情况 | 携带者倒地 → 自动掉落，浮石变静置（光环立刻生效，可帮来救人的队友降负重——设计上有意为之）；被另一人捡起重新累计；放下后被击退/位置不算异常 |

**可自动化断言**：拾取后每 150 tick 产生 1 条 `resonance` 且强度序列 0.30/0.40/0.50…；携带 20s 后放下，下一轮计时从 0 重新开始且序列回到 0.30；放下浮石后 64u 内携带 2 罐的队友移速由 86.4 → 103.2。

### 4.5 环境异常 A：连锁停电（Cascading Blackout）

| 项 | 最终值 |
|---|---|
| 触发条件（灰盒） | **撤离信标启动即首跳闸**：`t = EXTRACTION_OPEN_S (300s)` 时，`originRoom` 跳闸（把"撤离信标高负载冲击电网"作为灰盒的"过载/短路"等价触发）**＋**调试/测试覆盖：服务端参数 `--force-blackout=<roomIndex>` 可在任意 tick 从指定房间强触发（供自动化断言，单进程只触发一次） |
| 起始房间 | `originRoom`：非 entry/非 exit 房间中，距 exit 的 BFS **跳数最大**者（并列由 roomSeed 决定） |
| 蔓延 | 沿房间邻接图 BFS，逐房间：`tripTick(k) = triggerTick + k × BLACKOUT_SPREAD_STEP = 360 ticks (12s)`，k = 距起始房的跳数；每房只跳一次 |
| 跳闸效果 | 该房所有 `fluorescent` 灯 `on=false`（权威）；产出两条 depth-0 信号：① `{type:"powerOff", origin: roomId, x,y=房间中心, intensity:1.0, kind:"trip"}`；② `{type:"noise", origin: roomId, x,y=房间中心, intensity:BLACKOUT_TRIP_NOISE_INTENSITY=0.7, kind:"trip"}`（跳闸声，可被回声罐录到、被噤声偶衰减、计入 N=+14） |
| 应急灯 | 每房灯灭后 `EMERGENCY_LIGHT_DELAY = 10s`（300 ticks）该房应急灯 `on=true`：`kind="emergency"`，红色，全向，`range=EMERGENCY_LIGHT_RANGE=128u`（4m），`intensity=EMERGENCY_LIGHT_INTENSITY=0.6`，`lightId="emergency_<roomId>"`；产出 `lightChange` 事件 |
| 应急灯性质 | 是权威光源（参与 `compute_band`：范围内 L1）；是听伥的灯刺激（基础分 0.30）；对所在房玩家算"房间有真实灯亮" → `L=1.3` |
| 恢复条件 | **灰盒不恢复**：已跳闸房间直到本局结束保持"无荧光灯 + 应急灯常亮"；唯一下一局重置。（后续迭代项：跳闸后 60s 重合闸 / 手动拉闸隔离，不在灰盒） |
| 线索 | 灯灭 + 跳闸声（声音事件，带方向/失真）+ 10s 后红色应急灯亮起（`lightChanged` → 看到光变） |
| 服务端状态 | `{triggered, originRoom, tripped:{roomId:tripTick}, emergencyOn:{roomId:tick}, trippedCount}` |
| 与其它系统 | 镜苔：靠房间灯触发的假光随灯灭关闭；手电不受影响；回声罐可录跳闸声；噤声偶可衰减跳闸声（强度 0.7→0.07，低于听伥/潮阈值）；听伥被跳闸声吸引（0.55）并被应急灯吸引（0.30）——停电把"黑暗（看不见）"与"红灯（被看见）"同时带进每个房间 |

- 边缘情况：最后一个房间的跳闸时间上限 = `300 + (最远跳数 ≤ N−1) × 12 ≤ 300 + 9×12 = 408s`（最晚在 408s 完成，早于关窗 540s）；如果 `--force-blackout` 指定 entry/exit 房 → 拒绝并告警（entry 房间灯不掉）；同一房应急灯只注册一次。
- **可自动化断言**：强制触发后，`origin` 房灯在该 tick 熄灭；跳数 k 的房在 `triggerTick + k×360` 熄灭；每房在熄灭后 300 tick 应急灯 `on`（`range=128, kind=emergency`）；每房恰有 1 条 `powerOff` 与 1 条 `noise(kind=trip, intensity=0.7)`。

### 4.6 环境异常 B：回声潮（Echo Tide）

**区域噪声累积 N（灰盒定义）**

```
每 tick（环境阶段末、信号修改链之后）：
  对每条 type ∈ {noise, voice} 且 intensity ≥ NOISE_TIDE_MIN_INTENSITY(0.3) 的最终信号：
      N += intensity × NOISE_TIDE_GAIN(20.0)
  N = clamp(N − NOISE_TIDE_DECAY_PER_S(1.0) × dt, 0, NOISE_TIDE_MAX(120.0))
```

| 项 | 最终值 |
|---|---|
| 计入阈值 | `NOISE_TIDE_MIN_INTENSITY = 0.3`（脚步 0.25、救援 0.3 恰好计入、受衰减后的声音通常不计） |
| 增益/衰减 | `NOISE_TIDE_GAIN=20`（强度/条：0.3→6、0.5→10、0.7→14、1.0→20）；`NOISE_TIDE_DECAY_PER_S=1.0`；上限 120 |
| 触发 | `N ≥ NOISE_TIDE_THRESHOLD = 100` → 进入潮（`tide.active=true`，持续 `NOISE_TIDE_DURATION_S = 30s`） |
| 潮期间 | `N` **冻结**（不增不减）；每条 `type ∈ {noise, voice}`、`intensity ≥ 0.3`、且**非潮重播**的信号：①原位强度 `× NOISE_TIDE_AMPLIFY (2.0)`（上限 1.0）后再进听伥/回声罐等消费方；②方向失真 `distortion += NOISE_TIDE_DISTORTION (0.5)`（上限 1.0）、`directionBand` 偏移 ±2 档；③**额外重播 2 次**：在原信号产生后 `+0.25s` 与 `+0.75s`（`NOISE_TIDE_REPLAY_DELAY_1_S=0.25`、`_2_S=0.75`）各推 1 条 `{type:"noise", origin:<原origin>, x,y=<重播点>, intensity=min(1, 原强度×2), kind="tide", distortion=0.5, tide_replay:true}` 到 SignalBus；**重播点** = 原位置 + 随机方向（每 tick 由注入 RNG 取）偏移 `NOISE_TIDE_REPLAY_DISPLACE = 2m`（64u），两次各自独立取方向（方向失真 = 玩家与听伥都会找错位置） |
| 重播信号豁免 | `tide_replay=true` 的信号不进 N、不再被放大、不再重播（防递归爆炸）；但仍受噤声偶衰减、被回声罐记录、被听伥按 `tide` 权重（0.60×intensity）响应 |
| 结束 | 30s 后 `tide.active=false`，`N=0`，进入 `NOISE_TIDE_COOLDOWN_S = 60s` 冷却：冷却期 `N` 恒 0（不累积）；冷却结束后恢复累积 |
| 产出 SignalBus | `noise(kind="tide")` ×2/条；不新增信号类型 |
| 线索 | 潮起时全图可感的低沉声压/失真加重（客户端按 `tide` 状态渲染，属表现）；每条声音听感变大且方向飘；`distortion` 字段随 `noise` 事件下发 |
| 服务端状态 | `{n, active, timer, cooldown, pending_replays:[{due_tick, origin, x,y, intensity}]}` |
| 与其它系统 | 爆炸性驱动源：噤声偶爆音 +20/次、回声罐回放（满 0.4 → +8）、浮石共振满 +16/5s、连锁跳闸 +14/房、喊话 +10/条。潮期间声音放大 2× → 听伥听觉半径暴涨（`R_hear` 线性于 intensity）；重播位置偏移 → 并扰乱敌我定位；重播若超过频道每 tick 64 上限按 SignalBus 截断（不保证送达，记统计） |

- 边缘情况：单条 voice(0.5)×10 次 = 100 → 触发（约 5 秒连续喊话）；噤声偶范围内的 voice 已被 drop → 不计入；潮期间新触发不可能（N 冻结）；冷却期间即使满屏声音也不触发；同一 tick 多个信号跨阈值 → 只激活一次，`pending_replays` 按 `due_tick` 稳定排序。
- **可自动化断言**：连续注入 10 条 `voice(0.5)` → `tide.active=true`；潮期间注入 1 条 `noise(0.4)` → 额外产出 2 条 `kind="tide"` 信号（`intensity=0.8`，各自距原位置 64u）；潮 900 tick 后 `active=false, N=0, cooldown=1800`；冷却内注入不触发。

### 4.7 反主导策略自检（灰盒）

| 潜在主导策略 | 灰盒反制 |
|---|---|
| 全程摸黑最稳 | 黑暗中只能靠 1.9m 近距 L2 认物/认敌，找齐 6–10 房的目标类别很慢；护送/搬运时被听伥近身才看见；撤离室与出口房常亮/应急灯下，玩家会被 9m 外的听伥"看见"（0.70 分）；关灯不能阻止脚步被听（`R_hear` 4.5m） |
| 全程静默最稳 | 任务需带出 2 件异常 → 负重 86–103 移速，被 105u/s 的听伥追上（满负重 78）；静音不等于不被近身（接触 48u）；不沟通无法做"全员在撤离区"登载协议与救援 |
| 空手速撤最稳 | 窗口 5:00 才开，9:00 关 → 干等 4 分钟；空手无收益；结算/解锁都要带物 |
| 一人带全队 | 登载协议强制全员在区；倒地掉全部携带物、必须别人救；噤声偶持偶者失声；3 槽位/10kg 上限使单人带全部 5 件不可能（需 ≥2 人接力/放下） |
| 固定职业最稳 | 无职业；分工随持有物（谁拿浮石/谁拿偶）与位置自然涌现 |
| 永远开着灯 | 手电 250s 耗尽；开灯→ 被看见 0.70 分、`R_hear`×1.3；电量低档射程掉到 132u |
| 永远不碰异常 | 异常是任务目标与唯一经济来源；浮石本身还提供移速 |
| 刷回声潮杀敌 | 潮不伤害任何人，只放大/失真声音，并让听伥追错位置——也可能把队友带沟里；有 60s 冷却与 30s 时长限制 |

---

## 5. 敌意实体「听伥」（Listen-Wight）

> 原始名字与一句话定位：**「听伥」——一个没有眼睛的拾荒者残影。它不追你，它追你弄出来的动静和光。**

| 项 | 灰盒取值 |
|---|---|
| 数量 | 每局 **1 只**（固定） |
| 碰撞半径 | `ENEMY_RADIUS = 12u`（角色体量） |
| 出生 | 距 entry 的 BFS 跳数最大的中间房间（非 entry/非 exit；并列由 roomSeed）；且满足 **距任一玩家出生点 ≥ `ENEMY_SPAWN_MIN_PLAYER_DIST=12m`（384u）**、**距撤离区中心 ≥ `ENEMY_SPAWN_MIN_EXTRACTION_DIST=8m`（256u）**；不满足则取次远房间，全部不满足则重掷 roomSeed |
| 初始态 | `idle`，从 `active` 起算 `ENEMY_ACTIVATION_DELAY_S = 20s` 不感知不移动（开局保护 10s prepare + 20s = 30s） |
| 移速 | `patrol 45` u/s（1.4 m/s）｜`investigate 80`（2.5 m/s）｜`chase 105`（3.28 m/s）｜`search 60`（1.9 m/s）；**对比玩家 120**：空手（120）能甩掉；带镜苔/噤声偶（111.6–113.7）能险胜；带 1 件回声罐（103.2）或更重（86.4–94.8）会被 105 追上；满负重 78 必被追上；**持浮石 ×1.2**（浮石+回声罐=123.8）能反甩掉 |
| 寻路 | 房间邻接图节点 + 房间/走廊内直线趋近（占位）；与玩家共用同一墙体碰撞；不会离开地图 |
| 脚步声 | 移动时每 0.5s 发 `noise(intensity=0.25, kind="step", origin=敌id)`（可听、可被回声罐录）；自己忽略自己的信号 |

### 5.1 听觉（SignalBus `noise` / `voice`）

```
可听 ⇔ dist(敌, 信号位置) ≤ R_hear
R_hear = (ENEMY_HEAR_BASE_RADIUS + ENEMY_HEAR_GAIN × intensity) × M
ENEMY_HEAR_BASE_RADIUS = 96u (3m)   ENEMY_HEAR_GAIN = 192u (6m per 1.0 intensity)
M = 1                                                    （异常源：replay/burst/resonance/trip/tide…）
M = (1 + ENEMY_F_ALPHA × F_owner / 10) × L_owner          （玩家源：step/voice/rescue/impact）
F_owner = Σ signalFootprint(携带异常) + 0.5 × W_raw        （GDD §4 的 F 的灰盒简化）
L_owner = 1.3 if 该玩家 flashlightOn else 1.0             （GDD §4 的 L 系数只在"手电开"时生效；房间灯不在听觉里算 L）
ENEMY_F_ALPHA = 0.3   ENEMY_HEAR_MIN_INTENSITY = 0.15
```

| 信号 | R_hear（M=1） | 注 |
|---|---|---|
| 脚步 0.25 | 144u（4.5m） | 玩家靠"绕 4.5m 外"可潜行 |
| 喊话 voice 0.50 | 192u（6m） | 噤声偶范围内整条被 drop → 听不到 |
| 回放 replay 0.40（满） | 173u（5.4m） | 源强 1.0 时 |
| 爆音 burst 1.00 | 288u（9m） | 噤声偶爆炸声 |
| 共振 resonance 0.30→0.80 | 154→250u（4.8→7.8m） | 越拿越吵 |
| 跳闸 trip 0.70 | 230u（7.2m） | 每房一次 |
| 潮重播 tide ≤1.0 | ≤288u | 位置已偏移 |
| 受击 impact 0.60 | 211u（6.6m） | 命中时位置=受害者 |
| 救援 rescue 0.30 | 154u（4.8m） | 救起瞬间 |
| 信号强度 < 0.15 | 听不到 | 被噤声偶压到 0.1 的 noise 听不到 |

### 5.2 视觉 / 光感（均需 Agent→目标 的墙线无遮挡）

| 刺激 | 可见条件 | 基础分 |
|---|---|---|
| 玩家可见 `player_seen` | `dist ≤ ENEMY_SIGHT_RANGE=288u（9m）` 且（该玩家手电开 **或** 该玩家所在房间有 `on` 的真实灯 fluorescent/emergency） | 0.70 |
| 玩家近身 `contact` | `dist ≤ ENEMY_CONTACT_RADIUS=48u（1.5m）` 且无遮挡（**不看光**） | 1.00 |
| 镜苔假光源 | 假光源 `on`，`dist(敌→fakeAnchor) ≤ 288u` 且无遮挡 | 0.90 |
| 真实灯具（fluorescent / emergency `on`） | `dist(敌→灯位) ≤ 288u` 且无遮挡 | 0.30 |

- 玩家手电本身 = 上述 `player_seen`；房间灯下玩家也归 `player_seen`（同一 0.70）。
- `player_seen` 的 0.70 与 fake 0.90、burst 0.85 的比较见 §5.4。
- 视觉/光感不受 F 影响（F 只进听觉的 `M`，即 GDD 的 `R = R0(1+αF/10)L`）。

### 5.3 状态机

| 状态 | 移速 | 行为 | 转入条件 | 转出 |
|---|---|---|---|---|
| `idle` | 0 | 不动不感知 | 开局 | `t ≥ active+ENEMY_ACTIVATION_DELAY_S(20s)` → `patrol` |
| `patrol` | 45 | 每 `ENEMY_PATROL_ROOM_INTERVAL_S=15s` 沿邻接图随机去相邻房间（seed 决定） | 从 idle / search 结束 / investigate 无果 | 感知到任一刺激 → `investigate`（或 `chase`，见 §5.4） |
| `investigate` | 80 | 走向"当前最高分刺激"的位置；到达 `≤48u` 或 `ENEMY_INVESTIGATE_TIMEOUT_S=10s` → `search` | 最高分为异常/噪声类刺激 | 途中出现更高分玩家可见/接触 → `chase`；新刺激刷新目标点；丢失所有刺激继续走到点 |
| `chase` | 105 | 追"最高分玩家目标"当前位置；进入 `ENEMY_ATTACK_RADIUS=40u` 且冷却好 → 攻击 | 最高分为 `contact` 或 `player_seen` | 目标倒地或失联 `ENEMY_LOSE_TARGET_S=3.0s` → `search`（最后已知位置）；分数被更高刺激反超 → `investigate`（诱饵生效） |
| `search` | 60 | 围绕最后已知位置 `ENEMY_SEARCH_RADIUS=3m`（96u）随机游走，持续 `ENEMY_SEARCH_DURATION_S=8s` | 到达 investigate 点 / chase 丢失目标 | 8s 后无发现 → `patrol`；感知到玩家 → `chase`；感知到更高刺激 → `investigate` |

- `investigate` 走到点后进入 `search` 时，`search` 中心 = 该刺激位置。
- 攻击：`ENEMY_ATTACK_INTERVAL_S = 2.5s`；命中使目标 `healthBand −1`；向受害者单独发 `threatConfirmed{directionBand}`（**唯一**可触发危险红晕的事件）；同时产 `noise(impact, 0.6)` 于受害者位置；目标变 `pose_down` 后立即不再被攻击、不再被感知，敌人在原地进入 `search`（给救援留窗）。
- 听伥不 respawn、不 splits、不互相互动（只有 1 只）。

### 5.4 诱饵优先级表

**评分**：`score = 基础分 / (1 + dist / ENEMY_ATTRACTION_FALLOFF_M)`，`ENEMY_ATTRACTION_FALLOFF_M = 4m`（128u）。每 tick 在**全部可感知**刺激中取 `score` 最大者；**同分先玩家目标、再比距离近**。

| 刺激源 | 基础分（最大时） | 对"玩家被看见 0.70"的相对值 | 效果 |
|---|---|---|---|
| 玩家近身 contact | 1.00 | 高 | 直接 chase |
| 镜苔假光源 | 0.90 | **高** | 能把正在 chase 的敌人引走（GDD 指定的"优先追假光源"） |
| 噤声偶爆音 (burst=1.0) | 0.85 × intensity → 0.85 | **高** | 能抢走追击，也能把闲逛的敌人拉过去 |
| 玩家可见 player_seen | 0.70 | —（基准） | chase |
| 回声罐回放 (replay) | 1.75 × intensity → 0.70（仅当原声 1.0） | **持平（平手玩家优先）** | 玩家开灯/被看见时抢不走；玩家安静/在暗处（脚步 0.11、喊话 0.225）时能引走 |
| 回声潮重播 (tide) | 0.60 × intensity → 0.60 | 低于 | 单独抢不走追击；盖过安静玩家，扰乱定位 |
| 连锁跳闸声 (trip=0.7) | 0.786 × 0.7 → 0.55 | 低于 | 引走闲逛/搜索中的敌人 |
| 浮石共振 (resonance) | 0.625 × intensity → 0.50 | 低于 | 同上；满强度也压过脚步 |
| 玩家脚步/喊话 | 0.45 × intensity → 0.11 / 0.225 | 低 | 只触发 `investigate`（不是 chase）；走动会把自己位置暴露给"调查点" |
| 受击声 (impact=0.6) | 0.70 × 0.6 → 0.42 | 低于 | 会招来调查（残血+喊声=更危险） |
| 救援声 (rescue=0.3) | 0.50 × 0.3 → 0.15 | 低 | 偶尔招来调查 |
| 真实灯具（荧光灯/紧急灯 on） | 0.30 | 低于 | 只在无更高刺激时把敌人吸引到房间 |
| 吵醒的潮/跳闸连续出现 | 多条分别计分，取最高 | — | 距离衰减让近者胜 |

- "调查点"= 该刺激位置；玩家源噪声导致 `investigate` 而非 `chase`（除非同时 `player_seen/contact`）。
- 当前在 `chase` 时：若最高刺激仍为玩家目标 → 继续追；若被更高分异常刺激反超 → 立即转 `investigate`（诱饵成功）；玩家目标失联 `3s` → `search`。

### 5.5 alertBand 三档映射（协议 `enemies[id].alertBand`，粗档）

| 状态 | `alertBand` | 语义（客户端只作模糊呈现） |
|---|---|---|
| `idle` / `patrol` | 0 | 未察觉 |
| `investigate` / `search` | 1 | 起疑/搜索 |
| `chase` | 2 | 已锁定追击 |

- `alertBand` 只在 L2 可见；L1 只拿到剪影（`silhouetteId="pose_stand"`），看不到警觉。客户端不得用警觉度做任何预测。

**可自动化断言**：把一只听伥置于 A 点，在距其 3m 处注入 `noise(0.25, kind=step)` → 它转 `investigate` 走向该点；到达后 `search` 8s → `patrol`；在无遮挡 5m 处有一位开手电的玩家 → 立刻 `player_seen` 0.70 → 进入 `chase` 并以 105u/s 逼近；在其 3m 处点亮一个镜苔假光源 → 下一 tick 反超（距离衰减后仍 0.90/(1+…) > 0.70/(1+…)）转 `investigate` 假光源；目标切 `pose_down` → 3s 后 `search`。

---

## 6. 地图模块化

### 6.1 房间类型表（尺寸单位：格 × 64u = 世界单位）

| 房间类型 | type key | 用途 | 尺寸（格） | 世界尺寸 | 固定元素 | 权重 | 可放异常 |
|---|---|---|---|---|---|---|---|
| 入口厅 | `entry` | 出生/安全，恰 1 间 | 8×6 | 512×384（16×12m） | 4 出生点、荧光灯常亮 | 固定 | 否 |
| 中继厅 | `hall` | 连通枢纽 | 10×8 | 640×512（20×16m） | 荧光灯 1（初始亮由 roomSeed） | 1.4 | 是 |
| 实验间 | `lab` | 异常藏匿 | 8×6 | 512×384 | 荧光灯 1 | 1.0 | 是 |
| 档案室 | `archive` | 异常藏匿 + 掩体 | 10×8 | 640×512 | 荧光灯 1、2–4 个 64×64 掩体 | 1.0 | 是 |
| 暗储间 | `storage` | 无灯黑区 | 6×5 | 384×320（12×10m） | 无灯 | 0.9 | 是 |
| 撤离室 | `exit` | 撤离点，恰 1 间 | 8×6 | 512×384 | 撤离区 128×128（4m×4m）居中、撤离信标应急灯、荧光灯常亮 | 固定 | 否 |

- 走廊：宽 `CORRIDOR_WIDTH_CELLS = 2`（128u=4m）、长 `CORRIDOR_MIN_CELLS=2 .. CORRIDOR_MAX_CELLS=4`（4–8m），**无门**（开口）。
- 房间不重叠、间隔 ≥1 格；中间房间类型按权重抽取，并保证：≥1 间 `storage`、≥1 间 `archive` 或 `lab`（不满足重抽）。
- 掩体为 64×64 的碰撞 AABB（复用现有 `colliders`），不挡"光"？——**挡**（加入墙体线段参与 LoS 与 `compute_band` 遮挡，统一用线段）。

### 6.2 拓扑与拼接规则

- 房间数 `N = 6 + rng(0..4)` → 6–10（由 `roomSeed`）。
- 拓扑类型（`roomSeed`）：**分支树 0.45 / 链式 0.25 / 环 0.30**；生成 N 个节点连通图（树 + 环余加 1 条边），保证任意两房连通。
- 入口 `node 0`；撤离房 = 距入口 BFS 跳数最大的房间（并列取 roomSeed 较小者）；要求入口↔出口跳数 ≥ `MIN_EXIT_DISTANCE_HOPS = 3`，不满足则重抽拓扑（≤20 次）。
- 在网格上生长（BFS 布局，方向由 roomSeed 定），相邻房间由走廊边到边连接；失败重试（≤20 次后直接用链式）；确定性：同 `roomSeed` 必得同图。
- **连通性断言**：生成后所有房间从 entry 可达；exit 与 entry BFS 跳数 ≥3；每个中间房间至少 1 条走廊边；`exit` 房内撤离区中心与出口房中心重合。

### 6.3 roomSeed 决定什么

| 项 | 由 `roomSeed` 决定？ | 由服务端仿真 RNG（seed 派生）逐 tick 决定？ |
|---|---|---|
| 房间数（6–10）、拓扑、邻接、尺寸、类型、掩体位置 | ✔ | — |
| 走廊朝向/长度 | ✔ | — |
| 中间房灯初始亮（`p=0.7`） | ✔ | — |
| `targetCategory` | ✔（4 选 1 均匀） | — |
| 5 件异常落点/房间、镜苔 `fakeAnchor` | ✔ | — |
| 听伥出生房间 | ✔ | — |
| 停电起始房 `originRoom` | ✔ | — |
| 噤声偶释放延迟 5..15s、潮重播方向偏移、敌 patrol 随机目标 | 初始种子 | ✔（`ArbRng` 注入，确定性可复现） |
| 玩家出生点索引 / `identityMark` | ✘（按加入顺序 1..4） | — |

### 6.4 异常分发与落点

- 数量：`count(c) = 1 + (c == targetCategory ? 1 : 0)`，四类合计 **5 件**，每类 ≥1；`targetCategory` 由 `roomSeed` 四选一（均匀）。
- 落点约束：不在 entry/exit 房；每房最多 2 件；同房两件相距 ≥ 3m（96u）；距房间边缘 ≥1.5m（48u）；镜苔必须贴墙且有有效 `fakeAnchor`（同房、≤2m）；浮石可任意（离墙 ≥1m 以便被看见）。
- 若中间房数不足以各放 1 件：允许同房（≥3m）并尽量分房；6 间房（4 个中间房）时 → 5 件必有 1 房 2 件。
- **普通物资/线索物最小集合 = 0**：灰盒不投放普通战利品、电池、医疗、独立线索物；线索只由物品 L2 `cue/surface`、`noise` 事件、`lights/lightChanged` 事件承载。此点与 GDD §6.2"最小 HUD/无图鉴"一致。

---

## 7. 结算与经济（灰盒）

### 7.1 结算触发与项

- 触发：`phase → extracting` 后对**每个会话**计算一次 `SettlementSummary`（已撤离者按携带物；failed 者按失败模板）；写账走现有 `tools/persistence/settle.py`（SQLite WAL + `UNIQUE(session_id, extraction_id)`）。
- 字段取值（灰盒）：

| 字段 | 取值 |
|---|---|
| `extractionId` | 撤离成功者 `"x_<sessionId>_<tick>_1"`；failed 者 `"x_<sessionId>_0_fail"`（服务端生成，客户端不可提交） |
| `sessionId` | 服务端会话 id |
| `missionId` | `mission.id` |
| `recovered` | 撤离成功者：每件携带异常 `{itemId, value=economicValue}`（回声罐 10 / 噤声偶 5 / 镜苔 4 / 浮石 6）；failed：`[]` |
| `penalties` | 撤离成功者：`[]`；failed：`[{reason:"lost_cargo", value=Σ 其丢失/未带出异常 economicValue}]`（**仅记录，不扣 total**） |
| `total` | 撤离成功者：`Σ recovered.value + (任务完成 ? MISSION_BONUS 20 : 0)`；failed：`0` |
| `durabilityChanges` | `[]`（灰盒无耐久/电池道具） |
| `serverTime` | 结算 tick |
| `unlocks`（**建议新增字段**，见 §10） | 本局新解锁的 `unlock_id` 数组；无则 `[]` |

- 任务完成判定（队伍级，结算时一次算清）：统计**已撤离玩家**携带物 → 总数 ≥2 且 `targetCategory` ≥1。完成 → 每名已撤离玩家 +20；未完成 → 只结算物品价值。注意 `mission.progress` 是**实时展示**（在线玩家当前携带），与"结算时已撤离者携带"在窗口关闭/倒地掉落等时刻可以不同——以结算时计算结果为准。
- 幂等：键 `(sessionId, extractionId)`；重复 `extract`（同 `seq`/requestId）返回缓存 ack 同 `extractionId`；重复 `settled`/落库返回首次 summary（`duplicate=true`, `rows=1`，现有）。
- 示例：2 人队，target=回声罐；A 带出回声罐(10)+镜苔(4)，B 带出噤声偶(5)。任务完成（总数 3≥2，目标 1≥1）→ A total=14+20=34，B total=5+20=25，账本 2 行。

### 7.2 失败结算

- 关窗仍在场 / 团灭 / 断线超宽限：`recovered=[]`、`total=0`、`penalties=[{reason:"lost_cargo", value}]`。
- 失败玩家已带物品不返还、不掉在撒离点外可捡（raid 结束世界销毁）。
- 惩罚强度取"仅损失本局收益"（D6 建议默认值；待产品负责人拍板，见 `concept.md` §8）。

### 7.3 结算界面（最小）

- 每人一屏：带出的物品清单与价值、任务奖励（有/无）、失败原因（若有）、解锁提示（有则）、`total`；不显示他人 `total`（信息分区，靠语音交流）。客户端只读渲染 `SettlementSummary`，不计算。

### 7.4 一次性成长钩子（灰盒唯一 1 个）

| 项 | 值 |
|---|---|
| `unlock_id` | `battery_pack`（"备用电池组"） |
| 解锁条件 | 任一玩家在**单局**内**成功撤离且带出 ≥2 件异常**（按 `recovered.size() ≥ 2`） |
| 效果（一次性，永久） | 该玩家后续所有对局 `FLASHLIGHT_BATTERY_INIT` 由 100 → **150**（连续开灯 250s → 375s；HUD 电量条上限随之） |
| 灰盒持久化 | 服务端进程内 `account_unlocks: {nickname → set}`，同进程跨局生效（进程重启丢失，灰盒简化）；后续接旁路 sqlite |
| 可见方式 | `settled` 的 `SettlementSummary.unlocks=["battery_pack"]`（**需协议加字段**，见 §10；若无协议增量，则静默生效、下一局初始电量体现） |
| 验证点 | 同一队连续玩第 2 局：手电总续航从 250s → 375s，第 2 局策略变化（更敢开灯探索） |

**可自动化断言**：单局带出 ≥2 件 → `settled.unlocks` 含 `battery_pack`；同一 nickname 下一局 `prepare` 时初始电量 =150；之后每局唯一一次写 ledger（幂等键不变式）。

---

## 8. 灰盒试玩验收与观察表

> 将 GDD §6.4 的 7 条落成 10 人可执行脚本。**Go/No-Go**：#1–#4 硬性通过；#5–#7 方向性。

### 8.1 被试与排期（10 人）

| 组 | 人数 | 局次安排 | 目的 |
|---|---|---|---|
| A 单人组 | 2 人 | 每人连续 3 局单人局（不同 roomSeed） | 合作基线（#4） |
| B 双人组 | 8 人（4 对） | 每对连续 2 局（同一对搭档，新 roomSeed） | 主体验、重复价值/知识驱动（#3/#5/#6/#7） |
| C 四人加测 | 复用 B 组 4 人 | 1 局 4 人 | 多人同世界稳定性与 4 人体验（#1） |

- 每局前：5 分钟操作教学（只讲移动/手电/拾取/放下/撤离/手势/救援/结算界面，**不透露任何异常规则**）；研究员不提示策略。
- 每局后：3 分钟半结构化访谈（问卷见 §8.3）。
- 全程：屏幕 + 语音录制；服务端事件日志（drop/recover/extract/gesture/down/rescue/tide/blackout/enemy chase events）；研究员按 §8.2 编码。

### 8.2 观察编码表（每局一行，事件触发）

| 编码 | 判定口径（可观察、可重复） |
|---|---|
| `DEC-DROP` 弃物 | 出现 `drop` 意图，且访谈/语音确认因异常线索/敌人逼近/腾槽；或 ≤30s 内由线索触发（视频可证） |
| `DEC-REROUTE` 改路 | 语音/轨迹显示原定目标房间/走廊在 ≤5s 内被改变（轨迹偏离 ≥1 房/走廊） |
| `DEC-LIGHT` 改灯 | 手电关/开选择改变（因怕被看见/要看清）；或为照镜苔而开灯 |
| `DEC-VOICE` 改声 | 集体停声/改用手势/抢在潮前停止喊话/贴噤声偶而行 |
| `DEC-RESCUE` 回头救 | 已推进到别处后折返倒地队友 ≥2m 并开始救援计时 |
| `DEC-DECOY` 主动布饵 | 放下回声罐/浮石或引敌到某处（放下 + 语音说明意图） |
| `DEC-COOP` 协作动作 | `gesture`、双人同区登载、语音明确分工 |
| 线索归因 | 访谈中玩家能说出"是什么线索让我改了主意"（非瞎猜，且与视频对应） |

### 8.3 问卷（Likert 5 点；≥4 记为 affirmative）

- Q1："这一局里，我至少一次犹豫过要不要继续深入/现在就走。"
- Q2："我做过至少一次'因为怕暴露/怕吵'而放弃某个行动的决定。"
- Q3："我觉得有队友在身边让我更有安全感/更有用。"（反向：我觉得一个人也能做，反向题计分）
- Q4："这一局有些时刻我真的不确定那里是什么/发生了什么。"（正向=未知感）
- Q5："我能用上一局学到的东西影响这一局的做法。"
- Q6："我还想再玩一局。"（重复价值主观项）
- Q7 开放：这局你记得的异常线索/规则是什么？你哪一步判断错了？
- Q8 单人组专问："一个人最难的是什么？"

### 8.4 七项验收的测量口径

| GDD # | 测量方式 | 通过条件 |
|---|---|---|
| 1 多人同世界 | 4 人局 ×2；服务端日志：无位置同步错误（双方/对方位置差 >32u 持续 >0.5s 记 1 次）、非预期断线 0、band 契约违例 0（L1 无 L2 字段、L0 无包） | 两组均 0 违例、0 断线、完成一局 ≥ 8 min |
| 2 闭环成立 | 10 名受试者的局次：进图→拾取≥1件→带出或失败→看到结算屏 | ≥ 8/10 人至少完成 1 整局（有结算屏） |
| 3 异常改变决策 | §8.2 `DEC-*` 任一类至少 1 条且视频+访谈可确认 | ≥70% 局次出现 ≥1 条可编码决策变更；且 ≥50% 局次能**归因到具体异常线索**（非"因为敌人"也算线索=敌声/光） |
| 4 合作有意义 | 单人 6 局（A 组） vs 双人 8 局（B 组）：任务完成且成功撤离 = 成功 | 单人成功率 ≤33%，双人成功率 ≥75%，且差值 ≥40 个百分点（Fisher 精确/卡方辅助；样本小以方向性+现场观察为准） |
| 5 紧张感 | Q1 或 Q2 affirmative | ≥70% 受试者（每人按首局主问答卷）点头；且 4 人局最后一分钟（倒数 60s）语音音量/语速上升可观察 |
| 6 重复价值 | 同队第 2 局：`roomSeed` 派生至少 3 项不同（房间数/拓扑/异常房/目标类别/停电起点/敌出生房），且出现与第 1 局不同的至少 1 条 `DEC-*`/策略 | ≥75% 的复玩队出现"不同情境 + 不同决策"；Q6 ≥50% affirmative |
| 7 知识驱动 | 第 2 局出现至少 1 次基于第 1 局的策略（访谈确认 + 可观察；例：第 1 局被噤声偶爆音坑→第 2 局远离它/先放浮石；第 1 局手电耗尽→第 2 局间歇关灯；第 1 局被回放引敌→第 2 局用回声罐反诱） | ≥50% 的复玩队/受试者出现 ≥1 例可归因的知识驱动策略 |

### 8.5 记录表模板（每局一行）

`日期｜被试ID/队伍｜人数｜roomSeed｜targetCategory｜时长｜结局(pass/fail/wipe)｜tide 次数｜blackout 首跳时间｜敌 chase 次数/最长时长｜down 次数/救起次数｜drop 次数（分因）｜DEC-* 编码（时间+简述+归因线索）｜访谈关键引语｜Q1–Q6`

---

## 9. ADR-002 逐条复核结论 + 可调常量总表

### 9.1 ADR-002 逐条复核

| # | 原占位/问题 | 结论 | 最终口径 / 数值 |
|---|---|---|---|
| 1 | 回声罐回放强度 `原×（1−0.6）=0.4`，失真是否也改类型？ | **采用并澄清** | `ECHO_REPLAY_FACTOR=0.4`；`distortion=0.6` **只改呈现**（强度 ×0.4、方向档 ±2、音色/字幕失真）；信号类型固定 `noise`、`kind="replay"`；**不减免**听伥响应（仅玩家听感失真） |
| 2 | 录最近 10s、30s 回放；若距回放 >10s 窗已空 → 不回放。设计意图？ | **修改为"保持式（latch）"** | 回放"**自上次回放以来**录到的最近一条声音"；**取消 10s 清窗**（删除 `RECORD_WINDOW_S=10`）；回放后清空记录；共享冷却挡住时记录保留到下个周期；30s 周期不变 |
| 3 | 噤声偶延迟释放 5..15s、强度 1.0（GDD 无值） | **采用** | `HUSH_RELEASE_MIN_S=5`、`HUSH_RELEASE_MAX_S=15`、`HUSH_RELEASE_INTENSITY=1.0`、`HUSH_ABSORB_INTERVAL_S=60` |
| 4 | 同类共享 30s 冷却（多罐只放一次） | **采用** | 全局组 `echo_canister:replay` 30s；多罐按实例 id 字典序轮流，每 30s 全局至多 1 条；其余顺延至下一周期 |
| 5 | 噤声偶抑制 voice = 整条 drop（范围内外都收不到）？ | **采用并澄清** | 按**声源位置**在 5m 内 → `voice` 整条 drop；语义="范围内的人发不出声"，不是"听者听不到"；noise 按声源位置 ×0.1；自身爆音豁免 |
| 6 | 脱离激活区 5s 失效、回区立即恢复（无滞回） | **采用** | `OUT_OF_AREA_DECAY_SECONDS=5.0`；回区立即恢复、`out_of_area_time` 清零；灰盒 `active_area`=整图，实际不触发 |
| 7 | 剪影手势 `GESTURE_HOLD_TICKS=8`（0.27s）、`COOLDOWN=10`（0.33s）；`identityMark`=会话序号；`seen_seqs` 会话级累积 | **修改手感值 + 采用其它** | 持握 `GESTURE_HOLD_TICKS=24`（0.8s，L1 剪影才来得及被看见）；冷却 `GESTURE_COOLDOWN_TICKS=15`（0.5s，冷却<持握→可续 gesture 保持）；`identityMark = 会话序号 1..4`（采用）；`seen_seqs` 改为**每会话滑窗保留最近 300 条**（约 10s，防无限增长；同 seq 重放仍 `rateLimited`） |
| 8 | `maxCascadeDepth=8` | **采用** | 8（与 `MAX_SIGNALS_PER_TICK=64` 一并沿用） |

> ADR-002 里 "out-of-area" 的 5s（原第 6 条）已覆盖；`roomSeed`、`UNITS_PER_METER=32` 均沿用。

### 9.2 可调常量总表（建议直接落 `game/shared/balance.gd`）

> 命名仅为建议；全部纯常量、无 Node。**新增/修改** 的项来自本规范。

**时间/全局**

| 常量 | 值 | 单位 | 备注 |
|---|---|---|---|
| `UNITS_PER_METER` | 32.0 | u/m | 现有 |
| `CELL_SIZE` | 64.0 | u | 现有地图口径 |
| `PREPARE_S` | 10.0 | s | prepare 时长 |
| `EXTRACTION_OPEN_S` | 300.0 | s | 窗口开启 |
| `EXTRACTION_WINDOW_S` | 240.0 | s | 窗口持续（至 540s） |
| `SETTLE_PHASE_S` | 1.0 | s | extracting 时长 |
| `SETTLED_HOLD_S` | 10.0 | s | settled 停留 |
| `INTERACT_RADIUS` | 64.0 | u | 现有（2m） |
| `RECOVER_COOLDOWN_TICKS` / `DROP_COOLDOWN_TICKS` | 15 / 15 | ticks | 0.5s（现有 recover） |
| `EXTRACT_COOLDOWN_TICKS` | 60 | ticks | 现有 |
| `OUT_OF_AREA_DECAY_SECONDS` | 5.0 | s | 现有 |

**任务/结算**

| 常量 | 值 | 备注 |
|---|---|---|
| `MISSION_TARGET_TOTAL` | 2 | 带出异常总件数下限 |
| `MISSION_TARGET_CATEGORY_MIN` | 1 | 指定类别件数下限 |
| `MISSION_BONUS` | 20 | 每名已撤离玩家 |
| `ANOMALY_PER_CATEGORY` | 1 | 每类基础 1 件 |
| `ANOMALY_TARGET_EXTRA` | 1 | targetCategory 额外 1 件 |
| `UNLOCK_BATTERY_PACK_ID` | "battery_pack" | 一次性解锁 id |
| `UNLOCK_BATTERY_PACK_CONDITION_COUNT` | 2 | 单局带出 ≥2 件 |

**携带/负重**

| 常量 | 值 | 单位 | 备注 |
|---|---|---|---|
| `PLAYER_SPEED` | 120.0 | u/s | 现有 |
| `PLAYER_RADIUS` | 10.0 | u | 现有 |
| `CARRY_CAP_KG` | 10.0 | kg | 容量（3 槽最大可达 10kg） |
| `CARRY_SLOTS` | 3 | 件 | 槽位 |
| `WEIGHT_SLOW_K` | 0.35 | — | 满负重减速 |
| `FLOAT_SPEED_MULT` | 1.20 | × | 携带浮石 |
| `FLOAT_AURA_RADIUS` | 64.0 | u | 静置光环半径（2m） |
| `FLOAT_AURA_WEIGHT_MULT` | 0.5 | × | 光环内 W_eff 系数 |

**手电/灯**

| 常量 | 值 | 单位 | 备注 |
|---|---|---|---|
| `FLASHLIGHT_BATTERY_INIT` | 100.0 | 点 | |
| `FLASHLIGHT_BATTERY_INIT_UNLOCKED` | 150.0 | 点 | battery_pack |
| `FLASHLIGHT_DRAIN_PER_S` | 0.4 | 点/s | 开时 |
| `FLASHLIGHT_BAND_HIGH` / `_MID` | 50.0 / 20.0 | 点 | 电量档阈值 |
| `FLASHLIGHT_RANGE_BASE` | 240.0 | u | 7.5m（`visibility.gd` 默认） |
| `FLASHLIGHT_RANGE_FACTOR_HIGH/_MID/_LOW` | 1.00 / 0.80 / 0.55 | × | 240/192/132u |
| `FLASHLIGHT_CONE_DEG` | 90.0 | ° | |
| `INPUT_FLAG_TORCH` | 1 | bit | `flags & 1` 期望开灯 |
| `NEAR_RADIUS` / `AIM_RANGE` / `AIM_CONE_DEG` / `FAR_RADIUS` | 60 / 160 / 60 / 240 | u / u / ° / u | 现有 `visibility.gd` 默认 |
| `ROOM_LIGHT_RANGE` | 192.0 | u | fluorescent 6m |
| `ROOM_LIGHT_INTENSITY` | 0.7 | 0–1 | |
| `LIGHT_INITIAL_ON_PROB` | 0.7 | 概率 | 中间房荧光灯初亮 |

**回声罐**

| 常量 | 值 | 备注 |
|---|---|---|
| `ECHO_RECORD_RADIUS` | 256.0 u（8m） | |
| `ECHO_REPLAY_INTERVAL_S` | 30.0 s | 周期 |
| `ECHO_REPLAY_FACTOR` | 0.4 | `原×0.4` |
| `ECHO_DISTORTION` | 0.6 | 呈现失真 |
| `ECHO_DIRECTION_ERROR_BANDS` | 2 | directionBand ±2 |
| `ECHO_RECORD_BUFFER_MAX` | 64 | 调试保留 |
| ~~`RECORD_WINDOW_S`~~ | 删除（=latch） | ADR-002 #2 |

**噤声偶**

| 常量 | 值 | 备注 |
|---|---|---|
| `HUSH_RADIUS` | 160.0 u（5m） | |
| `HUSH_NOISE_ATTENUATION` | 0.1 | |
| `HUSH_ABSORB_INTERVAL_S` | 60.0 s | |
| `HUSH_RELEASE_MIN_S` / `_MAX_S` | 5.0 / 15.0 s | |
| `HUSH_RELEASE_INTENSITY` | 1.0 | |
| `HUSH_PENDING_MAX` | 32 | |

**镜苔**

| 常量 | 值 | 备注 |
|---|---|---|
| `MOSS_CHARGE_S` | 0.5 s | 连续受照蓄能（15 ticks） |
| `MOSS_LINGER_S` | 2.0 s | 断光余辉 |
| `MOSS_COOLDOWN_S` | 6.0 s | 再触发冷却 |
| `MOSS_FAKE_ANCHOR_MAX` | 64.0 u（2m） | 假光源离苔上限 |
| `MOSS_FAKE_LIGHT_RANGE` | 160.0 u（5m） | |
| `MOSS_FAKE_LIGHT_INTENSITY` | 0.6 | |
| `MOSS_FAKE_LIGHT_CONE_DEG` | 0（全向） | |

**浮石**

| 常量 | 值 | 备注 |
|---|---|---|
| `FLOAT_RESONANCE_INTERVAL_S` | 5.0 s | |
| `FLOAT_RESONANCE_BASE` | 0.30 | n=0 |
| `FLOAT_RESONANCE_RAMP` | 0.10 | 每次 +0.10 |
| `FLOAT_RESONANCE_MAX` | 0.80 | 封顶 |
| （`FLOAT_SPEED_MULT`、`FLOAT_AURA_*` 见上） | | |

**连锁停电**

| 常量 | 值 | 备注 |
|---|---|---|
| `BLACKOUT_SPREAD_STEP` | 360 ticks（12 s） | 每跳 |
| `BLACKOUT_TRIP_NOISE_INTENSITY` | 0.7 | 跳闸声 noise |
| `EMERGENCY_LIGHT_DELAY` | 300 ticks（10 s） | 灯灭→应急灯 |
| `EMERGENCY_LIGHT_RANGE` | 128.0 u（4m） | |
| `EMERGENCY_LIGHT_INTENSITY` | 0.6 | |
| `BLACKOUT_TRIGGER_ON_WINDOW_OPEN` | true | 灰盒触发=窗口开启（+ 调试覆盖 `--force-blackout`） |
| `EXTRACTION_BEACON_RANGE` / `_INTENSITY` | 128.0 u / 0.6 | 撤离信标应急灯（同应急灯规格） |

**回声潮**

| 常量 | 值 | 备注 |
|---|---|---|
| `NOISE_TIDE_GAIN` | 20.0 | N/强度条 |
| `NOISE_TIDE_DECAY_PER_S` | 1.0 | N/s |
| `NOISE_TIDE_MIN_INTENSITY` | 0.3 | 计入阈值 |
| `NOISE_TIDE_THRESHOLD` | 100.0 | 触发 |
| `NOISE_TIDE_MAX` | 120.0 | 上限 |
| `NOISE_TIDE_DURATION_S` | 30.0 | |
| `NOISE_TIDE_COOLDOWN_S` | 60.0 | |
| `NOISE_TIDE_AMPLIFY` | 2.0 | |
| `NOISE_TIDE_DISTORTION` | 0.5 | |
| `NOISE_TIDE_REPLAY_COUNT` | 2 | |
| `NOISE_TIDE_REPLAY_DELAY_1_S` / `_2_S` | 0.25 / 0.75 | |
| `NOISE_TIDE_REPLAY_DISPLACE` | 64.0 u（2m） | 重播点偏移 |
| `NOISE_TIDE_DIR_ERROR_BANDS` | 2 | |

**听伥**

| 常量 | 值 | 备注 |
|---|---|---|
| `ENEMY_COUNT` | 1 | 每局固定 |
| `ENEMY_RADIUS` | 12.0 u | |
| `ENEMY_ACTIVATION_DELAY_S` | 20.0 s | active 后 |
| `ENEMY_SPEED_PATROL` / `_INVESTIGATE` / `_CHASE` / `_SEARCH` | 45 / 80 / 105 / 60 u/s | |
| `ENEMY_HEAR_BASE_RADIUS` | 96.0 u（3m） | |
| `ENEMY_HEAR_GAIN` | 192.0 u（6m/强度1.0） | |
| `ENEMY_HEAR_MIN_INTENSITY` | 0.15 | |
| `ENEMY_F_ALPHA` | 0.3 | F 系数（GDD 的 α） |
| `ENEMY_CARGO_F_PER_KG` | 0.5 | m_base 的灰盒简化 |
| `ENEMY_LIGHT_MULT` | 1.3 | L（手电开） |
| `ENEMY_SIGHT_RANGE` | 288.0 u（9m） | |
| `ENEMY_CONTACT_RADIUS` | 48.0 u（1.5m） | |
| `ENEMY_ATTACK_RADIUS` | 40.0 u（1.25m） | |
| `ENEMY_ATTACK_INTERVAL_S` | 2.5 s | |
| `ENEMY_ATTACK_NOISE_INTENSITY` | 0.6 | impact |
| `ENEMY_LOSE_TARGET_S` | 3.0 s | |
| `ENEMY_SEARCH_DURATION_S` | 8.0 s | |
| `ENEMY_SEARCH_RADIUS` | 96.0 u（3m） | |
| `ENEMY_INVESTIGATE_TIMEOUT_S` | 10.0 s | |
| `ENEMY_PATROL_ROOM_INTERVAL_S` | 15.0 s | |
| `ENEMY_ATTRACTION_FALLOFF_M` | 128.0 u（4m） | 分数分母 |
| `ENEMY_SPAWN_MIN_PLAYER_DIST` | 384.0 u（12m） | |
| `ENEMY_SPAWN_MIN_EXTRACTION_DIST` | 256.0 u（8m） | |
| `ENEMY_STEP_INTERVAL_S` / `ENEMY_STEP_NOISE_INTENSITY` | 0.5 s / 0.25 | 敌方脚步 |
| 刺激权重 `W_*` | contact 1.00；fake light 0.90；burst 0.85；player_seen 0.70；replay 1.75×I（满 0.70）；tide 0.60×I；trip 0.786×I（满 0.55）；resonance 0.625×I（满 0.50）；step/voice 0.45×I；impact 0.70×I；rescue 0.50×I；real light 0.30 | 见 §5.4 |

**玩家声音/倒地/救援**

| 常量 | 值 | 备注 |
|---|---|---|
| `STEP_INTERVAL_S` / `STEP_NOISE_INTENSITY` | 0.5 s / 0.25 | 玩家脚步（kind=step） |
| `VOICE_INTENSITY` | 0.5 | 喊话一条（触发形式待 D8；灰盒可由预设喊话注入 voice 信号） |
| `PLAYER_MAX_HEALTH_BAND` | 2 | healthBand 初始 2 |
| `RESCUE_RADIUS` | 64.0 u（2m） | |
| `RESCUE_HOLD_S` | 3.0 s | 90 ticks |
| `RESCUE_GRANT_HEALTH_BAND` | 1 | 救起后 |
| `RESCUE_INVULN_S` | 4.0 s | |
| `RESCUE_NOISE_INTENSITY` | 0.3 | 救起时 kind=rescue |

**地图**

| 常量 | 值 | 备注 |
|---|---|---|
| `ROOM_COUNT_MIN` / `_MAX` | 6 / 10 | |
| `ROOM_SMALL_CELLS` / `ROOM_MEDIUM_CELLS` / `ROOM_LARGE_CELLS` | (6,5) / (8,6) / (10,8) | storage / entry·lab·exit / hall·archive |
| `CORRIDOR_WIDTH_CELLS` | 2 | 4m |
| `CORRIDOR_MIN_CELLS` / `_MAX_CELLS` | 2 / 4 | |
| `MIN_EXIT_DISTANCE_HOPS` | 3 | |
| `LAYOUT_BRANCH_P` / `LAYOUT_CHAIN_P` / `LAYOUT_RING_P` | 0.45 / 0.25 / 0.30 | |
| `ROOM_TYPE_WEIGHT_HALL/LAB/ARCHIVE/STORAGE` | 1.4 / 1.0 / 1.0 / 0.9 | |
| `EXTRACTION_ZONE_SIZE` | 128.0 u（4m） | 128×128 |
| `SPAWN_POINTS` | 4 | entry 房 |

**剪影/协议相关（沿用或修改）**

| 常量 | 值 | 备注 |
|---|---|---|
| `GESTURE_HOLD_TICKS` | 24（改，原 8） | 0.8s |
| `GESTURE_COOLDOWN_TICKS` | 15（改，原 10） | 0.5s |
| `SEEN_SEQ_WINDOW` | 300（新） | 每会话滑动窗口条数 |
| `MAX_SIGNALS_PER_TICK` / `MAX_CASCADE_DEPTH` | 64 / 8 | 现有 |
| `NOISE_KINDS`（协议常量） | 扩为 `step,replay,burst,resonance,trip,tide,impact,rescue`（去 door/device，或保留兼容） | 见 §10 |

---

## 10. 与现有文档的差异 / 冲突清单（交主理人收口）

> 原则：本文为灰盒唯一执行口径；以下每条给出对现有文档/代码的影响。**未直接修改任何其他文件**。

### 10.1 需协议增量的点（建议 `PROTOCOL_VERSION 1 → 2`）

| # | 增量 | 原因 | 影响范围 |
|---|---|---|---|
| P1 | `INTENT_KINDS` 追加 `"drop"`（复用现有 `itemId` 字段，无新字段） | §3.4 需要放下/布置浮石/弃物（核心账本决策）；现有 5 种意图无 drop | `protocol.gd`、`protocol.md` §3.5、`schema_validate.py`、`intents.gd`（校验） |
| P2 | `NOISE_KINDS` 扩为 `step / replay / burst / resonance / trip / tide / impact / rescue`（现有 `door/device` 灰盒不使用） | §4/§5 声音事件 kind 需要被客户端/字幕区分 | `protocol.gd` 常量、`protocol.md` §3.4、schema 镜像 |
| P3 | `SettlementSummary` 增加 `unlocks: string[]`（可空数组） | §7.4 一次性成长钩子需要在结算里回传（否则只能静默生效） | `protocol.gd` `FIELD_SETTLEMENT`、`settle.py`、`protocol.md` §3.6 |
| P4 | `mission.id` 编码 `m_recover2:<targetCategory>` | 任务需告知目标类别；现有 `mission` 只有 `id/progress/extractionOpen/countdown` 四字段 | 仅语义约定，无字段增量；客户端解析展示 |
| P5 | `mission.countdown` 语义定为"距下一个任务时间节点（开窗/关窗）的秒数" | 现有字段可复用 | 客户端 HUD 解读 |
| P6 | （建议，需拍板）镜苔假光源 `kind` 对外下发为 `"fluorescent"`（服务端内部仍为 `"fake"`） | 现在 `LIGHT_KINDS` 含 `fake`，客户端能凭 `kind` 直接识别"这是假光源"，削弱欺骗性 | payload 组装映射一行；字段集合不变。**若不采纳（方案 A：如实下发 fake）需在试玩前接受该信息泄露** |

### 10.2 与 GDD / 现有实现的差异（编号 Δ1–Δ22，区别于 DECISIONS 的 D1–D9）

| # | 项 | GDD / 现状 | 本文灰盒口径 | 理由 / 后续 |
|---|---|---|---|---|
| Δ1 | 回声罐录音窗 | GDD §2.3 "记录最近 10s"；PoC `RECORD_WINDOW_S=10` | **改为 latch（自上次回放以来最近一条；取消 10s 清窗）** | 无 UI 倒计时下 10s 滚动窗会让玩家无法学习规律；latch 可学（"在罐边出声，最多 30s 后放出来"）；见 §9.1 #2 |
| Δ2 | 手势常量 | PoC `HOLD=8 / CD=10` | `24 / 15` ticks | 0.27s 的剪影在 L1 几乎看不到，0.8s 才可能被队友识别（可辨识度仍需美术截图验证） |
| Δ3 | `seen_seqs` | 会话级无限累积 | 滑窗 300 条 | 防内存无限增长（架构侧 TODO） |
| Δ4 | 连锁停电触发 | GDD §2.4 A："任一电子设备短路 / 特定异常被激活" | 灰盒：**撤离窗口开启（信标启动过载）即首跳闸** + `--force-blackout` 调试触发 | 灰盒无门禁/设备短路系统；借用任务时间节点做可测触发；正式版接多触发源 |
| Δ5 | 撤离窗口 | GDD §4.1 `W = W0 − β×Stage` 随阶段压缩 | 固定 300–540s（240s），无 Stage | 灰盒未实现危险升级阶段；后续接 Stage |
| Δ6 | 敌意感知 | GDD §4.1 `F`、`R0(1+αF/10)L` 公式 | 灰盒实现为"刺激打分 + 听觉半径 `R_hear` 内嵌 F/L 两项"的线性版；真实视觉/光刺激单独打分 | 可断言、可调；公式骨架保留（F、L 系数仍被使用） |
| Δ7 | 双人运输 | GDD §3.4 `transportRequirement=2` | 灰盒 4 类全 1 人可带；合作闸门改为**登载协议（全员在撤离区）** + 倒地/救援 + 噤声偶失声 | 双人运输需新意图/双持有者语义，超出灰盒；后续作为"被迫合作"增强 |
| Δ8 | 房间门 | GDD 多处提"门/开门/门后区域" | 灰盒**无门**（开口走廊），`doorState` 信号无产生者 | 减范围；`roomStatic.walls` 仍完整支撑视线 |
| Δ9 | `toggleLight` 意图 | `INTENT_KINDS` 有，未实现 | 灰盒不实现（房间灯只被停电改变；手电走 `flags` bit0） | 范围控制 |
| Δ10 | 语音（voice） | D8 未拍板对讲机形式 | 灰盒在 SignalBus 层定义 `voice(0.5)`；触发形式可用预设喊话/文字替代真实语音（待 D8） | 不影响异常机制验证 |
| Δ11 | 镜苔"持续到光源移开" | GDD 字面 | 加 `0.5s` 蓄能 + `2.0s` 余辉 + `6s` 冷却；假光源 `kind="fake"`（见 P6） | 可测、防抖 |
| Δ12 | 浮石"负重减半" | GDD 字面 | 实现为**移速的负重系数 `W_eff×0.5`**（不影响容量/槽位） | 与公式 §3.3 对齐 |
| Δ13 | 倒地/死亡掉落 | GDD §2.2 边缘 2 默认 | 采用："倒地 → 掉落全部携带物、游离态照常运行"；死亡（灰盒无真死，倒地即失能） | 符合 GDD 默认，且制造救援窗口 |
| Δ14 | 撤离方式 | GDD §1 ⑦"登载协议（需队伍确认）"未细 | 细化为"全员在撤离区内 + ≥1 站立"，单人房例外 | 详见 §2.3；1 人房仍可玩 |
| Δ15 | `active_area` 脱离 5s | GDD 边缘 3 | 保留常量；灰盒 active_area=整图，实际不触发 | 留单测路径 |
| Δ16 | `intents.gd` 现状 | `_extract` 只校验"在区内+冷却" | 需补：`extractionOpen`、登载协议、`phase`；`_recover` 需补槽位/重量；新增 `drop` | 工程交接（§10.3） |
| Δ17 | 灯 `kind=fake` | 契约 `LIGHT_KINDS` 含 fake | Δ见 P6 | 设计建议：对外伪装为 fluorescent |
| Δ18 | 房间灯初始态 | 未定义 | entry/exit 常亮，其他 p=0.7，storage 无灯 | 灰盒起点 |
| Δ19 | `healthBand` 语义 | 协议只定义粗档 0..2 | 定：2 健康 / 1 受创 / 0 倒地；受 1 击各降 1 档；倒地后不再受击 | 需写入 UX/协议说明 |
| Δ20 | `mission.progress` | 未定义 | = 在线玩家携带中的可计入异常件数（上限 2）；不含已掉落的 | 展示口径 |
| Δ21 | 灰盒结局"关窗即失败" | GDD"撤离窗口"未定关窗后果 | 采用硬失败（未撤离者 failed）；无宽限/无二窗 | 灰盒最简可测；后续可加终末窗口 |
| Δ22 | 敌人数量 | GDD "少量" | 固定 1 只 | 范围控制 |

### 10.3 工程交接要点（给 engineering-lead，非冲突，仅落地清单）

1. `game/shared/balance.gd` **已由工程侧建占位版**（自述"等待本文落盘后逐项对齐"）：请按 §9.2 全量对齐（值 + 命名），差异清单见 §10.5；客户端可读本表（电量为本地推算，不进协议）。
2. `intents.gd`：加 `drop`；`_recover` 增槽/重校验；`_extract` 增窗口/登载协议/`phase` 与"全队同时撤离"分支。
3. `anomaly/definitions/`：回声罐改 latch（删 `RECORD_WINDOW_S`、`recorded_latest` 单槽）；新增 `mirror_moss.gd`、`negative_mass_stone.gd`（工程已建，按本文对齐）；`hush_doll.gd` 按 §4.2 常量；新增环境 `blackout` / `echo_tide` 系统（可作 `server/systems/environment/` 或共享模块）。
4. AI：`enemy_ai` 状态机（§5）+ 刺激打分；`alertBand` 映射；敌脚步 `noise` 注入。
5. 地图生成：`roomgen`（§6）；`roomStatic` 墙体线段 = 房间轮廓 + 掩体 + 走廊；`lights` 初始状态；`anomaly` 落点；`fakeAnchor`。
6. `silhouette.gd`：`GESTURE_HOLD_TICKS=24`、`GESTURE_COOLDOWN_TICKS=15`、`seen_seqs` 滑窗 300。
7. 结算：`settle.py`/`SettlementSummary` 按 §7；幂等键不变。
8. 调试参数：`--force-blackout=<roomIndex>`、`--room-seed=<n>`（自动化断言用）。

### 10.4 待产品负责人 / 主理人拍板项

1. **P6 假光源 `kind` 是否对外伪装为 `fluorescent`**（推荐伪装）。
2. **P3 `SettlementSummary.unlocks` 字段**是否本轮加（否则解锁静默生效）。
3. **DECISIONS D6 / §2.4 死亡惩罚**确认取"仅损失本局收益"（对应 D6 建议默认）。
4. **灰盒触发用"撤离窗口开启=首跳闸"**是否接受（若要求"设备短路"实体交互，需要新增可交互物与意图，超出灰盒）。
5. **D8 语音形式**：灰盒用预设喊话/文字产生 voice 信号是否可接受。

### 10.5 与工程已落盘占位实现的差异（Sprint2 并行施工中；以本文为对齐目标）

> 工程侧本 Sprint 已先行落盘 `game/shared/balance.gd`（注释明示"数值为占位，等待 `graybox-mvp-spec.md` 落盘后逐项对齐"）、`mapgen.gd`、`mission_flow.gd`、`enemy_ai.gd`、`env_anomalies.gd`、`raid_sim.gd` 与 `definitions/{mirror_moss,negative_mass_stone}.gd`。下表为**已识别的占位差异**（只列关键项；对齐后以上文各节为准），供主理人派单。

| 项 | 工程占位（现） | 本文口径（对齐目标） |
|---|---|---|
| 物品 id / 普通物资 | `negative_mass_stone`（**已与本文对齐**）；另有 `supply` 普通物资（`SUPPLY_COUNT=2`） | 4 类异常；**无普通物资**（§6.4）→ 删 `supply` 或显式标 out-of-scope |
| 携带 / 负重 | `CARRY_SLOTS=6`；`FREE_CARRY_MASS=5` + `CARRY_SLOW_PER_KG=0.05` 线性，`MIN_SPEED_MULT=0.4` | `CARRY_SLOTS=3`、`CARRY_CAP_KG=10`、`WEIGHT_SLOW_K=0.35`（公式 §3.3），无免惩罚段 |
| 手电 | `FLASHLIGHT_DRAIN_PER_S=5.0`（20s 耗尽），无电量档、无档位射程 | `0.4/s`（250s）+ 4 档（100/50/20/0）+ 射程系数 1.0/0.80/0.55/0（§3.1） |
| 脚步/噪声 | 玩家步噪 `interval 0.4s`；`NOISE_INTERACT_INTENSITY=0.6`、`NOISE_DROP_INTENSITY=0.4`；无 `kind` 体系 | 步噪 `0.5s / 0.25 / kind=step`（玩家与敌同规）；drop 不发声；交互声灰盒不定义（若保留 0.4/0.6 会进 N 与引敌，需删或压到 <0.3 / 明确保留） |
| 地图 | `MAP_CELL=320` 统一房间；kinds `corridor/storage/lab`；门洞宽 80；`EXTRACTION_ZONE 160×160` | 6 类房型 + 3 档尺寸（384×320 / 512×384 / 640×512）+ 走廊 2 格宽×2–4 格长；撤离区 128×128（§6.1）；"无门扇开口"两边一致（可保留其网格生长/连通骨架） |
| 任务 / 撤离 | 目标=`mapgen` 标 `is_target` 的**具体物品**（`MISSION_TARGET_KINDS` 固定两类）；**进度达目标数即开窗**；`EXTRACTION_WINDOW_S=45s`；**每人各自 extract**（无全员在区）；无 `prepare` 阶段；`mission_id="m_graybox_<seed>"` | 随机 `targetCategory` + 总数 ≥2 含 target ≥1；**固定 300s 开窗 / 540s 关窗**；**登载协议=全员在区**；`prepare 10s`；`mission.id="m_recover2:<target>"`（§2）——**玩法核心差异，必须对齐** |
| 阶段 / 失败 | `mission_flow`：`active/success/failed` + 原因 `windowExpired/teamDowned/incompleteExtraction` | 协议 4 phase（`prepare/active/extracting/settled`）；失败=`关窗未撤离/团灭/断线超时`（§2.1） |
| 敌人 AI | 无 `idle`（`patrol` 起）；速度 `55/75/100/60`；听觉 `intensity×640`（无 base/无 F/L）；光视距 420；近距视察 140；接触 18；假光优先 ×2；搜索 10s；出生距离 400/300；`ENEMY_RADIUS=10` | `idle 20s`→`patrol`；速度 `45/80/105/60`；`R_hear=(96+192×I)×M`（含 F/L）；视距 288；近距 48；接触 1.5m；假光 0.90 分制；`search 8s`；出生 384/256；半径 12（§5） |
| 连锁停电 | `BLACKOUT_SPREAD_INTERVAL_S=1.5`、`BLACKOUT_RESTORE_S=25`、应急范围 180、跳闸声 0.5；接口 `trigger_blackout(room_id)` | 每步 12s、**不恢复**、应急 128u/0.6、跳闸 noise 0.7 + `powerOff`；触发=窗口开启或 `--force-blackout`（§4.5）。接口可复用 |
| 回声潮 | 阈值 2.0、衰减 0.2/s、冷却 20s、放大 1.5、重播强度 ×1.0、无重播位移、无 `kind=tide` 豁免 | 阈值 100、衰减 1.0/s、冷却 60s、放大 2.0、重播 ×2 条 ×2m 位移、`kind=tide` + `tide_replay` 豁免（§4.6） |
| 镜苔 / 浮石 | `MIRROR_FAKE_*`（无蓄能/余辉/冷却）；`NEG_MASS_*`（共振 base 0.15 / step 0.15 / max 0.8） | `MOSS_*`（蓄能 0.5s / 余辉 2s / 冷却 6s / 假光 160u·0.6）；`FLOAT_*`（0.30 / +0.10 / 0.80）（§4.3/§4.4） |
| 常量命名 | 工程命名：`NEG_MASS_*`、`ECHO_TIDE_*`、`MIRROR_FAKE_*`、`REVIVE_RADIUS`、`FLASHLIGHT_BATTERY_MAX`、`MAP_MIN_ROOMS`… | 本文 §9.2 命名（`FLOAT_*`、`NOISE_TIDE_*`、`MOSS_FAKE_*`、`RESCUE_RADIUS`、`FLASHLIGHT_BATTERY_INIT`、`ROOM_COUNT_MIN`…）。**二选一**：按本文改名，或工程保留旧名做别名映射；**值一律以本文为准** |

> 处置建议：主理人派单给 engineering-lead 按本表对齐（值优先、命名次之；接口/骨架可保留）。若工程侧某占位经实测有更好依据，**回写本文 §9.2 并在试玩记录中注明**，不在 `balance.gd` 里私下留两套值。

---

*（本文所有数值为灰盒起点；任何改动改 `balance.gd` 与本文 §9.2，两处同步。阶段④试玩后按 §8 数据调平。）*
