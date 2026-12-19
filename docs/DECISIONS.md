# DECISIONS — 重要设计与技术决策记录

> 记录原则：重要决策及变更及时记录，确保会话中断、智能体更换或上下文丢失后项目仍可推进。
> 每项决策注明：编号、决策内容、状态、理由、替代方案、决策人、日期。

---

## 决策分级规则

- **低风险可逆**：专家团自行决定并记录（技术子选型、目录结构、参数起点等）。
- **重大决策**：需产品负责人拍板（核心定位、整体技术路线、付费服务/外部账号、不可逆操作、上线等）。

---

## A. 专家团已自行决定的技术决策（低风险可逆）

| # | 决策 | 理由 | 替代方案 / 回退路径 | 日期 |
|---|---|---|---|---|
| A1 | Phaser 4.x 使用稳定子集（Sprite/Text/Tilemap/Camera/Arcade Physics） | 2D 一等公民、光照能力补齐、浏览器自验证闭环最短 | 遇阻塞回退 Phaser 3.90；渲染层隔离 | 2026-12-19 |
| A2 | TypeScript strict + `src/shared` 纯函数共享层 | 一份协议类型两端 import，杜绝状态机漂移；核心规则可单测 | 不用纯 JS（放弃类型安全） | 2026-12-19 |
| A3 | Colyseus 0.18 房间制权威服务器，30Hz 固定步长 | 房间/增量同步/StateView 开箱即用，服务端权威默认，自托管免费 | 自研 Socket.IO 为极端后备；K8s/Serverless 属过度工程 | 2026-12-19 |
| A4 | SQLite + Drizzle 持久化，事务 + `sessionId+extractionId` 幂等 | 低频写入足够、零额外服务、可平移 PostgreSQL | 纯 JSON（不选，并发/事务自研 bug）；@colyseus/database（后续选项） | 2026-12-19 |
| A5 | 三层测试：Vitest / @colyseus/testing / Playwright + tsc 类型门 | 无 GUI 可自验证，覆盖纯逻辑/双客户端/浏览器 E2E | 不用 Jest（ESM/TS 配置繁琐）；不靠手工联机充当验证 | 2026-12-19 |
| A6 | 单进程 Node + Docker Compose + Caddy TLS；本地零成本 | 1–4 人小房间无需微服务 | Colyseus Cloud / Photon（付费，不选） | 2026-12-19 |
| A7 | 客户端先 Web 版，Tauri 2 桌面壳后续 | 不阻塞 MVP；Tauri 包体小、无 Chromium 捆绑 | Electron（体积大）；原生 Godot（换引擎路线） | 2026-12-19 |
| A8 | 可见性 L0/L1/L2 = 三档服务端数据授权；`band` 服务端每 tick 下发 | 防透视；避免判定与画面错位；合作成为信息获取的物理前提 | StateView 字段裁剪能力不足时，改用两个集合 + 事件切换 | 2026-12-19 |
| A9 | 灯开关是服务端权威；闪烁可访问性只降视觉振幅 | 灯影响敌人感知与异常触发，必须权威；防"关闪烁作弊"+光敏保护 | — | 2026-12-19 |
| A10 | L1 队友身份用非颜色形状徽记（`identityMark: 1\|2\|3\|4`） | 修复"靠配色认队友"与"L1 无颜色"冲突；配色降为 L2 辅助 | — | 2026-12-19 |
| A11 | MVP 直接支持 1–4 人全谱系 | 技术已支持，验证更充分 | 只打磨 2 人（待 D3 确认） | 2026-12-19 |
| A12 | 评审强度 lean：立项只调概念/系统/技术/美术四线 | 避免全员参与所有讨论；音频/QA/发布按阶段接入 | — | 2026-12-19 |

---

## B. 待产品负责人拍板的重大决策

| # | 决策 | 状态 | 专家团建议 | 影响 | 决策期限 |
|---|---|---|---|---|---|
| **D1** | 整体技术路线：A（TS+Phaser 4+Colyseus，45/50）vs B（Godot 4.8，36/50）vs C（Unity 6，33/50） | **✅ 已决策：选 B（Godot 4.8 原生）**，2026-12-19 产品负责人拍板 | 专家团原建议 A；用户基于编辑器工作流与原生桌面体验权重选 B | 技术线四份文档按 B 路线重写；可见性裁剪需自建；A 转为备选 | 已定 |
| **D2'** | 客户端分发（B 路线重开）：PC 原生 only / 还是也要 Web | 待拍板（MVP PC 原生不阻塞） | 先 PC 原生；若需 Web 须加 `WebSocketMultiplayerPeer` 专项 PoC（ENet 走 UDP，浏览器无法连接） | 玩家获取方式、品牌、Steam 路径；原 D2"先 Web 后 Tauri"随 A 方案作废 | 公开试玩前 |
| **D3** | 是否引入付费托管/外部账号：Colyseus Cloud、Photon、Steam/EOS 登录 | 待拍板（MVP 先不引入） | 当前全部不引入 | 持续费用、外部账号与合规义务 | 公开试玩/上线前 |
| **D4** | 上线时服务器所在地、真实玩家数据留存与备份责任人 | 待拍板 | 上线前单独评审 | 隐私与合规 | 正式上线前 |
| **D5** | 队伍规模重心：MVP 打磨 2 人 vs 直接 1–4 人 | 待拍板（建议已按 A11 推进） | 直接 1–4 人 | MVP 复杂度 | 阶段④试玩前 |
| **D6** | 死亡惩罚强度：仅损失本局收益 vs 损失部分跨局知识/装备 | 待拍板 | 先"仅本局损失" | 留存与分量平衡 | 阶段④试玩前 |
| **D7** | 恐怖尺度：严格零 jump scare vs 允许少量突发声光 | 待拍板（默认零 jump scare） | 严格零 jump scare | 内容边界 | 阶段⑤制作前 |
| **D8** | 对讲机形式：游戏内语音 vs 文本/预设语音 | 待拍板 | 需权衡社交体验与 moderation 成本 | 社交型玩家满意度、合规 | 阶段⑤制作前 |
| **D9** | 美术方向：色彩基调冷青灰 vs 琥珀锈色；可访问性 Standard vs Comprehensive | 待拍板（建议 Standard 打底） | 冷青灰 + Standard | 视觉风格与成本 | 阶段⑤制作前 |

> D1 已拍板为 B（Godot 4.8 原生），阻塞解除，技术线按 B 路线重写。D2/D3 须随路线切换重新审视：D2 原"先 Web 后 Tauri"不再适用（Godot 原生即桌面），D3 的 Colyseus Cloud 已随 A 方案一并排除。其余决策可用默认项推进 MVP，不阻塞开发。

### D1 变更的连带影响（2026-12-19）

- A 方案的 A3（Colyseus 权威房间）、A6（Node + Docker Compose 部署）、A7（Tauri 桌面壳）随路线切换失效，由 engineering-lead 在重写文档中给出 Godot 对应结论。
- 跨领域契约（可见性三档数据授权、灯权威、silhouetteId 剪影资源键、非颜色徽记等）**不随引擎变更**，是玩法层语义，新架构必须照样支撑。
- 原 A 方案文档作为决策依据保留在 Git 历史中，不删除。

---

## C. 已授权并执行的协作事项

| # | 事项 | 状态 | 日期 |
|---|---|---|---|
| C1 | Git 版本控制，远端 `LOAFER288/Anomaly-Recovery-Bureau`，origin 已关联 | 执行中 | 2026-12-19 |

---

## D. ADR 技术决策记录（实测驱动）

### ADR-001：可见性裁剪改用逐客户端 payload（`send_bytes`），弃用双 `MultiplayerSynchronizer`

- **状态**：✅ 已采纳（2026-12-19，Sprint1 可见性 PoC 实测后）
- **背景**：立项架构 `overview.md` §3.4 设计的可见性裁剪方案为"每实体挂 L1Sync/L2Sync 双 `MultiplayerSynchronizer` + `MultiplayerSpawner` 逐 peer 可见性"。Sprint1 用真实 Godot 4.8 headless 三进程（1 服务端 + 2 客户端）实测后，结论与设计不符。
- **实测证据**（可复现，`bash tests/integration/run_visibility_poc.sh sync|fallback`）：
  - 双同步器方案：band=0 确实不下发/不生成（PASS），band=2 完整（PASS），切换无残留（PASS）；但 **band=1 时客户端仍收到完整 L2 字段**（`surface=L2_SURFACE_MARKER` 等，bad_b1=9~10/10，两客户端一致）→ 违反"L1 仅 stub"契约，**不可作为信息保密边界**。
  - `visibility_update_mode=VISIBILITY_PROCESS_NONE` 下必须先 `update_visibility(peer)` 再 `set_visibility_for(peer,bool)` 才生效；`SceneMultiplayer.peer_packet` 在 4.8 实测为两参 `(peer_id, PackedByteArray)`。
  - 回退方案（服务端 `send_bytes(bytes, peer_id, RELIABLE, 0)`，band=0 一字节不发；客户端 `peer_packet` 收包）：四条断言全 PASS——L0 无包无节点、L1 仅 stub 九键（t/tick/band/id/stub_x/stub_y/silhouetteId/facingBand/identityMark，133B）、L2 完整字段（268B）、band 2→0 无残留。
- **决策**：**正式路线采用逐客户端 payload**；双同步器方案作为已否决 PoC 保留证据，不在正式代码启用。跨领域契约（L0/L1/L2 三档数据授权、band 服务端每 tick 下发）**不变**。
- **待办**：按此重写 `overview.md` §3.4 / `protocol.md` §3.3 / `risks.md` 相关条目；正式实现把 JSON 快照换紧凑二进制+差量，明确 30Hz tick 对齐与重连全量快照；修复 runner 退出码（sync 模式客户端 FAIL 但 rc=0 导致 runner 假 PASS）；修复 PoC 退出时 CanvasItem/ObjectDB 泄漏警告。
- **未验证**：30Hz 与 replication_interval 精确对齐（K6）；真实抓包（PoC 用服务端 bytes=0 日志 + 客户端 packets=0 采样）。
- **决策人**：主理人（据 engineering-lead 实测结论）；属低风险可逆技术决策，记录备查。

### ADR-002：异常规则引擎 PoC 的占位数值与实现假设（待设计侧复核）

- **状态**：⚠️ 占位假设，待 design-strategist 复核（2026-12-19，S1-9 实测后）
- **已实现**：`signal_bus.gd`（每 tick 上限 64、级联深度 8）+ 数据驱动 `anomaly_engine.gd` + 回声罐/噤声偶两个定义；28/28 断言 PASS（确定性、规则行为、级联有界）。
- **技术口径已统一**：`maxCascadeDepth` 起点定为 **8**（原 overview 写 64，已改）；`UNITS_PER_METER=32.0` 为占位，需与地图 cellSize 对齐。
- **待设计确认的实现假设**（工程侧按 GDD 字面 + 合理占位做的，未擅改 GDD）：
  1. 回声罐回放强度 `原强度×(1-0.6)=0.4`，失真只改强度（GDD 未给公式）。
  2. 回声罐"记录最近 10s + 30s 回放"字面实现——若末次声音距回放 >10s 记录窗清空则无回放；是否应为"录制段"待确认。
  3. 噤声偶延迟释放窗口 5–15s、爆音强度 1.0 为占位。
  4. 同类共享冷却对回声罐生效（多罐聚集时全局 30s 只回放一次）。
  5. 噤声偶范围内 voice 整条被抑制（范围内外都收不到）——若只需范围内听不到需改定向过滤。
  6. 脱离区域 5s 失效、回区域立即恢复（无滞回/无重激活冷却）。
  7. 组合规则（synergies/conflicts）未实现，留 TODO。
- **决策人**：主理人（技术占位，非最终数值）；数值调平在阶段④试玩。
