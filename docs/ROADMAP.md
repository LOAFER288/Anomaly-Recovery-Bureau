# ROADMAP — 《异常回收局》开发路线

> 状态：立项阶段完成；D1 已拍板 B 路线（Godot 4.8 原生），技术文档已按 B 重写；D2' 分发形态待公开试玩前拍板。
> 原则：先验证乐趣，再扩大规模。每阶段有可验证交付物，阶段切换处设质量门。

## 七阶段路线

| 阶段 | 目标 | 可验证交付物 | 质量门判定 |
|---|---|---|---|
| **① 概念 Concept** | 锁定支柱、卖点、体验边界、技术路线 | 立项方案获确认；D1 已拍板 B（Godot 4.8） | ✅ 已完成 |
| **② 系统设计 System Design** | 完成可实现的系统拆解与规则定义 | GDD v1、异常数据结构、系统依赖图、MVP 验收标准 | 与技术边界对齐后冻结 v1 |
| **③ 技术搭建 Tech Foundation** | 验证多人同步与核心系统可行性（最高风险前置） | 2–4 人同世界移动原型、光照/occluder PoC、异常规则引擎 PoC、**可见性裁剪 PoC（B 路线最大风险，双同步器+spawner）**、Godot 4.8 安装与 K1–K10 逐项 PoC | **架构评审**：联机方案定案、gdUnit4 三层测试基线全绿；可见性 PoC 失败须启用 rpc_id 回退 |
| **④ 预制作 Pre-production** | 用灰盒验证核心乐趣 | MVP 灰盒可玩版本、内部试玩报告、异常调平记录、美术风格测试图 | **Go/No-Go 关卡**：不通过则回炉，不进入制作 |
| **⑤ 制作 Production** | 按 Vertical Slice 范围完成内容生产 | 10–20 分钟完整 Demo、8–12 异常（含组合）、1 主题地图、基础 UX/音效 | 与美术/音频流水线对齐；设计评审 + 范围检查 |
| **⑥ 打磨 Polish** | 节奏、平衡、氛围、稳定性收敛 | 平衡数据表、紧张度曲线实测、Bug 清单收敛、性能与服务器部署验证 | **烟雾测试 + ≥3 轮 Playtest**；稳定版本冻结 |
| **⑦ 发布 Launch** | 上线并建立反馈—迭代闭环 | 发布版本、运维与更新计划、反馈渠道、内容更新路线图 | **最终 QA 签字放行**；需产品负责人授权上线 |

## 当前所处阶段

- **阶段 ① 概念完成**：立项方案已获确认，D1 拍板 B 路线（Godot 4.8 原生）。
- **阶段 ②/③ 技术搭建完成（Sprint1）**：11 项任务全完成，6 个可复跑 PoC（可见性三档数据授权、服务端权威 30Hz、预测/和解/插值、异常规则引擎、意图校验+结算幂等+sqlite、剪影合作、光照 PoC），ADR-001 改逐客户端 payload。
- **阶段 ④ 预制作（Sprint2）**：可玩灰盒单局已整合——6–10 房间随机地图、4 异常+2 环境异常、听伥 AI、300/540s 撤离窗口与登载协议、结算写库、机器人与窗口客户端 e2e/重连/截图全 PASS（`run_all.sh` 246s 全绿、gdUnit4 16/16）。
- **下一步（仍是阶段 ④ 的 Go/No-Go）**：按 `docs/gdd/graybox-mvp-spec.md` §8 组织 **10 人真实试玩**（验收「异常改变决策」「合作有意义」等 7 条）；补 Sprint3 工程债（prediction.gd 接 colliders、settle 移出 tick、解锁持久化、4 人长时稳定性）；公开试玩前拍板 D2' 与 D5–D9。**硬前提（公开部署）**：Godot 导出模板安装。

## 质量门说明

- **PASS**：满足全部硬性验收项，进入下一阶段。
- **CONCERNS**：存在非阻塞问题，须记录并指定 owner 与解决时点，经主理人确认后进入。
- **FAIL**：硬性项不达标，不得进入下一阶段；由主理人组织返工。

特别地，阶段 ④ 是制度性 Go/No-Go 关卡：若"异常改变决策"或"合作有意义"两项 MVP 硬门槛不达标，说明核心乐趣未成立，回到异常与合作机制迭代，不得进入制作。

## 阶段切换的已知风险与缓解

见 [docs/architecture/risks.md](risks.md) 与 [docs/PROJECT-CHARTER.md](PROJECT-CHARTER.md) §10、§13。核心风险：联机同步正确性、L1 剪影下合作硬依赖、可见性与画面表现错位、新 API 知识缺口、核心乐趣未验证。

## 范围分层（横向约束）

| 层级 | 目标 | 验证问题 |
|---|---|---|
| MVP | 灰盒验证核心玩法是否有趣 | 多人同世界/闭环/异常改变决策/合作/紧张与重复价值 |
| Vertical Slice | 完整体验样本、风格留存 | 10–20 分钟节奏、风格支撑恐怖、连续玩 3 局意愿 |
| Full Vision | 长期产品形态 | 数百小时重复游玩、健康成长曲线、服务器可持续 |

详细边界见 [docs/concept.md](concept.md) §4。

---

## 当前阶段（2026-12-19 更新）

- 阶段①②③ Sprint1（11 项 PoC）✅ → Sprint2（灰盒可玩单局）✅ → **Sprint3 收尾 ✅**：预测接入（ADR-005）、跨局解锁 `profile_unlocks`（ADR-007）、Web 通道 `--transport=ws` 实测 + 导出模板/Windows/Web 导出（ADR-006）。
- 下一关卡：**阶段④ 真实试玩 Go/No-Go**（`docs/gdd/graybox-mvp-spec.md` §8，必须由真人参与，是唯一强制请示项）。产品负责人已授权其余事项按最优判断推进。
- S4 候选：`settle.py` 移出 tick、回声潮二次放大、导出二进制运行时冒烟、浏览器 Web 联机实加载、试玩反馈调平。

---

## 2026-12-19 晚更新（Sprint4）

- 阶段④首轮真人试玩：仅作者本人 2 场（非盲测，01 空局/02 中途退出，见 `playtest/sessions/`）→ 不作验收数据；10 名外部真人按 §8.1 仍待组织。
- **Sprint4 ✅**：S4-1 回声潮二次放大（ADR-009，11/11）、S4-2 结算异步化（ADR-010，8/8）、总回归 15 步 446s 全绿。
- S5 候选：10 人外部真人试玩（Go/No-Go）；sidecar 看门狗；满员/长时稳定性；「未到撤离窗即退出」的引导与退出确认；wss 部署；潮期听感调平。


---

## 2026-12-19 夜更新（Sprint5）

- **Sprint5 ✅（去重后均为服务端健壮性 / 客户端 UX / 测试，无协议变更）**：
  - S5-1 结算 sidecar 超时看门狗（ADR-011，17/17）：`--settle-timeout-s`（默认 10s）超时即降级 SETTLED（附 `settleError`）+ `SETTLE_ERROR` + 孤儿回收，收尾不再被挂起任务阻塞。
  - S5-2 退出保护与撤离引导（ADR-012，15/15）：关窗/Esc 进入退出确认浮层（Enter 确认放弃本局不结算 / Esc 返回）；HUD 撤离引导条（未开窗红字警示、开窗引导、登载中）；结算面板 `settleError` 提示 —— 直接回应 S4-0 作者自测暴露的「未到撤离窗即退出」。
  - S5-3 4 人满员并发结算 + 长局压测（ADR-013，25/25）：2A+2B 同 tick 登载 → 4 路并行结算串行落账（rows 1→4，约 1.6s）；顺带修复撤离后输入缓冲堆积（`AUDIT bufferOverflow`）与机器人绕航点打转。
  - 总回归 `run_all.sh` **18 步 730s 全绿**（fullroom 25/25、exit_guard 15/15、settle_timeout 17/17、e2e 96/96、reconnect 17/17；gdUnit4 16/16；窗口冒烟复跑 PASS）；CI 同步新增 3 步（GitHub runner 仍未实跑）。
- **下一关卡不变**：阶段④ **10 名外部真人试玩 Go/No-Go**（`docs/gdd/graybox-mvp-spec.md` §8，唯一必须由产品负责人组织/参与的事项）；其余按授权继续。
- S6 候选：`hello` 读 `profile_unlocks` 异步化 + sidecar 进程级超时（若 Godot 支持）；`wss` 线上反代部署；潮期听感调平；4 人 + 听伥 / 同时断线压测；Firefox/Safari/移动端；CI runner 实跑；窗口类冒烟复跑。

---

## 2026-12-19 深夜更新（Sprint6：10 人排期落地 + 自动玩家彩排）

- 用户指示「试一下 10 人试玩吧」。10 名外部真人只能由用户组织，故本轮用 **10 个自动玩家按 §8.1 排期实跑 15 场**（3 波并发 10/10/6 人、共用一本账、各自 `--session-start` 段），**定位为彩排、不计入 §8.4 人工验收样本**。
- **Sprint6 ✅（ADR-014）**：
  - S6-1 排期种子册 `playtest/seed_book.md/json`：15 场种子经随机重启搜索选出，§8.4 #6 六项派生差异全部 ≥4（门槛 ≥3）、目标类别 4/4/3/4。
  - S6-2 共用账本并发加固：服务端 `--session-start=N`、sidecar 请求文件带 PID、`settle.py` 瞬时错误（locked/busy/readonly）12 次退避重试、无输出启动失败重试 3 次与错误取尾部 traceback —— `run_settle_contention_poc.sh` **8/8 PASS**。
  - S6-3 彩排调度器/断言器：`run_tenplayer_rehearsal.sh --mode=standard` **32/32 PASS**（总墙钟 968.6s；26 人次全部撤离落账、`rows` 1..26、账本合计 772、解锁 6 昵称、后续场次 `batteryInit=150` 登录 9 人次），报告 `playtest/rehearsals/2026-12-19_tenplayer_rehearsal.md`。
  - S6-4 总回归 `run_all.sh` **19 步 696s 全绿**；`ci.yml` 增 settle_contention；文档同步（ADR-014、README、TASKS、engine-ref §16、playtest/README §8）。
- **下一关卡不变**：阶段④ **10 名外部真人试玩 Go/No-Go**（`docs/gdd/graybox-mvp-spec.md` §8）——主持材料已备齐（`playtest/seed_book.md` + `playtest/README.md` §7），待产品负责人组织；其余按授权继续。

---

## 2026-12-19 再更新（Sprint7：服务端主路径去阻塞收口）

- 产品负责人指示「我上哪找 10 名玩家真人试玩去？……直接开发下一阶段！」——不等外部真人组织，按长期授权继续推进；本轮清掉 S5/S6 反复遗留的两条服务端主路径阻塞（**无协议/线格式变更**）。
- **Sprint7 ✅（ADR-015）**：
  - S7-1 入房读档异步化：`profile_unlocks` 读取移出 30Hz tick（`JOIN_DEFER` → WorkerThreadPool → `_poll_pending_hellos` → `JOIN_RESUME`/`JOIN_ASYNC_DONE`；等待中掉线 `JOIN_CANCELLED`；`_finish` 等 pending 清空）——`run_join_async_poc.sh` **15/15 PASS**。
  - S7-2 旁路进程级硬超时守卫：`tools/persistence/sidecar_guard.py`（超时 `kill` 子进程并返回 `guard_timeout after Ts (sidecar killed)`；透传输出/退出码），服务端默认开启（阈值=看门狗+2s，`--sidecar-guard-timeout-s=0` 可关）——`run_sidecar_guard_poc.sh` **13/13 PASS**；`run_settle_timeout_poc.sh` 17/17（场景 B 改判为守卫 kill 后 `SETTLE_TIMEOUT_DONE` 介于 PHASE_SETTLED 与 DONE 之间）。
  - S7-3 总回归 `run_all.sh` **21 步 750s 全绿**；10 人彩排 `--mode=standard` **32/32 PASS**（971.3s）保绿；`ci.yml` 增两步；文档同步（ADR-015、README、TASKS、engine-ref §17）。
- **下一关卡仍不变**：阶段④ **10 名外部真人试玩 Go/No-Go**（材料就绪、待组织）；S8 候选：听伥（`--enemy-count=1`）多人压测与 bot 躲敌行为、同时断线/宽限过期风暴、`wss` 线上反代部署、Firefox/Safari/移动端、潮期听感调平、CI runner 实跑、guard 低配机延迟标定。

---

## 2026-12-19 再更新（Sprint8：听伥联机闭环）

- 按授权继续推进（不等外部真人），把 S7 遗留的「`--enemy-count=1` 听伥多人对局从未联机跑过」补上——首跑即发现真实缺陷。
- **Sprint8 ✅（ADR-016，无协议版本变更）**：
  - S8-1 听伥 AI：出生点常与房间荧光灯重合，激活即 investigate→（到达）search→同一灯再 investigate 的**逐 tick 振荡/永不出生点**（约一半种子复现）；以 `pursued_key`（最近已调查/追猎的刺激键）让 search/patrol 不再重复响应同一静态刺激，`raid_sim_poc` **129/129**。
  - S8-2 服务端首次下发 `threatConfirmed`（协议 §3.4 已定义）：每次命中只向受击者单发，`[SERVER] THREAT_CONFIRMED` 可审计；客户端 HUD 受击红晕 + 方位箭头（1.2s）。
  - S8-3 机器人 `--enemy-mode=victim|rescuer` + 服务端 `--enemy-at` 测试后门 → `run_enemy_raid_poc.sh` **33/33 PASS**（墙钟 51.5s：两击倒地→3s 救起→无敌→转追救援者→团灭失败结算；5 条 threatConfirmed 专发不串）。
  - S8-4 `run_all.sh` **22 步 806s 全绿**；`ci.yml` 增一步；ADR-016、TASKS、README、engine-ref §18 同步。
- **下一关卡仍不变**：阶段④ **10 名外部真人试玩 Go/No-Go**（材料就绪、待组织）；S9 候选：4 人满员+听伥联机压测与 bot 躲敌/闪避、真人听伥难度与红晕调平、同时断线/宽限过期风暴、`wss` 线上反代、Firefox/Safari/移动端、潮期听感调平、CI runner 实跑。

---

## 2026-12-19 再更新（Sprint9：可玩入口——主菜单 + 一键开局 + 简报/帮助）

- 产品负责人指示「继续不要停，先跳过所有的真人试玩，一直开发到游戏能玩为止」——把「人能自己开一局并打完看到结算」的入口补齐（原状：必须敲 3 条终端命令、无菜单、连不上无声挂住、新手无规则/键位提示）；**不改任何玩法规则/协议/数值**。
- **Sprint9 ✅（ADR-017，无协议版本变更）**：
  - S9-1 主菜单成为 `run/main_scene`：昵称/服务器 `主机:端口` 输入、地址校验、开始/退出、设置记忆（`user://arb_settings.cfg`）；带 CLI 参数/Web 自动跳过菜单保持旧自动化口径；连接超时或断线自动回菜单、显示原因并预填原值（`RETURN_MENU` / `ERROR_SHOWN`）。`run_menu_boot_poc.sh` **29/29 PASS**。
  - S9-2 一键开局：`play.bat`/`play.sh` → `tools/launcher/play_launcher.py` 自动挑空闲 UDP 端口、起 headless 服务端等 READY、开 1–4 个窗口客户端（进主菜单并预填端口）或 `--bots` 自动队友、结算后等 `DONE` 收尾并打摘要、`--loop` 可换种子再来一局。`run_launcher_smoke.sh` **12/12 PASS**。
  - S9-3 开局简报（prepare 10s 居中卡：目标/撤离/失败/键位，不剧透异常规则）、`H`/`F1` 帮助浮层（Esc 先关帮助）、HUD 任务目标中文类别名；三张窗口截图目检并修正两处排版问题。
  - S9-4 `run_all.sh` **24 步 859s 全绿**；`ci.yml` 增两步；ADR-017、README（快速开始/运行方法/键位/测试表/限制）、TASKS、engine-ref §19（K42–K46）同步。
- **下一关卡仍不变**：阶段④ **10 名外部真人试玩 Go/No-Go**（材料就绪、待组织）；S10 候选：`play.bat` 双击/`--players 1` 真人全程手测与 `--loop`/`--exe`/多窗口路径、菜单/帮助像素断言、Web 重导出验菜单、4 人满员+听伥压测与真人躲敌/听伥难度调平、同时断线风暴、`wss` 线上部署、CI runner 实跑、潮期听感调平。

---

## 2026-12-20 更新（Sprint10：可玩闭环真机验证）

- 继续按授权推进（不等真人）：S9 把入口做齐了，S10 把「真机走通」补上——真实窗口经主菜单打完一局（含 `--loop` 两轮、双窗口、导出 exe）、浏览器真实点击菜单、当前版本重导出。**不改任何玩法/协议/数值**。
- **Sprint10 ✅（ADR-018）**：
  - S10-1 菜单 QA 钩子 `--menu-auto-start=1`（保留菜单并走真实「开始游戏」回调）+ `[MENU] LAYOUT` 坐标打印；Web 默认显示主菜单（预填页面主机:8920，网页版说明；仍 ws/wss）。`run_menu_boot_poc.sh` 增 P3 → **41/41 PASS**。
  - S10-2 重导出 Windows exe + Web（当前代码）；`web_cdp_check.js` 改为真 Chrome 里按坐标**真实鼠标点击**「开始游戏」→ 入局截图；`run_export_runtime_smoke.sh` **18/18 PASS**（Web 13 条，主菜单图 + 对局图，目检中文正常）。
  - S10-3 新增 `run_launcher_live.sh`（真窗口桌面会话）：L1 单窗口经菜单 + 1 机器人 + `--loop` 两轮（新种子）、L2 双窗口 + 1 机器人 = 3 人、L3 导出 exe 经菜单 → 全绿 **45/45 PASS**。
  - S10-4 `run_all.sh` **24 步 857s 全绿**；ADR-018、README、TASKS、engine-ref §20 同步。
- **下一关卡仍不变**：阶段④ **10 名外部真人试玩 Go/No-Go**（材料就绪、待组织）；S11 候选：真人手点 `play.bat` 全流程与输入法/键鼠手感、桌面窗口真实键鼠注入、4 人满员+听伥压测与听伥难度调平、同时断线风暴、`wss` 线上部署、Firefox/Safari/移动端、潮期听感调平、CI runner 实跑、guard 低配机标定。

## 2026-12-20 修订（Sprint10H：双击 `play.bat` 无反应修复，ADR-019）

- 用户实测：双击 `play.bat` 弹黑窗停在「请按任意键继续」、点「继续」无反应——根因是资源管理器 PATH 首命中的 `python` 为旧 Python 2.7（AutoDockTools）而旧脚本只 `where python`；服务端 `OS.execute("python", settle.py)` 同样会命中 2.7、且 Windows 管道编码非 UTF-8。
- 修复：`play.bat`/`play.sh` 逐个**实测**候选解释器（≥3.8、跳过 WindowsApps 占位符、`call` 防 `.bat` 候选吞输出）；启动器 `child_env()` 把自身解释器目录前置到子进程 PATH 并强制 UTF-8 IO；入口版本守卫；失败提示「按键盘任意键关闭（鼠标点击无效）」。
- 证据：真实资源管理器 PATH 复现→修复后同 PATH 跑通（`E://PYMOL//python.exe` 3.10.20 → READY → `SETTLE rows=1.0` → `BYE exit=0`；窗口路径 `MENU READY/LAYOUT`）；新 `run_play_bat_pick.sh` 16/16；`run_launcher_smoke.sh` 12/12；`run_launcher_live.sh` 45/45；`run_all.sh` 25 步 935s 全绿。
- 下一关卡不变：阶段④ 10 名外部真人 Go/No-Go（材料就绪、待组织）；S11 候选：4 人满员+听伥压测、真人躲敌/听伥难度调平、同时断线风暴、`wss` 线上部署、Firefox/Safari/移动端、CI runner 实跑、guard 低配机标定、潮期听感调平。

## 2026-12-20 上午更新（Sprint11：客户端程序化占位音效层）

- 用户实机试玩确认「双击 `play.bat` 可以正常游玩」并指示继续开发 → 阶段④→⑤之间补第一块体验层：**S11 声音（ADR-020，只动客户端表现层，无协议/服务端/数值变更）**。
  - `game_audio.gd` 运行时合成 16-bit mono 16kHz PCM（零外部资产、固定种子确定性）：13 个柔 cue（≤ -9dB）+ 4s 无缝循环环境底噪（-24dB），6 路播放池，D7 零 jump scare。
  - 接入真实事件（ui_start/torch/recover/drop/speak/threat/extract_open/warn/close/downed/revive/settle_ok/fail）；`M` 任意阶段静音、`--mute=1`、HUD「M 静音 / 已静音 M」与帮助浮层说明。
  - 证据：`run_audio_poc.sh` **22/22**（A1 86 检查 / A2 14 检查）；menu_boot 41/41、exit_guard 15/15、launcher_smoke 12/12、窗口冒烟 PASS、launcher_live 45/45；`run_all.sh` **26 步 948s 全绿**。
  - CI 实况（查 GitHub API）：最近 6 次 push 全部 success；`schema-contract` 在 GitHub runner 真跑通过；`godot-checks` 因 `vars.GODOT_4_8_URL` 未配置 skipped（Godot 步骤仍未在 runner 实跑）。
- 下一关卡不变：阶段④ 10 名外部真人 Go/No-Go（材料就绪、待组织；用户本人试玩确认仅作双击入口可用口头证据，不计入）；S12 候选：4 人满员+听伥压测、真人躲敌/听伥难度调平、同时断线风暴、`wss` 线上部署、Firefox/Safari/移动端、CI 配 `GODOT_4_8_URL` 实跑、guard 低配机标定、潮期听感调平、真人试听音效调平与音量设置。

## 2026-12-20 下午更新（Sprint12：姿态移动 + 装备/战斗/可击杀听伥 + 经济与补给商店，协议 v3）

- 用户实机试玩反馈四点（多档姿态与声响 / 新手装+战利品变卖+商店交易 / 武器可攻击 / 敌人巡逻+视听感知+可击杀）→ **S12（ADR-022/023，协议 v2→v3）**。
  - **姿态**：Ctrl 潜行（×0.55 移速、脚步 0.10 低于听觉下限 0.15 完全无声、听伥视距 ×0.6）/ Shift 奔跑（×1.5、脚步 0.55 很吵）/ 默认行走（不变）。
  - **装备与战斗**：`equipment.gd` 5 槽 10 件（新兵装布甲/铁管/钉枪/燃烧瓶/绷带；商店防暴背心/消防斧/霰弹枪/雷管罐/急救包）；护甲吸收受击、近战/远程/投掷/医疗、弹药与次数；听伥 HP120 可被击杀（dead 冻结，尸体 dead=true）。
  - **经济与商店**：sqlite 钱包/装备/高价值撤离计数；成功撤离同事务入账 + 里程碑免费发装备（1/2/3/4 次高价值→雷管罐/急救包/防暴背心/霰弹枪）；局内 B 商店 1–9/0 购买永久装备，下一局自动装备最高阶；中文昵称旁路输出改 ASCII；已结算后断线保持结算面板。
  - **证据**：`run_s12_sim_poc.sh` **46/46**；`run_shop_econ_poc.sh` **29/29**；`run_combat_shop_poc.sh` **29/29**；`run_audio_poc.sh` 22/22（18 cue）；menu_boot 41/41、launcher_smoke 12/12、play_bat_pick 16/16、exit_guard 15/15、enemy_raid 33/33（`--starter-gear=0`）；`run_all.sh` **29 步 993s 全绿**；探针补姿态注入后 `run_combat_shop_poc.sh` 29/29（19 检查）；重导出 v3 exe（113,116,272 B）/Web（index.pck 8,571,492 B）→ `run_export_runtime_smoke.sh` 18/18、`run_launcher_live.sh` 45/45、`run_graybox_client_smoke.sh` PASS（mean=0.0649）；窗口截图目检（简报/对局/帮助/商店/结算+成功结算夹具）。
- 下一关卡不变：阶段④ 10 名外部真人 Go/No-Go（材料就绪、待组织）；S13 候选：真人试玩调平姿态/潜行/战斗/经济、多听伥与 4 人满员战斗压测、手动配装与装备风险规则、商店异步化/Web 商店实测、鼠标左右键复验、`wss` 线上部署、Firefox/Safari/移动端、CI 配 `GODOT_4_8_URL` 实跑、guard 低配机标定、潮期/音效调平与音量设置。
