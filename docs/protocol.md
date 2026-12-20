# 《异常回收局》多人通信协议（Godot 4.8 / ENet + MultiplayerAPI）

- 文档状态：按 D1 决策（Godot 4.8 原生）重写；落地前须以 4.8 stable 实测校准
- 撰写：程基岩（技术负责人 / engineering-lead）
- 日期：2026-12-19
- 技术基线：Godot 4.8 stable / `ENetMultiplayerPeer`（UDP）/ `MultiplayerAPI` + `SceneMultiplayer` / `@rpc` / `MultiplayerSynchronizer` / 30Hz 固定步长
- 关联：`docs/architecture/overview.md` §3.4、`docs/architecture/tech-selection.md`、`docs/art/visual-direction.md`
- **标记约定**：`【设计意图】` = 协议语义已定但 Godot 精确 API/时序未在本机验证；所有此类项汇总于 §7 知识缺口。字段名是协议契约，不因传输实现改变。

---

## 1. 传输与连接

- 传输层：Godot 高层多人 API，**同一消息层、可切传输**（S3-3 / ADR-006 实测）。默认 `ENetMultiplayerPeer`（UDP，单端口，起点 8920）；`--transport=ws` 时改用 `WebSocketMultiplayerPeer`（`create_server(port)` / `create_client("ws://host:port")`），服务端/客户端/机器人/探针同一开关，端口号不变、payload 字节不变、`PROTOCOL_VERSION=3` 不变。ENet 与 WS 共用同一端口号但不能混连。浏览器端联机走 ws 通道（部署时对外建议 wss + 反代）；Web 导出经真实 Chrome 加载实测可连 ws（默认即 ws，https 页面自动 wss，默认主机=页面主机、端口 8920）；wss 线上反代部署未验证。
- 服务端 peer ID 恒为 **1**；客户端 peer ID 由 Godot 分配（随机正整数）。业务身份用服务端签发的 `sessionId`，peer→session 映射只在服务端维护；重连后 peer ID 变化而 `sessionId` 不变。
- 客户端只发**输入**与**意图**，所有结果由服务端计算后下发。客户端永不发送位置绝对值、伤害、奖励、物品属性。
- 版本：**协议版本 3**（Sprint12 灰盒增量，ADR-022；在 v2/B 之上：`players` 增 `stance`（0 行走/1 潜行/2 奔跑）与 `armorBand`（0..2 粗档）、`enemies` 增 `dead`、`state` 增逐客户端 `self`（自身弹药/投掷/医疗/护甲/武器槽与冷却，白名单 `FIELD_SELF` 16 字段）、意图新增 `attack`/`heal`/`buy` 与 `weapon` 字段、新增事件 `combat`/`profile`；`noise` 种类仍 9 类（枪声用 `impact`、爆炸用 `burst`））。握手携带 `protocolVersion` + `clientBuild` + `engineVersion`；不匹配时服务端拒绝并返回当前版本，避免旧客户端污染房间。
- 安全：ENet 无内建加密；认证令牌不进日志/URL，服务端对每条 C→S 消息用 `multiplayer.get_remote_sender_id()` 复核身份【设计意图：认证钩子时序待 4.8 核实】。

### 1.1 连接 / 房间 / 会话流程

```
1. 客户端 → 建立 ENet 连接（peer.create_client(host, port)）
2. 客户端 → 握手：{t:"hello", protocolVersion, clientBuild, engineVersion, nickname, rejoinToken?}
3. 服务端 → 校验版本/昵称/令牌；失败则 disconnect_peer 并给原因码
4. 客户端 → {t:"roomJoin", roomCode?} 或 {t:"roomCreate", missionId, teamSize}
           （邀请码为服务端短码，映射 roomId，不暴露内部 id）
5. 服务端 → 校验容量 ≤4 / 邀请码 / 房间相位；分配 sessionId
6. 服务端 → 首包 roomStatic（墙体线段、种子、坐标系、剪影注册表版本、tickRate）
            + 全量权威快照（光源、实体、任务、玩家自身库存）
7. 循环：客户端每 tick 发 input；服务端每 tick 广播裁剪后的状态增量 + 事件
8. 撤离/失败 → 服务端结算 → 事务写入 → settled 事件 → 回大厅相位
9. 断线 → 30s 宽限期（实体进入"失联"状态）；超时 → 结算失败并清理
```

房间分类：
- `lobby`（大厅）：低频状态，承载装备、任务选择、组队、邀请码；与 raid 同进程，逻辑隔离。
- `raid`（异常区域）：30Hz 高频模拟，1–4 人，核心同步场景。
- 客户端之间不直连 RPC：所有消息经服务端；`SceneMultiplayer.server_relay` 设为 false 以防客户端互相转发【设计意图：4.8 行为待核实】。

RPC 节点路径约束：Godot RPC 要求收发两端节点有相同 `NodePath`；动态创建的 RPC 节点 `add_child(node, true, Node.InternalMode.INTERNAL)` 时须保证名称稳定（官方文档提示动态节点使用 `force_read_name`）。【设计意图：具体参数顺序待 4.8 核实】

---

## 2. 消息分类（含 Godot 承载机制）

| 类别 | 方向 | 频率 | Godot 机制 | 内容 | 可靠性 |
|---|---|---|---|---|---|
| 输入 Input | C → S | 30Hz（每 tick 至多一条） | `@rpc("any_peer","call_remote","unreliable_ordered")` | 移动轴、朝向、动作 flags、seq/tick | 有序不可靠；客户端保留重发窗口 |
| 意图 Intent | C → S → 回执 | 事件驱动 | `@rpc("any_peer","call_remote","reliable")` | 回收/撤离/交易/开关灯/手势，带 requestId | 可靠；服务端回执 ack |
| 状态 State | S → C | 30Hz | `SceneMultiplayer.send_bytes` 逐客户端 payload（ADR-001；见 §3.3） | band 裁剪后的实体字段 + tick | `unreliable_ordered`；band=0 不发任何字节 |
| 事件 Event | S → C | 事件驱动 | `@rpc("authority","call_remote", ...)` + `rpc_id(peer,...)` | 声音、线索、灯变化、band 变化、结算摘要 | 关键事件 reliable；高频脚步 unreliable_ordered |
| 控制 Control | 双向 | 低频 | 握手 RPC / `SceneMultiplayer` 认证钩子 / ping | 版本、心跳、RTT、重连令牌 | 可靠 |

原则：**状态描述"世界现在是什么样"，事件描述"刚刚发生了什么"**。事件不承载持续状态；状态不承载一次性通知。声音事件是跨 StateView 的独立通道，不受 band 裁剪。

---

## 3. 关键消息格式

> 以下用 GDScript Dictionary 语义表达；字段名即协议契约。服务端使用 `protocol_schema.gd` 白名单校验，CI 用 `tools/ci/schema_validate.py` 防漂移。

### 3.1 输入（客户端 → 服务端）

```gdscript
{
  "t": "input",
  "seq": 1234,            # 客户端单调递增，用于去重/和解
  "tick": 987,            # 估算对应的服务端 tick
  "moveX": 0.0, "moveY": 1.0,                  # [-1,1]，服务端 clamp
  "aimX": 0.707, "aimY": -0.707,               # 朝向向量（手电几何来源）
  "flags": 0              # 位掩码：bit0=手电（1） / bit1=潜行蹲伏（2，移速×0.55、脚步 0.10 静音） / bit2=奔跑（4，移速×1.5、脚步 0.55）；同时按潜行优先
}
```

服务端：验证发送者 → clamp → 按 tick 放入该 session 的输入缓冲（起点 64 条）→ 每 tick 取一条；重复 seq 与超缓冲丢弃并记审计。**不使用消息自称的 sessionId**，只信 `get_remote_sender_id()` 映射出的身份。

### 3.2 首包静态几何（服务端 → 客户端，一次）

```gdscript
{
  "t": "roomStatic",
  "protocolVersion": 3,
  "roomSeed": 123456,
  "units": "world_units",
  "origin": Vector2(0, 0),
  "cellSize": 64.0,
  "walls": PackedVector2Array([...]),   # 成对 (ax,ay,bx,by)，服务端世界坐标，+X 右/+Y 下
  "blocksSight": true,
  "silhouetteRegistryVersion": 1,
  "tickRate": 30,
  # —— 协议 v2 扩展（灰盒：客户端建图与寻路所需；只发几何，不发实体）——
  "rooms": [ {"id":"r0","x":0,"y":0,"w":512,"h":384,"kind":"entry"} ],
  "colliders": [ {"x":0,"y":0,"w":512,"h":16} ],      # 与视觉遮罩同几何（厚 16）
  "extraction": {"x": 1024, "y": 640, "w": 128, "h": 128},
  "size": {"min_x": 0, "min_y": 0, "max_x": 2048, "max_y": 1280}
}
```

- 客户端据此一次性构建 `LightOccluder2D` / `OccluderPolygon2D`（正式接入 `wall_thickness` 传 16 与 colliders 同厚），**不逐帧同步多边形**。
- **只发几何**：`roomStatic` 严禁包含物品位置/类型、敌人位置、灯光初始表、异常落点、玩家列表——这些只按其对观察者的 band 经 `state` 下发（防泄露）。
- 服务端用同一份线段数据做权威视线判定；客户端 occluder 只负责视觉，不承担保密。
- 空间漂移导致连接关系变化时发 `topologyChanged {t, tick, addWalls, removeWallIds}`，仍是事件驱动。

### 3.3 状态与 SilhouetteStub（服务端 → 客户端，逐客户端裁剪）

```gdscript
# 只列公共可见字段；异常真实规则/内部状态永不进协议
RoomState = {
  "t": "state", "tick": 987, "serverNow": 0,
  "phase": "prepare|active|extracting|settled",
  "players": { /* sessionId -> { x, y, angle, healthBand, flashlightOn, carrying, stance, armorBand } */ },
  "enemies": { /* id -> { x, y, alertBand, dead }（dead=true 为被击杀的听伥，不再感知/攻击） */ },
  "self": { /* 仅观察者本人：ammo/ammoMax, throws/throwsMax, meds/medsMax, armor/armorMax, melee/ranged/throwable/medkit, meleeCd/rangedCd/throwCd/healCd */ },
  "items":   { /* id -> { x, y, surface } */ },
  "lights":  { /* id -> { x, y, angle, coneDeg, range, on, intensity, kind } */ },
  "mission": { "id": "m_recover2:<targetCategory>", "progress": 0.0, "extractionOpen": false, "countdown": 0.0 }
}
# mission.id：灰盒任务编码 `m_recover2:<targetCategory>`（带出 ≥2 件且含目标类别 ≥1）；
# mission.progress：在线玩家携带中可计入件数（上限 2）；
# mission.countdown：距下一个任务时间节点（t=300s 开窗 / t=540s 关窗）的秒数。

# L1 低细节版本：只含玩家本应知道的信息
SilhouetteStub = {
  "id": "e_0042",
  "x": 128.0, "y": 64.0,
  "silhouetteId": "pose_stand",   # 剪影资源键，不是实体类型 ID
  "facingBand": 3,                # 0..7，仅供剪影朝向表现，无玩法判定含义
  "identityMark": 2,              # 可选 1|2|3|4，队友形状徽记（圆/方/三角/横杠）
  "band": 1                       # 服务端每 tick 计算并下发
}
```

可见性裁剪的协议实现（对应 `overview.md` §3.4，**ADR-001：逐客户端 payload**）：

- **承载机制已由 ADR-001 定案**：状态与 stub 不再走 `MultiplayerSynchronizer`，而是服务端在每 tick 末尾按 peer 组装 payload，用 `SceneMultiplayer.send_bytes(bytes, peer_id, mode, channel)` 定向下发。本文 §2 表中"State → MultiplayerSynchronizer"的旧描述作废，以本节为准。
- `band=0`（全黑/墙后）：**服务端不发送任何字节**——payload 中不含该实体 id 或任何字段，客户端无从得知其存在。这是"不下发"，不是"下发后隐藏"。
- `band=1`：只发 stub 七字段 `id, x, y, silhouetteId, facingBand, identityMark, band` + 信封 `t, tick`（共 9 键）；`x, y` 为粗位。**不含** `surface, cue, healthBand, flashlightOn, alertBand, carrying`，也不含异常类型/规则、AI 警觉、物品属性、精确血量。
- `band=2`：stub + 完整可观察字段 `surface, cue, healthBand, flashlightOn, alertBand, carrying, stance, armorBand, dead`；`x, y` 为精确坐标；仍不含异常真实规则。`self` 只发观察者本人的装备/冷却状态（白名单 `FIELD_SELF`），不含他人弹药或钱包。
- `band` 由服务端每 tick 末尾、广播之前用 `ArbVisibility.compute_band()` 计算，与同 tick 状态同包生效；客户端**不得自行推导**，shader 只做连续光照衰减与视觉边界。
- **重连/首包**：新 peer 或重连 peer 先收 `roomStatic`，再收当前 band 的**全量** payload（不是增量）；客户端清空插值/输入缓冲后按新 tick 同步。
- **正式编码**：PoC 用 JSON 仅作语义验证；正式实现改为紧凑二进制 + 差量，L1/L2 字段白名单与本文一致。
- **实测记录（Godot 4.8 stable，2026-12-19，详见 `docs/engine-reference/godot/README.md` §4）**：
  - 双 `MultiplayerSynchronizer` + `MultiplayerSpawner`：band=0/2 与 2→0 无残留成立，但 band=1 泄露 L2 字段（`surface`、`x` 等），**已否决**。
  - `visibility_update_mode = VISIBILITY_PROCESS_NONE` 下必须调用 `update_visibility(peer)` 才会触发 spawner 生成/despawn；无 visibility filter 时 `update_visibility(peer)` 不会改写 `set_visibility_for()` 的值。
  - `SceneMultiplayer.peer_packet` 信号在 4.8 实测为**两个参数** `(peer_id: int, packet: PackedByteArray)`；回退方案客户端据此收包。
  - 说明：PoC 脚本为避免 L1/L2 坐标键冲突，临时用了 `stub_x / stub_y` 命名；正式实现统一用协议字段 `x, y`，由 band 决定精度（band=1 粗位、band=2 精确）。

`silhouetteId` 契约（不新增字段、不降级）：
- 注册表短键：`pose_stand` / `pose_down` / `pose_trapped`（权威姿态直出）；`gesture_stop` / `gesture_follow` / `gesture_danger` / `gesture_ok` / `gesture_rescue` / `gesture_look`（六类手势，客户端发意图、服务端校验状态合法性与冷却后广播）。
- 它是**可变资源键**：同一实体可在不同 tick 下发不同值；不携带类型、血量、警觉度或异常规则。
- `identityMark` 正交：任何姿态/手势下都要叠加渲染；姿态切换不丢队友身份。
- 注册表纳入 `protocolVersion`；客户端遇未知键回退 `pose_stand` + 记日志，不崩、不泄露信息。
- `facingBand` 只表达剪影朝向；手电光锥精确几何来自权威 `LightState.angle`。

灯与知识：
- `LightState.kind` 对外只有 `flashlight|fluorescent|emergency`；镜苔假光源由服务端内部注册为 `fake`（参与 StateView 与 AI），**下发 payload 时 kind 映射为 `fluorescent`**（P6，避免客户端凭 kind 识破假光）。
- 灯开/关是权威状态；**闪烁相位不进协议**，也不作任何机制输入；可访问性只改本地视觉振幅。
- 身份只在 `band==2` 时由服务端发 `knowledgeUnlock`；L1 只允许"那里有个东西"的位置记忆。

### 3.4 事件（服务端 → 客户端）

```gdscript
GameEvent =
  | {"t":"noise","id":12,"tick":987,"directionBand":5,"intensity":0.7,
     "kind":"step|replay|burst|resonance|trip|tide|impact|rescue|voice","distortion":0.6}
  | {"t":"anomalyCue","id":13,"tick":987,"itemId":"e_0042",
     "cue":"drift|shadowLag|flicker","intensity":0.4}
  | {"t":"lightChanged","id":14,"tick":987,"lightId":"l_03","on":false,"intensity":0.0}
  | {"t":"visibilityChanged","id":15,"tick":987,"entityId":"e_0042","from":0,"to":1}
  | {"t":"threatConfirmed","id":16,"tick":987,"directionBand":2}   # 唯一可触发红晕的事件
  | {"t":"knowledgeUnlock","id":17,"tick":987,"entryId":"k_07"}    # 仅 band==2 时发
  | {"t":"topologyChanged","id":18,"tick":987,"addWalls":[],"removeWallIds":[]}
  | {"t":"recovered","id":19,"tick":987,"itemId":"e_0042","by":"s_01"}
  | {"t":"extracted","id":20,"tick":987,"by":"s_01","extractionId":"x_9f3"}
  | {"t":"settled","id":21,"payload":SettlementSummary}
  | {"t":"notice","id":22,"text":"","level":"info|warn|danger"}
  # —— 协议 v3（S12）新增 ——
  | {"t":"combat","tick":987,"by":"s_01","weapon":"melee|ranged|throwable","enemyId":"e_01","killed":false,"x":0.0,"y":0.0}
  | {"t":"profile","nickname":"回收员","currency":0,"extractions":0,"highValueExtractions":0,"lifetimeValue":0,
     "gear":["armor_padded","medkit_small","melee_pipe","ranged_nailgun","throwable_bottle"],"unlocks":[]}
```

- `combat`（S12）：玩家攻击命中/爆炸/击杀的公开事件（广播；不含伤害数值的内部推导，客户端只据此播报/音效）；`profile`（S12）：按昵称的钱包与已拥有装备（只发本人；入房 `welcome` 的 `profile` 字段同构，购买成功后推送）。

- `noise` 是**跨 StateView 通道**：L0 实体的事件也照发，但只带声学属性（方位档 `directionBand`、强度、类型、失真度 `distortion`），**不带实体身份/坐标**；回声罐回放与真实声走同一通道，欺骗才成立。
- 音效字幕消费同一个 `noise` 事件，呈现同等级失真（"大致右侧、方向不确定"），不给精确坐标或实体身份——可访问性不等于信息优势。
- `threatConfirmed` 只在已受伤/极近距离接触时由服务端发；**声音事件永不喂给红晕**，否则回声罐诱饵被揭穿。
- `anomalyCue` 只描述可观察线索，不暴露异常类型或规则；强度由服务端决定。

### 3.5 意图 RPC（客户端 → 服务端 → 回执）

```gdscript
Intent =
  | {"t":"intent","id":31,"kind":"recover","itemId":"e_0042","seq":88}
  | {"t":"intent","id":32,"kind":"extract","zoneId":"z1","seq":89}
  | {"t":"intent","id":33,"kind":"transfer","itemId":"e_0042","to":"s_02","seq":90}
  | {"t":"intent","id":34,"kind":"toggleLight","lightId":"l_03","seq":91}
  | {"t":"intent","id":35,"kind":"gesture","gesture":"gesture_look","seq":92}
  | {"t":"intent","id":36,"kind":"drop","itemId":"e_0042","seq":93}    # 放到脚下（15 tick 冷却）
  | {"t":"intent","id":37,"kind":"speak","seq":94}                    # 预设喊话，产生 voice 0.5（灰盒）
  # —— 协议 v3（S12）新增 ——
  | {"t":"intent","id":38,"kind":"attack","weapon":"melee|ranged|throwable","seq":95}  # 近战/远程/投掷（服务端按装备与冷却校验）
  | {"t":"intent","id":39,"kind":"heal","seq":96}                     # 使用医疗用品回 1 档血
  | {"t":"intent","id":40,"kind":"buy","itemId":"melee_axe","seq":97} # 补给商店购买（扣货币、入档、推 profile）

IntentAck =
  | {"t":"ack","id":31,"ok":true,"tick":987}
  | {"t":"ack","id":31,"ok":false,
     "reason":"outOfRange|cooldown|notOwner|invalidState|rateLimited", "tick":987}
```

服务端校验链：发送者身份（`get_remote_sender_id()`）→ 存在性 → 所有权 → 距离/视线 → 状态机 → 冷却/速率 → 幂等（requestId/seq）。失败回执只给原因码，不泄露隐藏状态。手势意图校验后改写权威 `silhouetteId`，不向其他客户端下发"手势原始值"字段。

### 3.6 结算

```gdscript
SettlementSummary = {
  "extractionId": "x_9f3",       # 服务端生成，幂等键的一部分
  "sessionId": "s_01",
  "missionId": "m_01",
  "recovered": [ {"itemId":"e_0042","value":10} ],
  "penalties": [ {"reason":"injured","value":2} ],
  "total": 8,
  "durabilityChanges": [ {"itemId":"i_07","delta":-5} ],
  "unlocks": ["battery_pack"],   # 可选；带出 ≥2 件解锁，无解锁为 []
  "serverTime": 0,
  # "settleError": "sidecar_timeout after 10.0s"  # 可选（S5-1/ADR-011）：仅落账失败或超时降级时出现；正常结算无此键
}
```

结算由服务端单次事务写入旁路 SQLite（S4-2 起在 WorkerThreadPool 线程执行、`_sidecar_mutex` 串行，不阻塞 30Hz tick）；同一 `sessionId + extractionId` 重复提交不会产生第二条流水。客户端永不提交结算结果值。正常路径 `settled.payload` 字段集不含 `settleError`；仅当 sidecar 失败或超过 `--settle-timeout-s`（默认 10s）看门狗阈值时，服务端降级下发摘要并附 `settleError`（HUD 显示「本局未写入账本」）。

---

## 4. 断线重连

> 以下为**设计意图**；Godot 4.8 的认证钩子时序与 peer ID 变化处理待核实（见 §7）。

1. 加入房间时服务端签发 `rejoinToken`（短时效、单次使用），与 `sessionId` 绑定，只存客户端内存。
2. 断线后房间保留该玩家实体与库存快照一段宽限期（起点 30s），实体进入"失联"状态，AI/异常对其有明确定义（例如不再成为目标）。
3. 客户端重连建立新 ENet peer（新 peer ID），握手携带 `rejoinToken`；服务端校验令牌、房间仍存在、未超时，则把旧 peer→session 映射改绑到新 peer。
4. 重连后服务端发**全量快照**（不是增量），客户端清空插值缓冲与输入缓冲，按新 tick 重新同步；期间 UI 显示"重连中"并冻结关键操作。
5. 宽限期未重连：服务端标记撤离失败、结算写入、清理实体、令牌失效。
6. 幂等：所有意图带 `id`/`seq`，重连后按已处理集合去重；结算按 `extractionId` 去重。
7. 令牌不得出现在 URL 或日志；服务端记录断连原因码用于审计。

---

## 5. 延迟与同步质量策略

### 5.1 客户端预测

- 适用范围：**本地玩家移动/朝向**（可乐观表现的拾取动画仅限表现层）。
- 客户端调用与服务端**同一个** `shared.step()` 立即推进；输入带 seq 保存到 pending 队列直至服务端确认。
- 不预测：异常规则、AI、经济、任务、灯权威状态、他人状态。Godot 没有框架级 `Predict`，此为自研模块。

### 5.2 和解

- 收到权威状态后回滚本地实体到该 tick，重放未确认 pending 输入。
- 位置差 < 0.05 世界单位平滑吸收；超阈值硬校正。
- 【设计意图】权威状态以逐客户端 payload（`send_bytes`，ADR-001）+ 自定义 tick 字段承载；和解触发点的精确回调（signal/帧序）待 4.8 PoC 确定。

### 5.3 插值

- 远端玩家、敌人、可移动道具：渲染落后服务器约 100ms，在相邻快照间 lerp；抖动由缓冲吸收。
- 不预测 AI；交互提示/拾取判定一律以服务端状态为准，UI 提示需"光锥覆盖 + 服务端确认可达"才出现。

### 5.4 延迟补偿

- Godot 无内置 rewind。MVP 用"距离 + 视线 + 容差"简化判定；后续可自研服务端位置环形缓冲按 tick 回滚。【设计意图，非 MVP 承诺】

### 5.5 参数起点

| 参数 | 起点值 | 调整原则 |
|---|---|---|
| 服务端 tick | 30Hz | 手感不足再考虑 60，成本翻倍需谨慎 |
| 输入采样 | 30Hz（每 tick 一条），`unreliable_ordered` | 与 tick 对齐 |
| 远端插值延迟 | 100 ms | 抖动地区可升到 150ms |
| 和解平滑阈值 | 0.05 世界单位 | 过大穿模、过小抖动 |
| 输入缓冲 | 64 条（约 2 秒） | 超时丢弃并告警 |
| 断线宽限期 | 30 s | 公开测试后按实测调整 |
| 实体上限 | 200 / 房间 | 超限分块/兴趣区裁剪 |
| 目标体验 | RTT ≤120ms 良好；≤250ms 可接受 | 超时先降特效/实体数，不降权威校验 |

### 5.6 测试验证

- `tests/integration/two_client_sync.gd`：两客户端加入 → 各自移动 → 状态收敛。
- `tests/integration/visibility/l0_absent.gd`、`l1_stub_only.gd`、`band_timing.gd`：L0 无实体数据、L1 仅 stub、band 同 tick。
- `tests/unit/world/determinism.gd`：同输入序列的 `step()` 结果逐字段一致。
- `tests/integration/reconnect_idempotency.gd`：重连 + 重复 extractionId 只结算一次。
- 每次协议变更必须更新本文件、`protocol_schema.gd` 与协议版本号，并跑完整测试门。

---

## 6. 版本管理

- `protocolVersion` 是破坏性变更闸门：字段增删、`silhouetteId` 注册表变更、消息语义变更必须 +1；旧客户端被拒。
- `clientBuild` 与 `engineVersion` 仅用于诊断，不作为校验依据（除引擎大版本必须一致：服务端与客户端同为 4.8）。
- `silhouetteRegistryVersion` 独立编号，便于美术增补剪影而不动整体协议。
- 服务端与客户端共享 `game/shared/protocol_schema.gd`；CI 校验字段白名单与文档一致。

---

## 7. 知识缺口（未核实 API，按"设计意图"处理）

| # | 项 | 为什么未核实 | 核实方式 |
|---|---|---|---|
| K1 | `MultiplayerSpawner` + 双 `MultiplayerSynchronizer` 在 4.8 stable 下是否严格实现 band=0 不下发/无残留 | **已实测（2026-12-19）**：band=0/2/切换无残留成立，但 band=1 泄露 L2 字段；已按 ADR-001 改逐客户端 payload | 证据见 `docs/engine-reference/godot/README.md` §4 与 `tests/integration/visibility_poc_client.gd` |
| K2 | `set_visibility_for` / `update_visibility` 与 30Hz tick 的精确时序、`visibility_update_mode=VISIBILITY_PROCESS_NONE` 行为 | **已实测（2026-12-19）**：需先 `update_visibility(peer)` 再 `set_visibility_for`；无 filter 时 `update_visibility` 不覆盖 set 值 | 同上 §4；30Hz 精确对齐（K6）仍未测 |
| K3 | `SceneMultiplayer` 认证钩子（`send_auth`/`complete_auth`）在 4.8 的时序与重连 peer ID 绑定 | 4.4/4.5 文档确认存在，4.8 未测 | 4.8 类参考 + 双客户端重连测试 |
| K4 | `server_relay=false` 是否确实阻断客户端间转发 | 行为依赖 peer 配置 | 4.8 实跑 + 抓包 |
| K5 | RPC 动态节点 `add_child(..., force_read_name)` 的 4.8 精确签名 | 官方文档提示存在该参数 | 4.8 类参考 + 实跑 |
| K6 | `replication_interval` / `delta_interval` 与网络处理帧的关系 | 类参考已核实属性，未测 30Hz 对齐 | PoC 计时 |
| K7 | 预测/和解回调挂点（signal vs 帧序） | Godot 无现成框架 | headless 夹具验证 |
| K8 | ENet 的加密/认证增强方案（DTLS 或应用层） | 公开部署前必需 | 安全评审 + 实测 |
| K9 | `HTTPClient` 在 headless 下调用本机 Python 旁路服务的行为 | 本机未安装 Godot | 最小连通测试 |
| K10 | Web 通道（`WebSocketMultiplayerPeer`）的实际吞吐与延迟 | D2 未拍板，未做 PoC | 若 D2 要求 Web 再做专项 PoC |

> 上述 K 项在核实前一律按设计意图处理；任何实现不得声称"已验证"。核实记录留档于 `docs/engine-reference/godot/README.md`（K1/K2 已实测，见其 §4）。
>
> **gdUnit4 兼容性实测（2026-12-19，S2-HARDEN）**：`addons/gdUnit4` vendored 上游 master（v7.0.0）↔ Godot 4.8.stable，`tests/unit` 3 套件 **16/16 PASS**（`bash tests/integration/run_gdunit4.sh`；v6.2.x 仅到 4.7.1，故取 master）。本机 git-bash 直启 console exe 偶发 rc=127 时，用 `GODOT_BIN=<shim>` 覆盖。
