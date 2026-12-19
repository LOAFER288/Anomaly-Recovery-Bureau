# 《异常回收局》多人通信协议初步设计

- 文档状态：初步设计（落地前须按仓库内 Colyseus 0.18 `llms.txt` / 迁移指南核对精确 API）
- 撰写：程基岩（技术负责人 / engineering-lead）
- 日期：2026-12-19
- 技术基线：Colyseus 0.18 / WebSocket / 30 Hz 固定步长 / schema 二进制增量状态
- 关联：`docs/architecture/overview.md`、`docs/architecture/tech-selection.md`

> 本文中的消息结构是**协议意图**，不是最终代码签名。凡涉及 0.18 新增 API（`room.input()`、`Predict`、`setFixedTimestep()`、`allowRewindState()`、重连令牌）的精确名称与时序，实现前必须核对官方文档并在 `docs/engine-reference/colyseus/` 留档。

---

## 1. 传输与连接

- 传输层：WebSocket（TCP），单一端点，例如 `wss://<host>/colyseus`；服务端默认端口 2567，本地开发 `ws://localhost:2567`。
- 服务器权威：客户端只发**输入**与**意图**，所有结果由服务端计算后通过状态/事件下发。
- 版本：连接握手携带 `protocolVersion`，不匹配时服务端拒绝并返回当前版本，避免旧客户端污染房间状态。

### 1.1 连接 / 房间 / 会话流程

```
1. 客户端 → GET /health                       # 服务可用性/版本探针
2. 客户端 → client.joinOrCreate("raid", opts) # opts: missionId / roomCode / teamSize
3. 服务端 → 校验版本、昵称、房间容量(≤4)、邀请码
4. 服务端 → 分配 sessionId + rejoinToken，房间满员或房主开始后进入准备倒计时
5. 服务端 → 首包完整状态（地图几何、实体初始状态、房间种子、tickRate、服务器时间）
6. 循环：客户端每 tick 发 input；服务端每 tick 广播状态增量 + 事件
7. 撤离/失败 → 服务端结算 → 返回大厅房间状态 → 客户端展示结算
8. 断线 → 进入宽限期（见 §4）；超时 → 服务端清理玩家实体
```

房间分类：
- `hub`（基地/大厅）：低频状态，承载装备、任务选择、组队。
- `raid`（异常区域）：30 Hz 高频模拟，1–4 人，核心同步场景。
- 房间生命周期由 `onCreate/onJoin/onLeave/onDispose` 管理，空房间自动回收。

---

## 2. 消息分类

| 类别 | 方向 | 频率 | 内容 | 可靠性 |
|---|---|---|---|---|
| 输入 Input | C → S | 30 Hz（每 tick 至多一条） | 移动轴、朝向、动作按键、seq/tick | 有序；客户端缓冲重发窗口 |
| 意图 RPC | C → S → C | 事件驱动 | 回收、撤离、转移装备、开门、开关灯 | 可靠；带请求 ID，服务端回执 |
| 状态 State | S → C | 30 Hz 增量 | schema 二进制补丁（只发变化字段） | 可靠有序 |
| 事件 Event | S → C | 事件驱动 | 脚步噪声、异常触发、灯灭、提示、结算摘要 | 可靠；带 tick 与事件 ID |
| 控制 Control | 双向 | 低频 | 心跳、RTT 探测、重连、版本协商 | 可靠 |

原则：**状态描述「世界现在是什么样」，事件描述「刚刚发生了什么」**。事件不用于承载持续状态（如位置），状态不用于承载一次性通知（如「灯灭了」）。

---

## 3. 关键消息格式示意

> 字段名是协议契约；传输实现由 Colyseus schema 生成二进制补丁，下面用 JSON 表达语义。

### 3.1 输入（客户端 → 服务端）

```ts
type InputMessage = {
  t: "input";
  seq: number;        // 客户端单调递增序号，用于去重与和解
  tick: number;       // 预计对应的服务端 tick（由服务器时钟估算）
  moveX: number;      // [-1, 1]，服务端 clamp
  moveY: number;      // [-1, 1]，服务端 clamp
  aimX: number;       // 朝向向量（手电方向）
  aimY: number;
  flags: number;      // 位掩码：交互/奔跑/蹲伏等，只放「动作意图」
};
```

服务端用 `defineInput()` 声明该结构，并在 `sanitize` 中 clamp 各数值、丢弃超缓冲/重复 seq 的输入；固定步长循环每 tick 取一条。

### 3.2 状态（服务端 → 客户端）

```ts
// 只列公共可见字段；异常的「真实规则/内部状态」绝不进公共 schema
type RoomState = {
  tick: number;
  serverNow: number;
  phase: "prepare" | "active" | "extracting" | "settled";
  players: Map<sessionId, {
    x: number; y: number; angle: number;
    speed: number;
    healthBand: 0 | 1 | 2;      // 模糊三档，不给精确数值
    flashlightOn: boolean;      // 服务端权威，队友光源也用它
    carrying: number;           // 负重档位，不列具体物品
  }>;
  enemies: Map<id, { x: number; y: number; alertBand: 0 | 1 | 2 }>;
  items:  Map<id, { x: number; y: number; surface: number }>; // 表面表现参数
  lights: Map<id, { on: boolean; intensity: number }>;
  mission: { id: string; progress: number; extractionOpen: boolean; countdown: number };
};

// 弱光/光锥边缘实体的低细节版本，只含「玩家本应知道」的信息
type SilhouetteStub = {
  id: string; x: number; y: number;
  silhouetteId: string;     // 剪影资源键（不是实体类型 ID）；同一实体可随姿态/手势切换
  facingBand: 0|1|2|3|4|5|6|7;  // 仅供剪影朝向表现，无其他玩法含义
  identityMark?: 1|2|3|4;   // 队友的形状徽记（圆/方/三角/横杠），L1 下可读，属允许信息
  band: 1;
};
```

可见性裁剪（三档数据授权，见 overview.md §3.3）：
- `band=0` / 墙后：**实体完全不下发**，不是下发后隐藏。
- `band=1`：只下发 `SilhouetteStub`，不含异常类型/规则、AI 警觉、物品属性、血量。
- `band=2`：下发完整实体状态，含可观察线索；仍不含异常真实规则。
- `band` 由服务端每 tick 判定并下发，客户端不得自行推导，避免与服务端可见性判定错位。
- `facingBand` 只表达剪影朝向（8 档），不承担任何玩法判定；手电光锥的精确几何来自服务端权威的光源/朝向状态，因为光锥本身是玩家可观察的信息。
- `silhouetteId` 契约：它是**剪影资源键**，不是实体类型 ID。同一实体可在不同时刻下发不同的值，用来表达可观察的姿态/手势（例如站立 / 倒地 / 被困，以及停 / 跟我走 / 危险 / 我没事 / 需救援 / 照这边）。服务端根据自身权威状态（倒地、被困）或经校验的玩家意图（手势，带冷却与状态合法性）计算并下发；只表达玩家本应能观察到的信息，不携带类型、血量、警觉度或异常规则。
- 必须保持正交：任何姿态/手势下 `identityMark` 都要叠加渲染，确保 L1 下队友仍可辨认；姿态切换用增量补丁即可，资源键宜短且稳定（建议注册表式短字符串），并纳入协议版本号。
- 若 `StateView` 字段级裁剪能力不足，改用 `silhouettes` / `entities` 两个集合 + `visibilityChanged { id, from, to, tick }` 事件切换；此为低风险可逆实现选择。

### 3.3 事件（服务端 → 客户端）

```ts
type GameEvent =
  | { t: "noise"; id: number; tick: number; origin: [number, number]; intensity: number; kind: "step"|"door"|"device" }
  | { t: "anomalyCue"; id: number; tick: number; itemId: string; cue: "drift"|"shadowLag"|"flicker"; intensity: number }
  | { t: "lightChanged"; id: number; tick: number; lightId: string; on: boolean; intensity: number }
  | { t: "visibilityChanged"; id: number; tick: number; entityId: string; from: 0|1|2; to: 0|1|2 }
  | { t: "recovered"; id: number; tick: number; itemId: string; by: sessionId }
  | { t: "extracted"; id: number; tick: number; by: sessionId; extractionId: string }
  | { t: "settled"; id: number; payload: SettlementSummary }
  | { t: "notice"; id: number; text: string; level: "info"|"warn"|"danger" };
```

`anomalyCue` 只描述**可观察线索**，不暴露异常类型或规则；线索强度由服务端决定。

### 3.4 意图 RPC（客户端 → 服务端 → 回执）

```ts
type Intent =
  | { t: "intent"; id: number; kind: "recover";   itemId: string; seq: number }
  | { t: "intent"; id: number; kind: "extract";   zoneId: string; seq: number }
  | { t: "intent"; id: number; kind: "transfer";  itemId: string; to: sessionId; seq: number }
  | { t: "intent"; id: number; kind: "toggleLight"; lightId: string; seq: number };

type IntentAck =
  | { t: "ack"; id: number; ok: true; tick: number }
  | { t: "ack"; id: number; ok: false; reason: "outOfRange"|"cooldown"|"notOwner"|"invalidState"|"rateLimited"; tick: number };
```

服务端对意图做：存在性 → 所有权 → 距离/视线 → 状态机 → 冷却/速率 → 幂等（按 `id`/`seq`）校验。失败回执只给原因码，不泄露隐藏状态。

### 3.5 结算

```ts
type SettlementSummary = {
  extractionId: string;      // 服务端生成，幂等键的一部分
  missionId: string;
  recovered: { itemId: string; value: number }[];
  penalties: { reason: string; value: number }[];
  total: number;
  durabilityChanges: { itemId: string; delta: number }[];
  serverTime: number;
};
```

结算由服务端单次事务写入 DB；同一 `sessionId + extractionId` 重复提交不会产生第二条流水。

---

## 4. 断线重连思路

> 以下为**设计意图**；0.18 的精确 API（`rejoin token` / `allowReconnection` / `onLeave` 语义）落地前须核对官方文档。

1. 加入房间时服务端签发 `rejoinToken`，与 `sessionId` 绑定，暂存于客户端内存（MVP 不做跨设备恢复）。
2. 连接断开后，房间保留该玩家实体与库存快照一段宽限期（建议 30 秒），实体进入「失联」状态而非立即删除；AI/异常对该状态有明确定义（例如不再成为目标）。
3. 客户端用 `rejoinToken` 请求重连；服务端校验令牌有效、房间仍存在、未超时，则恢复同一 `sessionId` 与实体。
4. 重连后服务端发送**全量状态快照**（不是增量），客户端清空插值缓冲与输入缓冲，按新 tick 重新同步；期间 UI 显示「重连中」并冻结关键操作发送。
5. 宽限期内未重连：服务端把玩家标记为撤离失败，结算写入 DB 并清理实体；令牌失效。
6. 幂等保护：所有关键意图带 `id`/`seq`，重连后服务端按已处理集合去重；结算按 `extractionId` 去重。
7. 严禁在 URL 或日志中明文持久化令牌；令牌单次使用、短时效。

---

## 5. 延迟与同步质量策略

### 5.1 客户端预测（Client Prediction）

- 适用范围：**本地玩家的移动/朝向**（以及可安全乐观表现的拾取动画）。
- 做法：客户端用与服务端相同的 `shared.step()` 立即推进本地实体；每个输入带 seq，保存到 pending 队列直到服务端确认。
- 不适用：异常规则、AI、经济、任务、他人状态。对这些做预测会产生不可控分歧且收益低。

### 5.2 服务器和解（Reconciliation）

- 收到权威状态后，回滚本地实体到该 tick 的状态，重放所有尚未被服务端处理的 pending 输入。
- 若本地与权威位置差异小于阈值（如 0.05 世界单位），平滑吸收；超过阈值则硬校正（避免「橡皮筋」持续拉扯）。
- 0.18 的 `Predict` / `room.input()` 提供框架级和解循环，我们只提供确定性 `step()`；阈值与平滑参数放在配置里。

### 5.3 插值（Interpolation）

- 适用范围：**远端玩家、敌人、可移动道具**。
- 渲染时刻固定落后服务器约 100ms，在两个相邻快照之间 lerp；网络抖动由缓冲吸收。
- 不做 AI 预测：远端 AI 只跟随权威快照，避免本地猜测导致画面与判定背离。
- 边界：交互提示、拾取判定等**一律以服务端状态为准**，不能基于插值画面下结论；因此 UI 提示要在「光锥覆盖 + 服务端确认可达」时才出现。

### 5.4 延迟补偿（Lag Compensation）

- 命中/交互判定使用服务端回滚到操作者当时看到的状态（0.18 `allowRewindState()` + `lastSeenBy`），避免「明明打中了却判定 miss」。
- MVP 可先用「距离 + 视线 + 容差」的简化判定；等核心战斗稳定后再引入回滚，降低早期复杂度。

### 5.5 参数起点与质量目标

| 参数 | 起点值 | 调整原则 |
|---|---|---|
| 服务端 tick | 30 Hz | 动作手感不足再升到 60，成本翻倍需谨慎 |
| 输入采样 | 30 Hz（每 tick 一条） | 与 tick 对齐，简化缓冲 |
| 远端插值延迟 | 100 ms | 抖动地区可升到 150ms |
| 和解平滑阈值 | 0.05 世界单位 | 过大导致穿模，过小导致抖动 |
| 输入缓冲 | 64 条（约 2 秒） | 超时丢弃并告警 |
| 目标体验 | RTT ≤ 120ms 手感良好；≤ 250ms 可接受 | 超出时优先降级特效与实体数，不降低权威校验 |

### 5.6 测试验证

- `tests/integration/two-client-sync.test.ts`：两客户端加入 → 各自移动 → 断言彼此可见状态收敛。
- `tests/unit/world/determinism.test.ts`：相同输入序列在本地预测与服务端 step 上结果一致。
- `tests/e2e/two-player.spec.ts`：Playwright 双上下文，加入延迟/抖动模拟，截图对比最终状态。
- 每次协议变更必须更新本文件与 schema 版本号，并跑完整三层测试。
