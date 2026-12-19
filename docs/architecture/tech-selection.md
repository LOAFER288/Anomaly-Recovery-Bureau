# 《异常回收局》技术选型结论（D1 已拍板：B 路线）

- 文档状态：**已按产品负责人 D1 决策修订为 B 路线**（原 A 路线结论作废，A 转为备选/回退方案）
- 撰写：程基岩（技术负责人 / engineering-lead）
- 日期：2026-12-19
- 决策来源：`docs/DECISIONS.md` D1 —— 产品负责人正式拍板 **B 方案：Godot 4.8 原生**；专家团原建议 A，用户基于**编辑器工作流**与**原生桌面体验**权重改选 B
- 事实基线：git 2.55.0 / Node.js 22.23.4 / npm 10.9.9 / Python 3.13.14 实测可用；**本机未安装 Godot，凡需运行引擎验证的事实均标注"未实测"**
- 版本事实核对时间：2026-12-19（见文末 §7，附来源）

---

## 1. 一句话结论

**Godot 4.8 原生：客户端用 GDScript（强类型风格）+ Godot 2D 场景/光照管线；服务端用 Godot 4.8 dedicated server 导出（headless + `dedicated_server` feature tag）跑 30Hz 服务端权威模拟；网络用 Godot 内置 `ENetMultiplayerPeer` + `MultiplayerAPI` RPC，房间/大厅/邀请码/重连/逐客户端可见性裁剪自建；跨局持久化用本机 Python 3.13 + sqlite3 旁路服务（事务 + 幂等键）；测试用 gdUnit4 headless + 自建双客户端集成夹具 + 协议 schema 校验脚本。全程开源免费、可自托管，不引入任何付费服务或外部账号。**

一句话理由：产品负责人把"编辑器里所见即所得地调场景/光照/剪影"和"原生 PC 桌面体验"放到最高权重，Godot 是唯一同时给出**统一编辑器工作流 + 原生桌面导出 + 同源 dedicated server**的选项；代价是我们必须把 A 路线里 Colyseus 白送的房间、StateView、netcode 与测试闭环自己补上，因此把这些列为阶段③的 P0 技术门，而不是掩盖。

### 1.1 为什么产品负责人选 B（决策事实，不再论证对错）

| 用户权重项 | B 路线的对应优势 |
|---|---|
| 编辑器工作流 | 场景树、2D 光照、TileMap、动画、UI 均在编辑器内可视化编辑与预览；异常规则调参不必浏览器热重载链路 |
| 原生桌面体验 | 单可执行文件、原生窗口/输入/音频、无 WebView 与浏览器沙箱限制；后续 Steam 分发路径短 |
| 客户端与服务端同源 | 同一引擎、同一门语言共享协议与 step()，不需要 TS/GDScript 双栈 |
| 成本与可控 | 引擎 MIT 开源、dedicated server 可导出、无 CCU 计费 |

工程侧的保留意见（需正面承担，不许绕过）：A 路线在 **AI 可自验证、无 GUI 测试闭环、框架级 StateView/prediction** 上确实更省事；B 路线把这些变成自研工作。缓解方式是把风险前置到 GDD 阶段③的技术门：可见性裁剪 PoC、headless 双客户端收敛测试、30Hz 固定步长确定性测试三样先过，再进内容生产。

### 1.2 跨引擎必须保留的契约（换引擎不得丢失）

以下七条是玩法/美术/技术三方已定稿的语义，B 路线架构逐条承载，详见 `overview.md` §3.3 与 `protocol.md` §3：

1. L0/L1/L2 = 三档**服务端数据授权**：L0 实体完全不下发；L1 只下发 `SilhouetteStub {id, x, y, silhouetteId, facingBand, identityMark?, band}`；L2 下发完整可观察状态（仍不含异常真实规则）；`band` 由服务端每 tick 计算下发，客户端不得推导。
2. 灯的真实开关是**服务端权威状态**（敌人感知、镜苔假光源、连锁停电、共生机件、StateView 解锁、反摸黑策略）；可访问性"闪烁可关闭/减弱"只降视觉振幅，闪烁相位不得成为任何机制输入。
3. `silhouetteId` 是**可变剪影资源键**，不是实体类型 ID：同一实体随权威姿态（站立/倒地/被困）与经校验的手势意图（停/跟我走/危险/我没事/需救援/照这边）切换；`identityMark: 1|2|3|4` 正交叠加；不新增字段、不泄露类型/血量/警觉度；救援与手势机制不降级。
4. 身份仅 **L2 写入知识条目**；L1 只留"那里有个东西"的位置记忆。
5. 跨 StateView 的**声音事件通道**只带声学属性（方位、强度、类型、失真度），不带实体身份；音效字幕同等级失真、不给精确坐标（可访问性 ≠ 信息优势）。
6. **危险红晕只响应已确认威胁**（已受伤/极近距离实体接触），不响应未经确认声源，否则回声罐诱饵被揭穿。
7. **关键操作服务端权威**：回收/撤离/结算/交易走意图校验 + 状态机 + 冷却/速率 + 幂等键（`sessionId + extractionId`），结算事务化；客户端永不发送结果值。

---

## 2. 评估维度（保留原维度，按 D1 权重补充两项）

| 维度 | 权重 | 说明 |
|---|---|---|
| **编辑器工作流与所见即所得迭代** | 最高（D1 决定项） | 场景/光照/剪影/UI 可视化编辑与预览成本 |
| **原生桌面体验与 PC 分发** | 最高（D1 决定项） | 原生窗口、输入、音频、单包分发、Steam 路径 |
| 2D 俯视角开发效率 | 高 | 地图、碰撞、光照、动画、视野遮蔽 |
| 1–4 人实时联机 + 服务端权威 | 高 | 房间、状态同步、关键操作防作弊 |
| 独立服务器部署与运维成本 | 高 | 自托管、无 CCU 计费、无专有运行时 |
| AI 智能体可编写与调试 | 高 | **B 路线为短板**，需靠 headless 测试与 schema 校验补齐 |
| 自动化测试能力 | 高 | **B 路线为短板**，需下载引擎/CI 夹具 |
| 核心逻辑可测试性 | 高 | 逻辑必须能脱离渲染独立跑 |
| 长期扩展与可维护性 | 中 | 数据驱动、模块边界、依赖数量 |
| 美术音频集成难度 | 中 | 低成本风格化资源、TileMap/贴图/音频 |

---

## 3. 逐项选型结论（B 路线）

### 3.1 引擎 / 运行时

**结论：Godot 4.8 stable（2026-12-10 发布）。客户端与服务端均为 Godot 4.8；服务端以 dedicated server 模式导出，在 Linux x86_64 headless 运行。**

选择理由：
- 2D 是一等公民：Node2D/CanvasItem、TileMap、Light2D + LightOccluder2D/OccluderPolygon2D、SubViewport 离屏合成、AnimationPlayer、Control UI 都在编辑器内可调，直接支撑美术侧的场景/光照工作流。
- 官方 dedicated server 导出：导出预设选 "Export as dedicated server" 会**自动添加 `dedicated_server` feature tag**，并可把纹理/材质 Strip Visuals 或 Remove 以缩小 PCK；Godot 4.0 起任意二进制可用 `--headless`，服务端推荐用导出模板而非编辑器二进制（来源：Godot 官方导出文档，见 §7）。服务端无需 GPU/显示器。
- 同源部署：同一份 `res://game/shared/` 脚本被客户端与服务端打包，协议与 `step()` 只有一份事实来源。
- 零费用、无专有 runtime、无账号绑定。

替代方案与为什么不选：
- **A：TypeScript + Phaser 4 + Colyseus 0.18（备选/回退）**：测试闭环与框架能力仍是最优；但编辑器可视化与原生桌面体验弱于 B，已被 D1 否决。保留为"若阶段③可见性裁剪/测试门连续失败"的回退路线，回退成本主要在网络层与客户端渲染层，共享规则层可概念复用但不能直接搬。
- **Unity 6 + Netcode/Fish-Net**：C# 工具链成熟，但体积、许可与版本碎片更重，属过度工程。
- **Unreal 5**：为 3D 设计，对 2D 小房间项目严重不划算，排除。

风险与缓解：Godot 4.8 刚发布（2026-12-10），本机未安装、未跑过任何场景；所有"能跑"的判断必须等安装后由 PoC 证实。缓解：钉死 4.8 stable，建立 `docs/engine-reference/godot/VERSION.md` 记录已验证 API 片段；不跨小版本升级；在阶段③先只做最小原型。**此项为 D1 已定，不可逆；后续风险只能通过技术门缓解，不能再改回讨论选型。**

### 3.2 编程语言

**结论：GDScript（强类型写法：显式类型标注、`@export` 配置、禁用动态 `Variant` 传递协议字段）为主。C# 不作为 MVP 语言，保留为未来可选。**

选择理由：
- C# 在 Godot 4.2 起**仅支持桌面与移动端**（godotengine.org 首页 features 明示），若 D2 未来要求 Web 客户端，C# 直接出局；GDScript 无此限制。
- 服务端用 dedicated server 导出时不必引入 .NET SDK 8+ 与 mono 版导出模板，运维面更小。
- Colyseus Godot GDExtension **明确不支持 Godot Mono**（官方文档），若未来临时接回 Colyseus SDK，GDScript 是唯一可行语言。
- AI 智能体对 GDScript 的训练数据覆盖度高于 C#/Godot 组合；gdUnit4 同时支持 GDScript 与 C# 测试。

必须承认的短板与对策：
- 没有 `tsc --noEmit` 那种跨文件类型门。对策：CI 用 `godot --headless --script <file> --check-only` 做**逐脚本语法解析**（官方命令行文档确认 `--check-only` 需与 `--script` 同用，一次一个脚本），配合 `gdformat`/`gdlint`（pip `gdtoolkit`，待核实版本）做风格检查。
- 协议类型一致性不能靠编译器。对策：把协议字段白名单放进 `game/shared/protocol_schema.gd`（纯数据），CI 跑 `tools/ci/schema_validate.py` 校验消息字段、剪影资源键注册表和 `band` 取值，任何未登记字段即失败。
- 共享层不能是 `Resource` 对象直接复制：Godot 的 `MultiplayerSynchronizer` **不支持 Object 类型属性（如 Resource）同步**，实例 ID/RID 也不可同步（官方文档）。对策：共享规则用纯 Dictionary/Array + 静态函数，异常定义以 JSON/字典数据加载，永不进网络复制字段。

替代方案：**C#（Godot .NET）**——强类型、IDE 体验好、可用 gdUnit4Net/VSTest；但引入 .NET 8 SDK、mono 导出模板、Web 不支持、SDK 不兼容，MVP 不选。**纯 GDScript 弱类型写法**——禁止，协议漂移风险不可接受。

### 3.3 网络框架 / 传输层

**结论：Godot 内置高层多人 API：`ENetMultiplayerPeer`（UDP，PC 端）+ `MultiplayerAPI`/`SceneMultiplayer` 的 `@rpc` / `rpc_id()` / `MultiplayerSynchronizer`；房间、大厅、邀请码、重连、逐客户端可见性裁剪全部自建。不采用 Colyseus Godot SDK。**

已核实可用的原生能力（来源见 §7）：
- `ENetMultiplayerPeer.new()` → `create_server(port, max_clients)` / `create_client(address, port)` → `multiplayer.multiplayer_peer = peer`；服务端 peer ID 恒为 1，客户端为随机正整数；`peer_connected` / `peer_disconnected` / `connected_to_server` / `connection_failed` / `server_disconnected` 信号。
- `@rpc(...)` 注解（`"any_peer"` / `"authority"` / `"call_local"` / `"call_remote"` / `"reliable"` / `"unreliable_ordered"` 等）、`rpc()` / `rpc_id(peer_id, ...)`；`multiplayer.get_remote_sender_id()` 用于服务端识别真实发送者。
- `MultiplayerSynchronizer`：**`public_visibility`、`set_visibility_for(peer, visible)`、`add_visibility_filter(Callable)`、`update_visibility(for_peer=0)`、`visibility_update_mode`**；`MultiplayerSpawner` 会按 synchronizer 可见性生成/消失节点（官方文档）——这正是自建三档裁剪的关键抓手，详见 `overview.md` §3.3。
- `SceneMultiplayer` 有认证钩子（`send_auth` / `complete_auth` / `peer_authenticating` / `peer_authentication_failed`）与 `send_bytes(bytes, id, mode, channel)`、`server_relay` 开关（官方文档 4.4/4.5）——用于握手与定向下发；4.8 精确时序待核实。
- 若未来必须支持浏览器：`WebSocketMultiplayerPeer.create_server(port, bind_address, tls_options)` / `create_client(url, tls_options)` 在 **4.8 类参考中已存在**；Web 导出不能跑 ENet/UDP，只能走 WebSocket 或 WebRTC。

**是否使用 Colyseus Godot SDK？结论：不使用。** 理由：
1. 官方明确标注 **GDExtension 处于 beta，可能不稳定；Native SDK 仍在开发中，预期有破坏性变更；不支持 Godot Mono**（docs.colyseus.io/getting-started/godot）。
2. 它只解决"Godot 客户端连 Colyseus Node 服务器"，服务端仍是 Node.js；采用它等于把 A 路线的服务端搬回来，与 D1 的"Godot 原生 + Godot dedicated server 权威"相冲突。
3. 它会引入一个体积约 91.5 MB 的 addon（v0.18.9 release asset）与又一套 beta API 知识缺口。
4. 我们不能把 StateView 的保密职责交给一个 beta 客户端 SDK——L0 不下发必须由我们自己的权威服务端保证并可测试。

替代方案与为什么不选：
- **Socket.IO / Nakama / Photon**：分别意味着自研全套 netcode、引入 Go 服务、CCU 计费与外部账号；与低成本自托管冲突。
- **Godot WebRTC**：适合 P2P，不适合服务端权威；排除。
- **WebSocket 作为唯一传输（跨平台统一）**：可行且能同时覆盖 Web，但 TCP 队头阻塞对 30Hz 动作同步不如 ENet。**作为 D2 若要求 Web 时的备选**，见 §6 新增决策项。

风险与缓解：房间/匹配/重连/预测/和解/延迟补偿全部自研，是 B 路线最大的工程量与 bug 来源。缓解：把网络层收敛到 `game/server/net/` 与 `game/client/net/` 两个目录，对外只暴露 `submit_input()` / `send_intent()` / `on_state()` 三个接口；传输层用 `NetTransport` 抽象以便换成 WebSocket 或（极端情况）Colyseus；阶段③必须先过 headless 双客户端收敛测试。另：**ENet 无内建加密**，认证令牌与协议数据不得明文依赖 UDP 隔离，公开部署时需评估 DTLS/应用层方案（待核实）。

### 3.4 服务端部署形态

**结论：单进程 Godot 4.8 dedicated server（Linux x86_64，headless），单个 UDP 端口承载大厅 + 逻辑房间；同机 Python 持久化旁路（仅 loopback）；前置防火墙只放行该 UDP 端口。若启用 Web 传输，另加一个 TLS 反向代理（Caddy）承载 wss。**

选择理由：
- 1–4 人小房间，单进程足够；逻辑房间用 peer→room 映射隔离，避免每房间一端口的防火墙与端口管理成本（备选方案：每房间独立 UDP 端口，隔离更好但运维更重，MVP 不选）。
- `dedicated_server` 导出会剥离视觉资源、强制 headless，适合无 GPU VPS。
- 无专有账号、无 CCU 计费；公开测试时约 5–10 美元/月 VPS 量级（仅届时）。

风险与缓解：headless 进程无画面，诊断只能靠日志/遥测；Godot 版本必须与客户端完全一致；UDP 端口在 NAT 后需端口转发。缓解：启动即打印版本/feature tag/端口；健康检查走本地 loopback 端口；部署脚本校验客户端与服务端 `version.gd` 一致；日志不记录令牌。

### 3.5 数据库 / 持久化

**结论：跨局持久化（账号匿名 ID、库存、知识解锁、结算流水、审计）由本机 Python 3.13 标准库 `sqlite3` 旁路服务提供，Godot 服务端通过 loopback HTTP 调用；SQLite WAL + 事务 + 唯一约束 `sessionId + extractionId` 保证幂等。局内瞬时状态只存 Godot 服务端内存。**

选择理由：
- Godot 4.8 **没有官方 SQLite 绑定**；为了让事务与幂等落在可靠的数据库层而不是自研文件锁，引入一个约百行的本机旁路进程比装 GDExtension 风险更低，且 Python 3.13.14 已实测可用。
- 引擎侧的职责保持纯粹：Godot 只做权威模拟与分发，持久化是基础设施侧车。
- 与 A 路线的 SQLite/Drizzle 思路一致，事务语义与幂等键不变。

替代方案：
- **GDExtension SQLite 绑定**：少一个进程，但新增 C++ 扩展与版本兼容风险，**待核实**后再考虑。
- **保留 Node.js + Drizzle（A 路线组件）**：可行，但违背"减少技术栈数量"的初衷；作为回退选项记录。
- **纯 JSON 文件**：事务/并发/恢复全靠自研，拒绝。

明确边界：这是**低风险可逆的技术子决策**（专家团自行决定并记录），不是引入付费或外部服务；但因为它让部署从 1 个进程变成 2 个，需在 handoff 中让产品负责人知悉。

### 3.6 测试框架

**结论：gdUnit4 v6.2.3 为主单测框架（支持 GDScript、CI 命令行、JUnit XML、headless）；自建 headless 双客户端集成夹具（1 个 dedicated server + 2 个脚本化客户端进程）；`tools/ci/schema_validate.py` 做协议/剪影注册表校验；`godot --headless --script X --check-only` 做逐脚本语法门。**

已核实：gdUnit4 v6.2.3 发布于 2026-11-01（GitHub releases），其 CI 已在 Godot 4.8.dev7 上升级验证；v6.2.0 资产库说明支持命令行运行、HTML/JUnit 报告、GDScript 与 C#。GUT 9.6.1（2026-07-09）明确**要求 Godot 4.6**，在 4.8 上的兼容性**待核实**，列为备选。

三层测试分工：
| 层 | 覆盖 | 自动化程度 |
|---|---|---|
| 单元（gdUnit4） | 异常规则、结算幂等、seeded RNG、确定性 `step()`、可见性 band 计算纯函数 | 可自动化（装好 Godot 后） |
| 集成（自建 headless 夹具） | 两/四客户端加入、输入下发、状态收敛、L0 实体不下发、越权意图被拒、断线重连 | 可自动化（需 Godot 二进制 + 端口隔离） |
| E2E / 视觉 | 真实窗口、光照遮罩、剪影手势可辨识度、性能采样 | **当前本机无法验证**（无 Godot、无 GUI/渲染证据），须在有显示环境实测并留截图 |

AI 无 GUI 自验证闭环：`gdUnit4 headless` + `schema_validate.py` + `--check-only` + 集成夹具的 stdout/JUnit 断言。这比 A 路线的 `tsc + Vitest + Playwright` 重，但能覆盖"核心逻辑正确"与"同步收敛"这两条硬要求；视觉与手感必须人工/真实环境验证，不许用代码存在冒充。

### 3.7 客户端分发（D2 关联）

**结论：MVP 交付 PC 原生可执行文件（Windows 优先，Linux 次之）；Godot Web 导出不在 MVP 范围内。**

关键事实：**ENet 走 UDP，浏览器不暴露原生 UDP，Web 导出无法连接 ENet 服务器**；若 D2 拍板要 Web，必须新增 `WebSocketMultiplayerPeer` 传输通道并做额外 PoC（该 API 在 4.8 类参考中已确认存在）。这构成 D2 的重新评估项，见 §6。

---

## 4. 候选方案对比矩阵（1–5 分，越高越好）

保留原矩阵并补两项 D1 权重维度；分数按 B 路线重估（自建可见性/测试闭环给 B 扣分，编辑器与桌面体验给 B 加分）：

| 维度 | A. TS + Phaser 4 + Colyseus 0.18（备选） | **B. Godot 4.8 原生（D1 已选）** | C. Unity 6 + Netcode/Fish-Net |
|---|---|---|---|
| 2D 俯视角开发效率 | 4 | **5** | 4 |
| 1–4 人联机 + 服务端权威 | 5（框架即权威） | **4（权威自建，可见性自建）** | 4 |
| 部署与运维成本 | 5（Node 自托管） | **4（headless 导出 + 侧车）** | 3 |
| AI 可编写与调试 | 5（单语言、无 GUI 验证） | **3（依赖 headless 夹具补齐）** | 3 |
| 自动化测试能力 | 5 | **3（引擎依赖重）** | 3 |
| 核心逻辑可测试性 | 5（纯函数共享） | **3（需 gdUnit4 + 纯字典层）** | 3 |
| 长期扩展与维护 | 4 | **4** | 3 |
| 美术音频集成 | 4 | **5** | 5 |
| 个人开发者友好 | 5 | **4** | 3 |
| 桌面分发体验 | 3（需 Tauri 壳） | **5（原生）** | 5 |
| **编辑器工作流（D1 权重）** | 3 | **5** | 5 |
| **原生 PC 体验（D1 权重）** | 3 | **5** | 5 |
| **合计（原始分）** | **51 / 60** | **50 / 60** | **46 / 60** |

矩阵不是数学裁决：按未加权的原始分，A 仍以 1 分略高于 B——这正说明工程侧对"B 的测试闭环与同步正确性更重"的保留意见有依据。D1 之所以选 B，是因为产品负责人把**编辑器工作流**与**原生 PC 体验**两项定为最高权重，而 B 在这两项均为满分、A 均为 3 分；按该权重加权后 B 反超。这不是推翻工程判断，而是把 A 路线的优势转化为 B 路线必须承担的 P0 技术门：可见性裁剪 PoC、headless 双客户端收敛、30Hz 确定性三样**先过再扩内容**，否则 B 的编辑器优势会被返工吃掉。

---

## 5. 成本与运维评估

| 项目 | 方案 | 费用 |
|---|---|---|
| 引擎 | Godot 4.8（MIT） | 0 |
| 语言/运行时 | GDScript（引擎内置）、Python 3.13 标准库 | 0 |
| 网络 | Godot 内置 ENet/WebSocket peer | 0 |
| 测试 | gdUnit4（MIT）、自建夹具、Python 校验脚本 | 0 |
| 数据库 | SQLite（本地文件） | 0 |
| CI | GitHub Actions 免费额度（需下载 Godot 编辑器/导出模板，流量成本注意） | 0（MVP 量级） |
| TLS | 仅 Web 通道需要：Let's Encrypt + Caddy | 0 |
| 服务器 | 公开测试时约 5–10 美元/月 VPS 量级；本地开发 0 | 可选 |
| 明确不选 | Photon/Colyseus Cloud/付费 CI/托管 DB/外部账号 | 避免 |

运维最小集：1 个 Godot headless 进程 + 1 个 Python loopback 持久化进程 + 1 个 SQLite 文件 + 每日备份 + 健康检查 + 版本一致性检查。**不引入外部账号体系**（早期房间昵称 + 服务端签发匿名 token）。

---

## 6. 决策分级

### 6.1 低风险可逆——专家团自行决定并记录

1. GDScript 强类型写法与 `gdtoolkit` 风格配置（回退：调整 CI 检查项）。
2. `NetTransport` 抽象与 ENet/WebSocket 通道实现（回退：换传输不改玩法层）。
3. Python sqlite3 旁路服务的接口形态（回退：换 GDExtension 或 Node/Drizzle）。
4. gdUnit4 版本与 CI 夹具脚本、目录结构、参数起点。
5. 房间参数（30Hz、插值 100ms、最大 4 人、实体上限 200）。
6. 剪影资源键注册表的短字符串命名（纳入协议版本）。

### 6.2 重大决策——需产品负责人拍板 / 知悉

| 编号 | 决策 | 状态 | 说明 |
|---|---|---|---|
| **D1** | 整体技术路线 | **✅ 已决策：B（Godot 4.8 原生）**，2026-12-19 | 本文即按此修订；A 转备选 |
| **D2'** | **客户端分发形态需重新评估**：B 路线下 ENet 不支持浏览器；MVP 按 PC 原生推进，若要 Web 必须新增 WebSocket 通道并做 PoC | **待拍板（不阻塞 PC MVP）** | 这是 D1 带来的新约束，不是推翻 D1；请在公开试玩前明确 |
| D3 | 是否引入付费托管或外部账号（Colyseus Cloud / Photon / Steam/EOS 登录） | 待拍板，MVP 不引入 | 当前全部不引入 |
| D4 | 正式上线时服务器所在地、数据留存与备份责任人 | 上线前评审 | 真实玩家数据与隐私 |
| — | **知悉项**：持久化采用 Python sqlite3 旁路进程，部署从 1 进程变 2 进程；无费用、无账号、可回退 | 专家团决定，已记录 | 见 §3.5 |

---

## 7. 版本事实与知识缺口

### 7.1 已核实（核对时间 2026-12-19，附来源）

- **Godot 4.8 为当前稳定版，2026-12-10 发布**。来源：godotengine.org 首页 "Latest releases / Godot 4.8 – Putting all the pieces together — 10 December 2026"。
- **dedicated server 导出**：导出预设选 "Export as dedicated server" 时自动添加 `dedicated_server` feature tag；可用 Strip Visuals / Keep / Remove 处理资源；Godot 4.0 起任意二进制支持 `--headless`；推荐用导出模板而非编辑器二进制跑服务器。来源：docs.godotengine.org/en/4.5/tutorials/export/exporting_for_dedicated_servers.html（4.x 中文页同述）。
- **高层多人 API**：`ENetMultiplayerPeer.create_server(port, max_clients)` / `create_client(address, port)`、`multiplayer.multiplayer_peer`、server ID = 1、`@rpc`、`rpc()` / `rpc_id()`、`peer_connected` 等信号。来源：docs.godotengine.org/zh-tw/4.3/tutorials/networking/high_level_multiplayer.html。
- **`MultiplayerSynchronizer` 逐 peer 可见性**：`public_visibility`、`set_visibility_for(peer, visible)`、`add_visibility_filter(Callable)`、`update_visibility(for_peer=0)`、`visibility_update_mode`；`MultiplayerSpawner` 按 synchronizer 可见性处理节点；Object/Resource 类型属性不支持同步。来源：docs.godotengine.org/en/stable（及 4.2/4.3/4.x）classes/class_multiplayersynchronizer.html。
- **`SceneMultiplayer`**：认证钩子 `send_auth` / `complete_auth` / `peer_authenticating` / `peer_authentication_failed`、`send_bytes(bytes, id, mode, channel)`、`server_relay`。来源：docs.godotengine.org/zh-cn/4.4~4.5/classes/class_scenemultiplayer.html。
- **`WebSocketMultiplayerPeer`（4.8 类参考）**：`create_client(url, tls_client_options=null)`、`create_server(port, bind_address="*", tls_server_options=null)`。来源：docs.godotengine.org/en/4.8/classes/class_websocketmultiplayerpeer.html。
- **Web 导出不能跑 ENet/UDP**：浏览器不暴露原生 UDP，需 WebSocket/WebRTC。来源：docs.godotengine.org/zh_TW/4.x/tutorials/networking/high_level_multiplayer.html（高层 API 使用 UDP）与浏览器能力事实；另有第三方综述佐证。
- **C# 平台限制**：Godot 4.2 起 C# 仅桌面与移动平台可用（Web 不支持）。来源：godotengine.org 首页 features#script。
- **gdUnit4 v6.2.3** 发布于 2026-11-01；支持 CI 命令行、JUnit XML；其 CI 已升级到 Godot 4.8.dev7。来源：github.com/MikeSchulze/gdUnit4/releases。**GUT 9.6.1** 要求 Godot 4.6。来源：Godot Asset Library asset/1709。
- **Colyseus Godot SDK**：官方标注 GDExtension beta、Native SDK 开发中且可能有破坏性变更、不支持 Godot Mono；v0.18.9 release asset 约 91.5 MB。来源：docs.colyseus.io/getting-started/godot、github.com/colyseus/native-sdk/releases。
- **本机环境**：`godot` / `godot4` 均不在 PATH，**未安装**；src/ 与 tests/ 目录为空。所有需运行引擎的验证项均标注未实测。

### 7.2 待核实（不臆造 API；核实前按"设计意图"处理）

1. **`MultiplayerSpawner` + `MultiplayerSynchronizer` 在 4.8 stable 下对三档可见性的实际行为**：尤其 band=0 时实体节点是否真的不在客户端场景树/收不到任何字段、`set_visibility_for` 切换后是否残留旧状态。核实方式：安装 4.8 后写最小 headless PoC，抓客户端包与节点树，存证到 `tests/integration/visibility/`。
2. **`replication_interval` / `delta_interval` 与 30Hz 固定步长的对齐**、网络处理帧与 `_physics_process` 的关系；核实方式：PoC 打点计时。
3. **`SceneMultiplayer` 认证钩子在 4.8 的精确调用时序**，以及重连时 peer ID 变化与 token 绑定的衔接；核实方式：4.8 类参考 + 双客户端重连测试。
4. **gdUnit4 v6.2.3 对 4.8 stable 的兼容性**（其 CI 用的是 4.8.dev7）；核实方式：安装后跑空测试套件。
5. **headless 双客户端夹具的 CLI 参数组合**（`-s` + `SceneTree` 脚本、端口隔离、`--check-only` 边界）；核实方式：官方文档命令行教程 + 实跑。
6. **ENet 加密/认证方案**：是否可用 DTLS 或需要应用层加密；公开部署前必须核实。
7. **C# .NET dedicated server 导出模板细节**（若未来启用 C#）；核实方式：Godot .NET 文档 + 实导。
8. **Python 旁路 HTTP 调用在 Godot 4.8 `HTTPClient` 上的 headless 行为**；核实方式：最小连通测试。
9. **2D 渲染性能**：SubViewport 半分辨率遮罩、LightOccluder2D、逐光源 shader 在目标 PC 上的真实开销；本机无 Godot/显示环境，未验证；由 art-director 在可视环境实测，性能预算仅作目标值。
