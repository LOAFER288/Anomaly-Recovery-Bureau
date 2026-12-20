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

- **状态**：✅ 已由 design-strategist 复核并收口（2026-12-19，S2-DESIGN，见 ADR-003 与 `docs/gdd/graybox-mvp-spec.md` §9）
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

### ADR-003：Sprint2 灰盒单局口径与协议 v2 增量（设计规格收口 + 主理人拍板）

- **状态**：✅ 已采纳（2026-12-19，S2；设计侧 `docs/gdd/graybox-mvp-spec.md` 为灰盒唯一执行口径）
- **ADR-002 复核结论**（design-strategist，详见 spec §9）：①失真只改呈现、不改类型、不减 AI 响应；②回声罐录音改 **latch**（取最近一条，删 `RECORD_WINDOW_S=10`）；③噤声偶 5–15s / 1.0 爆音采用；④共享冷却采用（全局 30s 只放 1 个，按 id 字典序顺延）；⑤voice 整条 drop 采用；⑥脱离 5s 采用；⑦手势改 `HOLD=24` / `CD=15`、`seen_seqs` 300 条滑窗、identityMark=会话序号；⑧cascadeDepth=8 采用。
- **灰盒核心口径（相对 Sprint1 占位的调整）**：撤离窗口固定 t=300s 开 / t=540s 关（关窗未撤离=失败）；**登载协议**（窗口开 + 所有在线玩家在撤离区 + ≥1 站立，单人房例外，通过后全员同 tick 撤离）；任务 5 件异常（`targetCategory` 随机，带出 ≥2 且含目标 ≥1 → +20）；手电 100 电量 / 0.4 per s / 4 档（电量客户端本地推算、不进协议）；负重 `v=120×(1−0.35×clamp(W_eff,0,10)/10)×(1.2 若持浮石)`、3 槽 10kg；倒地 2 击、掉落全部携带物、2m 内 3s 救起；敌意实体「听伥」每局 1 只、刺激打分优先级与听觉/视觉公式按 spec §5；连锁停电 12s/房 不恢复、窗口开启即首跳闸；回声潮 N≥100 → 30s 重播 ×2；镜苔 0.5s 蓄能→假光 160u/0.6→2s 余辉→6s 冷却；浮石持者 ×1.2、每 5s 共振 0.30→0.80、静置 2m 内 W_eff×0.5。
- **协议增量（PROTOCOL_VERSION 1→2）**：
  - P1 `INTENT_KINDS` 加 `drop`、`speak`（预设喊话 → `sim.speak` 产生 voice 0.5）；P2 `NOISE_KINDS` 扩为 9 类 `step/replay/burst/resonance/trip/tide/impact/rescue/voice`；P3 `SettlementSummary` 加 `unlocks: string[]`（`settle.py` 同步）；P4 `mission.id = "m_recover2:<targetCategory>"`；P5 `mission.countdown` = 距下一个任务时间节点秒数。`roomStatic` 扩为 14 字段（`rooms/colliders/extraction/size`，只发几何不发实体）。
  - **P6（主理人拍板）**：镜苔假光源对外 payload 的 kind 映射为 `fluorescent`（服务端内部仍记 `fake`，对外契约灯 kind 仅 `flashlight/fluorescent/emergency`），避免客户端凭 kind 识破假光。
- **其他拍板**：死亡惩罚 = 仅损失本局收益（D6 默认确认）；灰盒语音 = 预设喊话/文字产生 0.5 voice（D8 正式形式仍待产品负责人）；成长钩子 = 带出 ≥2 件解锁 `battery_pack`（初始电量 100→150，灰盒进程内按昵称持久化）。
- **与 GDD 的简化（Δ1–Δ22）**：无门/无 toggleLight/无普通物资线索物/无敌意共鸣与空间漂移/单只敌人/双人运输改为登载协议等，spec §10.2 全表；正式版再逐项补回。
- **未验证**：灰盒真实玩家试玩（阶段④ Go/No-Go）、10 人验收（spec §8）、GPU 光照分项耗时、非 960×540 分辨率。
- **决策人**：主理人（P1–P6、死亡惩罚、黑盒触发、灰盒语音）；设计数值由 design-strategist 负责，可调。

### ADR-004：S2-HARDEN 收尾（voice 噪声类、剪影滑窗修复、gdUnit4 vendor、CI 接入）

- **状态**：✅ 已采纳（2026-12-19，S2 收尾）
- **`NOISE_KINDS` 定为 9 类**：`step/replay/burst/resonance/trip/tide/impact/rescue/voice`（`speak` 意图的 voice 事件走同一公开噪声通道；e2e 断言严格 `∈ NOISE_KINDS`，无特判）。`PROTOCOL_VERSION = 2` 不变。
- **缺陷修复**：`game/server/silhouette.gd::process_gesture` 曾每次 `seen_order[session] = []` 清空 → `SEEN_SEQ_WINDOW=300` 裁剪永不生效；改为仅在缺失时初始化。新增 `tests/integration/silhouette_window_poc.gd`（13 条）并接入 `run_silhouette_poc.sh`；已对照验证旧实现会被断言抓住（300 条后 order=1 等）。
- **gdUnit4**：上游 master（v7.0.0；v6.2.x 仅兼容到 Godot 4.7.1）vendored 到 `addons/gdUnit4/`（仅运行所需 275 文件，不启 EditorPlugin，CLI 模式）；`tests/unit` 3 套件 **16/16 PASS**（`bash tests/integration/run_gdunit4.sh`）。
- **CI**：`.github/workflows/ci.yml` 保留 schema job；Godot 条件 job 新增 `run_raid_sim_poc.sh`（SKIP_REGRESSION=1）、`run_graybox_e2e.sh`、`run_reconnect_poc.sh` 与 gdUnit4 实跑步骤；窗口类（view_poc diag / client smoke）因无显示不入 CI。**GitHub runner 未实跑**（仅本地等价命令）。
- **总回归**：`tests/integration/run_all.sh`（10 步，全量 ≈246s；`--skip-e2e` ≈97s）。主理人独立复跑：`[ALL] RESULT PASS (all steps green)`，246s。
- **本机注记**：git-bash 直启 Godot console exe 偶发 `rc=127`；脚本支持 `GODOT_BIN=<shim>` 覆盖（`/tmp/godot_shim.sh`: `exec "<exe>" "$@"`）。
- **未验证**：GitHub Actions runner、4 人满员长时稳定性、真人键鼠手感、GPU 性能剖析。

### ADR-005：S3-1 本地预测正式接入客户端（colliders 注入 + 负重移速本地重算）

- **状态**：✅ 已采纳（2026-12-19，Sprint3）
- **问题**：Sprint2 客户端本地玩家直接跟随权威坐标（30Hz 跳点 + 相机平滑），原因是 `prediction.gd` 和解时重建的 world 没有 colliders，贴墙滑行无法收敛。
- **决策**：`prediction.gd::set_colliders(roomStatic.colliders)` 注入同一份 AABB 几何（16u 墙厚）；`on_authority` 重建 base world 时带上 colliders、`carrying/healthBand/flashlightOn`，按 `ackSeq` 丢弃已确认输入并重放未确认输入；负重移速用 `ArbBalance` 常量 `speed_mult_for()` 本地重算（与服务端 `_update_carry_modifiers` 同式，省略浮石静置光环，由和解吸收差异）。
- **客户端节拍**：`game_client.gd` 输入与预测统一按 30Hz（`Protocol.TICK_RATE`）产出（原 60Hz 每帧发送与 30Hz 步长失配）；仅 `phase=="active"` 预测，`prepare/extracting/settled` 用 `reset_to()` 跟随权威并清残差；`my_pos = render_position()`（预测 + 平滑残差），相机 lerp 与 `ArbLightingLayer.set_view` 不变。
- **证据**：`tests/integration/run_prediction_wall_poc.sh` → **20/20 PASS**：900 tick 撞墙/滑行/换向 + 3 tick 延迟，逐 tick diff=0.00000、hard=0、预测-权威差 ≤ 12.05u（延迟上界 12.48u）、权威与预测全程不穿墙；对照组（无 colliders）穿墙 172u 证明碰撞分支被触发；`speed_mult_for` 与服务端 `speedMult` 逐值一致（8kg=0.72、持石=1.2、倒地=0）。
- **未验证**：真人键鼠手感（本地预测体感；输入采样 30Hz 是否可接受待试玩）、远端插值无改动。

### ADR-006：D2' 定案（Web 通道可行）——`--transport=ws` + 导出模板安装 + 导出实测

- **状态**：✅ 已采纳（2026-12-19，Sprint3；产品负责人确认 D2' 按"先做 Web 通道专项 PoC"推进）
- **D2' 结论**：**Web 通道可行，保留双传输**。`raid_room_server.gd` / `game_client.gd` / `game_bot.gd` / 探针新增 `--transport=enet|ws`（默认 enet）；ws 走 `WebSocketMultiplayerPeer.create_server(port)` / `create_client("ws://host:port")`，消息层完全不变（`send_bytes` JSON、逐客户端 payload、同端口号），`PROTOCOL_VERSION = 2` 不变。
- **证据**：`tests/integration/run_ws_transport_poc.sh` → **PASS**：`[SERVER] TRANSPORT mode=ws`；WS 探针收到 `WELCOME`；WS 机器人（`--transport=ws --role=A`）完整打完一局并 `SETTLE total=40 unlocks=["battery_pack"]`、`UNLOCK_GRANT persisted`，exit 0、settledEvents=1。
- **导出模板**：Godot 4.8 stable 官方 `Godot_v4.8-stable_export_templates.tpz`（1.35GB，36 文件，`version.txt=4.8.stable`）已安装到 `%APPDATA%/Godot/export_templates/4.8.stable/`（约 2.0GB；含 `windows_*`、`web_*`（含 `web_nothreads_*`）等）。仓库新增 `export_presets.cfg`（Windows Desktop + Web，排除 `tests/ docs/ tools/ addons/ *.md design/ production/`；`build/` 仍 gitignore）。
- **导出实测**（headless `--export-release`，2026-12-19）：
  - Windows Desktop → `build/windows/AnomalyRecoveryBureau.exe`（单文件 104,905,944 B，embed pck）exit 0。
  - Web → `build/web/index.html` + `index.wasm`（32,012,415 B）+ `index.pck`（361,160 B）+ `index.js`，exit 0。
- **未验证**：导出后的 Windows exe 未做运行时冒烟、Web 构建未在浏览器中实加载联机（浏览器连接 `ws://` 服务端的行为未实测）；Web 版需在 HTTPS 页面下用 `wss://` 或反代，本次未做部署层验证。

### ADR-007：S3-2 跨局解锁持久化（`profile_unlocks`）+ 产品负责人批量拍板

- **状态**：✅ 已采纳（2026-12-19，Sprint3）
- **问题**：Sprint2 的 `nickname_unlocks` 仅在进程内记录，从未在加入时生效；`settle.py` 也无跨局档案表。
- **决策**：`settle.py` 新增 `profile_unlocks(nickname, unlock, granted_at, PK(nickname, unlock))` 表与 `unlock_grant` / `unlocks` 两个 op（幂等 `INSERT OR IGNORE`、昵称 1–24 字符校验）；服务端加入新玩家时读 `unlocks`，含 `battery_pack` → `sim.apply_unlock_battery(sid, FLASHLIGHT_BATTERY_INIT_UNLOCKED=150)`；成功撤离并把 `unlocks` 写入账本后调 `unlock_grant` 落库。旁路调用统一为 `_run_sidecar(request)`。
- **证据**：`tests/integration/run_unlock_persist_poc.sh` → **PASS**：`unlock_ops_check.py` 12/12；真服务端 + 登录探针：预置 `vet` → `PROFILE nick=vet unlocks=["battery_pack"] batteryInit=150.0`、`WELCOME ... batteryInit=150`；`rookie` → `batteryInit=100`；灰盒 e2e 日志出现 `UNLOCK_GRANT nick=botA unlocks=["battery_pack"] ok=true persisted=["battery_pack"]`。
- **产品负责人批量拍板（2026-12-19 消息："你说的这些我都确定"；并授权除真人试玩外不再逐项请示）**：D2' 做 Web 通道专项 PoC（→ 已做，结论见 ADR-006）；D5 队伍 1–4 人（沿用）；D6 死亡仅损失本局收益；D7 严格零 jump scare；D8 游戏内语音暂不做，用文本/预设喊话（`speak`）；D9 冷青灰基调 + 可访问性 Standard；安装导出模板并启动 Sprint3。后续普通技术/设计决策由主理人与专家团自决并记 ADR，仅在真实试玩/外部凭据/不可逆操作等场景请示。
- **全量回归**：`bash tests/integration/run_all.sh` → **13 步 408s 全绿**（schema/anomaly/prediction/pred_wall/net/intent_settle/silhouette/visibility/raid_sim/unlock_persist/e2e/ws_transport/reconnect）。
- **未验证/遗留**：`settle.py` 仍在 tick 内同步调用（S4 候选：旁路线程化）；回声潮对异常内部噪声的二次放大未做；导出后二进制运行时冒烟未做。

### ADR-008：S3-6 导出产物运行时实测 + Web 浏览器实加载（修复 Web 中文缺字）

- **状态**：✅ 已采纳（2026-12-19，Sprint3 补测）
- **背景**：ADR-006 只验证了导出 exit 0，未验证产物能跑。
- **Windows exe**：`build/windows/AnomalyRecoveryBureau.exe`（112.5MB 单文件，内嵌字体后增大）直连 ENet 服务端：`--auto-walk=1` 走到 active、截图 960×540 mean=0.074、exit 0，服务端 `JOIN`；截图目检 HUD/手电锥/视野正常。
- **Web 构建**：Godot 4.8 Web 导出为单线程（`single-threaded, no GDExtension`），仍要求 COOP/COEP 响应头（`ensureCrossOriginIsolationHeaders:true`）。`game_client.gd` 增加：`OS.has_feature("web")` 时默认 `transport_mode=ws`、`host=window.location.hostname`，页面 `https:` 时 `wss://`。用真实 Chrome（Playwright-Core CDP，headless + SwiftShader WebGL）加载 `build/web/index.html`：控制台出现 `[CLIENT] CONNECTED → WELCOME → ROOMSTATIC → STATE_FIRST`，服务端 `TRANSPORT mode=ws` + `JOIN`。
- **发现并修复的缺陷**：Web 首测 HUD 中文全部为方框——`SystemFont` 在浏览器环境取不到系统 CJK 字体。改为内嵌 `game/client/assets/fonts/NotoSansSC-Regular.otf`（8.3MB，OFL 1.1，附 `LICENSE-OFL.txt`），并把该字体不含的 `▸` 改为 `·`；复测 Web 与桌面截图中文渲染完整。代价：Web pck 361KB→7.96MB，exe 104.9→112.5MB。
- **测试脚本**：`tests/integration/run_export_runtime_smoke.sh`（+`export_smoke/{coi_server.py,web_cdp_check.js}`）→ **12/12 PASS**（A: exe 6 条；B: Web 6 条）。依赖桌面会话 + 本机 Chrome + playwright-core；不入 CI。
- **回归**：字体替换后 `run_graybox_client_smoke.sh` 仍 PASS（mean=0.0787，截图中文正常）。
- **未验证**：Firefox/Safari、移动端浏览器、HTTPS/wss 线上反代部署、Web 端键盘输入/音频实听、导出 exe 在无 Godot 环境机器的首次启动。

### ADR-009：S4-1 回声潮二次放大——异常引擎内部噪声也过潮变换

- **状态**：✅ 已采纳（2026-12-19，Sprint4）
- **问题**：`graybox-mvp-spec.md` §4.6 规定潮期间「每条 `type∈{noise,voice}`、`intensity≥0.3`、非潮重播的信号」放大 ×2、失真 +0.5、方向 ±2 档并排程 2 条重播；但旧实现只在 `env.step` 阶段 5 处理玩家原始噪声，异常引擎 `on_tick` 产出的内部噪声（回声罐回放、噤声偶爆音、浮石共振）在阶段 6 直接入总线，绕过了潮变换（S3 遗留 TODO）。
- **决策**：
  - `anomaly_engine.step(bus, tick, dt, rng, emit_filter = null)` 新增可选 `emit_filter`：`on_tick` 产出先 `_normalize`，再过 `emit_filter` 后 `bus.push(..., 0)`；默认 null 时行为与旧版一致（既有单测/调用点不变）。
  - `RaidSim` 阶段 6 注入 `Callable(env, "apply_tide_to_emission")`；`ArbEnvAnomalies._tide_transform(sig)` 统一变换（原始噪声循环与内部噪声共用）：符合条件 → 强度 ×2（上限 1.0）、`distortion += 0.5`（上限 1.0）、`dir_offset` RNG ±2 档、排程 `elapsed+0.25s/+0.75s` 各 1 条 `kind="tide"`、`tide_replay=true`、`intensity=min(1,原×2)`、位置=原位+独立随机方向 64u、origin 保留。RNG 取数顺序与旧原始噪声路径一致（dir_offset → 2 次位移），旧路径逐 bit 不变。
  - 豁免：`tide_replay=true`、非 noise/voice、`intensity<0.3` 原样返回且不排程；`on_signal` 反应器当前不产 noise/voice，未加过滤。
  - 时序：潮由 `observe_final_signals` 在引擎之后判定，故**触发当 tick** 的内部噪声不放大；从下一 tick 起生效。
- **证据**：`tests/integration/run_tide_secondary_poc.sh` → **11/11 PASS**（对照无潮共振 0.30 无重播；潮期 0.60、失真 0.50、dir=-1、2 条重播 tick 差 8/23、字段/64u 位置/阈值 0.2 不放大/`tide_replay` 豁免/爆音 1.0 截断仍 1.0 并排 2 条/同种子签名一致）；`run_raid_sim_poc.sh` 既有 **127/127** 不变。
- **未验证 / 风险**：潮期内部噪声（爆音 1.0 也追加 2 条 1.0 重播、共振重播）让潮更「吵」，强度与可读性需真人试玩调平；每 tick 64 条总线上限截断的极端场景未压测。

### ADR-010：S4-2 结算异步化——`settle.py` 旁路移出 30Hz tick

- **状态**：✅ 已采纳（2026-12-19，Sprint4）
- **问题**：`_settle_extraction`（成功撤离）与 `_handle_raid_end`（关窗失败/团灭/宽限没收）在 `_physics_process` 内同步 `OS.execute("python", settle.py …)`，每个玩家一次进程调用（2 人同 tick 约两次串行），阻塞 30Hz 固定步长；且解锁 `profile_unlocks` 需再起一次进程。
- **决策**：
  - 主线程 `_enqueue_settle(summary, deliver_sid)` 只写请求 JSON（`settle`，有解锁且在线时追加 `unlock_grant` 请求），`WorkerThreadPool.add_task` 在线程里 `OS.execute`+`JSON.parse_string`（`_exec_sidecar_raw`，不碰节点/场景树），用 `_sidecar_mutex` 串行化同一 sqlite 写入；结果写回 `box` 字典。
  - 主循环每 tick `_poll_settle_jobs()`：按 job_id 升序收割已完成任务（`is_task_completed` + `wait_for_task_completion`），`_complete_settle_job` 保持原日志格式（`SETTLE`/`SETTLE_ERROR`/`UNLOCK_GRANT`）、更新 `nickname_unlocks`、标记 `settled_sessions`、下发 `MSG_SETTLED`。
  - 收尾：`settled` 阶段 `_settle_jobs` 非空时不累计 `_settled_hold`（10s）；`_finish(reason)` 遇未完成任务转 `_finish_reason_pending`，任务清空后 `_drain_pending_finish` 再退出（含 `tick_limit` 等外部 reason）。
  - 同步 `_run_sidecar` 仅保留给 hello 时读 `profile_unlocks`（不在 tick 内）；`_persist_summary`/`_run_settle` 删除。**无协议/线格式变更**（`PROTOCOL_VERSION=2` 不变）。
- **证据**：
  - `tests/integration/run_settle_async_poc.sh` → **8/8 PASS**（`--window-open=2 --window-close=5`：探针收到 `SETTLED session=s_01 extractionId=x_s_01_0_fail total=0.0 penalties=1 reason=lost_cargo`；`SETTLE ... duplicate=false rows=1` 行先于 `PHASE_SETTLED outcome=failed`；10s 后 `DONE reason=settled_hold`；sqlite `rows=1`；无 `SETTLE_ERROR/PERSIST_ERROR`）。
  - `run_graybox_e2e.sh` 既有 **99/99** 通过（2 bot 同 tick 撤离：EXTRACT 4327 → 两条 SETTLE duplicate=false → PHASE_SETTLED 4361 → DONE 4660；账本 2 行）；`run_unlock_persist_poc.sh`、`run_ws_transport_poc.sh`、`run_reconnect_poc.sh` 全绿；总回归 `run_all.sh` **15 步 446s 全绿**；gdUnit4 **16/16**。
- **未验证 / 风险**：4 人满员同时结算 + 高并发未压测；sidecar 挂起无超时看门狗（任务不返回会一直不进入收尾保持，需后续加超时与降级）；`hello` 读取 `profile_unlocks` 仍为同步进程调用（不在 tick 内，暂留）。

### S4-0：真人试玩首轮记录（作者自测，不计入验收样本）

- 2026-12-19 作者本人（已知全部规则、非盲测）通过导出 exe 连本机服务端试玩 2 场：`owner_solo_01` 作废空局（窗口 110s 被关、0 操作）；`owner_solo_02` 中途退出（128.2s、仅拾取 1 件浮石、试 5 种手势 + 13 次喊话 + 丢弃/重取，2:07 关窗，未到撤离窗、无结算）。归档见 `playtest/sessions/`。
- 结论：仅证明导出 exe 的规范时长联机与输入链路可用；**不构成 §8.4 任何验收数据**，10 名外部真人试玩仍待执行。作者随后指示「继续开发」，本 Sprint 按授权推进 S4-1/S4-2。


### ADR-011：S5-1 结算 sidecar 超时看门狗——降级收尾 + 孤儿任务回收

- **状态**：✅ 已采纳（2026-12-19，Sprint5）
- **问题**：ADR-010 遗留——`WorkerThreadPool` 里的 `settle.py` 若挂起（python 卡死/磁盘抖动/sqlite 锁），任务永不返回 → `_settle_jobs` 永不为空 → `_settled_hold` 不累计、`_finish` 永远转 `_finish_reason_pending` → 服务端不收尾，客户端也收不到 `MSG_SETTLED`。
- **决策**：
  - `BAL.SETTLE_TIMEOUT_S = 10.0`（基础设施超时，不属 §9.2 玩法数值）；CLI `--settle-timeout-s=` 可覆盖（`≤0` 关闭看门狗）；非默认值打印 `TEST_OVERRIDE settle_timeout_s=`。
  - 入队 job 记录 `enqueued_tick`。`_poll_settle_jobs` 对 `tid>=0` 且未完成、`tick - enqueued_tick ≥ round(timeout×30)` 的任务：打 `[SERVER] SETTLE_TIMEOUT jid= session= tick= waited_ticks= timeout_s=`；`task_id` 转入 `_orphan_settle_tasks`；用合成失败 box（`{settle:{ok:false,error:"sidecar_timeout after Xs"}}`）走既有 `_complete_settle_job` 错误分支 → `SETTLE_ERROR … detail=sidecar_timeout after Xs`；在线会话仍收到降级摘要 `MSG_SETTLED`（附可选键 `settleError`，**正常路径不出现**；`PROTOCOL_VERSION=2` 不变），标记 `settled_sessions`；离线归档路径（`deliver_sid==""`）只记日志不发送。
  - 收尾不再等孤儿：`_settle_jobs` 清空后 `_settled_hold` 正常累计 10s → `DONE reason=settled_hold`。孤儿任务自然结束后由 `_reap_orphan_settle_tasks` 观察到 `is_task_completed` 时 `wait_for_task_completion` **恰好一次**回收并打 `SETTLE_TIMEOUT_DONE task= tick= timeouts=`；`DONE` 之后不再轮询。
  - 测试夹具 `tests/integration/sidecar_hang_proxy.py`（仅测试用）：`op=settle` 挂起 `ARB_HANG_S` 秒后回迟到失败，其余 op 透传真实 `settle.py`。
- **证据**：`tests/integration/run_settle_timeout_poc.sh` → **17/17 PASS**（`--settle-timeout-s=1`）：
  - 场景 A（挂起 4s）：探针 SETTLED `total=0 penalties=1 reason=lost_cargo settleError=sidecar_timeout after 1.0s`；`SETTLE_TIMEOUT jid=1 session=s_01 … waited_ticks=30 timeout_s=1`；`SETTLE_ERROR … detail=sidecar_timeout after 1.0s` 恰 1 条（迟到结果被丢弃）；无成功 `SETTLE` 行；`SETTLE_TIMEOUT_DONE task=1 tick=552 timeouts=1`；DONE tick=751；账本 0 行；顺序 TIMEOUT(12) < PHASE_SETTLED(15) < 孤儿回收(16) < DONE(17)。
  - 场景 B（挂起 12s）：`PHASE_SETTLED tick=452`、`DONE tick=751`（差 299 tick = 10s 保持）；DONE 早于孤儿自然结束（≈tick 782）→ 收尾未被挂起 sidecar 阻塞；无 `SETTLE_TIMEOUT_DONE`（DONE 后不再轮询）；账本 0 行。
  - 既有 `run_settle_async_poc.sh` 仍 **8/8 PASS**、`run_exit_guard_poc.sh` **15/15 PASS**（探针日志追加 `settleError=` 字段，不影响旧断言）。
- **未验证 / 风险**：看门狗**不能杀**已挂起的 python 进程（`OS.execute` 无超时/取消）——挂起期间该工作线程与 `_sidecar_mutex` 仍被占用，之后排队的结算任务会逐个同样超时降级（日志按会话各打一条 `SETTLE_TIMEOUT`）；`hello` 时同步读 `profile_unlocks` 的 `_run_sidecar` 不在看门狗覆盖内（仍待异步化）。默认 10s 阈值为拍定值，未在慢盘机器上实测标定。

### ADR-012：S5-2 退出保护与撤离引导——关窗/Esc 退出确认 + 引导条 + 降级结算提示

- **状态**：✅ 已采纳（2026-12-19，Sprint5）
- **问题**：S4-0 作者自测 `owner_solo_02` 在 2:07 直接关窗：未到撤离窗、无结算、无任何提示（灰盒单局「撤离窗未开时退出」缺少保护与引导）。
- **决策**：
  - `game_client.gd`：`_ready` 置 `get_tree().auto_accept_quit = false`；`_notification(NOTIFICATION_WM_CLOSE_REQUEST)` → `_on_close_request()`：已结算或未入局（`session_id==""`）直接 `_quit(0)`；行动中（含 prepare/extracting）仅置 `menu_open=true` 并打 `[CLIENT] EXIT_GUARD window_close_blocked phase= tick= carrying= menu=1`（不退出、不断线；多人联机不暂停）。
  - `_unhandled_input`：浮层打开时只响应 Enter/KP_ENTER（`EXIT_CONFIRM phase= tick= carrying=` + `_quit(0)`）与 Esc（`EXIT_MENU open=false`），屏蔽其余按键；浮层关闭时 Esc 打开（`EXIT_MENU open=true`）；已结算仍 Enter/Esc 正常退出。
  - `game_hud.gd`（model 新增布尔 `menu`）：`_draw_guidance` 左下自身面板上方 420×46 引导条——prepare 准备倒计时；active 未开窗红字「撤离窗未开启（距开窗 N s）· 现在退出/关窗＝放弃本局，不结算」+ 携带数/任务条件；开窗后绿字「进入撤离区自动登载」或「你在撤离区内，等待全员到齐」；extracting「登载中…」；`_draw_menu` 居中退出确认浮层（当前相位/撤离窗/携带 + Enter 确认退出 + Esc 返回 + 联机不暂停提示）；`_draw_settled` 对 `settleError`（ADR-011）追加「本局未写入账本（…）· 请截图告知主持者」警示行；`_draw_hint` 补「Esc 退出确认」并上移至引导条上方（`y = vs.y - 184`）。
  - 无协议变更（`menu` 仅在本地 HUD model）。
- **证据**：
  - `tests/integration/run_exit_guard_poc.sh` → **15/15 PASS**：真实 `game_client.tscn` 在 `exit_guard_poc.gd` 中 headless 实例化连真服务端——`auto_accept_quit=false`；投递 `NOTIFICATION_WM_CLOSE_REQUEST` → `EXIT_GUARD window_close_blocked phase=active`、`menu_open=true` 未退出；`Input.parse_input_event` 发 Esc → `EXIT_MENU open=false`、仍在线且 state 计数 280→298 继续增长；再 Esc → `EXIT_MENU open=true`；Enter → `EXIT_CONFIRM phase=active` + `QUIT code=0`，探针进程 exit 0；服务端仅 JOIN + REJOIN_GRACE/EXPIRED，无 EXTRACT/SETTLE/SETTLE_ERROR，账本 0 行，`DONE reason=settled_hold`。
  - 目检截图（`tests/view_poc/hud_states_shot.gd`，窗口渲染假 model 驱动真实 HUD）：`tests/graybox_poc/out/hud_guidance_closed.png`、`hud_guidance_open.png`、`hud_menu.png`、`hud_settled_degraded.png`——主理人逐张目检，文字不溢出、不与自身/字幕面板重叠（首轮发现操作提示与引导条重叠，已上移修复并复拍）。
- **未验证 / 风险**：以投递 `NOTIFICATION_WM_CLOSE_REQUEST` 等价模拟关窗，未做 OS 级鼠标点关闭按钮的实测；Web 导出/浏览器无法拦截关闭标签页（仅 Esc 浮层有效，且游戏内 Esc 需页面先有键盘焦点）；引导条与浮层文案对真人可理解度待 §8.4 试玩反馈。

### ADR-013：S5-3 4 人满员并发结算与长局稳定性压测（兼修：撤离后输入缓冲堆积、机器人绕航点）

- **状态**：✅ 已采纳（2026-12-19，Sprint5）
- **问题**：ADR-010/011 遗留「4 人满员同时结算 + 高并发写库稳定性未压测」；S4 清单另列「4 人满员/长时稳定性」。
- **决策**：
  - **服务端** `_handle_input`：`settled_sessions.has(sid)` 或 `not sim.world["players"].has(sid)`（已撤离/未入局）→ 只推进 `last_seq` 后返回，不再写入输入缓冲。原因：撤离后到收到 `SETTLED` 之间客户端仍按 30Hz 发 1–3s 输入，而 world 中已无该玩家、缓冲只进不出，4 人实测 `s_04` 触发 `AUDIT bufferOverflow` ×7。
  - **机器人**（`game_bot.gd`，仅测试用）：`_goto` 航点推进阈值 16→18u，且「下一航点比当前航点近 4u 以上即推进」；新增 3s 无进展看门狗（距目标未拉近 6u 即换路 + 侧移，`goal_*` 字段）；`_work_tick` 取件 9s 靠不近 → 放弃该件 `ABANDON_FETCH`；扫描角 7s 到不了 → 跳过 `ABANDON_SCANPT`。原因：4 人首轮中 `botA1` 围绕 `r5` 扫描角航点打转约 220s（绕圈移动不触发旧「静止」卡住判定），其余 3 人在撤离区等到 `tick_limit` 超时。
  - **新回归** `run_fullroom_poc.sh` + `fullroom_check.py`：1 服务端（`--seed=7 --window-open=2 --window-close=300 --tick-limit=8400 --rejoin-grace=2 --enemy-count=0`）+ 4 机器人（2A+2B 错峰 0.3s，`--max-wall=290`）。**25 条断言**：4 报告 exit0 / 会话 s_01..s_04 / 徽记 1..4 / 同 seed / 2A+2B；4 人 SETTLED 无 `settleError`；JOIN×4、EXTRACT `missionComplete` 一致、SETTLE×4 `duplicate=false` 且累计 `rows` 为 1..4；每人 total == Σrecovered +（完成 ? 20 : 0）、无罚项、带出 ≥2 件者解锁 `battery_pack`；账本 rows=4、会话与逐人 total/extractionId 一致、总和一致、解锁按昵称落库；日志无 `SETTLE_ERROR/SETTLE_TIMEOUT/PERSIST_ERROR/PROFILE_ERROR/SCRIPT ERROR/ERROR`、无 `AUDIT`、无 `bufferOverflow`；`PHASE_SETTLED outcome=extracted`、`DONE reason=settled_hold outcome=extracted`、`DONE−PHASE_SETTLED∈[298,330]`、DONE tick 与 READY→DONE 墙钟×30 偏差 ≤2.5s。
  - 已接入 `run_all.sh`（18 步，`--skip-e2e` 时跳过 fullroom）与 `.github/workflows/ci.yml`（runner 未实跑）。
- **证据**：
  - 首轮（修 bot 前）：4 人 290s `wall_timeout`（code=3）失败，如实留档。
  - 修 bot 后第 1 次（修 `_handle_input` 前）：4 人同 tick 登载（tick 4811 `EXTRACT s_03 … missionComplete=true`），4 条 SETTLE rows 1→4（约 1.6s 内 4 个 python 串行落账完毕），`PHASE_SETTLED` 4859，`DONE` 5158，wall 172.2s、节拍偏差 0.26s；暴露 `AUDIT bufferOverflow session=s_04` ×7。
  - 修 `_handle_input` 后第 2 次：`EXTRACT s_03 x_s_03_4911_1 missionComplete=true tick=4911` → `SETTLE s_01 total=20` / `s_02 total=25` / `s_03 total=40 unlocks=["battery_pack"]` / `s_04 total=24` → `PHASE_SETTLED 4971` → `DONE 5270`；4 bot exit 0、4 份 SETTLED 无 `settleError`、账本 4 行合计 109、AUDIT=0、节拍偏差 0.34s；修正后的断言器对该次日志 **25/25 PASS**（两次运行物品归属不同——第 2 次 s_01 空手仅得 +20 奖励——断言按数据驱动口径判定）。最终 `run_all.sh` 18 步 **730s 全绿**中 fullroom 步骤 **25/25 PASS**（wall 187.69s：`EXTRACT s_03 x_s_03_5261_1 missionComplete=true tick=5261` → `SETTLE s_01 20 / s_02 25 / s_03 40 unlocks=[battery_pack] / s_04 24` rows 1→4 → `PHASE_SETTLED 5317` → `DONE 5616`）。
- **未验证 / 风险**：仅 seed=7、`--enemy-count=0`（听伥默认 1 在 4 人下未压测）；4 人同时断线/同时宽限过期未测；未注入磁盘/GC 秒级停顿；CI runner 未实跑。

### ADR-014：10 人试玩自动玩家彩排（排期种子册 + 会话号段 + 共用账本并发加固）

- **状态**：✅ 已采纳（2026-12-19，Sprint6）
- **问题**：产品负责人指示「试一下 10 人试玩吧」。§8.4 的 10 名外部真人只能由用户组织，作者无法代替；但 §8.1 的 15 场排期此前只存在于文档，从未实际跑过——种子怎么选、15 场共用一本账会不会撞 `sessionId`/幂等键、多服务端并发写 sqlite 是否稳定、跨局解锁在真实排期顺序下是否生效，都是未知数。另：本机实测 10 个 Godot 进程（5–6 个服务端）同时启动时，`settle.py` 出现 `attempt to write a readonly database`（WAL 最后一个连接关闭删 `-wal/-shm` 与新开连接竞争）与 `database is locked`，`SETTLE_ERROR` 导致该场降级失败。
- **决策**：
  - **彩排定位**：用 10 个 headless 自动玩家（`game_bot.gd --role=A|B`）按 §8.1 名单/局数分 3 波并发（10/10/6 人，波内 5/6/4 个服务端进程同时跑）实跑 15 场；**明确标注为彩排（rehearsal），不计入 §8.4 人工验收样本**，不产出 Go/No-Go 结论。`--enemy-count=0` 仅用于彩排确定性（bot 不会躲敌/救援），服务端打 `TEST_OVERRIDE`。
  - **种子册**（`tools/playtest/seed_dump.gd` + `make_seed_book.py` → `playtest/seed_book.md/json`）：名单 A1、A2（各 3 场单人）、P1–P4（4 对搭档各 2 场）、C（复用 B3a/B3b/B4a/B4b 1 场四人局）；随机重启搜索种子，要求 §8.4 #6 六项派生（房间数/拓扑/异常房/目标类别/停电起点/敌出生房）上：A 链相邻两局与各搭档两局 ≥4 项不同、C 与 P3/P4 各场 ≥3 项不同（规格门槛 ≥3）、15 场目标类别每类 2–5 场；第 9 次尝试命中（score=48），最终类别分布 echo_canister 4 / hush_doll 4 / mirror_moss 3 / negative_mass_stone 4；实际最小差异 4 项（A2_r2↔A2_r3、A2_r1↔A2_r3），其余 5–6 项。
  - **会话号段**：服务端新增 `--session-start=<N>`（默认 1 不变；只影响会话序号起点 `s_<N>`，不涉玩法/协议）；15 场分别用 `101/201/…/1501` 段，26 个 `sessionId` 全局唯一、幂等键 `(sessionId, extractionId)` 跨场不碰撞；启动打 `[SERVER] SESSION_BLOCK start= first=`。
  - **请求文件隔离**：sidecar 请求文件改为 `<db>.req_<pid>_<call>.json`（原 `<db>.req_<call>.json` 在多服务端进程共用一本账时会互覆盖）；调度器收尾清理 out 顶层的 `settle.sqlite3.req_*.json`。
  - **`settle.py` 并发加固**：`_connect` 用 `timeout=15.0` + `PRAGMA busy_timeout=15000`；`main()` 整段（连接+建表+分发 op）包进 `for attempt in range(12)`，仅对 `_is_transient_sqlite_error`（小写含 `locked`/`busy`/`readonly`）重试，退避 `min(0.35, 0.05*(attempt+1))` 秒；业务错误照旧直接失败；耗尽返回 `_fail("sqlite busy after retries: …")`。不改变任何 op 的语义/返回结构/退出码口径。
  - **服务端 sidecar 启动重试与诊断**：`_exec_sidecar_raw` 对「退出码非 0 且 stdout 为空」重试 ≤3 次（退避 120/240ms，应对本机偶发启动即失败）；失败 `err_text` 取 stdout 尾部 400 字符（保留 Python traceback 原因，原实现取头部会丢），空则 `sidecar_spawn_failed code=N`；`_complete_settle_job` 的 `detail` 为空时退为 `sidecar_failed code=N`。
  - **测试**：`tests/integration/run_tenplayer_rehearsal.sh`（`--mode=standard|quick --out= --waves= --port-base=`，调 `tenplayer_rehearsal.py` 调度再调 `tenplayer_check.py` 断言，32 条）；`tests/integration/run_settle_contention_poc.sh` + `settle_contention_check.py`（8 条：3 轮 × 26 并发 `settle.py` + 8 个已落账键并发幂等重放 + 12 路并发 `unlock_grant` 含重复昵称）；接入 `run_all.sh`（19 步）与 `.github/workflows/ci.yml`（settle_contention；彩排不进 CI——约 16 分钟且断言依赖 15 场整局）。
- **证据**：
  - `bash tests/integration/run_settle_contention_poc.sh` → **8/8 PASS**：3 轮并发墙钟 1.39/1.34/1.60s，rows 1..78，total 1950，解锁 U00..U07。
  - **彩排调试轨迹（如实）**：quick 模式 2 轮暴露 `SETTLE_ERROR` 空 detail 的瞬时启动失败（加 `_exec_sidecar_raw` 重试/诊断）与多进程首建库竞争（调度器先 `op=init`、settle 加重试）；standard 第 1 轮 18/32，`C_q1`（s_1501）与 `P3_r2`（s_1201）出现 `SETTLE_ERROR … attempt to write a readonly database`（随后 26 并发×6 轮回放 180 请求 0 失败复现修复；修复后 12 次重试覆盖 readonly）。
  - **standard 第 2 轮**（`--mode=standard`，规范时序准备 10s / 300s 开窗 / 540s 关窗）：三波墙钟 323.47/322.73/322.42s，总墙钟 968.6s；15 场 26 人次机器人全部 exit 0、全部拿到 `SETTLED` 无 `settleError`；`EXTRACT×15`、`PHASE_SETTLED outcome=extracted×15`、`DONE reason=settled_hold outcome=extracted×15`；`SETTLE` 26 条 `duplicate=false`，`rows` 恰为 1..26；账本 26 行、total 合计 772（= 机器人 SETTLED 合计），解锁昵称 A1/A2/B1a/B2a/B3a/B4a（`profile_unlocks` 6 行），后续场次 `batteryInit=150` 登录 9 人次、100 登录 17 人次；日志无 `SETTLE_ERROR/SETTLE_TIMEOUT/PERSIST_ERROR/PROFILE_ERROR/AUDIT/SCRIPT ERROR/bufferOverflow`。
  - 该轮首次断言 23/32：9 个多人场次全部卡在断言器自身 bug——误以为「同 tick 全员登载共用一个 `extractionId`」，而实际是逐会话 `x_<sessionId>_<tick>_<seq>`（`EXTRACT` 日志行只打印发起者自己的 xid；服务端/账本/机器人报告均正确）。修正断言器为逐人校验「行内 xid 以 `x_<本人 sessionId>_<EXTRACT tick>_` 开头且等于本人 `settled.extractionId`、发起者行内 xid 等于 `EXTRACT` 行 xid」后，对**同一输出目录**复核 **32/32 PASS**（未重跑整局）。归档：`playtest/rehearsals/2026-12-19_tenplayer_rehearsal.md`。
  - 排期/并发/账本/解锁/种子设计全链路由此跑通；真人场次直接按 `playtest/seed_book.md` 与 `playtest/README.md` §7 执行。
- **未验证 / 风险**：**彩排不是、也不能替代 §8.4 的 10 名外部真人 Go/No-Go**（bot 不做 `DEC-*` 决策、不填问卷，#3/#4/#5/#6 后半/#7 仍无真人数据）；彩排关闭听伥（`--enemy-count=0`）、同机进程并发（未跨物理机/未走公网），Web/`wss` 未纳入；`settle.py` 重试是对 Windows WAL readonly/locked 竞争的应用层缓解而非根治，若 12 次退避（合计约 2.3s）仍耗尽则该场照样降级 `SETTLE_ERROR`；CI runner 未实跑。

### ADR-015：S7-1 入房读档异步化 + S7-2 旁路进程级硬超时守卫

- **状态**：✅ 已采纳（2026-12-19，Sprint7）
- **问题**（ADR-011/013/014 遗留的两条服务端主路径阻塞）：
  1. `_handle_hello` 在 tick 回调内同步 `OS.execute("python", settle.py unlocks)` 读 `profile_unlocks`（每个有昵称的新玩家入房阻塞主线程 ~0.1–0.6s，多人同刻进房逐个排队，拖慢 30Hz 全房间）。
  2. 看门狗（ADR-011）只能「主线程不再等」：挂起的 python 进程仍活着并占着 WorkerThreadPool 线程与 `_sidecar_mutex`，其后所有结算任务排队并逐个超时降级；进程退出前无法回收。
- **决策**：
  - **S7-1 异步入房**：`_handle_hello` 只做校验；重连（未过期令牌 + `sim.import_player` 成功）与空昵称新入房保持同步（不读库）。有昵称的新入房：容量预检（`session_order + grace + _pending_hellos ≥ MAX_CLIENTS` → `JOIN_REJECT full`）→ 主线程写 `unlocks` 请求文件 → `WorkerThreadPool.add_task` 线程 `_exec_sidecar_raw` → 记 `_pending_hellos[peer_id]={peer,nickname,token,job,task_id,box,hello_tick,cancelled}` 并打 `JOIN_DEFER peer= nick= job= tick=`。
    - `_poll_pending_hellos()` 每 tick 在 `_expire_grace` 后、`_poll_settle_jobs` 前收割：任务完成才 `wait_for_task_completion` 恰好一次 → `JOIN_RESUME peer= nick= job= tick= waited_ticks=` → `_complete_new_join`（此时才 `_alloc_session_id`/`sim.add_player`/应用 `battery_pack` 电量 100→150/打 `PROFILE`/`JOIN`）→ `JOIN_ASYNC_DONE session= peer= nick= waited_ticks=`。公共尾部抽为 `_join_online`（welcome→roomStatic→state、`JOIN`/`REJOIN_OK` 日志格式不变）。
    - 取消与边界：pending 中 `PEER_DISCONNECTED` → `cancelled=true`，任务完成后 `JOIN_CANCELLED … waited_ticks=`（不分配 session）；pending 期间非 hello 包静默忽略；pending 中重复 hello → `AUDIT duplicateHello`；`_finish` 在 `_settle_jobs` 或 `_pending_hellos` 非空时转 `_finish_reason_pending`，`_drain_pending_finish` 等两者皆空，待收尾期间完成的 pending 记 `JOIN_CANCELLED`。
    - 删除 `_load_profile_unlocks` / `_run_sidecar`：tick 路径不再有同步 sidecar 调用；`PERSIST_ERROR`/`PROFILE_ERROR` 文本口径保留（读档失败按无解锁处理）。
  - **S7-2 进程级硬超时守卫** `tools/persistence/sidecar_guard.py`：`--timeout-s T -- <sidecar 命令…>`；`Popen([sys.executable, *cmd])` + `communicate(timeout=T)`；正常或业务失败原样透传子进程 stdout+stderr（原始字节，等价 `OS.execute(..., read_stderr=true)` 合并输出）与退出码；超时 `kill()` 后向 stdout 打 `{"ok":false,"error":"guard_timeout after <T>s (sidecar killed)","code":-9,"killed":true}` 并 exit 0（服务端按普通失败结果处理）。服务端 `--sidecar-guard=<py>`（默认 `res://tools/persistence/sidecar_guard.py`）、`--sidecar-guard-timeout-s=<float>`（默认 = `_settle_timeout_s + 2.0`，即默认 12s；`0` 关闭；显式给出打 `TEST_OVERRIDE sidecar_guard_timeout_s=`）；`_guard_args` 包裹 settle / unlock_grant / unlocks 三类命令，阈值 ≤0 或脚本缺失时原样直调。
  - **默认行为变化（有意）**：默认开启守卫后，`--settle-timeout-s=1` 的挂起场景由 3s 守卫 kill 子进程 → 孤儿任务在 `PHASE_SETTLED` 之后、`DONE` 之前完成并被回收（`SETTLE_TIMEOUT_DONE` 出现，不再遗留到进程退出）；`run_settle_timeout_poc.sh` 场景 B 的断言相应更新（`DONE tick=751` 不变）。无协议/线格式变更。
- **证据**：
  - `tests/integration/run_join_async_poc.sh` → **15/15 PASS**（夹具 `sidecar_slow_proxy.py` 只对 vet/vet2 的 `unlocks` 延迟 1000ms；`unlock_join_probe.gd` 增 `--drop-after-ms`）：vet `JOIN_DEFER tick=23 → JOIN_RESUME tick=81 waited_ticks=58`（`RESUME=DEFER+waited`）；等待期间 late2 完成入房 `JOIN tick=75` 严格落在 (23, 81) → 读档不阻塞 tick；vet `welcome batteryInit=150` / `PROFILE unlocks=["battery_pack"]`，late2=100；vet2 读档中掉线 → `JOIN_CANCELLED`（无 JOIN 行），本局 JOIN 恰 2 条；`DONE tick=240 reason=tick_limit` rc=0；日志无 `AUDIT/PERSIST_ERROR/PROFILE_ERROR/SETTLE_ERROR/SCRIPT ERROR`；账本 0 行。
  - `tests/integration/run_sidecar_guard_poc.sh` → **13/13 PASS**（夹具 `sidecar_hang_proxy.py`）：G1（看门狗 10s、守卫 1.5s、挂起 30s）探针 `SETTLED … settleError=guard_timeout after 1.5s (sidecar killed)`、探针墙钟 15525ms（<20s；无守卫走 10s 看门狗需 ≈23–24s）、`SETTLE_ERROR` 恰 1 条 `detail=guard_timeout after 1.5s (sidecar killed)`、无 `SETTLE_TIMEOUT/SETTLE_TIMEOUT_DONE`（任务按普通失败完成，未进孤儿表）、账本 0 行、`PHASE_SETTLED 476 → DONE 775`；G2（`--sidecar-guard-timeout-s=0`、看门狗 1s、挂起 4s）回到纯看门狗路径：`SETTLE_TIMEOUT` + `SETTLE_TIMEOUT_DONE` + `settleError=sidecar_timeout after 1.0s`，无 `guard_timeout`。
  - `run_settle_timeout_poc.sh` **17/17 PASS**（场景 A 不变；场景 B 改判为守卫 kill 后 `SETTLE_TIMEOUT_DONE tick=523` 介于 `PHASE_SETTLED 452` 与 `DONE 751` 之间）；`run_unlock_persist_poc.sh`（ops 12/12 + 探针 vet=150 / rookie=100）、`run_settle_async_poc.sh` 8/8、`run_reconnect_poc.sh` 17/17 均 PASS。
  - `run_all.sh` **21 步 750s 全绿**（新增 join_async 10s、sidecar_guard 55s；e2e 149s 96/96、fullroom 167s 25/25、ws_transport、settle_contention 5s 等不受影响）；`run_tenplayer_rehearsal.sh --mode=standard` **32/32 PASS**（总墙钟 971.3s）——10 人 15 场在新入房路径与默认守卫下复跑全绿，报告已更新 `playtest/rehearsals/2026-12-19_tenplayer_rehearsal.md`。
- **未验证 / 风险**：
  - 异步入房后 `sessionId` 与徽记按「读档完成顺序」分配（非 hello 到达顺序），同刻进房的昵称↔序号不再固定；现有断言（e2e/fullroom/tenplayer）只依赖「互异 + 集合」故不受影响，真人对序号无感。
  - 守卫使每次 sidecar 调用多一层 python 进程（guard → 真实脚本）；入房/结算单次墙钟开销上升（测试机 guard+代理+settle 三进程 ≈0.9s，生产两进程约 0.6s），但都在主线程之外。低配机上的启动延迟未标定。
  - guard 只 kill 直接子进程，不杀孙进程（当前 `settle.py` 与测试夹具都不 fork）；`OS.execute` 仍无超时——若 guard 自身卡死，退化为看门狗降级 + 孤儿回收（旧路径），进程退出时由引擎清理线程。
  - `_pending_hellos` 与空昵称同步入房共用 `MAX_CLIENTS` 上限时存在窄窗口：同步空昵称入房不占 pending 坑（仅 `_alloc_session_id` 计数），极端并发下 pending 完成时可能 `JOIN_REJECT full`（不崩溃、不发 welcome）；正常客户端都有昵称，未做专项压测。
  - CI 新增 join_async / sidecar_guard 两步（GitHub runner 仍未实跑）。

### ADR-016：听伥联机闭环——静态光源不再钉死 AI + threatConfirmed 专发 + 受击红晕 + 机器人受控演练

- **状态**：✅ 已采纳（2026-12-19，Sprint8）
- **问题**：
  1. 灰盒规范默认 `--enemy-count=1`，但此前所有联机测试（e2e/fullroom/彩排）都传 `--enemy-count=0`，听伥只在纯 sim 单测里被「摆到指定位置」验证——真实联机对局路径（服务端 + 网络 + 客户端可见性）从未跑过听伥。
  2. 首次把听伥放进 30Hz 服务端跑就暴露 AI 缺陷：听伥出生点常与房间荧光灯重合（真实灯是 0.30 分刺激）。激活后 idle→patrol 同一 tick 见灯 → investigate（目标=自身位置，到达 0u）→ 下一 tick 转 search；`_enter_search` 清空 `last_stimulus_key`，search 立刻以同一灯键再次 investigate → **逐 tick investigate↔search 振荡、永不出生点**（探针 52 个种子里 26 个复现；`state_history` 每 tick +1 条，`alertBand` 在 1/1 间不闪但永不移动、永不 patrol）。
  3. 协议 §3.4 已定义 `threatConfirmed`（「唯一可触发危险红晕的事件」），服务端从未下发、客户端 HUD 也无红晕；`sim.threat_events` 只吃不消。
  4. `game_bot.gd` 不观察敌人 / 自身 healthBand / 队友倒地，无法驱动听伥联机场景。
- **决策**：
  - **S8-1 听伥 AI 不再对同一静态刺激重复 investigate**（`game/shared/enemy_ai.gd`）：新增 `pursued_key`，在 `_enter_investigate(key)` / `_enter_chase(sid)` 时记忆；`STATE_SEARCH` 与 `STATE_PATROL` 仅在 `best_key != pursued_key` 时重新 investigate/chase。效果：到达刺激点 → search 8s 绕点游走 → patrol 沿邻接图去邻房；同一盏常亮房间灯不再重复触发（新灯/新噪声/新玩家仍立即反应）。评分表、速度、攻击、诱饵优先级、状态迁移条件均不改；`pursued_key="player:<sid>"` 与感知键（`seen:`/`contact:`/`noise:`/`light:`）不同名，追丢后重新看见/听见照旧反应。
  - **S8-2 服务端下发 threatConfirmed**（`game/server/raid_room_server.gd`）：`sim.step` 后按游标 `_threat_sent` 消费 `sim.threat_events` 新增项 → `_send_to_session(受击者, {"t":"threatConfirmed","id":N,"tick":T,"directionBand":D})`（`id` 服务端全局递增），并打 `[SERVER] THREAT_CONFIRMED session=…`；**只发受击者本人、不广播**；禁用声音事件触发。协议消息/字段不变（仍 v2，无版本号变更）。
  - **S8-3 客户端 HUD 受击红晕**（`game_client.gd` + `game_hud.gd`）：收 `threatConfirmed` 记 `threat_flash_t/dir` → model.threat={age,dir} → HUD `_draw_threat`：四边 3 层红色渐隐叠条 + 屏幕中心朝向箭头 + 顶部「受击！威胁来自：<方位>」，1.2s 线性衰减；仅 threatConfirmed 驱动。
  - **S8-4 机器人受控演练模式 + 联机闭环测试**：`game_bot.gd` 增 `--enemy-mode=victim|rescuer`（默认空=旧行为不变）：victim 站桩（`--torch=1` 开手电、不救人），rescuer 手电关、见队友倒地（band2 healthBand≤0 或剪影 pose_down）走到其 30u 内站定；两者均记录 healthTrace/threatEvents/听伥可见性观测/队友倒地状态并入报告。服务端增 TEST_OVERRIDE `--enemy-at=x,y`（首只听伥落地坐标，与 `raid_sim_poc._place_enemy` 同口径；日志 `TEST_OVERRIDE enemy_at=(…)`）。`run_enemy_raid_poc.sh` + `enemy_raid_check.py`（种子 20261220；听伥摆在 A 出生点西 80u）：激活→chase 首击（29.7s）→2.5s 后再击倒地→B 走近 3s 救起（轨迹 2→1→0→1→0）→听伥近身接触（≤48u 不看光）转追 B→B 倒地→A 再倒→teamWiped 失败结算。
- **证据**：
  - `raid_sim_poc.gd` **129/129 PASS**（新增 2 条：前 8 tick 无 investigate/search 抖振；12s 内 search→patrol 离开出生点位移>80u）。
  - `run_enemy_raid_poc.sh` **33/33 PASS**，墙钟 51.5s（连跑 3 次 33/33，51.50/51.49/51.45s）：threatConfirmed 5 条——s_01×3（id 1,2,5）、s_02×2（id 3,4），两组 id 不相交且并集=服务端全部行；victim 首击 29.7s、命中间隔 2.50s、倒地→救起 3.33s；双方各收到 impact/rescue 噪声；听伥在 band=2 的 alertBand ∈{1,2}、band<2 无 alertBand 字段（violations=0）；两人失败结算 total=0/lost_cargo/x_<sid>_0_fail、账本 2 行。
  - `run_all.sh` **22 步 806s 全绿**（新增 enemy_raid 53s）；`ci.yml` 增一步（runner 未实跑）。
- **未验证 / 风险**：
  - 真人听伥对局手感未验证：修复后听伥从「约一半地图钉死出生点不动」变为会离点巡游、会逐盏调查可见真实灯（alertBand 更多时间=1），实际难度与压迫感须真人试玩确认；红晕仅逻辑+绘制实现，无像素级自动断言（窗口冒烟未覆盖听伥）。
  - `--enemy-at` 为测试后门（日志打 TEST_OVERRIDE），正式对局不使用；演练 bot 为脚本化行为（不闪避），未覆盖 4 人满员+听伥、真人躲敌、听伥被回声罐/镜苔诱饵拉走的联机表现（纯 sim 已测）。
  - 听伥脚步噪声同 tick 与 `threatConfirmed` 的客户端音画对位未在窗口类实测。

### ADR-017：可玩入口——主菜单 + 一键开局启动器 + 开局简报/帮助浮层（S9）

- **状态**：✅ 已采纳（2026-12-19，Sprint9）
- **问题**（「能玩」门槛不在规则而在入口）：
  1. 此前要玩一局必须开终端敲 3 条命令（headless 服务端 + 带 `--host/--port/--nickname` 的 `game_client.tscn`），`project.godot` 的主场景直接就是对局客户端：**没有任何菜单/输入界面**，双击导出 exe 只会连 `127.0.0.1:8920`、15 秒后无声挂住；普通玩家（以及真人试玩主持）无法自行开局。
  2. 连接失败路径不友好：`_process` 在 `connect_wait` 到期后停止重试但**不提示也不退出**；对局中服务器断开直接 `_quit(1)`，窗口一闪而过。
  3. 新手在 10 秒准备阶段没有任何规则/键位提示（此前只靠 README 与主持人口头教学）；HUD 任务栏显示的是 `echo_canister` 等英文 id。
  4. 产品负责人指示「先跳过所有真人试玩，一直开发到游戏能玩为止」——先把「人能自己开一局并打完看到结算」这条通路做扎实（不改任何玩法规则/协议/数值）。
- **决策**（**无协议/线格式/玩法数值变更**，`PROTOCOL_VERSION=2`；全部为入口、呈现与本地编排）：
  - **S9-1 主菜单（`game/client/main_client.gd/.tscn`，`run/main_scene` 切到 `main_client.tscn`）**：Godot Control 树 + 内嵌 NotoSansSC（同 HUD，Web 中文字体可用）；标题、昵称（≤12 字）、服务器 `主机:端口`、状态/报错行、开始游戏/退出按钮、一局流程与键位速览。地址解析（`_parse_addr`）：接受 `host`、`host:port`、`ws://`/`wss://` 前缀；主机限 `[A-Za-z0-9._-]`、端口 1–65535，非法则原地报错不切场景。设置存 `ConfigFile`（`user://arb_settings.cfg`，`--settings-path=` 可改，测试/多开隔离）。点开始/回车：存设置 → 写 SceneTree meta `arb_launch={host,port,nickname,from_menu:true}` → `call_deferred("_enter_game", …)` 实例化 `game_client.tscn`、挂到 root 并接替 `current_scene`、释放自身。
    - 兼容既有自动化：菜单检测到 `--host=`/`--port=`/`--nickname=`/`--auto-walk=`/`--shot-path=`/`--quit-after=`/`--auto-start=1` 或 **Web 导出** 时不显示菜单，直接进 `game_client`（保持导出冒烟/窗口测试口径）；`--default-host=/--default-port=/--default-nick=` 只预填菜单（启动器用）。
  - **S9-1b 失败回菜单**：`game_client.gd` 读一次性 meta `arb_launch`（CLI 参数仍可覆盖、新增 `--connect-wait=`）；`connect_wait` 到期（默认 15s）打 `CONNECT_TIMEOUT`，`from_menu` 时不再沉默——`_return_to_menu` 打印 `RETURN_MENU reason=connect_timeout|disconnected`、把 SceneMultiplayer 切回 `OfflineMultiplayerPeer`、写 meta `arb_menu_error`/`arb_menu_prefill`、实例化菜单并接管 `current_scene`；菜单 `_ready` 消费并显示红色原因行、预填刚才的地址/昵称（`ERROR_SHOWN`）。直接 CLI 启动（无 from_menu）仍 `_quit(1)`，旧测试不变。菜单 `_ready` 重置 `auto_accept_quit=true`（菜单里关窗=退出）；进入对局后 game_client 再设回 `false` 并接管退出保护（S5-2 不变）。
  - **S9-2 一键开局启动器** `tools/launcher/play_launcher.py` + 根目录 `play.bat`（Windows 双击）/`play.sh`：找 Godot（`--godot` > `GODOT_BIN` > PATH > winget 包）；`--port 0` 时从 8920 起找空闲 UDP 端口；起 headless 服务端（日志/设置/账本在 `build/play/`，账本 `settle.sqlite3` 跨局保留解锁）并等 `[SERVER] READY`；开 N 个窗口客户端（`--players` 1–4，默认用同目录非 console 版 Godot 以免多弹黑框；`--no-menu` 直连；`--exe` 用导出 exe；`--pass-arg` 透传）或 M 个 headless 机器人队友（`--bots`，role A/B 交替）；`--window-open/--window-close` 测试覆盖、`--wall-timeout`、`--loop`（本局有 SETTLED 时按 Enter 换随机种子再来一局）。收尾：客户端全退后若服务端已到结算（日志见 `PHASE_SETTLED`/`SETTLE`）等它自然走完 settled hold 打 `DONE`（≤14s），否则立即强停；打印 `SERVER_DONE`/`BYE joined=…` 摘要。空客户端配置（players=0 & bots=0）立即报错退出 1。
  - **S9-3 开局简报与帮助浮层**（`game_client.gd` + `game_hud.gd`，纯呈现、不改规则）：`H`/`F1` 开关 `help_open`（→ model.help → `_draw_help` 680×452 盖层：任务/撤离/键位表/倒地救援/失败条件/“听伥没有眼睛，追的是声音和光”提示，不透露异常解法）；帮助开着时 `Esc` 先关帮助、不弹退出确认（退出确认浮层打开时 H 无效，退出确认逻辑不变）；`prepare` 阶段居中 `_draw_briefing`（目标类别中文名、撤离窗 5:00/9:00、失败条件、键位、10 秒后行动）；HUD 任务栏目标改中文类别名 `TARGET_NAMES`（不再溢出面板）；引导条 prepare 文案修正（此前误把 `mission.countdown`=距开窗 300s 写成「距行动开始」，现只述规则并提示 H）；底部提示行加 H 帮助。
- **证据**：
  - `tests/integration/run_menu_boot_poc.sh` **29/29 PASS**（P1 `menu_boot_poc.gd`：菜单三控件就绪、默认昵称非空、非法地址「这不是地址」被拒且留在菜单报错、点开始按钮后切入 `game_client`（`from_menu=true`、菜单节点已释放）、入局收到 state、`settings.cfg` 落盘昵称/地址、`H` 开帮助且 HUD model.help=true、`H` 关、帮助开着 `Esc` 只关帮助且 `menu_open=false` 未退出；P2 `menu_timeout_poc.gd`：连死端口 `connect-wait=1.2` → 1.29s 内回菜单、`CONNECT_TIMEOUT`/`RETURN_MENU reason=connect_timeout`/`ERROR_SHOWN` 状态栏含「无法连接服务器 127.0.0.1:8969」、地址/昵称预填、旧客户端释放、meta 已消费）。
  - `tests/integration/run_launcher_smoke.sh` **12/12 PASS**（`play_launcher.py --players 0 --bots 2 --port 0 --seed 7 --window-open 3 --window-close 12`：自动挑端口 8920、READY、两机器人 JOIN（会话号按读档完成顺序，机器人2 得 s_01）、关窗失败 `PHASE_SETTLED outcome=failed`、`SERVER_DONE tick=994 reason=settled_hold`、`BYE joined=2 exit=0`、两机器人 `DONE code=0 settled=true`；空配置 rc=1）。
  - 回归既有：`run_exit_guard_poc.sh` 15/15 不变；`run_graybox_client_smoke.sh`（窗口截图 mean=0.0626）PASS；逐脚本 `--check-only` 通过。
  - 窗口实测：主场景带 `--port=… --nickname=… --auto-walk=1` 自动跳过菜单（`AUTO_START reason=cli_args`）→ CONNECTED/WELCOME/STATE_FIRST/SHOT/QUIT code=0；`--default-host/--default-port` 启动菜单窗口打印 `MENU READY host=127.0.0.1 port=8991`。三张 960×540 截图（主菜单 / 开局简报 / 帮助浮层）人工目检布局与中文渲染，并据目检修了两处（菜单提示与规则行换行、任务栏英文 id 溢出→中文类别名），截图在 `build/ui_shots/`（不入库）。
  - `run_all.sh` 扩为 **24 步 859s 全绿**（新增 menu_boot 9s、launcher_smoke 37s）；`ci.yml` 增两步（runner 未实跑）。
- **未验证 / 风险**：
  - **真人手动交互未走**：`play.bat` 双击（cmd 窗口）与 `--players 1` 的「点开始→打完→Enter 退出→再来一局」全程未由人手完整走过；已覆盖的是 headless 探针（点按钮/按键/回退）与窗口级单点实测。`--loop` 的「再来一局」分支、`--exe` 导出客户端路径、`--players ≥2` 多窗口同机、`--no-menu` 窗口路径未实跑。
  - 主菜单/简报/帮助三图仅目检、**无像素级自动断言**；headless 下 Control 以 64×64 视口布局，探针只断言状态与逻辑，不校验排版；字号/颜色对不同显示器可读性未做真人测试。
  - Web 构建未重导出验证本轮：导出页仍自动跳过菜单（保持 S3-6 口径），浏览器里使用菜单（含 LineEdit 输入法/焦点）未验证。
  - 启动器在 Linux/macOS 走 `GODOT_BIN`/PATH（本机仅在 Windows git-bash 实测）；端口探测为 UDP bind 近似（极短竞争窗口由服务端 `FATAL`+启动器报错兜底）。
  - 不改玩法与难度：S8 遗留的 4 人+听伥压测、真人躲敌手感、修复后听伥难度调平、CI runner 实跑、`wss` 线上部署等仍在待办。

### ADR-018：可玩闭环真机验证——菜单 QA 钩子 + Web 默认走菜单 + 启动器真窗口闭环（loop/多窗口/exe）

- **状态**：✅ 已采纳（2026-12-20，Sprint10）
- **问题**（S9 之后「代码路径齐了，但真机没人验过」）：
  1. S9 的「点开始游戏」只在 headless 探针里用 `pressed.emit_signal` / 直接调 `_on_start()` 验证过；真实窗口/浏览器里「玩家真的去点那个按钮」没有自动验证手段（自动化不知道按钮在画面哪里，也没有既保留菜单又能自动进入的入口）。
  2. 一键开局启动器只在 `--players 0 --bots 2`（无窗口）路径跑过：`--loop` 再来一局、`--players 2` 多窗口、`--exe` 导出客户端这三条「玩家真会用到」的分支未实跑；`--players 1` 的窗口客户端需要人手点开始、手动退出。
  3. Web 导出仍自动跳过菜单（S9 的兼容口径），浏览器用户看不到主菜单也填不了地址；且 `build/windows` 与 `build/web` 仍是 S8 时的产物，不含主菜单/简报/帮助。
  4. 主菜单布局不对外暴露坐标，自动化无法在真实 canvas 上点按钮。
- **决策**（**无协议/线格式/玩法数值变更**；`PROTOCOL_VERSION=2`）：
  - **S10-1 菜单 QA 钩子**（`game/client/main_client.gd`，仅 QA/自动化，玩家不感知）：
    - `--menu-auto-start=1`：强制保留主菜单（忽略 `--host/--port/--nickname/--auto-walk/--shot-path/--quit-after/--auto-start=1` 的「自动跳过菜单」判定；其余参数照常透传给对局），首帧布局后打印 `[MENU] AUTO_START_MENU via=arg` 并调用**真实按钮回调** `_on_start()`——与玩家点「开始游戏」同一条代码路径（地址校验→存设置→`arb_launch` meta→切场景→`game_client(from_menu=true)`）。
    - `_ready` 在打印 `READY` 之后 `await get_tree().process_frame`（`is_inside_tree()` 守卫）再打印 `[MENU] LAYOUT view=WxH start=x,y,w,h`（`start_btn.get_global_rect()`）；P1/P2 探针口径不变（READY 仍在 await 之前）。
  - **S10-2 Web 默认显示主菜单**：移除「Web 自动跳过菜单」分支（不再出现 `AUTO_START reason=web`）；Web 打开即主菜单，地址预填 `页面主机:8920`，状态栏加网页版说明（需服务端以 WebSocket 启动）；传输仍 `OS.has_feature("web") → ws`（https 页面自动 wss）。明确的 CLI 参数（`--port=` 等）仍可跳过菜单，自动化口径保留。
  - **S10-3 Web E2E 真实点击**（重写 `tests/integration/export_smoke/web_cdp_check.js` + `run_export_runtime_smoke.sh` B）：真 Chrome（Playwright-Core）加载导出页 → 等 `[MENU] READY/LAYOUT` → 截主菜单图 → 按 LAYOUT 的视口坐标 + canvas `getBoundingClientRect()` 换算 CSS 坐标 → `page.mouse` 真实按下/抬起点「开始游戏」→ 等 `[CLIENT] STATE_FIRST` → 截对局图。断言：无 `AUTO_START reason=`、`MENU READY host=127.0.0.1 port=8920`、`LAYOUT`、`MENU START ... nick=回收员`、`CLIENT START ... from_menu=true`、CONNECTED/WELCOME/STATE_FIRST、服务端 JOIN 回收员、菜单图与对局图各 >5KB。
  - **S10-4 启动器真窗口闭环**（新增 `tests/integration/run_launcher_live.sh`；需桌面会话 + 已导出 exe，不入 `run_all`/CI）：
    - L1 `--players 1 --bots 1 --loop`（`--pass-arg=--menu-auto-start=1 --auto-walk=1 --quit-after=25`，`printf '\n'` 喂一次 Enter；`--window-open 2 --window-close 8` 关窗失败结算）：两轮 START（seed 不同）、两轮窗口日志 `MENU READY`（且无 `AUTO_START reason=`）/`AUTO_START_MENU`/`MENU START`/`from_menu=true`/`WELCOME+STATE_FIRST`/`SETTLED`/`QUIT code=0`、两轮服务端 JOIN（回收员+机器人1）与 `PHASE_SETTLED outcome=failed`、2×`BYE joined=2 exit=0`、`settings.cfg` 落盘；第二轮后 stdin EOF 由 `input()` EOFError 正常退 0。
    - L2 `--players 2 --bots 1`：2 窗口（玩家1/玩家2）+ 1 机器人 = 3 人；服务端 3 条 JOIN；`settings_p1.cfg`/`settings_p2.cfg` 各自落盘；两窗口均 from_menu→SETTLED→QUIT 0；`BYE joined=3 exit=0`。
    - L3 `--exe build/windows/AnomalyRecoveryBureau.exe --players 1 --bots 1`：导出 exe 走菜单（`MENU READY`/`MENU START`/`from_menu=true`）→ SETTLED → QUIT code=0；服务端 JOIN 回收员+机器人1（前提：用当前代码重导出 exe）。
  - **S10-5 `run_menu_boot_poc.sh` 增 P3**（headless，入 CI）：真实主场景（`run/main_scene`）+ `--menu-auto-start=1 --default-host --default-port --default-nick --auto-walk=1 --quit-after=7`：断言 `MENU READY`（预填本局端口）、无 `AUTO_START reason=`、`LAYOUT`、`AUTO_START_MENU`、`MENU START`、`CLIENT START ... from_menu=true` 且 host/port/nick 取自菜单、CONNECTED/WELCOME/STATE_FIRST、QUIT、服务端 JOIN 自动员、设置落盘。
- **证据**：
  - `run_menu_boot_poc.sh` **41/41 PASS**（原 29 + P3 12）；`run_launcher_live.sh` **45/45 PASS**（L1 26 / L2 11 / L3 8；含 `--loop` 两轮，seed 18453→86901 示例）；`run_export_runtime_smoke.sh` **18/18 PASS**（A exe 5 条不变；B Web 13 条：Chrome 点击换算 css=292.0,368.5，主菜单截图 55.9KB、对局截图 106KB，目检主菜单中文与网页版说明正常）。
  - 重导出当前代码：Windows exe（112.8MB，`--export-release "Windows Desktop"`）与 Web（`index.pck` 8.25MB，`build/web/index.html` 2026-12-20 00:10）；`main_client.gd --check-only` 通过。
  - `run_all.sh` **24 步 857s 全绿**（menu_boot 17s，含新增 P3；其余步骤同量级：e2e 147s / ws 138s / fullroom 158s / exit_guard 32s / settle_contention 17s 重试后过 / launcher_smoke 37s）。
- **未验证 / 风险**：
  - 仍是「程序化驱动」而非真人手：`--menu-auto-start` 调的是按钮回调（不是鼠标事件）；真实鼠标点击只在 Web（Chrome/CDP）上验证过；桌面窗口的真实鼠标/键盘输入（LineEdit 输入法、Tab 焦点、按钮 hover）未做自动注入；`play.bat` 双击的 cmd 窗口体验仍靠 `pause` 兜底，未真人确认。
  - `run_launcher_live.sh` 需桌面会话 + 已导出 exe，不入 `run_all`/CI；L1/L2 窗口在测试机 960×540 会话下通过（两窗口同屏），多显示器/DPI 缩放/窗口遮挡未验。
  - `--menu-auto-start=1` 是 QA 参数，不是游戏功能；正式玩家路径不经过它。
  - Web：仍未验证 Firefox/Safari、移动端触屏点按、HTTPS/wss 线上反代、Web 输入框的 IME/剪贴板；Web 昵称默认「回收员」、设置写 IndexedDB。
  - 玩法层未改动：4 人满员+听伥、真人躲敌手感与听伥难度调平、同时断线风暴、潮期听感调平、CI runner 实跑、guard 低配机标定仍在待办。

### ADR-019：双击 `play.bat` 只弹黑窗停在「请按任意键继续」——启动器解释器探测 + 服务端旁路 Python 兜底

- **状态**：✅ 已采纳（2026-12-20，Sprint10 修订；无协议/线格式/玩法数值变更）
- **问题**：用户双击 `play.bat` 只弹出黑色命令行窗口、停在「请按任意键继续」，鼠标点「继续」无反应，游戏主菜单从未出现（`build/play` 也未生成）。
- **根因**（本机复现，两层）：
  1. **直接用错了 Python**：资源管理器会话的 PATH 里 `where python` 首命中 `E://CADD//autodock4.2.6//python.exe`（AutoDockTools 自带 **Python 2.7.11**，排在 `E://PYMOL`（3.10.20）、WindowsApps 商店占位符、`E://ananconda` 之前）；旧 `play.bat` 只 `where python` 判「有没有」→ 用 Python 2.7 跑 `play_launcher.py` → `SyntaxError: Non-ASCII character … line 2` 退出 1 → `if errorlevel 1 pause` 停在「请按任意键继续」（`pause` 只认键盘任意键，鼠标点击无效）→ 看起来就是「点继续没反应」。
  2. **服务端旁路的次生雷**：即便启动器用对的 Python 3 跑起来，服务端 `OS.execute("python", settle.py …)` 与守卫子进程仍按 PATH 找 `python` → 同样命中 2.7；且 `settle.py` 输出 `ensure_ascii=False` 的 JSON，Windows 管道默认按局部编码（中文机 cp936）写、Godot 按 UTF-8 读 → 真实双击环境下结算/读档旁路会挂或乱码（此前测试都在注入了 `PYTHONUTF8=1`/`PYTHONIOENCODING=utf-8` 的 shell 里跑，被掩盖）。
- **决策**：
  - **`play.bat`（ASCII-only）与 `play.sh` 改为「实测」候选解释器**：顺序 `ARB_PYTHON`（显式覆盖）→ `where python` / `where python3` 的每一项 → 常见安装目录（`%LOCALAPPDATA%\Programs\Python\Python3*`、`C://Python3*`、anaconda3/miniconda3）→ `py -3`；每个候选执行一次 `-c "import sys; raise SystemExit(0 if sys.version_info>=(3,8) else 3)"`（Python 2.7 也能解析该条件表达式并返回 3），只接受退出码 0 的；跳过 `\WindowsApps\` 的商店占位符（运行只会弹商店）；用 `call "%CAND%"` 调用候选（`.bat/.cmd` 候选不加 `call` 会转移控制并把 `>nul` 泄漏吞掉脚本后续全部输出）；失败时打印原因并提示「按键盘任意键关闭（鼠标点击无效）」。`play.bat` 保持纯 ASCII（cmd 按 OEM 代码页解析 .bat，UTF-8 中文注释会吞行——本轮踩过）。
  - **`play_launcher.py`**：入口加版本守卫（`<3.8` 明确报错）；子进程统一 `child_env()`——PATH 前置当前解释器目录（服务端 `OS.execute("python", …)`、`sidecar_guard.py` 与 `settle.py` 都落到同一个 Python 3），并强制 `PYTHONIOENCODING=utf-8`、`PYTHONUTF8=1`；启动打印 `[LAUNCH] PY interpreter=… version=…`。
- **证据**：
  - 复现：资源管理器真实 PATH（从 `explorer.exe` 环境块读取确认）→ `where python` 顺序 `E://CADD//autodock4.2.6//python.exe`（`Python 2.7.11`）→ `E://PYMOL//python.exe` → `WindowsApps\python.exe`（占位符）→ `E://ananconda//python.exe`；旧脚本用 2.7 跑 `play_launcher.py` → `SyntaxError … line 2`、exit 1、无 `build/play`。
  - 修复后同一 PATH：`[play] python: "E://PYMOL//python.exe"`（3.10.20）→ 起服 READY → 短局 `[SERVER] SETTLE … rows=1.0`（旁路成功、无 `SETTLE_ERROR`/`SyntaxError`/`invalid json`）→ `BYE joined=1 exit=0`；默认窗口路径 `--players 1` 实测到 `[MENU] READY`/`[MENU] LAYOUT view=960x540 start=192,345,200,43`（并记录到一次真实点击 `MENU START → from_menu=true → WELCOME → STATE_FIRST`）。
  - 新回归 `run_play_bat_pick.sh` **16/16 PASS**（P1 `play.bat`：PATH 最前放伪 2.7 `python.bat` → 被跳过、选中真 Python 3、短局跑通且服务端 SETTLE 成功；P2 `play.sh` 同理）；`run_launcher_smoke.sh` **12/12 PASS**；`run_launcher_live.sh` **45/45 PASS**；`run_all.sh` **25 步 935s 全绿**（play_bat_pick 64s）。
- **未验证 / 风险**：仅在本机验证（命中 `E://PYMOL` 的 3.10.20）；「机器上没有任何 Python 3」时走 `:no_python` 提示未实机跑过；`py -3` 成功分支未验（本机 `py -3` 指向不存在的 `C://Python314`，只验证了失败跳过）；macOS/Linux 真机未跑（`play.sh` 只在 Git Bash 验过）；未做免 Python 的独立启动器 exe。

### ADR-020：客户端程序化占位音效层（S11，零外部资产、零 jump scare、M 静音）

- **状态**：✅ 已采纳（2026-12-20，Sprint11；**只动客户端表现层**，无协议/服务端/玩法数值变更）
- **背景**：用户 2026-12-20 实机试玩确认「双击 `play.bat` 可以正常游玩」后指示继续开发。此时灰盒闭环、入口、联机、听伥、撤离结算都已可用，但**整局没有任何声音**——对以「声音传播/听伥听觉/回声潮」为核心机制的恐怖探索游戏，紧张感与反馈感缺失明显（GDD §2.2 也写明倒计时 ≤30s 需「红色/音频提示」）。项目处于阶段④→⑤（制作/Complete Demo）之间，Charter 对 Vertical Slice 的要求包含「基础 UX/音效」；正式音频资产尚未进入制作，故先做**占位音效层**。
- **决策**：
  - 新增 `game/client/game_audio.gd`（`extends Node`，preload 引用、不注册 class_name）：运行时用 GDScript 合成 16-bit mono 16kHz PCM 写入 `AudioStreamWAV`（**不读任何音频文件、零外部资产**）；固定种子自实现 LCG 噪声（不用全局 `randf`）→ 同一 cue 两次实例化**逐字节一致**；波形只用正弦/三角 + 指数衰减包络 + 一阶低通，峰值软限幅 0.90（不削波）。
  - **13 个 cue + 1 条环境底噪**：`ui_start`(0.32s E4→A4，-12dB) / `torch`(0.08s 闷点咔哒，-14dB) / `recover`(0.34s G4→C5，-11dB) / `drop`(0.16s 140→80Hz 闷响，-13dB) / `speak`(0.20s A4→D5 双脉冲，-12dB) / `extract_open`(0.75s G4→C5→E5 三音上行，-10dB) / `extract_warn`(0.30s 440Hz 双脉冲，-9dB) / `extract_close`(0.42s 220→110Hz 下行，-11dB) / `threat`(0.38s 70+105Hz 低频闷击，-9dB，无高频尖叫) / `downed`(0.55s 200→80Hz 下坠，-10dB) / `revive`(0.42s G3→D4→G4，-11dB) / `settle_ok`(0.82s C 大调三和弦，-10dB) / `settle_fail`(0.82s E4→C4→A3 下行，-10dB)；环境底噪 4.0s 无缝循环（棕/粉噪两级 420Hz 低通 + 55/110Hz 轻嗡声，首尾 0.25s 交叉淡化，`LOOP_FORWARD`，-24dB）。
  - **播放**：6 路 `AudioStreamPlayer` 池轮询 + 独立环境循环 player；全部 cue 音量 ≤ -9dB、环境 -24dB（遵守 D7 严格零 jump scare，柔和克制）。日志约定（测试依赖）：`[AUDIO] READY cues=13 muted=<bool> ambient=true rate=16000`、`[AUDIO] CUE name=<cue> muted=<bool>[ suppressed=1]`、`[AUDIO] MUTE muted=<bool>`、`[AUDIO] UNKNOWN name=<cue>`。接口：`play(cue)`、`set_muted(v)`、`toggle_mute() -> bool`、`get_stream(cue)`、`get_ambient_stream()`、`cue_names()`、`CUES`。
  - **接入 `game_client.gd`**：`from_menu` 进局 → `ui_start`；`F` 真正切换手电 → `torch`；`MSG_RECOVERED` 且 `by==session_id` → `recover`；`ACK ok`（按 intent id→kind 映射，仅留最近 32 条）→ `drop`/`speak`；`MSG_THREAT_CONFIRMED` → `threat`；`MSG_SETTLED` → `total>0` 或 `recovered` 非空则 `settle_ok` 否则 `settle_fail`；`_on_state` 读 `mission.extractionOpen/countdown` → `extract_open`（若开窗即 `countdown<=30` 立刻补 `extract_warn` 并记本窗已警示）、开窗期间首次 `<=30` → `extract_warn` 一次、`true→false` → `extract_close`；读自身 state `healthBand`（`raid_sim` 对自身 BAND_FULL 输出该字段）`>0→0` → `downed`、`0→>0` → `revive`（首帧 `-1` 不触发）。
  - **静音**：`M` 在 `_unhandled_input` 最前（`pressed/echo` 之后、结算/确认浮层之前）→ `toggle_mute()`，任何阶段含结算页可用；静音时 cue 只打日志不占池、环境 `stream_paused=true`；新增 CLI `--mute=1`（初值静音，`[AUDIO] READY muted=true`；`[CLIENT] START` 末尾追加 `mute=<bool>`，原字段不变）。HUD：`_build_hud_model` 加 `muted`；底部操作提示末尾 `· M 静音` / `· 已静音 M`；帮助浮层键位表加第 6 行「静音 M 开/关提示音」（面板 680×452 不必加高）。
  - **测试**：新 `tests/integration/audio_poc.gd`（单测：13 cue 流格式/16-bit/mono/16k/时长/数据长度/RMS>0.003/峰值<0.98 不削波/两次实例化逐字节一致/池 stream 赋值/静音不播放/环境 `LOOP_FORWARD` 接缝跳变小 + 静音 `stream_paused`/未知 cue 不崩）、`tests/integration/audio_client_probe.gd`（真服务端 `--window-open 2 --window-close 8 --enemy-count 0 --quit-after=27` + headless 客户端：注入 `F`/`M`/`M`/`T` 并驱动真实流程）、`run_audio_poc.sh`；接入 `run_all.sh`（25→26 步）与 `ci.yml`。
- **证据**：
  - `bash tests/integration/run_audio_poc.sh` **22/22 PASS**（A1 单测 86 检查 / `SYNTH_MS≈153–160ms`；A2 探针 14 检查：`READY cues=13`、`CONNECTED`、`CUE torch`、`MUTE muted=true`、`MUTE muted=false`、`CUE speak`（T→ACK ok）、`CUE extract_open`、`CUE extract_warn`、`CUE settle_fail`（`SETTLED total=0 recovered=[]`）、`QUIT code=0`、无 `UNKNOWN`/`SCRIPT ERROR`；服务端 `SETTLE rows=1.0`）。
  - 回归：`run_menu_boot_poc.sh` 41/41、`run_exit_guard_poc.sh` 15/15、`run_launcher_smoke.sh` 12/12、`run_graybox_client_smoke.sh` PASS（窗口真实音频驱动下截图非全黑 mean=0.0794）；重导出 Windows exe（112,814,512 B）与 Web（`index.pck` 8,269,732 B，含 game_audio）→ `run_export_runtime_smoke.sh` **18/18**（Chrome 真实点击主菜单→ws 入局）；`run_launcher_live.sh` 初版曾退化为 42/45（L2 第二窗口连接超时，见 ADR-021），修复后 **45/45 PASS**；`run_all.sh` **26 步 948s 全绿**（audio 33s）。
  - 手测 `--mute=1`：`[AUDIO] READY cues=13 muted=true …`、`[CLIENT] START … mute=true`。
- **未验证 / 风险**：
  - 只验证 PCM 数学量与事件接线日志；**真人戴耳机的主观听感/音量平衡未验证**（音色是占位级合成音，是否好听、是否够紧张只能靠人耳；后续 Vertical Slice 应由正式音频设计与资产替换）。
  - headless dummy 音频驱动不验证真实声卡输出（窗口客户端冒烟/live 在真实音频驱动下不报错且画面正常，但声音本身未录制核对）；`--mute=1` 仅手测+单测，未入 A2 集成断言；`threat/downed/revive` 的真实触发未做端到端（A2 关敌人/无受击）；`extract_close` 在「关窗即失败结算」流程中服务端 state 的 `extractionOpen` 不会先变 false（边沿代码已写、真实流程不可达，未断言）；静音偏好不落盘（重开恢复默认开声）、无独立音量滑杆。

### ADR-021：双窗口同启时第二客户端握手被 0.5s 重连循环打断——客户端连接重试修复（S11 回归暴露）

- **状态**：✅ 已采纳（2026-12-20，S11 修复；纯客户端连接逻辑，无协议/服务端/数值变更）
- **问题**：S11 加音效层后 `run_launcher_live.sh` L2（`--players 2 --bots 1`，3 人）由 45/45 退化为 42/45，且连续重跑同样失败：`玩家2` 首次 `CONNECT_TIMEOUT waited=15.0` → 回菜单 → `--menu-auto-start=1` 再次进局时对局已结算 → 连接/回菜单循环 → `--wall-timeout 70` 强停 `exit=2`（`BYE joined=3` 但窗口未走完，L2 三条断言 FAIL）。
- **根因**（诊断：临时打印每次重试的 `fps`/`peer.get_connection_status()`，并在 `f83c47c` 临时 worktree 用同参数对照——基线 L2 通过）：
  1. `game_client._process` 未连接时每 0.5s 调一次 `_connect()`，而 `_connect()` 每次都 `ENetMultiplayerPeer.new().create_client(host, port)` 并替换 `get_multiplayer().multiplayer_peer` → **打断仍在进行中的 ENet 握手**。
  2. 被替换掉的尝试在服务端留下**半开连接**；服务端 `ENetMultiplayerPeer.create_server(port, MAX_CLIENTS=4)` 槽位有限，半开连接要等 ENET 超时（数秒~十几秒）才释放。启动首帧本来就慢（实测 0.5s+，之后 700–1600 fps），音效层让 `_ready` 又多 ~150ms + 首帧更慢 → 第一次握手还没完成就被 0.5s 重试打断 → 每次重试都新增一个半开连接，很快占满 4 个槽位 → 新 SYN 被丢，直到约 19s 后半开连接超时才放行（此时对局已 settle），表现为「第二窗口十几秒连不上」。
  3. 诊断观察：失败期间每次重试 `status=1`（`CONNECTION_CONNECTING`），服务端 `PEER_CONNECTED` 直到 settle 后才出现；`--mute=1`（仍合成、不播放）同样失败，排除播放/声卡；对照基线同参数 L2 直接 3 人入局。故为**既有隐患被 S11 启动时序变化触发**，非音效逻辑错误。
- **决策**：`_process` 重试前检查 `peer != null and peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTING` → 保持现状、不重建；仅在 `peer == null` 或状态为 `CONNECTION_DISCONNECTED` 时才 `_connect()`；整体 `connect_wait`（默认 15s）超时与回菜单/预填逻辑不变。枚举名实测为 `MultiplayerPeer.CONNECTION_CONNECTING`（写成 `CONNECTION_STATUS_CONNECTING` 会 Parse Error）。
- **证据**：修复后同参数 L2 —— 服务端 3 条 JOIN（`s_01 机器人1` tick 50 / `s_02 玩家1` tick 113 / `s_03 玩家2` tick 117，不再等 settle）；两窗口 `CONNECTED → SETTLED → QUIT code=0`；`BYE joined=3 … exit=0`。`run_launcher_live.sh` **45/45 PASS**（重建后重导出的 exe）；`run_menu_boot_poc.sh` 41/41（含死端口 `--connect-wait` 超时路径）；`run_audio_poc.sh` 22/22；`run_all.sh` **26 步 948s 全绿**。回归防线：`run_launcher_live.sh` L2（桌面会话）。
- **未验证 / 风险**：ENet 自行超时期间（约 5–30s）不再主动重建 peer，若服务端恰在 `connect_wait` 内才启动，客户端可能在 15s 窗口内只尝试 1–2 次（超时后 `connect_wait` 回菜单，重试仍可用；此场景未实跑）；WebSocket 通道同用该重试逻辑，Web E2E 用重导出的 `build/web` 复跑确认基线可用（`run_export_runtime_smoke.sh`）；桌面真实弱网/切网未验证。

### ADR-022：姿态移动（潜行/奔跑）+ 装备/武器战斗/可击杀听伥 + 经济与补给商店（Sprint12，协议 v3）

- **状态**：✅ 已采纳（2026-12-20，Sprint12；**协议 v2→v3 破坏性增量**：`players` 加 `stance`/`armorBand`、`enemies` 加 `dead`、`state` 加逐客户端 `self`（`FIELD_SELF` 16 字段）、意图新增 `attack`/`heal`/`buy` 与 `weapon`、新增事件 `combat`/`profile`；`schema_validate.py` 71/71 与 `docs/protocol.md` 已同步）
- **需求来源**：用户 2026-12-20 实机试玩后反馈四点——①移动只有单一速度，要求加入走路/潜行/奔跑且产生不同程度声响（Ctrl 下蹲更慢更静、Shift 奔跑更快更吵）；②进局应有基础装备（护甲/近战/远程/投掷/医疗），新手装起步，带出高价值物品撤离可获奖，战利品可变卖为货币并在交易/商店系统购买；③带入局内的武器可以攻击；④敌人需要巡逻 AI 与视觉/听觉感知范围，且可被玩家攻击杀死。
- **决策**：
  1. **姿态（共享模拟，纯 flags 驱动，预测与服务端同一 `ArbStep`）**：`flags` bit1=潜行（2）/ bit2=奔跑（4），同时按潜行优先（bit0 仍手电）。移速倍率 潜行 ×0.55 / 奔跑 ×1.50（乘在负重/浮石 `speedMult` 之外，`step.gd` 内直接读 flags）；脚步间隔/强度：潜行 0.70s/0.10（**低于听觉下限 `ENEMY_HEAR_MIN_INTENSITY=0.15` → 听觉完全听不见**）、行走 0.5s/0.25（不变）、奔跑 0.32s/0.55（听觉半径≈201u 很吵）。听伥视觉对潜行者探测距离 ×0.6（288→172.8u；仍要求 LOS 且玩家开手电或所在房有真实灯）。客户端按住 Ctrl/Shift 读 `Input.is_physical_key_pressed` + `is_key_pressed` 兜底并打 `[CLIENT] STANCE stance=<0|1|2>`；`state.players[].stance` 公开粗档（0/1/2）。
  2. **装备目录单一来源 `game/shared/equipment.gd`（`ArbEquipment`，纯数据/静态函数）**：5 槽（armor/melee/ranged/throwable/medkit）10 件。新兵装 `STARTER_GEAR`=`armor_padded`（布甲吸收 2 次）/`melee_pipe`（铁管 40 伤害/56 距/0.55s）/`ranged_nailgun`（钉枪 22 伤害/6 发/340 距/0.35s）/`throwable_bottle`（燃烧瓶 80 范围伤害/96 半径/2 个/220 距/0.9s）/`medkit_small`（绷带回 1 档/1 次/0.8s）；商店件 `armor_heavy`(120,4 次)/`melee_axe`(90,75 伤害)/`ranged_shotgun`(140,60 伤害 4 发 240 距)/`throwable_canister`(80,120 伤害 3 个 120 半径 240 距)/`medkit_large`(70,2 次)。**每槽自动装备已拥有最高 tier**（无手动配装/无死亡掉落/永久拥有，局内弹药·投掷·医疗按装备 `count/ammo` 每局补满）。`sim.apply_loadout(sid, loadout)` 写 `player_equip` 与 `armorBand`（0 无/1 残/2 充足）；旧单测直接 `add_player` 默认空装备（零影响）。服务端 `--starter-gear=0` 关闭入局装备（S8 听伥受击/救援用例保持裸装口径；日志 `TEST_OVERRIDE starter_gear=0`）。
  3. **战斗与护甲（模拟权威，意图触发，冷却/数量校验沿用 `invalidState`/`cooldown` 原因码）**：新意图 `attack{weapon}`（melee 近战：±70° 扇形、射程+12u 敌半径、LOS；ranged：沿瞄准方向射线，投影/垂距 ≤ 敌半径+8u、LOS，消耗弹药；throwable：沿瞄准 8u 步进到墙前落点，半径+12u 范围伤害，**即时落地爆炸**，消耗次数）与 `heal`（未倒地且未满血、有医疗次数，回 1 档血）。护甲先吸收整次受击（不扣血档但仍产生 `threatConfirmed` 专发与 impact 噪声，timeline 记 `armor_hit`），耗尽后才按原 2→1→0 扣血档；近战/枪声/爆炸发出 `impact` 0.30–0.85 / `burst` 0.95 的公开噪声（复用既有 `NOISE_KINDS`，听伥会来调查）。攻击/击杀/爆炸广播 `combat{tick,by,weapon,enemyId,killed,x,y}`；`self` 逐客户端下发弹药/投掷/医疗/护甲/当前四槽 id 与剩余冷却。
  4. **听伥可击杀与感知**：`ENEMY_HP=120`（`EnemyAI.hp/max_hp/dead`，`take_damage`），HP≤0 → `state="dead"` 冻结（不再感知/移动/攻击；尸体保留在 state.enemies 且 `dead=true`、`alertBand=0`，payload band 规则不变）；新兵铁管 3 击、钉枪 6 发、燃烧瓶 2 个、消防斧 2 击、霰弹枪 2 发（60×2≥120）。原 S8 巡逻（`idle→patrol→investigate→chase→search`）与视觉/听觉感知保留，本轮加潜行视距缩减与可击杀性。
  5. **经济/商店持久化（`tools/persistence/settle.py`）**：新表 `profile_economy(nickname PK,currency,extractions,high_value_extractions,lifetime_value)`、`profile_gear(nickname,gear_id)`；`op_unlocks` 接受可选 `starter`（由服务端传 `Equipment.STARTER_GEAR`，首次按昵称入库、已拥有 `INSERT OR IGNORE`），响应扩展返回钱包/次数/装备；`op_settle` 接受可选 `profile{nickname,recoveredValue,highValue,milestones}`，**同一事务**仅在新账本行写入时 `currency += total`、`extractions+1`、`highValue ? high_value+1`、`lifetime += recoveredValue`，并按 `high_value_extractions` 发放里程碑装备（1 次→雷管罐、2 次→急救包、3 次→防暴背心、4 次→双管霰弹枪；已拥有不重复发），返回 `credit{currency,highValueExtractions,newGear,duplicateCredit}`；重复 `(sessionId,extractionId)` 不重复入账/发装备；失败结算（total=0）不传 profile 不入账。高价值撤离阈值 `HIGH_VALUE_EXTRACTION_VALUE=15`（带出异常回收价值合计）。`op_shop_buy{nickname,gearId,price,requiresHv}` 在 `BEGIN IMMEDIATE` 内校验 `alreadyOwned`/`needHighValue`/`insufficient`，扣款并入库，返回新余额/装备列表。服务端入局欢迎带 `profile`，购买后推 `MSG_PROFILE`；成功撤离 `_complete_settle_job` 把 `wallet`/`currencyEarned`/`newGear` 写入下发结算摘要并记 `[SERVER] CREDIT`（失败摘要无这些键）。商店购买在服务端**同步调用旁路**（仅购买瞬间，非 tick 常态路径；单次约 0.1–0.3s，未异步化）；购买**永久生效、下一局入局自动按最高阶装备**。
  6. **客户端/HUD/音效**：键位 `Ctrl` 潜行、`Shift` 奔跑、左键或 `J` 近战、右键或 `K` 远程、`G` 投掷、`R` 医疗、`B` 商店（数字键 `1–9` 与 `0`=第 10 项购买，`Esc/B` 关闭）；`--aim-dir=x,y`（QA/自动化锁定瞄准，忽略鼠标）；`--mute=1` 不变。HUD：自面板加高 144（姿态/护甲/生命/医疗/远程弹药/投掷/近战/携带）、提示两行、引导条上移；帮助浮层改 700×488 九行；简报更新四行键位；新增商店浮层（钱包/高价值次数/10 件目录/已拥有/价格/结果提示）；结算面板显示「货币 +X（余额 Y）」「里程碑奖励：…」。音效层 `CUES` 13→18（新增 `swing/shot/boom/heal/buy`，仍 ≤ -9dB、低通柔化、零 jump scare），`combat` 广播驱动近战/射击/爆炸音、`ACK ok` 驱动医疗/购买音。主菜单规则/键位行补新键。
  7. **协议 v3 同步**：`protocol.gd` `PROTOCOL_VERSION=3`、`FIELD_PLAYER + stance,armorBand`、`FIELD_ENEMY + dead`、`FIELD_L2_OBSERVABLE + stance,armorBand,dead`、`FIELD_STATE + self`、新增 `FIELD_SELF`、`FIELD_INTENT + weapon`、`INTENT_KINDS + attack,heal,buy`、`MSG_COMBAT`/`MSG_PROFILE`；`world_state.gd` `FIELD_WORLD + self`、make_player/make_enemy 新字段；`tools/ci/schema_validate.py` 镜像 71/71；`docs/protocol.md` 同步；探针/e2e/10 人检查中版本硬编码 2→3。
- **证据**：
  - `bash tests/integration/run_s12_sim_poc.sh` **46/46 PASS**（姿态移速比值 0.55/1.50、同按潜行优先；脚步 6/4/9 次与强度 0.25/0.10/0.55；听伥视距 230u 行走 chase vs 潜行 patrol、听觉 0.10 不响应/0.55 在 150u 响应、230u 超半径不响应；best_loadout/apply_loadout/self/护甲 2 次吸收后第 3 击掉血；铁管 3 击击杀与冷却/背后不命中/噪声；钉枪 6 发 hp 98→0 与弹药耗尽拒绝；燃烧瓶落点 472,192、2 个击杀与 burst 0.95；绷带回血/冷却/耗尽/满血拒绝；dead 听伥冻结且 payload dead=true）。
  - `bash tests/integration/run_shop_econ_poc.sh` **29/29 PASS**（新兵装首次入库/不重复；余额不足/门槛/负价格/空昵称拒绝；成功入账 35→货币 35、hv1、里程碑发雷管罐；同提取幂等不重复入账；DB economy/gear 断言；第二次 40→75；买斧 90→余额 5、重复购买 alreadyOwned；第 2 次高价值发急救包、已拥有不重复发；昵称隔离；旧口径 settle 不入账；账本 6 行）。
  - `bash tests/integration/run_combat_shop_poc.sh` **29/29 PASS**（真服务端 seed=7 + 真 `game_client.tscn` headless，aim-dir=-1,0；中文昵称「试玩员」预置钱包 200：welcome profile currency=200 + 新兵装 5 件 + self 初始 6/2/1/2；按住 Ctrl/Shift 注入 → state 自身 stance=1/2/0；按 B 开店 → 按 4 买消防斧 → ACK ok、PROFILE currency=110 且 gear 含 melee_axe、`[AUDIO] CUE buy`；Esc 关店；按 J 近战命中（hp 120→80）→ 按 K 远程 4 发（22×4）击杀 → `COMBAT killed=true`、enemy dead、ammo 6→2、`CUE swing/shot`；满血 R 被拒 invalidState；关窗失败结算 total=0 无 wallet 键不入账；服务端 PROFILE/LOADOUT/SHOP_BUY/COMBAT/heal 拒绝/SETTLE/DONE 行；sqlite 钱包 110 + 装备 6 件；客户端 `QUIT code=0`）。
  - 回归：`run_audio_poc.sh` **22/22**（18 cue，A1 单测与 A2 探针更新）；`run_menu_boot_poc.sh` 41/41；`run_launcher_smoke.sh` 12/12；`run_play_bat_pick.sh` 16/16；`run_exit_guard_poc.sh` 15/15；`run_settle_async_poc.sh` / `run_settle_contention_poc.sh` 8/8 / `run_sidecar_guard_poc.sh` / `run_join_async_poc.sh` / `run_unlock_persist_poc.sh` PASS；`run_enemy_raid_poc.sh` 33/33（加 `--starter-gear=0` 保持裸装受击口径）；`run_all.sh` **29 步 993s 全绿**（s12_sim 2s / shop_econ 8s / combat_shop 37s / audio 33s）；随后给 `combat_shop_probe` 补 Ctrl/Shift 姿态注入检查（state 自身 stance=1/2/0）并单独复跑 `run_combat_shop_poc.sh` **29/29（探针 19 检查，33s）**。
  - 按协议 v3 重导出 `build/windows/AnomalyRecoveryBureau.exe`（113,116,272 B）与 `build/web/index.pck`（8,571,492 B，含 equipment/新 HUD）；`run_export_runtime_smoke.sh` **18/18**（导出 exe 联机 + Chrome 真实点击主菜单→ws 入局）、`run_launcher_live.sh` **45/45**（真窗口经菜单/loop/双窗口/导出 exe）、`run_graybox_client_smoke.sh` PASS（窗口真实音频驱动，SHOT mean=0.0649 bytes=152971）。
  - 窗口目检（960×540，5 张截图）：简报四行键位不溢出、对局自面板 144 高与两行提示/引导条无重叠、帮助 700×488 九行+注记完整、商店 10 件列表与余额清晰、失败结算与（HUD 夹具渲染的）成功结算「货币 +35（余额 45）/里程碑奖励」排版正常。目检发现并修正：自面板加高后需整体上移引导条/提示两行。
- **未验证 / 风险**：
  - 所有数值（姿态速度/噪声、潜行听觉盲区、敌人 HP 与武器伤害、护甲吸收、高价值阈值 15、里程碑/价格）均为设计初值，**未经真人试玩调平**；目前默认仍只有 1 只听伥（`--enemy-count` 可调），多敌/4 人满员战斗难度未压测。
  - 鼠标左/右键点击攻击路径已实现但自动化只走了键盘等价位（`J/K`）；真实鼠标点击/右键菜单冲突未手测；`G/R/B/数字键` 在窗口中的手点未由真人复验（仅 headless 按键注入 + 窗口截图目检）。
  - 商店购买在服务端主线程同步调旁路（单次阻塞 tick ~0.1–0.3s，未异步化）；高并发同刻购买未测；跨机器共享同一 sqlite 时以旁路事务/重试兜底（继承 S6-2 风险）。
  - 设计取舍：装备永久拥有、死亡不丢失（非硬核搜打撤的「带出/损失」循环）；每槽自动选最高阶（不可手动选装）；弹药/投掷/医疗不可单独购买，按已拥有装备每局补满；投掷物即时落点爆炸无飞行/引信；远程为射线命中无弹道；护甲为「吸收整次受击」而非减伤百分比；高价值撤离按带出回收价值 ≥15 判定（非稀有度）；里程碑装备免费发，商店仍可提前原价购买（已拥有则不重复发/不可再买）。
  - 客户端 `aim-dir` 为 QA 参数；正式体验仍靠鼠标瞄准（窗口未做自动鼠标瞄准测试）。
  - Web 构建/导出 exe 需按 v3 重导出（旧 exe 协议 v2 会被新服务端拒绝）；Web 的 B 商店/中文昵称钱包显示未做浏览器实点验证。
  - 10 名外部真人 Go/No-Go 仍待组织（用户本人试玩确认仅口头入口证据）。

### ADR-023：S12 附带修复——`settle.py` stdout 中文编码致旁路 JSON 解析失败 + 已结算后服务端退出把客户端踢回连接超时

- **状态**：✅ 已采纳（2026-12-20，S12 回归暴露；两处均为既有隐患，非 S12 新逻辑缺陷）
- **问题 1（中文昵称读档/购买失败）**：中文昵称（如「试玩员」）首次入局出现 `[SERVER] PERSIST_ERROR … invalid json from sidecar: {"currency": 200, …`、`PROFILE_ERROR op=unlocks`，导致 welcome 无 profile、LOADOUT 为空、`SHOP_BUY … ok=false reason=invalid json from sidecar`。根因：`settle.py` 末尾 `json.dumps(result, ensure_ascii=False)` 把中文原样写到 Windows 管道（子进程默认 cp936），Godot `OS.execute(..., true)` 按 UTF-8/其规则解码得到非合法 JSON（与 ADR-019 记录的启动器侧同类问题；此前服务端测试昵称均为 ASCII 未触发，`play_launcher` 设置 `PYTHONUTF8=1` 掩盖了双击场景）。**修复**：`settle.py` stdout 统一 `ensure_ascii=True`（Unicode 转义，纯 ASCII 输出；调用方 `json.loads`/Godot `JSON.parse_string` 仍解码为正确中文，文件请求仍 UTF-8 读取/写入）。证据：`run_combat_shop_poc.sh` 中文昵称 29/29（探针 19 检查，含姿态注入）；`run_shop_econ_check.py` 29/29；`run_unlock_persist_poc.sh`/`run_join_async_poc.sh` 等旧回归全绿。
- **问题 2（结算后服务端退出，客户端误走连接超时/回菜单）**：`game_client.gd::_process` 以 `if not connected:` 判「尚未连上」，而 `_on_disconnected` 在已收到 SETTLED 后不处理，`connected` 仍变 false → 服务端 `SETTLED_HOLD_S=10s` 后 DONE 断连时，`elapsed` 已远超 `connect_wait=15s` → 打印 `CONNECT_TIMEOUT host=… waited=28.6 from_menu=false` 并 `_quit(1)`；若从主菜单进入（`from_menu=true`）则 `_return_to_menu` 会把玩家刚看到的结算面板顶掉回主菜单。**修复**：`_process` 仅在「未连接且 `session_id == ""`」时做连接重试/超时；`_on_disconnected` 在 `settled_payload` 非空时只打印 `SERVER_DISCONNECTED … settled=1 keep_panel` 并保持结算面板（不重连/不回菜单/不退出）；入局后（`session_id != ""`）断线沿用原逻辑（from_menu 回菜单显示原因 / CLI `_quit(1)`）。证据：`run_combat_shop_poc.sh` 探针 `--quit-after=32` 跨过服务端 DONE（tick 870 ≈28.6s）后 `QUIT code=0`，无 `CONNECT_TIMEOUT`；此前同参数为 `QUIT code=1` 且 `CONNECT_TIMEOUT waited=28.6`。
- **未验证 / 风险**：真实双击 `play.bat` 打完一局停留结算页 10s 以上等服务器自动退出再按 Enter 的手感未真人复验（逻辑已由探针跨 DONE 覆盖）；中文昵称在 Web/其它 Python 环境的 stdout 编码路径未逐平台复测（`ensure_ascii=True` 后应与环境无关）；主菜单已结算后断连的场景（from_menu=true）探针未单测（同一分支代码路径）。
