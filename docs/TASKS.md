# TASKS — 当前任务与完成情况

> 更新原则：任务状态实时维护；完成的定义 = 有可验证交付物 + 证据路径，不是"代码存在"。

## 图例

- ✅ 完成（有交付物）· 🔄 进行中 · ⬜ 待办 · ⛔ 阻塞

---

## 立项阶段（阶段 ① 概念）

| # | 任务 | 状态 | 交付物 / 证据 |
|---|---|---|---|
| P0-1 | 环境诊断（工具链、Git、工作区） | ✅ | 立项方案 §0 事实基线 |
| P0-2 | 组建专家团队并 spawn 三条线 | ✅ | 团队 anomaly-recovery-bureau |
| P0-3 | 概念文档 | ✅ | `docs/concept.md`（189 行） |
| P0-4 | 核心系统 GDD | ✅ | `docs/gdd/core-systems.md`（523 行，含 §3.8 L1 硬依赖） |
| P0-5 | 技术选型 | ✅ | `docs/architecture/tech-selection.md`（218 行） |
| P0-6 | 软件架构初步设计 | ✅ | `docs/architecture/overview.md`（249 行） |
| P0-7 | 多人通信协议 | ✅ | `docs/protocol.md`（218 行） |
| P0-8 | 技术风险登记册 | ✅ | `docs/architecture/risks.md`（224 行，15 条） |
| P0-9 | 美术与视觉方向 | ✅ | `docs/art/visual-direction.md`（v0.6，326 行，Godot 管线） |
| P0-10 | 三方对齐（视觉/玩法/技术语义） | ✅ | L0/L1/L2 数据授权、灯状态权威、非颜色徽记、L1 合作硬依赖、三条视觉接口约定已落盘 |
| P0-11 | 立项方案汇编 | ✅ | `docs/PROJECT-CHARTER.md` |
| P0-12 | 知识管理文档（README/AGENTS/ROADMAP/DECISIONS/TESTING/TASKS） | ✅ | 本目录与仓库根目录 |
| P0-13 | Git 仓库初始化、远端关联、初始提交并推送 | ✅ | 3 次提交（516cf72、5057064、127e22e），已推送至 origin/master |
| P0-14 | **产品负责人总体确认** | ✅ | 立项方案已确认；D1 拍板选 B |
| P0-15 | **D1 路线切换：A → B（Godot 4.8 原生）** | ✅ | 四份技术文档按 B 重写（tech-selection 261 行 / overview 301 行 / protocol 290 行 / risks 243 行）；美术 v0.6（326 行，Godot 管线）；立项方案与知识文档同步更新；待提交 |

> D1 由产品负责人于 2026-12-19 拍板选 B（Godot 4.8 原生），专家团原建议 A。技术线四份文档与美术侧已按 B 路线重写；策划侧机制文档（不可见性三档授权、灯权威、剪影契约）不随引擎变更。

---

## 第一阶段执行计划（阶段 ②③，确认后启动 · B 路线）

| # | 任务 | 负责人 | 状态 | 验收证据 |
|---|---|---|---|---|
| S1-0 | 安装 Godot 4.8 stable + 导出模板，跑通 headless 语法门 | engineering-lead | ✅ | `4.8.stable.official.6b1d9928d` 已装并验证；headless 加载/语法门/class_name 注册通过（提交 2936725） |
| S1-1 | 工程骨架（res://game/{shared,server,client}/、project.godot、gdUnit4/CI） | engineering-lead | ✅ | 骨架落盘并通过语法门；CI 与 `.godot/` 忽略已加（gdUnit4 addon 已于 S2-HARDEN vendor，见 S2-5） |
| S1-2 | 钉 Godot 4.8 stable + 已核实 API 与 K1–K10 留档 | engineering-lead | ✅ | `docs/engine-reference/godot/README.md` 含实测记录与 K1/K2 实测结论 |
| S1-3 | Python sqlite3 旁路持久化服务骨架（事务 + 幂等） | engineering-lead | ✅ | `tools/persistence/settle.py`：WAL + BEGIN IMMEDIATE + UNIQUE(session_id, extraction_id)；重复 settle 返回首次 summary 且 rows=1；独立复跑确认 |
| S1-4 | 共享层协议 schema + 世界状态 + seeded RNG（纯 GDScript 值类型） | engineering-lead | ✅ | protocol/rng/world_state/step/visibility 已实现；schema 校验 51/51、17 项运行时冒烟通过；gdUnit4 单测 3 套件 16/16 已在 S2-HARDEN 实跑通过 |
| S1-5 | dedicated server 骨架：ENet 连接/房间/30Hz step/输入缓冲 | engineering-lead | ✅ | 3 进程实测 PASS：两客户端加入、30Hz tick（delta=0.03333）、越权输入 clamp 审计、band=0 时 payload 无对方、恢复后收敛；`bash tests/integration/run_net_poc.sh` exit 0（`game/server/raid_server.gd` + `game/client/net_client.gd`） |
| S1-6 | 移动预测 + 和解 + 远端插值最小实现 | engineering-lead | ✅ | 实测 PASS：确定性自检、注入 10 单位误差后 hard 和解拉回（final diff=0.00000）、远端 100ms 插值 strict_between=220/615 无越界；net 回归 + schema 51/51；`run_prediction_poc.sh` exit 0（`prediction.gd`/`remote_interpolator.gd`/`prediction_client.gd`） |
| S1-7 | **可见性裁剪 PoC（B 路线最大风险）** | engineering-lead | ✅ | **结论：双同步器 FAIL（band=1 泄露 L2 字段）、逐客户端 send_bytes PASS（四断言全过，两客户端复现）**；主理人已独立复跑确认；决策 ADR-001 改用逐客户端 payload（提交 3419b5b） |
| S1-8 | 光照遮罩 SubViewport + LightOccluder2D 可见多边形 PoC | art-director | ✅ | 窗口渲染实测 **12 PASS / 0 FAIL**（RTX 3060）：SubViewport 480x270 → shader 三档量化、手电锥+PCF5 阴影墙后截断、L1 中性灰/L2 保异常色/L0 近黑、flicker_amp=0 档位稳定、brightness/contrast 生效；截图 `tests/lighting_poc/out/`；CPU wall-clock ≈0.5ms（非 GPU 成本，性能预算仍未实测不承诺）；headless 仅逻辑自检 |
| S1-9 | 异常规则引擎 PoC（数据驱动 + SignalBus + 2 异常） | engineering-lead | ✅ | 28/28 断言 PASS：SignalBus 上限 64/级联深度 8 截断、回声罐记录+回放、噤声偶衰减+抑制 voice+爆音、共享冷却、脱离区域 5s、确定性签名一致、可扩展注册；`run_anomaly_poc.sh` exit 0 |
| S1-10 | 关键操作防作弊 + 结算幂等 | engineering-lead | ✅ | 17 条客户端断言 PASS：合法 recover ok、越距/不可见/重复 seq/超频/错误所有权各返对应原因码、不可见与不存在同码不泄露、extract 生成 extractionId、重放同幂等键返回同一 id；ledger 仅 1 行、重复提交 duplicate=true；三项回归 + schema 63/63；`run_intent_settle_poc.sh` exit 0 |
| S1-11 | **L1 剪影合作机制**：服务端权威倒地姿态 + 六类手势剪影（silhouetteId 资源键 + identityMark 正交） | engineering-lead | ✅ | headless 实测 PASS：观察者 199 样本 stub 恰好 7 键（+信封 2 = 9）+ band=1 无 L2 字段；stand→down→trapped→stand 时间线；六手势逐一 accepted=6；identityMark 切换不变；伪造/冷却/非法/超频被拒且不泄露到 stub；回归 + schema 65/65；`run_silhouette_poc.sh` exit 0。美术可辨识度截图待 S1-8 |

---

## 待确认项（不阻塞立项，须在对应阶段解决）

| # | 待确认 | 责任人 / 归属 | 期限 |
|---|---|---|---|
| Q1 | ~~D1 技术路线~~ **已定：B（Godot 4.8 原生）**；其余 D2'–D9 见 `docs/DECISIONS.md` | ✅ D1 已解决；D2' 待产品负责人 | D2' 公开试玩前 |
| Q2 | ~~`silhouetteId` 语义~~ **已定：可变的剪影资源键，非实体类型 ID**；六类手势 + 权威姿态 + `identityMark` 正交；不新增字段、不泄露类型/血量/警觉度；机制无需降级 | engineering-lead 已确认 → art-director 定剪影资产清单 | ✅ 已解决；资产清单待阶段③ |
| Q3 | "L2 才写入身份 / 位置重裁剪"的服务端实现成本 | engineering-lead | 阶段③ |
| Q4 | **D2' 分发形态**：ENet 走 UDP，Web 导出无法连接；若需 Web 须加 `WebSocketMultiplayerPeer` 专项 PoC | 产品负责人 | 公开试玩前（MVP PC 原生不受影响） |
| Q5 | **K1–K10 Godot 4.8 知识缺口**：双同步器+spawner 行为、可见性时序、30Hz 对齐、gdUnit4 兼容性、Web 通道吞吐等 | engineering-lead | 阶段③逐项 PoC（见 `protocol.md` §7） |
| Q6 | ~~光照性能与剪影可辨识度~~ 光照 PoC 已完成（窗口渲染 12/0 PASS，CPU wall-clock ~0.5ms 非 GPU 成本）；**仍缺 GPU 分项计时 / 4 光源压力 / 剪影六手势真实截图可辨度（待与光照整合）** | art-director | 阶段④前 |
| Q7 | 音效字幕文案（与音频侧协作） | audio-director | 阶段⑤ |

---

## Sprint1 收尾（2026-12-19）

- 11 项任务 S1-0 ~ S1-11 全部完成，均有可复跑实测证据（`tests/integration/run_*_poc.sh`、`tests/lighting_poc/run_lighting_poc.sh`）。
- 提交链：2936725 → 3419b5b → 408061c → e43fe75 → cc268ab → 5bca155 → 71a3672 → 60fc92f → 56cb2a1（已推送 origin/master）。
- **已知未验证/待办（Sprint2 候选）**：
  1. 正式化：把 6 个 PoC（raid_server/net_client/prediction/anomaly/intents/silhouette）整合成单一正式 `RaidRoom` 服务端与客户端入口；状态 payload 从 JSON 换紧凑二进制差量；unreliable_ordered 策略与丢包重发窗口。
  2. 重连宽限期 + 令牌 + 重连全量快照（S1-7 重连部分）。
  3. 地图模块化生成（6–10 房间随机拼接）、任务/撤离点/窗口、结算 UI。
  4. 其余 MVP 异常：镜苔、浮石（共生机件/忆液留后）；异常线索网络复制（anomalyCue）。
  5. 敌意实体 AI（感知噪声/光、可诱导）。
  6. gdUnit4 addon 离线 vendor 并跑通 tests/unit 三个单测；CI 跑通。
  7. 设计侧复核 ADR-002 占位与剪影/手势手感常量；真实玩家灰盒试玩（阶段④ Go/No-Go）。
  8. GPU 性能分项、4 光源压力、剪影六手势截图可辨度；audio 线接入。
  9. 公开试玩前必须拍板 D2'（PC 原生 only vs Web 通道）与其余 D5–D9。

---

## Sprint2：整合可玩灰盒单局（进行中）

> 目标：把 Sprint1 的 11 个 PoC 整合成可玩的灰盒单局（进入→搜索→回收→撤离→结算）。唯一执行口径：`docs/gdd/graybox-mvp-spec.md`。决策：ADR-003。

| # | 任务 | 负责人 | 状态 | 证据 |
|---|---|---|---|---|
| S2-1 | 灰盒单局规格 + ADR-002 复核（`docs/gdd/graybox-mvp-spec.md`） | design-strategist | ✅ | 918 行规格：撤离窗口 300/540s、登载协议、4 异常+2 环境异常、听伥 AI、地图/结算/试玩验收 |
| S2-2 | 视觉模块：`ArbLightingLayer` + `ArbGrayboxDraw`（`game/client/view/`） | art-director | ✅ | `tests/view_poc/run_view_poc.sh all` → **53 PASS / 0 FAIL**（窗口 960×540）；主理人独立复跑 + 截图目检确认 |
| S2-3 | 共享模拟层：balance/mapgen/raid_sim/镜苔/浮石/连锁停电/回声潮/听伥/mission_flow | engineering-lead | ✅ | `run_raid_sim_poc.sh` → **127/127 PASS**，schema 69/69，全量回归绿；主理人独立复跑确认（提交 `e1c6157`） |
| S2-4 | **正式 RaidRoom 整合 + 可玩窗口客户端 + e2e + 重连** | engineering-lead | ✅ | `raid_room_server.gd` + `game_client.tscn`（接 `ArbLightingLayer`/`ArbGrayboxDraw`/`game_hud.gd`）+ `game_bot.gd`；主理人独立复跑 **e2e 99/99 PASS**、**reconnect 17/17 PASS**、**窗口冒烟 PASS**（截图 `tests/graybox_poc/out/client_shot.png` 已目检） |
| S2-5 | gdUnit4 vendor + 滑窗修复 + `voice` 噪声类 + run_all + CI | engineering-lead | ✅ | `addons/gdUnit4` v7.0.0/master vendor → **16/16 PASS**；`run_silhouette_poc` 加 `[WINDOW]` 13 条（旧 bug 可被抓）；`run_all.sh` 全量 **246s 全绿**（主理人独立复跑）；CI 已加 raid_sim/e2e/reconnect 步骤（GitHub runner 未实跑） |

**协议 v2 增量**（ADR-003，`PROTOCOL_VERSION 1→2`）：`INTENT_KINDS += drop, speak`；`NOISE_KINDS` 8 类；`FIELD_SETTLEMENT += unlocks`；`LIGHT_KINDS` 3 类（假光源对外伪装 `fluorescent`）；`mission.id = m_recover2:<targetCategory>`、`countdown`=距下一节点秒数。

**灰盒已知简化/未验证**：Δ1–Δ22（无门/toggleLight/无敌意共鸣/单只敌人/无双人运输）；真实玩家试玩（阶段④ Go/No-Go）未做；GPU 光照分项耗时未测；`prediction.gd` 未接入正式客户端（本地用权威位置 30Hz + 相机平滑，远端 100ms 插值）；CI/GitHub runner 未实跑；4 人满员长时稳定性、真人键鼠手感未验证；`--battery-init`/解锁跨局账号持久化未接存储（仅进程内 + 结算返回 unlocks）；`settle.py` 同步调用仍在 tick 内。

**总回归入口**：`bash tests/integration/run_all.sh`（10 步，≈246s；`--skip-e2e` ≈97s）；`bash tests/integration/run_gdunit4.sh`（16 条单测）；窗口类：`tests/view_poc/run_view_poc.sh all`（53 条）、`tests/integration/run_graybox_client_smoke.sh`（需显示环境）。

---

## Sprint3：预测接入 + 跨局成长 + Web 通道与导出（收尾，2026-12-19）

> 依据：产品负责人授权（除真人试玩外不再逐项请示，按最优判断推进）。决策：ADR-005 / ADR-006 / ADR-007。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S3-1 | 本地预测接入客户端（colliders 注入 + 负重移速本地重算 + 30Hz 输入节拍 + reset_to） | ✅ | `run_prediction_wall_poc.sh` **20/20 PASS**（900 tick 撞墙 diff=0.00000 / hard=0 / 不穿墙 / 延迟上界 12.05≤12.48u；对照组穿墙 172u；speed_mult_for 与服务端一致） |
| S3-2 | 跨局解锁持久化（`profile_unlocks` + `unlock_grant`/`unlocks` ops + 加入时生效） | ✅ | `run_unlock_persist_poc.sh` **PASS**（ops 12/12；真服务端 vet=150 / rookie=100）；e2e 日志 `UNLOCK_GRANT ... persisted=["battery_pack"]` |
| S3-3 | D2' Web 通道 PoC（`--transport=ws`：server/client/bot/探针）+ 导出模板安装 + Windows/Web 导出 | ✅ | `run_ws_transport_poc.sh` **PASS**（WS 机器人完整结算局 total=40 + 解锁落库）；模板 4.8.stable 已装；`build/windows/*.exe` 104.9MB、`build/web/*` 导出 exit 0（未做运行时/浏览器加载验证） |
| S3-4 | 回归/CI 接入 + 文档同步（DECISIONS/README/ENGINE-REF/ROADMAP/TASKS） | ✅ | `run_all.sh` **13 步 408s 全绿**（主理人实跑：pred_wall 2s / unlock_persist 7s / e2e 159s / ws_transport 142s / reconnect 38s）；`ci.yml` 增 3 步；文档同步 |
| S3-5 | 遗留（S4 候选） | ⏳ | `settle.py` 移出 tick（旁路线程化）；回声潮对异常内部噪声二次放大；导出二进制运行时冒烟 + 浏览器 Web 联机实加载；真人试玩（阶段④ Go/No-Go，唯一必须由产品负责人/真人参与项） |

**Sprint3 总回归入口**：`bash tests/integration/run_all.sh`（13 步；`--skip-e2e` 跳过 e2e+ws 两个慢项）。

| S3-6 | 导出产物运行时实测（Windows exe 联机运行 + Web 构建 Chrome 实加载）与 Web 默认 ws/内嵌中文字体修复 | ✅ | `run_export_runtime_smoke.sh` **12/12 PASS**；`run_graybox_client_smoke.sh` 仍 PASS；ADR-008 |

---

## Sprint4：回声潮二次放大 + 结算异步化 + 真人试玩首轮（2026-12-19）

> 依据：产品负责人授权（除 10 人外部真人试玩 Go/No-Go 外自决推进）；S4-0 作者自测后指示「继续开发」。决策：ADR-009 / ADR-010。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S4-0 | 真人试玩首轮（作者自测 2 场，导出 exe + 规范时长） | ✅（仅冒烟） | `playtest/sessions/2026-12-19_owner_solo_{01,02}.md`：01 空局作废；02 中途退出 128.2s、1 件浮石、5 手势/13 喊话/丢弃重取均 ACK ok；未到撤离窗、无结算；**不计入 §8 验收样本，10 人外部真人仍待测** |
| S4-1 | 回声潮二次放大（异常引擎内部噪声过同一潮变换） | ✅ | `run_tide_secondary_poc.sh` **11/11 PASS**；`run_raid_sim_poc.sh` 127/127 不变；ADR-009 |
| S4-2 | 结算异步化（WorkerThreadPool + `_sidecar_mutex`，失败/成功/宽限路径） | ✅ | `run_settle_async_poc.sh` **8/8 PASS**；`run_graybox_e2e.sh` 99/99；ADR-010 |
| S4-3 | 总回归/CI 接入 + 文档同步 | ✅ | `run_all.sh` **15 步 446s 全绿**；`ci.yml` 增 tide_secondary/settle_async；gdUnit4 16/16；README/DECISIONS/TASKS/ROADMAP/engine-ref 同步 |
| S4-4 | 遗留（S5 候选） | ⏳ | 10 人外部真人试玩（阶段④ Go/No-Go）；sidecar 超时看门狗；4 人满员结算/长时稳定性压测；作者短局暴露的「未到撤离窗即退出」灰盒引导/退出确认 UX；`wss` 线上部署；潮期内部重播听感调平 |


---

## Sprint5：结算看门狗 + 退出保护/撤离引导 + 4 人满员压测（2026-12-19）

> 依据：产品负责人授权（除 10 人外部真人试玩 Go/No-Go 外自决推进，本轮口谕「直接继续」）。决策：ADR-011 / ADR-012 / ADR-013。全部为服务端健壮性、客户端 UX 与测试，**无协议/线格式变更**（`PROTOCOL_VERSION=2` 不变）。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S5-1 | 结算 sidecar 超时看门狗（`--settle-timeout-s`，默认 10s）：超时降级 SETTLED（附 `settleError` 可选键）、`SETTLE_TIMEOUT`/`SETTLE_ERROR`、孤儿任务回收、收尾不被挂起任务阻塞 | ✅ | `run_settle_timeout_poc.sh` **17/17 PASS**（场景 A 挂起 4s：waited_ticks=30、SETTLE_ERROR 恰 1 条、`SETTLE_TIMEOUT_DONE`、账本 0 行；场景 B 挂起 12s：`DONE tick=751` 早于孤儿结束≈782）；`run_settle_async_poc.sh` 8/8 不变；ADR-011 |
| S5-2 | 退出保护与撤离引导：`auto_accept_quit=false` + 关窗/Esc 退出确认浮层（Enter 确认放弃本局 / Esc 返回）；HUD 引导条（未开窗红字警示/开窗引导/登载中）；结算面板 `settleError` 警示行 | ✅ | `run_exit_guard_poc.sh` **15/15 PASS**（真实 `game_client.tscn` headless 驱动 + 真服务端：关窗被拦、Esc 取消后 state 280→298 继续、Enter 退出后服务端无 EXTRACT/SETTLE、账本 0 行）；4 态 HUD 截图目检（`tests/graybox_poc/out/hud_*.png`）；ADR-012 |
| S5-3 | 4 人满员并发结算 + 长局稳定性压测；兼修：撤离后输入缓冲堆积（`_handle_input` 对已撤离/已结算不入缓冲）、机器人绕航点打转（`_goto` 航点推进 + 3s 无进展换路 + 取件 9s/扫描点 7s 放弃） | ✅ | `run_fullroom_poc.sh` **25/25 PASS**（seed=7，三次整局：第 1 次修 bot 前 A1 卡死 290s 失败；第 2 次修复后 EXTRACT 4811 → 4 条 SETTLE → 暴露 `bufferOverflow`×7；第 3 次修缓冲后 EXTRACT 4911 → rows 1→4 total 20/25/40/24，s_03 解锁 `battery_pack` → PHASE_SETTLED 4971 → DONE 5270，账本 4 行合计 109，AUDIT=0，节拍偏差 0.34s；run_all 中第 4 次 EXTRACT 5261 → PHASE_SETTLED 5317 → DONE 5616，wall 187.69s，25/25）；过程如实记入 ADR-013 |
| S5-4 | 回归/CI 接入 + 文档同步 | ✅ | `run_all.sh` **18 步 730s 全绿**（settle_timeout 57s / exit_guard 32s / fullroom 192s / e2e 155s / ws_transport 137s / reconnect 38s；intent_settle 第 1 次瞬时启动失败重试后通过，属既有 rc=127 抖动）；fullroom 实跑 25/25（EXTRACT tick 5261 → rows 1→4 → PHASE_SETTLED 5317 → DONE 5616，wall 187.69s）；`ci.yml` 增 3 步（runner 未实跑）；gdUnit4 16/16；窗口冒烟 `run_graybox_client_smoke.sh` 复跑 PASS（新引导条入镜）；DECISIONS ADR-011/012/013、README、ROADMAP、protocol §3.6、engine-ref §15、本表、工作日志同步 |
| S5-5 | 遗留（S6 候选） | ⏳ | **10 人外部真人试玩（阶段④ Go/No-Go，唯一待用户组织项）**；看门狗无法终止挂起的 python 进程（`OS.execute` 无取消）+ `hello` 同步读 `profile_unlocks` 待异步化；窗口真实点关闭按钮 OS 级实测与 Web 关闭标签不可拦的文案说明；HTTPS/`wss` 线上反代部署；潮期内部重播听感调平；4 人 + 听伥（`--enemy-count=1`）与同时断线压测；Firefox/Safari/移动端兼容；GitHub Actions runner 实跑 |

---

## Sprint6：10 人试玩排期落地 + 自动玩家彩排（2026-12-19）

> 依据：产品负责人「试一下 10 人试玩吧」。10 名外部真人只能由用户组织，故本轮以 **10 个自动玩家按 §8.1 排期 15 场实跑**（彩排，不计入 §8.4 人工验收样本）验证整条流水线，并补齐真人场次可直接执行的种子册/手册；同时修复实跑暴露的共用账本并发问题。决策：ADR-014。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S6-1 | 排期种子册：`tools/playtest/seed_dump.gd` + `make_seed_book.py` → `playtest/seed_book.md/json`（15 场：A 6 单人 / B 8 双人 / C 1 四人；session-start 段 101…1501） | ✅ | 随机重启搜索第 9 次命中；§8.4 #6 六项派生差异全部 ≥4（门槛 ≥3），类别分布 4/4/3/4；`seed_book.md` §7 已写入 `playtest/README.md` |
| S6-2 | 多服务端共账加固：服务端 `--session-start=N`（会话号段）、请求文件带 PID、`settle.py` 15s 超时 + busy_timeout + 12 次瞬时错误（locked/busy/readonly）退避重试、`_exec_sidecar_raw` 无输出重试 3 次 + 错误取尾部 400 字符 | ✅ | `run_settle_contention_poc.sh` **8/8 PASS**（3 轮 × 26 并发墙钟 1.39/1.34/1.60s，rows 1..78，total 1950，unlocks U00..U07）；standard 彩排 0 次 `SETTLE_ERROR`；ADR-014 |
| S6-3 | 彩排调度器 + 断言器：`tests/integration/tenplayer_rehearsal.py`（按 seed_book 3 波并发、线程/进程管理、超时回收、收尾清理 req 文件）+ `tenplayer_check.py`（32 条断言）+ `run_tenplayer_rehearsal.sh` | ✅ | `--mode=standard` **32/32 PASS**，总墙钟 968.6s；三波 323.47/322.73/322.42s；26 人次全部撤离落账、rows 1..26、账本 26 行合计 772、解锁 6 昵称、后续 150 登录 9 人次；报告 `playtest/rehearsals/2026-12-19_tenplayer_rehearsal.md`。轨迹：调试 quick 2 轮 → standard 第 1 轮 18/32（readonly 失败）→ 第 2 轮 23/32（断言器误设共用 xid）→ 修断言器后同一输出目录复核 32/32 |
| S6-4 | 回归/CI 接入 + 文档同步 | ✅ | `run_all.sh` **19 步 696s 全绿**（新增 settle_contention 5s；settle_async 28s / settle_timeout 58s / exit_guard 32s / e2e 155s 96/96 / ws_transport 138s / fullroom 168s 25/25 / reconnect 38s 17/17）；`ci.yml` 增 settle_contention（彩排 ~16 分钟不入 CI）；DECISIONS ADR-014、README、ROADMAP、engine-ref §16（K28–K32）、playtest/README §8、本表、工作日志同步 |
| S6-5 | 遗留（S7 候选） | ⏳ | **10 人外部真人试玩（阶段④ Go/No-Go，唯一须用户组织）**：材料已就绪（`playtest/seed_book.md`、`playtest/README.md` §7）；彩排为 bot + `--enemy-count=0` + 同机进程；`settle.py` 重试仅缓解 Windows WAL 竞争；听伥下 10 人并发/跨物理机/`wss` 未测；AI 专家团 S5 既有遗留（看门狗无法杀 python、`hello` 同步读 unlocks、OS 级关窗、潮期听感调平、CI runner 实跑、Firefox/Safari/移动端） |

---

## Sprint7：服务端主路径去阻塞收口（异步入房 + 旁路进程级硬超时）（2026-12-19）

> 依据：产品负责人「我上哪找 10 名玩家真人试玩去？……直接开发下一阶段！」——阶段④的 10 名外部真人不可得，按长期授权不等真人、按最优判断推进开发：把 S5-5/S6-5 反复遗留的两条服务端主路径阻塞清掉。决策：ADR-015。**无协议/线格式变更**（`PROTOCOL_VERSION=2` 不变）。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S7-1 | 入房读档异步化：`profile_unlocks` 读取移出 tick（`JOIN_DEFER`→工作线程→`_poll_pending_hellos`→`JOIN_RESUME`/`JOIN_ASYNC_DONE`；等待中掉线 `JOIN_CANCELLED`；`_finish` 等 pending 清空）；删除 `_load_profile_unlocks`/`_run_sidecar` | ✅ | `run_join_async_poc.sh` **15/15 PASS**（vet 延迟 1s 读档期间 late2 完成入房，`DEFER 23 < late2 JOIN 75 < RESUME 81`；vet welcome 150 / late2 100；vet2 掉线取消无 JOIN；`DONE tick=240 reason=tick_limit`）；ADR-015 |
| S7-2 | 旁路进程级硬超时守卫：`tools/persistence/sidecar_guard.py`（`Popen`+`communicate(timeout)`，超时 `kill` 返回 `guard_timeout after Ts (sidecar killed)`；透传输出/退出码）；服务端 `--sidecar-guard` / `--sidecar-guard-timeout-s`（默认看门狗+2s，0 关闭）；settle/unlock_grant/unlocks 统一外包 | ✅ | `run_sidecar_guard_poc.sh` **13/13 PASS**（G1 守卫 1.5s 先杀：探针 SETTLED `settleError=guard_timeout after 1.5s (sidecar killed)`、墙钟 15525ms、`SETTLE_ERROR` 1 条、无 `SETTLE_TIMEOUT`、账本 0 行；G2 守卫关闭回纯看门狗）；`run_settle_timeout_poc.sh` 17/17（场景 B 改判为守卫 kill 后 `SETTLE_TIMEOUT_DONE 523` ∈ (452, 751)）；ADR-015 |
| S7-3 | 回归/CI 接入 + 文档同步 | ✅ | `run_all.sh` **21 步 750s 全绿**（新增 join_async 10s、sidecar_guard 55s）；10 人彩排 `--mode=standard` **32/32 PASS**（总墙钟 971.3s，323.98/323.89/323.24s 三波）；`ci.yml` 增 join_async / sidecar_guard 两步（runner 未实跑）；ADR-015、README、ROADMAP、engine-ref §17、本表、工作日志同步 |
| S7-4 | 遗留（S8 候选） | ⏳ | **10 名外部真人 Go/No-Go 仍待组织**（唯一必须真人的验收项；材料见 `playtest/`）；`--enemy-count=1`（听伥）下多人/满员压测与 bot 躲敌；同时断线/宽限过期风暴压测；`wss` 线上反代部署与 HTTPS 实测；Firefox/Safari/移动端实加载；潮期内部重播听感调平（需真人或可听化代理）；OS 级点关闭按钮/Web 关闭标签文案；GitHub Actions runner 实跑；guard 在低配机延迟标定 |

---

## Sprint8：听伥联机闭环（2026-12-19）

> 依据：S7-4 遗留「`--enemy-count=1`（听伥）下多人压测与 bot 躲敌」为首项；继续按长期授权不等外部真人推进。首跑即暴露听伥 AI 缺陷与协议缺口。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S8-1 | 听伥 AI 修复：`enemy_ai.gd` 加 `pursued_key`，search/patrol 不因同一静态刺激键重复 investigate（修出生点与房间灯重合时逐 tick investigate↔search 振荡/永不出生点）；`raid_sim_poc.gd` 增 2 条回归（无抖振、12s 内离点 >80u） | ✅ | `run_raid_sim_poc.sh` **129/129 PASS**；修复后探针：种子 1/3/9463/9067 均 investigate→search→patrol 离开出生点，80s 位移 1476–2644u |
| S8-2 | 服务端 `threatConfirmed` 专发：`_threat_sent` 游标消费 `sim.threat_events` → 只向受击者 `_send_to_session({"t":"threatConfirmed","id","tick","directionBand"})` + `[SERVER] THREAT_CONFIRMED`；协议不变（v2） | ✅ | `run_enemy_raid_poc.sh` 33/33（5 条：s_01×3 id 1,2,5 / s_02×2 id 3,4，不广播、不串发） |
| S8-3 | 客户端受击红晕：`game_client.gd` 收 threatConfirmed → `game_hud.gd::_draw_threat`（四边红色渐隐叠条 + 朝向箭头 + 方位文字，1.2s）；机器人记录 healthTrace/threatEvents/听伥观测/队友倒地并入报告 | ✅ | 同上报告字段断言；HUD 绘制逻辑无像素自动断言（未做窗口实拍） |
| S8-4 | 听伥联机演练：`--enemy-mode=victim\|rescuer`（默认空=旧行为）+ 服务端 TEST_OVERRIDE `--enemy-at=x,y`；`run_enemy_raid_poc.sh` + `enemy_raid_check.py`（33 条） | ✅ | **33/33 PASS**，墙钟 51.5s（连跑 3 次稳定 51.45–51.50s）；victim 2→1→0→1→0、首击 29.7s、间隔 2.50s、救起 3.33s、teamWiped、账本 2 行 |
| S8-5 | 回归/CI 接入 + 文档同步 | ✅ | `run_all.sh` **22 步 806s 全绿**；`ci.yml` 增 enemy_raid；ADR-016、README、ROADMAP、engine-ref §18、本表、工作日志同步 |
| S8-6 | 遗留（S9 候选） | ⏳ | **10 名外部真人 Go/No-Go 仍待组织**（材料见 `playtest/`）；4 人满员 + 听伥（`--enemy-count=1`）联机压测与 bot 闪避/躲敌；真人听伥难度/红晕可读性调平（修复后听伥会离点巡游、逐灯调查）；同时断线/宽限过期风暴；`wss` 线上反代与 HTTPS 实测；Firefox/Safari/移动端；潮期听感调平；CI runner 实跑；guard 低配机延迟标定 |

---

## Sprint9：可玩入口——主菜单 + 一键开局 + 开局简报/帮助（2026-12-19）

> 产品负责人指示「继续不要停，先跳过所有的真人试玩，一直开发到游戏能玩为止」——先补「人能自己开一局并打完看到结算」的入口（原状：必须敲 3 条终端命令，无菜单、连不上无声挂住、新手无键位/规则提示）。决策：ADR-017。**无协议/线格式/玩法数值变更**（`PROTOCOL_VERSION=2`）。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S9-1 | 主菜单（`main_client.gd/.tscn`，`run/main_scene` 切换）：昵称/地址输入、开始/退出、地址校验、设置记忆、`arb_launch` meta 切场景；CLI/Web 自动跳过菜单兼容；连接超时/断线回菜单（原因+预填） | ✅ | `run_menu_boot_poc.sh` **29/29 PASS**（P1 菜单就绪/非法地址被拒/点开始切 `game_client(from_menu)`/入局 state/设置落盘/H 开关帮助（HUD model 同步）/Esc 只关帮助；P2 死端口 1.29s 回菜单 + 错误提示 + 预填 + 旧客户端释放）；`run_exit_guard_poc.sh` 15/15 不变 |
| S9-2 | 一键开局启动器：`tools/launcher/play_launcher.py`、`play.bat`、`play.sh`（找 Godot、挑空闲端口、起服等 READY、开 N 窗口/机器人队友、结算等待 DONE、摘要、`--loop`、`--exe`、`--wall-timeout`） | ✅ | `run_launcher_smoke.sh` **12/12 PASS**（`--players 0 --bots 2 --port 0`：READY 8920/seed7、2 机器人 A/B JOIN、短窗失败结算 `SERVER_DONE reason=settled_hold outcome=failed`、`BYE joined=2 exit=0`、机器人 `DONE code=0 settled=true`；空配置 rc=1） |
| S9-3 | 开局简报（prepare 居中卡）+ `H`/`F1` 帮助浮层（Esc 先关帮助）+ HUD 任务目标中文类别名 + prepare 引导条文案修正 | ✅ | 逻辑：`menu_boot_poc` help_open/hud model/Esc；呈现：三张 960×540 窗口截图人工目检（`build/ui_shots/`，不入库），据目检修菜单换行与任务栏英文 id 溢出；窗口冒烟 `run_graybox_client_smoke.sh` PASS；逐脚本 `--check-only` 通过 |
| S9-4 | 回归/CI 接入 + 文档同步 | ✅ | `run_all.sh` **24 步 859s 全绿**；`ci.yml` 增 menu_boot/launcher_smoke（runner 未实跑）；ADR-017、README、ROADMAP、engine-ref §19、本表、工作日志、MEMORY 同步 |
| S9-5 | 遗留（S10 候选） | ⏳ | **10 名外部真人 Go/No-Go 仍待组织**（材料见 `playtest/`）；`play.bat` 双击/`--players 1` 真人全程手动走一遍、`--loop`/`--exe`/多窗口路径实跑；菜单/简报/帮助像素级断言与可读性；Web 重新导出验菜单；4 人满员+听伥压测、真人躲敌手感、听伥难度调平、同时断线风暴、`wss` 线上部署、CI runner 实跑、guard 低配机标定、潮期听感调平 |

---

## Sprint10：可玩闭环真机验证——菜单 QA 钩子 + Web 默认走菜单 + 启动器真窗口闭环（2026-12-20）

> 继续按长期授权不在真人处停等：把 S9「代码路径齐了但真机没人验过」的空白补上——真实窗口经主菜单打完一局（`--loop` 两轮 / 双窗口 / 导出 exe）、浏览器真实点击菜单、当前版本重导出。决策：ADR-018。**无协议/线格式/玩法数值变更**（`PROTOCOL_VERSION=2`）。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S10-1 | 菜单 QA 钩子 + 布局打印 + Web 默认走菜单：`--menu-auto-start=1`（保留菜单、忽略自动跳菜单参数、布局后走真实 `_on_start` 回调、打 `AUTO_START_MENU`）；`_ready` 首帧后打 `[MENU] LAYOUT view=WxH start=x,y,w,h`；移除 Web 自动跳过分支（Web 打开即主菜单、预填页面主机:8920、网页版状态说明、仍 ws/wss） | ✅ | `run_menu_boot_poc.sh` P3（headless 主场景）12 条全 PASS；`main_client.gd --check-only` 通过 |
| S10-2 | 当前版本重导出 + Web 真实点击 E2E：重导出 Windows exe 与 Web；重写 `web_cdp_check.js`（等 READY/LAYOUT → 截主菜单 → 按 LAYOUT+canvas rect 换算 CSS 坐标真实鼠标点击 → 等 STATE_FIRST → 截对局）；`run_export_runtime_smoke.sh` B 改断言 | ✅ | `run_export_runtime_smoke.sh` **18/18 PASS**（A exe 5 条不变；B 13 条：无 `AUTO_START reason=`、`MENU READY host=127.0.0.1 port=8920`、`LAYOUT`、`MENU START nick=回收员`、`from_menu=true`、CONNECTED/WELCOME/STATE_FIRST、服务端 JOIN、菜单图 55.9KB + 对局图 106KB；点击 css=292.0,368.5）；目检 Web 主菜单中文正常 |
| S10-3 | 启动器真窗口闭环（新脚本 `run_launcher_live.sh`，桌面会话手动/发布前跑）：L1 单窗口经菜单 + 1 机器人 + `--loop` 两轮（`printf '\n'` 喂 Enter，新种子，两轮 SETTLED/QUIT 0）；L2 两窗口 + 1 机器人 = 3 人、独立设置文件；L3 导出 exe 经菜单进入结算 | ✅ | `run_launcher_live.sh` **45/45 PASS**（L1 26 / L2 11 / L3 8；seed 18453→86901；三轮均 `BYE … exit=0`、`PHASE_SETTLED outcome=failed`） |
| S10-4 | 回归/文档同步 | ✅ | `run_all.sh` **24 步 857s 全绿**（menu_boot 17s）；ADR-018、README、ROADMAP、engine-ref §20、本表、MEMORY、工作日志同步 |
| S10-5 | 遗留（S11 候选） | ⏳ | **10 名外部真人 Go/No-Go 仍待组织**（材料见 `playtest/`）；真人手点一遍 `play.bat`（鼠标/键盘/输入法）；桌面窗口真实键鼠注入；`play.bat` 在无 `python` 但有 `py` 启动器机器上的兼容；4 人满员+听伥压测与真人躲敌/听伥难度调平；同时断线风暴；`wss` 线上反代部署；Firefox/Safari/移动端 Web；潮期听感调平；CI runner 实跑；guard 低配机标定；`run_launcher_live.sh` 纳入发布前清单 |

## Sprint10 修订：双击 `play.bat` 无反应修复——解释器实测选型 + 服务端旁路 Python 兜底（2026-12-20，ADR-019）

> 用户实测反馈：双击 `play.bat` 只弹黑窗停在「请按任意键继续」，点「继续」无反应。根因是 PATH 首命中的 `python` 是旧 Python 2.7（AutoDockTools）且启动器只 `where python`；服务端旁路 `OS.execute("python", …)` 亦有同样隐患 + Windows 管道编码问题。**无协议/线格式/玩法数值变更**（`PROTOCOL_VERSION=2`）。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S10H-1 | `play.bat`（ASCII-only）/`play.sh` 逐个实测候选解释器（跳过 WindowsApps 占位符与 <3.8；`call` 防 `.bat` 候选吞输出）；`play_launcher.py` 版本守卫 + `child_env()`（PATH 前置自身解释器目录 + UTF-8 IO）+ `[LAUNCH] PY …` | ✅ | 资源管理器真实 PATH 下复现旧行为（Python 2.7.11 → `SyntaxError` exit 1）；修复后同 PATH 选中 `E://PYMOL//python.exe`(3.10.20) → READY → `SETTLE rows=1.0` → `BYE joined=1 exit=0`；窗口路径实测 `[MENU] READY/LAYOUT` |
| S10H-2 | 新回归 `run_play_bat_pick.sh`（Windows/Git Bash；P1 伪 2.7 占位排最前 → `play.bat` 跳过并跑通短局+旁路成功；P2 `play.sh` 同理）并加入 `run_all.sh`（24→25 步） | ✅ | `run_play_bat_pick.sh` **16/16 PASS**；`run_launcher_smoke.sh` 12/12；`run_launcher_live.sh` 45/45；`run_all.sh` **25 步 935s 全绿** |
| S10H-3 | 文档同步 | ✅ | ADR-019、本表、ROADMAP、README（快速开始故障排查 + 测试表/限制）、engine-ref §20（K53–K55）、MEMORY、工作日志 |
| S10H-4 | 遗留 | ⏳ | 10 名外部真人 Go/No-Go 仍待组织；无 Python 3 机器上的 `:no_python` 提示实机未验；`py -3` 成功分支未验；macOS/Linux 真机 `play.sh` 未验 |

## Sprint11：客户端程序化占位音效层（2026-12-20，ADR-020）

> 用户 2026-12-20 实机试玩确认「双击 `play.bat` 可以正常游玩」后指示「请继续开发」。按长期授权自主选择下一增量：灰盒各项机制/联机/入口已可用，但整局无声——补齐客户端**程序化占位音效层**（零外部资产、零 jump scare、M 静音）。**只动客户端表现层**，无协议/服务端/玩法数值变更（`PROTOCOL_VERSION=2`）。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S11-1 | `game/client/game_audio.gd`：GDScript 运行时合成 16-bit mono 16kHz PCM→`AudioStreamWAV`（零音频文件、固定种子 LCG 确定性）；13 cue（ui_start/torch/recover/drop/speak/extract_open/extract_warn/extract_close/threat/downed/revive/settle_ok/settle_fail）+ 4s 无缝循环环境底噪；6 路播放池、按 cue 音量 ≤ -9dB、环境 -24dB、一阶低通、峰值软限幅 0.90；`play/set_muted/toggle_mute/get_stream/cue_names`；`[AUDIO] READY/CUE/MUTE/UNKNOWN` 日志 | ✅ | `tests/integration/run_audio_poc.sh` A1 **86 检查 0 失败**（格式/时长/RMS>0.003/峰值<0.98/逐字节确定性/池赋值/静音不播放/环境循环接缝 avg_diff≈0.013、`stream_paused`/未知 cue）；`SYNTH_MS≈153–160ms`；`--check-only` rc=0 |
| S11-2 | 客户端接入：`game_client.gd` 加 `game_audio` 子节点与事件（from_menu→ui_start、F→torch、recover by=me、ACK ok→drop/speak、THREAT_CONFIRMED→threat、SETTLED→settle_ok/fail、extractionOpen/countdown 边沿→extract_open/warn/close、`healthBand` 边沿→downed/revive）；`M` 任意阶段静音、`--mute=1` 初值、`START` 行追加 `mute=`；HUD `muted` + 提示/帮助文案补 M | ✅ | `audio_client_probe.gd` 真实服务端 14 检查 0 失败：`READY cues=13`/`CONNECTED`/`CUE torch`/`MUTE true,false`/`CUE speak`/`extract_open`/`extract_warn`/`settle_fail`/`QUIT code=0`、无 `UNKNOWN`/脚本错误；手测 `--mute=1` READY muted=true |
| S11-3 | 测试：`audio_poc.gd` + `audio_client_probe.gd` + `run_audio_poc.sh`；接入 `run_all.sh`（25→26 步）与 `ci.yml`（launcher_smoke 后）；回归 menu_boot/exit_guard/launcher_smoke/graybox_client_smoke/launcher_live | ✅ | `run_audio_poc.sh` **22/22 PASS**（32s）；`run_menu_boot_poc.sh` 41/41；`run_exit_guard_poc.sh` 15/15；`run_launcher_smoke.sh` 12/12；`run_graybox_client_smoke.sh` PASS（真实音频驱动，mean=0.0794）；`run_launcher_live.sh` 45/45 |
| S11-F | 修复（ADR-021）：双窗口同启时第二客户端连接被 0.5s 重连循环打断——`_process` 重试前检查 `peer.get_connection_status()==MultiplayerPeer.CONNECTION_CONNECTING` 则不再重建 peer（避免打断 ENet 握手 + 服务端半开连接占满 4 槽位）；`connect_wait` 超时/回菜单不变 | ✅ | S11 后 L2 两次复现 42/45 → 修复后同参数 L2：3 条 JOIN（tick 50/113/117）、两窗口 SETTLED/QUIT 0、`BYE joined=3 exit=0`；`run_launcher_live.sh` 45/45；`run_menu_boot_poc.sh` 41/41（死端口路径）；基线 f83c47c 同参数对照通过（既有隐患被时序触发） |
| S11-4 | 回归/文档/提交：ADR-020、本表、ROADMAP、README（状态/声音条/键位 M/测试命令与表/CI 实况/限制边界）、engine-ref §21、MEMORY/日志；记录用户试玩确认；查 GitHub Actions | ✅ | 重导出当前代码 exe（112,814,512 B）/Web（`index.pck` 8,269,732 B 含 game_audio）+ `run_export_runtime_smoke.sh` 18/18；`run_all.sh` **26 步 948s 全绿**（audio 33s）；Actions 最近 push（f83c47c）success（schema-contract 真跑，godot-checks 因 `vars.GODOT_4_8_URL` 未配置 skipped）；提交已推送（ADR-020/021） |
| S11-5 | 遗留（S12 候选） | ⏳ | 10 名外部真人 Go/No-Go 仍待组织（用户已口头确认单人能正常玩）；S12 候选：4 人满员+听伥联机压测与 bot 躲敌/难度调平、同时断线风暴、`wss` 线上反代部署、Firefox/Safari/移动端、CI 配置 `GODOT_4_8_URL` 让 Godot 步骤真跑、guard 低配机标定、潮期听感调平、真人试听音效调平/音量滑杆与静音持久化 |

## Sprint12：姿态移动 + 装备/战斗/可击杀听伥 + 经济与补给商店（2026-12-20，ADR-022/023；协议 v3）

> 用户 2026-12-20 实机试玩反馈四点（多档姿态与声响、新手装与交易/商店、武器可攻击、敌人巡逻/视听感知且可击杀）后按长期授权自主推进。**协议 v2→v3 破坏性增量**（新增 `stance/armorBand/dead/self` 字段、`attack/heal/buy` 意图、`combat/profile` 事件；`schema_validate.py` 71/71；旧 v2 客户端被拒）。

| # | 任务 | 状态 | 证据 |
|---|---|---|---|
| S12-1 | 协议 v3 + 共享定义：`balance.gd` 姿态/战斗/高价值常量；`equipment.gd`（10 件 5 槽/新兵装/里程碑/best_loadout）；`protocol.gd`/`world_state.gd` 字段与消息；`schema_validate.py` 71/71 + `docs/protocol.md` 同步 + 测试版本硬编码 2→3 | ✅ | `python tools/ci/schema_validate.py` **71/71**；`--check-only` 全共享脚本通过 |
| S12-2 | 共享模拟：`step.gd` 姿态移速；`raid_sim.gd` 姿态跟踪/脚步噪声（潜行 0.10 静音、奔跑 0.55）/装备槽与 `apply_loadout`/护甲吸收/近战·远程·投掷·医疗（冷却/弹药/次数/噪声）/`self` 视图/`dead` 听伥冻结/导入导出装备与签名；`enemy_ai.gd` HP/`take_damage`/潜行视距 ×0.6 | ✅ | `run_s12_sim_poc.sh` **46/46 PASS**（姿态比值/噪声次数强度/视听感知/装备/护甲/四类动作/击杀）；`run_raid_sim_poc.sh` 129/129 不变 |
| S12-3 | 经济持久化 `settle.py`：`profile_economy/profile_gear`；`op_unlocks` 携带 starter 返回钱包/装备；`op_settle` 同事务入账/高价值计数/里程碑（幂等不重复）；`op_shop_buy` 原子校验余额/门槛/重复；stdout 改 ASCII（ADR-023） | ✅ | `run_shop_econ_poc.sh` **29/29 PASS**；中文昵称经旁路读取/购买在端到端用例通过 |
| S12-4 | 服务端：hello 读档带 starter→`session_profile`→`best_loadout` 发装备（`--starter-gear=0` 兼容旧听伥用例）；welcome 带 profile；意图 `attack/heal/buy`（buy 同步旁路 + `MSG_PROFILE`）；`MSG_COMBAT` 广播；成功撤离入账写入结算摘要 `wallet/currencyEarned/newGear` | ✅ | `run_combat_shop_poc.sh` **29/29 PASS**（中文昵称钱包 200→买斧 110；Ctrl/Shift 姿态入 state；近战命中+远程 4 发击杀；heal 满血拒绝；失败不入账；sqlite 落库） |
| S12-5 | 客户端/HUD/音效：Ctrl/Shift 姿态；左键/J 近战、右键/K 远程、G 投掷、R 医疗、B 商店（1–9/0 购买）；`--aim-dir` QA；profile/combat 消息；HUD 自面板 144/帮助 700×488/简报/商店浮层/结算货币+新装备；`game_audio` 18 cue（+swing/shot/boom/heal/buy）；断开后保持结算面板（ADR-023） | ✅ | `run_combat_shop_poc.sh` 29/29；`run_audio_poc.sh` 22/22（18 cue）；`run_menu_boot_poc.sh` 41/41；窗口截图 5 张目检通过并修排版 |
| S12-6 | 回归/文档/提交：新 3 测试入 `run_all`（26→29 步）与 `ci.yml`；重导出 v3 exe/Web；ADR-022/023、本表、ROADMAP、README、engine-ref §22、MEMORY/日志；检查 Actions | ✅ | 逐项回归全绿（menu_boot 41/41、launcher_smoke 12/12、play_bat_pick 16/16、exit_guard 15/15、unlock_persist、join_async、sidecar_guard、settle_async、settle_contention 8/8、enemy_raid 33/33 裸装口径）；`run_all.sh` **29 步 993s 全绿**（s12_sim 2s / shop_econ 8s / combat_shop 37s / audio 33s）；探针补姿态注入后 `run_combat_shop_poc.sh` 29/29（19 检查）；重导出 v3 exe 113,116,272 B / Web index.pck 8,571,492 B → `run_export_runtime_smoke.sh` 18/18、`run_launcher_live.sh` 45/45、`run_graybox_client_smoke.sh` PASS（mean=0.0649）；提交已推送 |
| S12-7 | 遗留（S13 候选） | ⏳ | 10 名外部真人 Go/No-Go 仍待组织；真人试玩调平姿态/潜行/战斗/经济数值；多听伥（`--enemy-count=2+`）与 4 人满员战斗压测；手动配装/装备丢失风险规则；商店异步化/Web 商店实测；鼠标左右键与窗口手点复验；`wss` 线上部署、Firefox/Safari/移动端、CI 配 `GODOT_4_8_URL` 实跑、guard 低配机标定、潮期听感调平、音量滑杆/静音持久化 |
