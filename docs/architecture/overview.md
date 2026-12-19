# 《异常回收局》软件架构设计（Godot 4.8 / B 路线）

- 文档状态：按 D1 决策（Godot 4.8 原生）重写；与 `tech-selection.md`、`protocol.md`、`risks.md` 配套
- 撰写：程基岩（技术负责人 / engineering-lead）
- 日期：2026-12-19
- 技术基线：Godot 4.8 stable 客户端 + Godot 4.8 dedicated server（headless）+ GDScript 强类型风格 + `ENetMultiplayerPeer`/`MultiplayerAPI` + Python 3.13 sqlite3 持久化旁路 + gdUnit4 headless 测试
- 关联：`docs/architecture/tech-selection.md`、`docs/protocol.md`、`docs/architecture/risks.md`、`docs/art/visual-direction.md`、`docs/gdd/core-systems.md`
- **验证状态**：本机未安装 Godot，本文凡需运行时确认的实现细节均标注"设计意图 / 待 PoC"，不得当作已验证事实

---

## 1. 架构总览

### 1.1 一张图

```mermaid
flowchart LR
  subgraph Client[客户端 Godot 4.8 · PC 原生]
    P[表现层<br/>Node2D/CanvasItem·Light2D 遮罩·SubViewport·Control UI·音频]
    L[客户端逻辑层 GDScript<br/>输入采样·本地预测·和解·远端插值·视图模型]
    P <--> L
  end

  subgraph Server[服务端 Godot 4.8 dedicated server · headless]
    N[网络会话 net/<br/>ENet peer·peer↔session·大厅/房间/邀请码·重连·输入缓冲]
    V[可见性裁剪 visibility/<br/>逐客户端 band 表·L1/L2 双同步器·下发生成闸门]
    S[模拟核心 shared/<br/>固定 30Hz step·世界状态·seeded RNG]
    M[玩法系统 server/systems/<br/>移动交互·异常规则·AI·环境·任务撤离·结算]
    N --> S --> M --> V --> N
  end

  subgraph Infra[基础设施]
    DB[(Python 3.13 + SQLite<br/>账号/库存/知识/结算流水/审计)]
    C[(配置与内容数据<br/>异常定义 JSON·地图模块·剪影注册表)]
  end

  L -- 输入/意图 RPC (ENet/UDP) --> N
  N -- 逐客户端裁剪状态 + 事件 RPC --> L
  M <--> DB
  S <--> C
```

### 1.2 四层职责一句话

| 层 | 职责 | 绝对不做 |
|---|---|---|
| 客户端表现层 | 把授权到的状态画出来：地图、剪影/细节、光照遮罩、HUD、音效字幕 | 不持有权威状态；不自行判定拾取/撤离/结算；不因本地设置泄露或放大信息 |
| 客户端逻辑层 | 采样输入、本地预测与和解、远端插值、消费事件、维护只读视图模型 | 不判定命中/归属/奖励；不直接改库存；不自行推导 `band` |
| 服务端权威层 | 唯一真相：固定步长模拟、规则裁判、关键操作、逐客户端可见性裁剪 | 不渲染、不信任任何客户端传来的状态值 |
| 基础设施/数据层 | 跨局持久化、事务与幂等；提供内容配置 | 不参与每帧热路径；不做游戏判定 |

### 1.3 共享层（横切）

`res://game/shared/` 是唯一允许被客户端与服务端同时 import 的目录：协议字段白名单、世界状态纯数据、确定性 `step()`、seeded RNG、可见性 `compute_band()` 纯函数都在这里。

硬约束：
- 只使用纯 GDScript 值类型（Dictionary / Array / int / float / String / Vector2），**不依赖 Node/SceneTree/Resource 对象做复制**（Godot 的 `MultiplayerSynchronizer` 不支持 Object/Resource 属性同步，见 tech-selection §7.1）。
- 禁 `Time`/`OS`/`randf()`/`randi()` 等非确定源；随机由服务端房间种子 + 注入 RNG 产生。
- 协议字段与剪影键以纯数据声明在 `protocol_schema.gd`，CI 用 `tools/ci/schema_validate.py` 校验，杜绝两端各写一份导致漂移。
- 它是 `step()` 的单一事实来源，本地预测与服务端模拟必须调用同一个函数。

---

## 2. 模块划分与职责

| 模块 | 所在层 | 职责 | 关键接口/产物 |
|---|---|---|---|
| 网络会话 `server/net/` | 服务端 | ENet peer 生命周期、peer→session 映射、大厅/邀请码/房间、输入缓冲、重连、RPC 网关 | `RaidGateway`、`submit_input()`、`send_intent()`、`NetTransport` 抽象 |
| 世界模拟 `shared/world/` | 共享 | 固定步长状态推进、碰撞/视线几何、seeded RNG | `step(state, inputs, dt, rng)`、`compute_band()` |
| 异常规则 `shared/anomaly/` + `server/systems/` | 共享规则 + 服务端裁决 | 每件异常规则、触发、状态机、连锁、与环境/AI/物品互动 | JSON 定义 + `reduce_anomaly(ctx)`；服务端唯一裁决 |
| 敌人 AI `server/systems/ai/` | 服务端 | 感知（声/光/热/signal）、状态机、寻路、可调试快照 | `perceive(world, agent)`、`update_ai()`、`dump_snapshot()` |
| 环境系统 `server/systems/environment/` | 服务端 | 灯光/电力/噪声/门/地面、拓扑变化、事件源 | 产生 `Signal`、维护权威 `LightState` 列表 |
| 任务/撤离/结算 `server/systems/mission/` | 服务端 | 目标、撤离条件、倒计时、结算事务与幂等 | `settle(sessionId, extractionId)` |
| 经济成长 `server/systems/economy/` + 基础设施 | 服务端 + 旁路 | 库存、知识解锁、交易校验、流水持久化 | 经 `PersistenceClient` 调用旁路服务 |
| **可见性裁剪 `server/visibility/`** | 服务端 | 逐客户端 band 计算、L1/L2 同步器可见性切换、L0 不下发、声音事件旁路 | `ViewCutter`、`band_table[peer][entityId]`、双 synchronizer |
| 客户端表现 `client/render/` | 客户端 | 半分辨率遮罩、L1/L2 呈现、剪影与徽记、UI、音效字幕 | `LightingPipeline.render()`、`SilhouetteRegistry` |
| 客户端网络 `client/net/` | 客户端 | 连接、预测、和解、插值缓冲、重连 UI | `Predictor`、`Interpolator`、输入 seq |

### 2.1 依赖方向铁律

`shared ← server / client`；**server 与 client 不得互相 import**。表现层不得写共享模拟状态；UI 只读视图模型；所有跨层调用经显式接口或事件。Godot autoload 只允许放无状态的纯工具（如 `SignalBus` 实例由 Simulation 持有，不做全局 autoload，避免客户端误用）。

---

## 3. 权威模型

### 3.1 状态归属表

| 状态 | 权威方 | 客户端行为 |
|---|---|---|
| 玩家位置/朝向/速度 | 服务端 | 本地预测 + 和解；远端插值 |
| 背包、装备、知识解锁、资源 | 服务端（旁路 DB 最终持久化） | 只读缓存；操作发意图 |
| 异常真实规则与内部状态 | 服务端（**永不下发**） | 只接收可观察线索（视觉/声音/事件） |
| 异常"表面表现"（微位移、影子错误） | 服务端驱动参数 | 本地时间插值，但触发由服务端决定 |
| 敌人位置/AI 警觉 | 服务端 | 插值渲染；警觉只显示模糊档（L2 也不给精确值） |
| **灯开/关、电力、镜苔假光源** | **服务端权威光源状态** | 只渲染；本地设置仅改视觉振幅 |
| 噪声/脚步事件 | 服务端 | 播放表现；不自行生成影响 AI 的噪声 |
| 任务/撤离倒计时/结算 | 服务端 | 只读显示 |
| `band` | **服务端每 tick 计算下发** | 只消费，不推导 |
| 相机、粒子、UI、可访问性参数 | 客户端 | 完全本地，不进协议 |

### 3.2 关键操作防作弊

| 操作 | 客户端发送 | 服务端校验 | 落库方式 |
|---|---|---|---|
| 回收异常 | `intent.recover {requestId, itemId, seq}` | 存在/未回收/距离 ≤ 交互半径/视线/冷却/携带上限/状态机合法 | 内存状态 + 事件广播 |
| 撤离 | `intent.extract {requestId, zoneId, seq}` | 在区内、任务条件、倒计时、队伍状态合法 | 生成唯一 `extractionId`，事务化结算 |
| 结算 | 无客户端输入 | 服务端按回收清单/损伤/任务条件计算 | `sessionId + extractionId` 幂等键，事务写入 |
| 交易/转移 | `intent.transfer {requestId, itemId, to, seq}` | 所有权、距离、双方状态、白名单槽位、频率限制 | 双方库存同事务 + 审计 |
| 手势意图 | `intent.gesture {requestId, kind, seq}` | 发送者身份、状态合法性、冷却；服务端改写权威 `silhouetteId` | 不下发手势原始值给其他客户端，只下发剪影键 |
| 移动/朝向 | `input {seq, tick, moveX, moveY, aimX, aimY, flags}` | clamp、按 tick 缓冲、每 tick 至多一条、速度上限、瞬移检测 | 不入 DB |

通用防线：客户端永不发送结果值（位置绝对值/伤害/奖励/物品属性）；服务端用 `multiplayer.get_remote_sender_id()` 确认真实发送者，不信任消息自称 ID；房间种子与 RNG 在服务端；意图做速率限制与 seq/requestId 去重；非法输入记审计；跨房间引用一律拒绝。

### 3.3 跨领域契约（换引擎不得丢失，逐条落地）

1. **三档数据授权**：L0 实体完全不进客户端状态流；L1 只下发 `SilhouetteStub {id, x, y, silhouetteId, facingBand, identityMark?, band}`；L2 下发完整可观察状态（仍不含异常真实规则）。`band` 由服务端每 tick 计算并随实体下发。
2. **灯权威**：真实开关驱动敌人感知、镜苔假光源、连锁停电、共生机件、StateView 解锁、反摸黑策略。可访问性"闪烁可关闭/减弱"只降视觉振幅；**闪烁相位不进协议、不作任何机制输入**（本地如需同步观感，可用 `tick + lightId` 的确定性函数生成，但玩法不得读取）。
3. **`silhouetteId` 可变资源键**：注册表短键 `pose_stand|pose_down|pose_trapped` + `gesture_stop|follow|danger|ok|rescue|look`（六类手势）；权威姿态直出、手势经服务端校验广播；`identityMark: 1|2|3|4` 正交叠加，任何姿态下都渲染；不新增字段、不泄露类型/血量/警觉度；救援与手势机制不降级。
4. **身份仅 L2 写入知识条目**：服务端只在 `band==2` 时发 `knowledgeUnlock`；L1 只允许客户端记"那里有个东西"的位置记忆。
5. **跨 StateView 声音事件通道**：只带声学属性（方位档、强度、类型、失真度），不带实体身份；回放声与真实声走同一通道；音效字幕消费同一事件，同等级失真、不给精确坐标。
6. **危险红晕只响应已确认威胁**：服务端仅在受伤/极近距离接触时发 `threatConfirmed {directionBand, tick}`；声音事件永远不喂给红晕，保护回声罐诱饵。
7. **关键操作服务端权威**：见 §3.2 与 `protocol.md` §3.4，意图校验 + 状态机 + 冷却/速率 + 幂等键，结算事务化。

### 3.4 可见性裁剪正式方案（ADR-001：逐客户端 payload / send_bytes）

> **决策来源**：`docs/DECISIONS.md` ADR-001（2026-12-19）。本方案替代原"双 `MultiplayerSynchronizer` + `MultiplayerSpawner`"设计。
> **实测依据**：`docs/engine-reference/godot/README.md` §4；PoC 代码 `game/server/visibility_poc.gd`、`tests/integration/visibility_poc_client.gd`；复现命令 `bash tests/integration/run_visibility_poc.sh fallback`。

#### 3.4.1 为什么不用双同步器（已实测否决的备选）

Godot 4.8 stable 实测（1 headless 服务端 + 2 headless 客户端，真实 ENet）：

| 断言 | 双同步器结果 |
|---|---|
| band=0：客户端节点树无实体、无字段包 | PASS（节点不生成） |
| band=1：只有 stub 七字段，无 L2 字段 | **FAIL**（服务端 `L2Sync` 对该 peer 已为 `false`，客户端仍收到 `surface=L2_SURFACE_MARKER`、`x=123`） |
| band=2：拿到完整可观察字段 | PASS |
| band 2→0：节点 despawn、无残留 | PASS |

结论：**双同步器在 band=1 无法保证 stub-only，不能作为信息保密边界**。其 PoC 代码与日志保留为证据，正式实现不得启用。
附带实测结论：`visibility_update_mode=VISIBILITY_PROCESS_NONE` 下必须调用 `update_visibility(peer)`，否则 spawner 不生成/不 despawn；无 filter 时 `update_visibility(peer)` 不会覆盖 `set_visibility_for()` 的值。

#### 3.4.2 正式方案：逐客户端 payload

**服务端每 tick（30Hz）末尾、广播之前**：

```
对每个房间、每个 tick：
  1. 更新权威光源列表（含镜苔假光源、应急红灯）与墙体线段集合。
  2. 对每个玩家 peer p：
     a. 求 ViewSources(p) = 自身近距圆盘 ∪ 朝向窄锥 ∪ 手电扩展锥
                          ∪ 队友手电共享锥 ∪ 已打开的门后区域 ∪ 持有物（恒在视图内）。
     b. 对每个候选实体 e（先经空间分桶粗筛）：
          调用 ArbVisibility.compute_band(observer, entity, walls, light_state) 得到 0/1/2。
     c. 写 band_table[p][e.id]，与上 tick 比较产生 visibilityChanged。
  3. 按 band 组装该 peer 的 payload：
       band=0：不发送任何字节（不把实体 id 或字段放进任何包）。
       band=1：只发 stub 七字段 id,x,y,silhouetteId,facingBand,identityMark,band + 信封 t,tick（共 9 键）。
       band=2：stub 七字段 + 完整可观察字段 surface,cue,healthBand,flashlightOn,alertBand,carrying，
               x,y 使用精确坐标。
  4. 用 SceneMultiplayer.send_bytes(bytes, peer_id, mode, channel) 定向下发；事件另行 rpc_id 定向。
```

关键约束：

- **band=0 是"不发送"，不是"发送后隐藏"**：L0 实体不出现在任何 payload 中，客户端无从得知其存在。
- **客户端不推导 band**：只消费服务端下发的 `band`；shader 只做连续光照衰减与视觉边界。
- **band 与同 tick 状态同包生效**：band 在 tick 末尾、广播之前计算，禁止滞后一 tick。
- **字段白名单单一事实来源**：`game/shared/protocol.gd` 的 `FIELD_STUB`（7 字段）与 `FIELD_L2_OBSERVABLE`；L2 字段不得出现在 band=1 payload；`tools/ci/schema_validate.py` 持续校验。
- **重连/首包**：新 peer 加入或重连后先发 `roomStatic`（墙体线段、种子、坐标系、tickRate），再按当前 band 发一次**全量** payload（不是增量），客户端清空插值/输入缓冲后按新 tick 同步。
- **正式编码**：PoC 用 JSON 仅作验证；正式实现改为紧凑二进制 + 差量（L1/L2 分档字段白名单、按 tick 增量、ack/基线），减少带宽与 GC。
- **声音事件旁路**：不受 band 限制，只带声学属性（方位档、强度、类型、失真度），不带实体身份/坐标；回放声与真实声同通道。
- **队友手电、镜苔假光源**必须注册为权威光源，同时影响 `compute_band` 与 AI，否则误导机制落空。
- **服务端与客户端共用同一份墙体线段数据**：服务端用它做视线判定（保密），客户端只用于 `LightOccluder2D`/`OccluderPolygon2D` 视觉。

#### 3.4.3 性能约束

- 起点：房间实体上限 200、玩家 ≤ 4；每 tick 最多 4 × 200 = 800 次 band 判定，30Hz 即 24k 次/秒。
- 粗筛：空间网格分桶，只对落入玩家视图矩形（含最大光源半径）的实体做射线判定；单 tick 射线总数上限 512，超限告警并降级为粗判。
- 服务器 headless 无渲染开销，CPU 预算优先给模拟与裁剪；目标单 tick 裁剪 ≤ 2ms（未实测，实测后调参）。
- payload 组装只对已算出的 band 做一次；禁止为每个 peer 重复做几何计算。

## 4. 状态同步策略

| 项目 | 策略 |
|---|---|
| 传输 | ENet（UDP）高层 API；逻辑房间共享一个 peer；必要时 `NetTransport` 换成 WebSocket |
| 服务端频率 | 固定 30Hz：服务端用累加器把 `_physics_process(dt)` 拆成固定 `1/30` 步长；与渲染帧率解耦。具体 Godot 循环挂钩方式【设计意图，待 PoC】 |
| 客户端频率 | 60 FPS 渲染；输入按 30Hz 采样，带 seq/tick |
| 本地玩家 | 预测：客户端调用与服务端同一个 `shared.step()` 立即推进；收到权威状态后回滚 + 重放未确认输入 |
| 远端玩家/敌人/可移动物 | 插值：渲染落后服务器约 100ms，在相邻快照间 lerp；不预测 AI |
| 离散事件 | 拾取、异常线索、脚步、灯灭、剪影姿态切换等用事件消息（带 tick/seq），按序表现，不插值 |
| 大状态 | 地图静态几何与剪影注册表进房首包下发一次；空间漂移走拓扑增量事件 |
| 抖动/丢包 | 输入走 `unreliable_ordered` + 缓冲；关键事件走 reliable；插值缓冲吸收抖动 |
| 快照上限 | 实体数 ≤ 200（起点），超限分块/兴趣区裁剪 |
| 和解阈值 | 位置差 < 0.05 世界单位平滑吸收，超过则硬校正 |

边界提醒：**预测只用于本地玩家位置/朝向**；异常规则、AI、经济、任务、灯权威状态一律不预测。Godot 没有 Colyseus 那样的框架级 `Predict`/`allowRewindState`，预测/和解/插值与（可选的）延迟补偿均为自研；MVP 的命中/交互判定先用"距离 + 视线 + 容差"，回滚式延迟补偿列为后续增强，不阻塞 MVP。

---

## 5. 异常系统 × 环境 × AI × 物品：连锁危机的 Godot 实现

目标是"系统互相作用产生连锁危机"。不能用节点信号直接互相调用（Godot signal 是同步的，递归会变成重入与不可复现），采用**显式信号队列 + 数据驱动规则**：

```
环境系统 ──push──> [SignalQueue] <──push── 异常规则
                      │                    ▲
                      ├──AI 感知消费───────┘
                      └──物品 modifiers 改参数──┘
```

- `SignalBus` 是一个由 Simulation 持有的 `RefCounted` 对象（非 autoload，避免客户端误用），接口 `push(sig)` / `flush(ctx)`；`Signal` 为纯 Dictionary：`{type, origin, position, intensity, tick}`，类型如 `noise`、`lightChange`、`powerOff`、`itemMoved`、`playerPanic`、`doorState`。
- 每 tick `flush()` 按固定顺序处理：环境 → 异常规则 → AI → 交互/任务；新产生的 Signal 进入下一层队列并带 `depth+1`，**`maxCascadeDepth` 起点 8**（Sprint1 实测 PoC 已按 8 验证级联被截断、无无限递归；每 tick 信号上限 64，见 `game/shared/anomaly/anomaly_constants.gd`），超限截断并告警，防无限递归。
- 异常定义放在 `game/shared/anomaly/definitions/*.json`（触发条件、效果、可观察线索、冷却、组合规则），服务端加载；新增异常不改引擎代码。定义是 `Resource`/Dictionary，但**不进网络复制字段**。
- AI 感知读取 SignalQueue 快照，可导出 `dump_snapshot()` 供无 GUI 调试与单测断言。
- 固定 tick 顺序：输入 → 环境 → 异常 → AI → 交互/任务 → 可见性 → 广播；顺序固定才有确定性与可复现种子。
- 连锁示例：玩家关灯（`powerOff`）→ 异常 A 触发位移 Signal → 异常 B 改变附近灯光 → AI 感知光变化进入搜索 → 玩家被迫转向。全过程服务端裁决；客户端只收可观察线索。

---

## 6. 渲染与视觉接口（对接 art-director，不替美术下结论）

工程侧提供的接口与约束：

- **权威光源列表**：服务端每 tick 下发 `LightState {id, x, y, angle, coneDeg, range, on, intensity, kind}`；`kind` 含 flashlight / fluorescent / emergency / fake（镜苔）。客户端不得自行决定他人光源；本地手电朝向可预测，远端约 100ms 插值；`facingBand` 只表达剪影朝向，不作为光锥几何来源。
- **墙体 occluder**：进房首包下发墙体线段（世界坐标，+X 右 / +Y 下），客户端一次性构建 occluder；服务端用同一数据做保密射线判定。空间漂移走拓扑增量事件。
- **band 闸门**：服务端 band 是玩法真值；客户端 shader 只做连续衰减与 L1/L2 视觉边界。工程侧支持 art-director 选择的 "SubViewport 半分辨率遮罩 + 全屏 shader 量化" 路径；逐光源 `light()` 量化会造成玩法闸门与视觉不一致，不作为 band 依据。
- **剪影**：`silhouetteId` 注册表短键（见 §3.3 契约 3），姿态切换走增量；`identityMark` 永远正交叠加；L1 中性深灰、不带异常禁区色（美术规格由 art-director 定）。
- **可访问性参数**：亮度/对比度/闪烁振幅/色盲调色板只在本地 RendererSettings，不进协议、不改灯权威、不提供信息优势；音效字幕走声音事件通道。
- **危险红晕**：只订阅 `threatConfirmed`，不订阅声音事件。
- **性能预算**：Godot 4 提供 Light2D / LightOccluder2D+OccluderPolygon2D / CanvasItem shader / SubViewport 离屏合成（已核实存在）。目标值（**未实测，不作承诺**）：光照合成 ≤ 2ms、可见多边形/射线 ≤ 1ms、反光贴花 ≤ 0.5ms；降级链：遮罩分辨率 → 射线数 → 特效层。本机无 Godot/显示环境，实测由 art-director 在可视环境完成，工程侧在 CI 只做逻辑与协议断言。

---

## 7. 建议项目目录结构

```
Anomaly Recovery Bureau/
├─ project.godot                       # Godot 4.8 项目入口
├─ export_presets.cfg                  # 含 dedicated_server 导出预设
├─ addons/gdunit4/                     # gdUnit4 v6.2.3（钉版本）
├─ game/
│  ├─ shared/                          # 纯 GDScript，两端共用
│  │  ├─ protocol_schema.gd            # 字段白名单、剪影注册表、版本号
│  │  ├─ rng.gd                        # seeded RNG
│  │  ├─ world/                        # 状态、step()、碰撞/视线几何
│  │  ├─ visibility/band.gd            # compute_band() 纯函数
│  │  └─ anomaly/definitions/*.json    # 数据驱动异常定义
│  ├─ server/
│  │  ├─ main_server.gd                # headless 入口、固定步长循环
│  │  ├─ net/                          # ENet peer、RPC 网关、输入缓冲、重连
│  │  ├─ visibility/                   # ViewCutter、L1/L2 双同步器管理
│  │  ├─ systems/                      # 环境、异常、AI、任务、经济、SignalBus
│  │  └─ persistence/persistence_client.gd
│  └─ client/
│     ├─ main_client.gd
│     ├─ scenes/                       # Boot/Hub/Raid/UI
│     ├─ render/                       # 光照遮罩、剪影、贴花
│     ├─ net/                          # 连接、预测、和解、插值
│     └─ ui/                           # HUD、背包、设置（只读视图模型）
├─ sidecar/persistence/                # Python 3.13 + sqlite3 旁路服务
├─ resources/                          # tileset、剪影资源、调色板、配置
├─ tests/
│  ├─ unit/                            # gdUnit4：规则、结算、RNG、确定性、band
│  ├─ integration/                     # headless 双客户端、可见性、意图校验
│  └─ tools/                           # 测试夹具脚本、性能采样
├─ tools/ci/                           # schema_validate.py、run_tests.sh
├─ docs/engine-reference/godot/        # VERSION.md + 已验证 API 片段（钉 4.8）
├─ docs/architecture/ · protocol.md · art/ · gdd/
├─ assets/ · design/ · production/
```

---

## 8. 编码标准（按路径作用域）

- `game/shared/**`：纯函数、确定性；禁 Node/SceneTree 依赖、`Time`/`randf()`/网络 I/O；所有输入显式传参；每个模块必须有单测。
- `game/server/**`：不信任任何客户端值；`get_remote_sender_id()` 确认身份；意图先校验再改状态；写库走事务 + 幂等键；AI 可导出快照；不得引用 client 场景。
- `game/server/visibility/**`：任何新增实体类型必须显式声明 L1/L2 字段白名单；**默认不可见**，忘记声明不得导致泄露。
- `game/client/ui/**`：不持有游戏状态，只读视图模型；不直接发 RPC，经 client/net 接口。
- `game/client/render/**`：不得改变游戏状态；可访问性参数只作用于本地渲染；性能预算见 §6，特效可降级。
- 通用：字段/资源键用协议 schema 登记，禁硬编码数值（放配置）；禁无 owner 的 TODO；每个 Story 附测试证据路径。

---

## 9. 测试与验收映射（技术门）

| 架构关注点 | 测试方式 | 证据路径（待建立） |
|---|---|---|
| 异常规则与连锁有界 | gdUnit4 单元 + 固定种子快照 | `tests/unit/anomaly/` |
| `step()` 确定性（预测前提） | 同输入序列两端结果逐字段比对 | `tests/unit/world/determinism.gd` |
| **L0 实体根本不下发** | headless 双客户端：在 L0 区域断言客户端节点树无该实体、无该字段包 | `tests/integration/visibility/l0_absent.gd` |
| **L1 只有 stub 字段** | 包级断言：L1 客户端不含类型/警觉/血量字段 | `tests/integration/visibility/l1_stub_only.gd` |
| band 服务端时序 | 同 tick band 与状态包一致；客户端不重算 | `tests/integration/visibility/band_timing.gd` |
| 关键操作防作弊 | 越距/越权/重复意图被拒并记审计 | `tests/integration/intent_validation.gd` |
| 双客户端同步收敛 | headless server + 2 client 进程，移动后状态一致 | `tests/integration/two_client_sync.gd` |
| 断线重连与幂等 | 30s 宽限期内重连，重复 extractionId 只结算一次 | `tests/integration/reconnect_idempotency.gd` |
| 剪影契约 | 六手势 + 三姿态在 L1 下随 stub 下发，identityMark 仍可读 | `tests/integration/silhouette_contract.gd` |
| 协议漂移 | CI schema 校验脚本 | `tools/ci/schema_validate.py` |
| 视觉/性能 | 有显示环境实跑、截图与分项计时 | **当前未验证**，待 art-director/GPU 环境 |

**阶段③技术门（先过再扩内容）**：L0 不下发断言通过；L1 stub-only 断言通过；双客户端收敛通过；同输入确定性通过；30Hz 固定步长与双 synchronizer 行为在 4.8 stable 上实测确认。任一不通过，先修门，不进入内容生产。
