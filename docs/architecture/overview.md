# 《异常回收局》软件架构初步设计

- 文档状态：初步设计（与 tech-selection.md 配套）
- 撰写：程基岩（技术负责人 / engineering-lead）
- 日期：2026-12-19
- 技术基线：TypeScript strict / Phaser 4 客户端 / Colyseus 0.18 权威服务器 / SQLite + Drizzle / WebSocket
- 关联文档：`docs/architecture/tech-selection.md`、`docs/protocol.md`、`docs/architecture/risks.md`、`docs/art/visual-direction.md`

---

## 1. 架构总览

### 1.1 一张图

```mermaid
flowchart LR
  subgraph Client[客户端浏览器 / Tauri 壳]
    P[表现层 Phaser 4<br/>渲染·光照遮罩·UI·音频]
    L[逻辑层 TS<br/>输入采样·客户端预测·和解·插值·表现状态]
    P <--> L
  end

  subgraph Server[服务端权威层 Node.js + Colyseus]
    N[网络会话<br/>房间·匹配·输入缓冲·重连]
    S[模拟核心<br/>固定 30Hz step·世界状态·规则调度]
    M[玩法系统<br/>移动交互·异常·AI·环境·任务撤离·经济]
    N --> S --> M
  end

  subgraph Data[数据层]
    DB[(SQLite<br/>账号/库存/成长/结算流水)]
    C[(配置与内容数据<br/>异常定义·地图模块·任务表)]
  end

  L -- 输入 / 意图 (WebSocket) --> N
  N -- 二进制增量状态 + 事件 --> L
  S <--> DB
  S <--> C
```

### 1.2 四层职责一句话

| 层 | 职责 | 绝对不做 |
|---|---|---|
| 客户端表现层 | 把状态画出来：地图、实体、光照遮罩、HUD、音效 | 不持有权威游戏状态；不自行决定拾取/结算结果 |
| 客户端逻辑层 | 采样输入、跑本地预测、和解、远端插值、事件表现 | 不判定命中/归属/奖励；不直接改库存 |
| 服务端权威层 | 唯一真相：固定步长模拟、规则裁判、关键操作、可见性裁剪 | 不做渲染、不信任客户端传来的任何状态值 |
| 数据层 | 持久化账号/成长/结算流水；提供内容配置 | 不参与每帧热路径；不做游戏判定 |

### 1.3 共享层（横切四层）

`src/shared` 是本项目最重要的目录：**协议类型、世界状态 schema、纯函数规则、确定性 step()** 都在这里，服务端与客户端 import 同一份代码。它必须保持纯净（无 DOM、无 Node API、无网络 I/O、无随机源），随机数通过注入的 seeded RNG 传入。这样：
- 客户端预测与服务端模拟跑的是**同一个 step**，预测才有意义；
- AI 智能体一次类型检查就能发现两端协议漂移；
- 所有核心规则都能进 Vitest 做确定性测试。

---

## 2. 模块划分与职责

| 模块 | 所在层 | 职责 | 关键接口/产物 |
|---|---|---|---|
| 网络会话 `net/session` | 服务端 | 房间生命周期、匹配/邀请码、输入缓冲（每客户端每 tick 一条）、重连令牌、踢人/超时 | `RaidRoom`（maxClients=4）、`defineInput()`、rejoin token |
| 移动与交互 `world/movement` | 共享 + 服务端 | 碰撞、路径与速度、朝向、拾取/放置/开门的意图校验 | `stepMovement(state, input, dt)` |
| 异常物品系统 `anomaly/` | 共享（规则）+ 服务端（裁决） | 每件异常的规则、触发条件、状态机、与环境/AI/物品的连锁反应 | `AnomalyDefinition`、`reduceAnomaly(ctx)` |
| 敌人 AI `ai/` | 服务端 | 感知（视觉/听觉/光照/噪声）、状态机、寻路、行为产物 | `perceive(world, agent)`、`updateAI()`；可调试快照 |
| 环境系统 `environment/` | 服务端 | 灯光/电力/噪声/门/地面状态、时间推进、事件发射 | `emitSignal()` → 事件队列 |
| 任务/撤离/结算 `mission/` | 服务端 | 任务目标、撤离点条件、倒计时、结算事务、幂等写入 | `settleExtraction(sessionId, extractionId)` |
| 经济成长 `economy/` | 服务端 + 数据层 | 装备、库存、资源、交易校验、持久化流水 | `applyTransaction()`（事务 + 幂等键） |
| 可见性裁剪 `net/visibility` | 服务端 | 按客户端计算可见实体集合，避免 L0 区域实体数据泄露 | Colyseus `StateView` / 每客户端视图 |
| 客户端表现 `client/render` | 客户端 | Phaser 场景、半分辨率光照遮罩、raycast 可见多边形、UI、音频 | `LightingPipeline.render()` |
| 客户端网络 `client/net` | 客户端 | 连接、预测、和解、插值缓冲、断线重连 UI | `Predict`、输入序列号 |

### 2.1 依赖方向铁律

`shared ← server / client`，**server 与 client 不得互相 import**。表现层不得直接写共享模拟状态；UI 只读客户端视图模型。任何跨层调用必须显式经过事件或接口，方便替换与测试。

---

## 3. 权威模型

### 3.1 状态归属表

| 状态 | 权威方 | 客户端行为 |
|---|---|---|
| 玩家位置/朝向/速度 | 服务端 | 本地预测 + 和解；远端插值 |
| 背包内容、装备、资源 | 服务端（DB 最终持久化） | 只读缓存；操作发意图请求 |
| 异常物品真实规则与内部状态 | 服务端（**不下发**） | 只接收可观察线索（视觉/音效/事件） |
| 异常「表面表现」（微位移、影子错误） | 服务端驱动参数，客户端渲染 | 可用本地时间插值，但触发由服务端决定 |
| 敌人位置/AI 状态/警觉度 | 服务端 | 插值渲染；警觉度只显示模糊档位 |
| 灯光开关、荧光灯闪烁节律 | 服务端 | 视觉可减弱振幅，但不可改变真实开关状态 |
| 噪声/脚步声事件 | 服务端 | 客户端播放表现；不自行生成影响 AI 的噪声 |
| 任务进度、撤离 countdown、结算结果 | 服务端 | 只读显示 |
| 相机、粒子、UI、后处理 | 客户端 | 完全本地 |

### 3.2 关键操作防作弊

| 操作 | 客户端发送 | 服务端校验 | 落库方式 |
|---|---|---|---|
| 回收异常物品 | `intent.recover { itemId, seq, tick }` | 物品存在、未回收、距离 ≤ 交互半径、视线可见、冷却/携带上限、无冲突状态 | 内存状态更新 + 事件广播 |
| 撤离 | `intent.extract { zoneId, seq }` | 玩家在撤离区内、任务条件满足、倒计时结束、队伍状态合法 | 生成唯一 `extractionId`，事务化结算 |
| 结算 | 无客户端输入 | 服务端根据回收清单/损伤/任务条件计算 | `sessionId + extractionId` 幂等键，事务写入；重连不重复发奖 |
| 交易/转移装备 | `intent.transfer { fromSlot, toPlayerId, itemId }` | 所有权、距离、双方状态、白名单槽位、频率限制 | 双方库存同事务更新 + 审计记录 |
| 移动/朝向 | `input { seq, tick, moveX, moveY, aim }` | `sanitize` clamp、按 tick 缓冲、每 tick 至多一条、速度/加速度上限、瞬移检测 | 不入 DB（瞬时状态） |

通用防线：
1. 客户端永不发送「结果值」（位置绝对值、伤害数、奖励数、物品属性）。
2. 服务端 RNG 用房间种子，异常生成/掉落不可由客户端预测后预取。
3. 意图消息做速率限制与 seq 去重；非法输入记入审计日志。
4. 服务端按房间隔离状态，任何跨房间引用都拒绝。

### 3.3 可见性即安全边界（与美术 §1.3 强相关）

美术定义的 L0/L1/L2 可见度分级**同时是三档数据授权**，不只是画面效果（已与 art-director 对齐，2026-12-19）：

| 档位 | 服务端下发内容 | 客户端能做什么 |
|---|---|---|
| L0 全黑/墙后 | **实体完全不进该客户端状态流** | 无数据，改客户端也无法透视 |
| L1 剪影/弱光 | `SilhouetteStub { id, x, y, silhouetteId, facingBand, identityMark?, band }`，只含玩家本应知道的信息 | 渲染中性深色剪影；不含异常类型/规则、AI 警觉、物品属性、血量 |
| L2 光锥核心 | 完整可观察状态（含 surface 与可观察 cue） | 渲染完整颜色/纹理/细节；仍不含异常真实规则 |

关键实现约束：
- `band` 由**服务端每 tick 计算并随实体下发**，客户端不自行推导。否则会出现「服务端判 L1 但客户端 shader 算成 L0（有数据却全黑）」或反向「该全黑却露细节」的错位。
- 客户端 shader 只负责连续光照衰减与 L1/L2 的视觉呈现边界；玩法语义以 `band` 为准。
- 画面遮罩不承担保密职责，保密由服务端裁剪完成。
- L1 剪影优先由现有精灵运行时生成（alpha 二值化 + 纯色填充），仅英雄敌人/关键异常物做少量手工覆盖；L1 不使用异常禁区色，避免线索过早暴露。
- 队友在 L1 下的身份识别不靠颜色：采用形状徽记（圆/方/三角/横杠，见美术 v0.3 §3.1），作为 `identityMark?: 1|2|3|4` 进入 stub 字段，属允许信息；配色仅作 L2 辅助识别。
- `facingBand` 仅用于剪影朝向表现，无玩法判定含义；手电光锥几何来自服务端权威光源状态。
- `silhouetteId` 是**可变的剪影资源键**（不是实体类型 ID）：服务端按可观察姿态（站立/倒地/被困）或经校验的手势意图（4–6 种预设）切换下发，L1 下可读，支撑救援发起与噤声时的手势协作；不携带类型、血量、警觉度或异常规则。姿态切换时 `identityMark` 必须继续叠加，保证队友在 L1 下仍可辨认。
- 实现细节低风险可逆：若 Colyseus `StateView` 字段级裁剪能力不足，改为 `silhouettes` / `entities` 两个集合 + `visibilityChanged` 事件切换。
- 代价：可见性计算每 tick 对 4 名玩家各做一次，需限制实体数量与空间分桶。

---

## 4. 状态同步策略

| 项目 | 策略 |
|---|---|
| 传输 | WebSocket；Colyseus room 状态用 schema 二进制增量补丁（只发变化字段） |
| 服务端频率 | 30 Hz 固定步长模拟；每 tick 广播一次状态补丁（可按网络状况合并） |
| 客户端频率 | 60 FPS 渲染；输入按 30 Hz 采样并带 seq/tick |
| 本地玩家 | 客户端预测：用 `shared.step()` 立即推进；收到权威快照后和解（回滚 + 重放未确认输入） |
| 远端玩家/敌人 | 插值：渲染时刻固定落后服务器约 100ms，在两个快照间 lerp；不预测 AI |
| 命中/交互判定 | 服务端按 shooter/交互者视角做延迟补偿（0.18 `allowRewindState`），MVP 可先用简单距离+视线判定 |
| 离散事件 | 拾取、异常触发、脚步噪声、灯灭等用事件消息（带 tick），客户端按序表现，不做状态插值 |
| 大状态 | 地图静态几何只在进房时下发一次；每 tick 只同步动态实体增量 |
| 抖动/丢包 | 客户端插值缓冲吸收抖动；输入缓冲避免丢包导致空 tick；超时重连见 protocol.md |
| 快照上限 | 房间实体数设上限（如 ≤ 200），超限通过分块/兴趣区裁剪，避免带宽失控 |

边界提醒：**预测只用于本地玩家位置/朝向**；异常规则、AI、经济、任务一律不预测（预测这些会引入不可控的不一致，且收益极低）。

---

## 5. 异常系统 × 环境 × AI × 物品：架构如何支撑连锁危机

设计目标是「系统互相作用产生连锁危机」，不能靠系统间直接互相调用（会变成 spaghetti）。采用**信号事件总线 + 数据驱动规则**：

```
环境系统 ──emit──> [SignalBus] <──emit── 异常规则
                │                    ▲
                ├──AI 感知读取───────┘
                └──物品效果修改规则参数──┘
```

- `Signal` 是统一数据结构：`{ type, origin, position, intensity, tick }`，类型如 `noise`、`lightChange`、`powerOff`、`itemMoved`、`playerPanic`、`doorState`。
- 环境系统（灯、门、电力、噪声）产生 Signal；异常规则**订阅** Signal 并可能产出新 Signal；AI 感知**消费** Signal 决定警觉/搜索；物品携带 `modifiers` 改变规则的阈值或输出。
- 所有规则定义在 `src/shared/anomaly/definitions/*.ts`，以数据描述（触发条件、效果、可见线索、冷却），新增异常**不改引擎代码**。
- 服务端每 tick 的处理顺序固定：输入 → 环境 → 异常规则 → AI → 交互/任务 → 广播。固定顺序保证确定性与可测试性。
- 连锁示例（架构上天然支持）：玩家关灯（`powerOff`）→ 异常 A 触发位移 Signal → 异常 B 响应位移改变附近灯光 → AI 感知到光变化进入搜索 → 玩家被迫转向另一区域。
- 安全要求：规则产生的伤害/奖励必须经服务端裁决；客户端只收到「可观察线索」事件，异常真实规则字段不进公共 schema。

性能约束：异常规则循环必须在实体数上限内有界；Signal 每 tick 设上限（如 64 条），防止连锁反应无限递归——用 `maxCascadeDepth` 硬限制并记录告警。

---

## 6. 渲染与视觉约束（对接 docs/art/visual-direction.md）

- 光照：一张**半分辨率**遮罩 RenderTexture，最多 4 个动态光源形状加性合成；自定义 shader 把亮度量化为 L0/L1/L2；墙后多边形由 raycasting 生成，射线数 64–128/光源，30Hz 重算、60Hz 插值朝向。
- 队友手电：位置/朝向来自服务端权威状态（远端 100ms 插值，本地用预测朝向），客户端不得自行决定他人光源。
- 荧光灯闪烁：服务端驱动真实开关状态；美术的「闪烁可关闭/减弱」只降低视觉振幅，不改变可玩性语义（防止客户端关闪烁作弊）。
- 潮湿反光：单张 tiling 高光层 + 滚动 UV + Additive/Screen 混合；不做逐 tile 叠加。
- 帧预算（16.6ms）：光照合成 ≤ 2ms、raycasting ≤ 1ms、反光/贴花 ≤ 0.5ms；降级顺序：遮罩分辨率 → 射线数 → 特效层级。
- 可访问性：亮度/对比度调节在 shader 参数层实现；色盲模式通过替换异常色与叠加形状线索实现，与服务端规则无关。

---

## 7. 建议项目目录结构

遵循 AGENTS.md「docs/ 文档、src/ 源码、tests/ 测试、assets/ 资源、design/ 设计源、production/ 冲刺与任务」：

```
Anomaly Recovery Bureau/
├─ package.json                  # npm workspaces: src/shared, src/server, src/client
├─ tsconfig.base.json            # strict
├─ .github/workflows/ci.yml      # 类型检查 + 三层测试
├─ src/
│  ├─ shared/                    # 纯 TS，客户端/服务端共用
│  │  ├─ protocol/               # 消息类型、schema、版本号
│  │  ├─ world/                  # 世界状态、step()、碰撞
│  │  ├─ anomaly/                # 异常定义与规则纯函数
│  │  ├─ economy/                # 库存/结算纯函数
│  │  └─ rng.ts                  # seeded RNG
│  ├─ server/
│  │  ├─ rooms/RaidRoom.ts       # Colyseus 房间、生命周期
│  │  ├─ net/                    # 输入缓冲、可见性裁剪、重连
│  │  ├─ systems/                # 环境、AI、任务、撤离调度
│  │  ├─ persistence/            # Drizzle schema、结算事务
│  │  └─ config/                 # 服务器环境配置
│  └─ client/
│     ├─ scenes/                 # Phaser 场景：Boot/Base/Hub/Raid/UI
│     ├─ render/                 # 光照遮罩、可见多边形、贴花
│     ├─ net/                    # 连接、预测、和解、插值
│     ├─ ui/                     # HUD、背包、设置（只读视图模型）
│     └─ audio/
├─ tests/
│  ├─ unit/                      # Vitest：规则、结算、RNG、step 确定性
│  ├─ integration/               # @colyseus/testing：房间/双客户端同步
│  └─ e2e/                       # Playwright：双浏览器实测、截图证据
├─ docs/
│  ├─ architecture/              # 本目录
│  ├─ protocol.md
│  ├─ art/ · gdd/
│  └─ engine-reference/colyseus/ # 钉版本的 llms.txt / 迁移指南
├─ assets/                       # 贴图、音频、字体、Tiled 地图
├─ design/                       # 设计源文档
└─ production/                   # 冲刺、任务、Story 与验收证据
```

---

## 8. 编码标准（按路径作用域）

- `src/shared/**`：纯函数、确定性；禁止 `Date.now()`/`Math.random()`/DOM/Node API；所有输入显式传参；必须有单元测试。
- `src/server/**`：不信任任何客户端值；意图先校验再改状态；所有写库走事务与幂等键；AI 行为可导出快照调试。
- `src/client/ui/**`：不持有游戏状态，只读视图模型；不直接发网络请求，经 client/net 接口。
- `src/client/render/**`：不得改变游戏状态；性能预算见第 6 节；特效可降级。
- 通用：禁硬编码数值（放配置）；禁 TODO 无 owner；每个 Story 附测试证据路径。

---

## 9. 测试与验收映射

| 架构关注点 | 测试方式 | 证据路径 |
|---|---|---|
| 异常规则与连锁 | Vitest 纯函数 + 固定种子快照 | `tests/unit/anomaly/...test.ts` |
| step 确定性（预测一致性前提） | 同输入序列两端 step 结果比对 | `tests/unit/world/determinism.test.ts` |
| 关键操作防作弊 | 房间集成测试：伪造越距/越权意图应被拒 | `tests/integration/intent-validation.test.ts` |
| 双客户端状态同步 | @colyseus/testing 两客户端加入/移动/断线 | `tests/integration/two-client-sync.test.ts` |
| 结算幂等 | 同一 extractionId 重复提交只结算一次 | `tests/unit/economy/idempotency.test.ts` |
| 浏览器端最终一致 | Playwright 双上下文 + 截图 | `tests/e2e/two-player.spec.ts` |
| 渲染性能 | 浏览器 Performance 采样，预算断言 | `tests/e2e/perf-lighting.spec.ts` |
