# 异常回收局（Anomaly Recovery Bureau）

2D 俯视角 · 多人合作（1–4 人）· PvE · 搜打撤 · 恐怖探索 · Godot 4.8 原生

> **当前状态：可玩的灰盒单局（阶段④ 预制作）**。已有真实可运行的服务端 + 客户端 + 机器人：进图 → 搜索 → 回收异常 → 撤离 → 结算 闭环可跑通，全部有可复跑测试证据。**S9 起有可玩入口**：双击 `play.bat`（或 `bash play.sh`）自动开服并打开主菜单——填昵称即可开始，游戏内有开局简报与 `H` 帮助，连不上会回菜单并说明原因，结算后可一键再来一局。**S10 起这条「真机」路径有自动实测**：真实窗口经主菜单打完一局（`--loop` 两轮 / 双窗口 / 导出 exe）、浏览器（Chrome）里真实鼠标点击主菜单「开始游戏」入局，全部 PASS。**S10 修订**：修复了「双击 `play.bat` 只弹黑窗停在『请按任意键继续』」——启动器与 `play.sh` 改为实测候选、跳过旧 Python 2/商店占位符，并把同一个 Python 3 传给服务端结算旁路（见「快速开始」故障排查）。**S11 起有声音**：客户端内置程序化占位音效（零外部资产，`game_audio.gd` 合成 18 个提示音 + 低音量环境底噪；`M` 静音、`--mute=1` 初始静音、默认全部柔和 ≤ -9dB、零 jump scare）——菜单入局/手电/回收/放下/喊话/受击/倒地/恢复/撤离窗开与 30s 警示/结算成功失败都有提示音。**用户 2026-12-20 实机试玩确认：双击 `play.bat` 可正常游玩**。**S12 起有姿态移动、装备战斗与补给商店（ADR-022，协议 v3）**：`Ctrl` 潜行（慢而静）/ `Shift` 奔跑（快而吵）；新兵装五槽（护甲/近战/远程/投掷/医疗），局内可近战/射击/投掷/回血，听伥可被击杀；带出异常自动变卖货币，`B` 打开补给商店买永久装备，高价值撤离累计免费发里程碑装备。
> 尚未验证：真实玩家试玩（Go/No-Go）、精细美术/音频、4 人长时稳定性、公开服务器部署。
> 立项方案：[《项目立项与开发方案》](docs/PROJECT-CHARTER.md) ｜ 灰盒唯一执行口径：[docs/gdd/graybox-mvp-spec.md](docs/gdd/graybox-mvp-spec.md)

## 快速开始（一键玩）

```bash
# Windows：双击仓库根目录的 play.bat（或命令行）
play.bat                    # 1 人开局：自动挑空闲端口起服务端 + 打开主菜单
play.bat --players 2        # 同一台电脑开 2 个窗口（各自独立昵称与设置）
play.bat --bots 1           # 1 个窗口 + 1 个自动玩家队友
play.bat --exe build\windows\AnomalyRecoveryBureau.exe   # 用导出的客户端 exe 代替 Godot 控制台

# Git Bash / Linux / macOS
bash play.sh                # 同上（参数原样转发）
python tools/launcher/play_launcher.py --help
```

主菜单：填**昵称**（结算与跨局解锁记忆用，最多 12 字）与**服务器**（`主机:端口`，默认 `127.0.0.1:8920`，`play.bat` 会自动预填本局端口），点「开始游戏 / 回车」。设置记在 `user://arb_settings.cfg`。进入对局后：`Ctrl` 潜行 / `Shift` 奔跑；左键或 `J` 近战、右键或 `K` 射击、`G` 投掷、`R` 医疗；`B` 打开补给商店（数字键 `1–9`、`0` 购买，`Esc/B` 关闭）；`H`/`F1` 随时看操作帮助；准备阶段 10 秒有开局简报（目标/撤离/键位）；`Esc` 或关窗弹退出确认（联机不暂停）；结算后按 `Enter` 退出；`play.bat --loop` 会问「再来一局」（换新随机地图）。连接失败或中途断线会自动回菜单并提示原因、保留刚才填的地址。每局日志/设置/账本在 `build/play/`（不入库）。

> 也可以不用启动器，手动开服 + 开客户端（见下文「运行方法」）；`godot --path .` 默认进主菜单，带 `--host/--port/--nickname` 等参数时自动跳过菜单直连（自动化/导出冒烟沿用）。
>
> Web 版（`build/web/`，先按下方「导出」命令导出）：把 `build/web` 用任意静态服务托管（本机调试如 `python -m http.server 8080 -d build/web`，服务端加 `--transport=ws` 启动 `raid_room_server.gd`），浏览器打开即主菜单——地址默认填「页面主机:8920」（https 页面自动走 wss），点「开始游戏」。

> **双击 `play.bat` 只弹出一个黑窗口、停住不动（或显示「请按任意键继续」点击没反应）？**（S10 修订，ADR-019 已修）原因是机器 PATH 里排在前面的 `python` 可能是旧 Python 2.x（如 AutoDockTools 自带 2.7）或微软商店占位符，旧版脚本会拿错解释器直接报错退出并 `pause`——`pause` 只认**键盘任意键**，鼠标点击无效。现在 `play.bat` / `play.sh` 会逐个实测候选、只选真正能跑 Python 3.8+ 的那个（首行会打印 `[play] python: …` 供核对）；若仍失败，窗口会写明原因，可设置环境变量 `ARB_PYTHON` 指向 `python.exe` 完整路径（如 `set ARB_PYTHON=E://PYMOL//python.exe`）再双击，或把窗口文字截图反馈。

## 现在能玩到什么（灰盒）

- **一局**：`prepare 10s → active`；`t=300s` 撤离窗口开启、`t=540s` 关闭（未撤离失败）。**登载协议**：窗口开启 + 所有在线玩家都在撤离区内 + ≥1 人站立 → 全员同 tick 撤离。
- **地图**：6–10 个房间（entry/hall/lab/archive/storage/exit 六类房型）按 `roomSeed` 确定性随机拼接，走廊连通，房间灯状态随机。
- **异常**：4 个异常物品——回声罐（录音回放诱敌）、噤声偶（静音罩+延迟爆音）、镜苔（被照投射假光源诱敌）、浮石（负重减半+提速+共振噪声）；2 个环境异常——连锁停电（窗口开启首跳闸，沿房间图 12s/房蔓延）、回声潮（噪声累积 N≥100 触发 30s 重播）。
- **敌意实体「听伥」**：1 只（`--enemy-count` 可调）；听觉/视觉/诱饵优先级驱动 `idle→patrol→investigate→chase→search`；**HP 120 可被玩家攻击杀死**（`dead` 后不再感知/行动）；2 击倒地；队友 2m 内持续 3s 救起。
- **有限信息**：L0/L1/L2 三档是**服务端数据授权**（L0 实体根本不下发）；手电 4 档耗电；负重移速公式；3 槽 10kg。
- **结算**：带出异常价值 + 任务奖励（`m_recover2:<targetCategory>`，带出 ≥2 件且含目标类别）+ 一次性解锁 `battery_pack`；幂等键 `(sessionId, extractionId)` 写入 SQLite 旁路。**跨局解锁（S3-2）**：`profile_unlocks` 表按昵称持久化，再进局时 `battery_pack` 生效（初始电量 100→150）。
- **断线重连**：30s 宽限 + `rejoinToken`（测试用 `--rejoin-grace` 可调）。
- **本地预测（S3-1）**：`active` 阶段本地玩家走 `prediction.gd`（同一 `ArbStep` + colliders + 负重移速本地重算，30Hz 输入节拍，按 `ackSeq` 和解）；远端仍 100ms 插值。
- **双传输（S3-3 / D2'）**：服务端/客户端/bot 支持 `--transport=enet`（默认，UDP）或 `--transport=ws`（WebSocket，浏览器/Web 导出通道）；消息层完全相同。已实测 `--export-release` 导出 Windows 单文件 exe 与 Web 构建（`build/` 不入库）。
- **入口与上手（S9，ADR-017）**：主菜单（昵称/服务器/开始/退出 + 设置记忆）→ 对局；本地一键启动器 `play_launcher.py`（自动挑空闲端口、起服、开客户端、等待就绪、收尾、可选 `--loop` 再来一局/`--bots` 自动队友/`--exe` 导出客户端）；开局 10 秒简报卡；`H`/`F1` 帮助浮层；连接超时/断线自动回菜单显示原因并预填；HUD 任务目标显示中文类别（回声罐/噤声偶/镜苔/浮石）。
- **姿态与潜行（S12，ADR-022）**：行走（默认）/ 潜行（按住 `Ctrl`，移速 ×0.55，脚步强度 0.10 低于听伥听觉下限 0.15 → 完全听不见，听伥视距 ×0.6）/ 奔跑（按住 `Shift`，移速 ×1.5，脚步 0.55 很吵、听觉半径≈201u）；脚步噪声与移速均由共享 `ArbStep` 处理，本地预测自动同步。
- **装备 / 战斗 / 商店（S12，ADR-022，协议 v3）**：`game/shared/equipment.gd` 5 槽 10 件——新兵装（布甲吸收 2 次受击 / 铁管 40 伤害 / 钉枪 6 发 22 伤害 / 燃烧瓶 2 个 80 范围伤害 / 绷带回 1 档血）；商店件（防暴背心 4 次 / 消防斧 75 / 双管霰弹枪 4 发 60 / 雷管罐 3 个 120 / 急救包 2 次）。护甲先吸收整次受击；近战（±70° 扇形）、远程（射线耗弹）、投掷（220u 落点范围爆炸）、医疗（回 1 档）均有冷却与次数；每槽自动装备已拥有最高阶（永久拥有、每局补满弹药/投掷/医疗）。带出异常自动变卖为**货币**（`total` 入账 sqlite `profile_economy`）；带出回收价值 ≥15 计一次高价值撤离，累计 1/2/3/4 次免费发放雷管罐/急救包/防暴背心/双管霰弹枪；`B` 补给商店用货币购买其余装备（服务端原子扣款、下一局生效）。
- **声音（S11，ADR-020 + S12）**：`game/client/game_audio.gd` 运行时合成 16-bit mono 16kHz PCM 写 `AudioStreamWAV`（不读任何音频文件）：18 个提示音（`ui_start` 入局 / `torch` 手电 / `recover` 回收 / `drop` 放下 / `speak` 喊话 / `extract_open` 开窗 / `extract_warn` 倒计时≤30s / `extract_close` 关窗 / `threat` 受击 / `downed` 倒地 / `revive` 救起 / `settle_ok` 结算成功 / `settle_fail` 结算失败 / `swing` 近战 / `shot` 射击 / `boom` 爆炸 / `heal` 医疗 / `buy` 购买）+ 4s 无缝循环环境底噪（-24dB）；6 路播放池轮询、按 cue 限幅（≤ -9dB）与一阶低通，零 jump scare；`M` 任意阶段开/关静音（底部提示与帮助浮层可见「已静音 M」），`--mute=1` 初始静音。日志 `[AUDIO] READY/CUE/MUTE/UNKNOWN`。
- **S12 附带修复（ADR-023）**：①`settle.py` stdout 改 ASCII（Unicode 转义），修复中文昵称经 Windows 管道在 Godot `OS.execute` 下 `invalid json from sidecar`（此前 ASCII 昵称测试掩盖）；②客户端仅在尚未入局（`session_id==""`）时做连接重试/超时，收到结算后服务端 `settled_hold` 退出不再把结算面板顶回主菜单或 `QUIT code=1`。
- **S11 顺带修复（ADR-021）**：双窗口同时启动时第二窗口偶尔/必现连接 15s 超时（S11 音效层让启动变慢后触发）——根因是未连接时每 0.5s 重建 `ENetMultiplayerPeer` 打断进行中的握手，被弃尝试在服务端 `MAX_CLIENTS=4` 留下半开连接占满槽位；现在只在 `CONNECTING` 结束（断开）后才重建，双窗口 3 人恢复同时入房。
- **入口真机验证（S10，ADR-018）**：真窗口经主菜单入局并结算（含 `--loop` 换种子两轮、双窗口 3 人、导出 exe 客户端）；Web 构建（`build/web/`，静态服务即可，建议同源反代）打开即主菜单、预填页面主机:8920，真实鼠标点击「开始游戏」经 ws 入局；菜单提供 `[MENU] LAYOUT` 坐标供自动化点击，`--menu-auto-start=1` 为 QA 专用（保留菜单并走真实开始回调）。

## 快速导航

| 想了解 | 看这里 |
|---|---|
| 灰盒单局规则与数值（唯一执行口径） | [docs/gdd/graybox-mvp-spec.md](docs/gdd/graybox-mvp-spec.md) |
| 项目整体方案与执行计划 | [docs/PROJECT-CHARTER.md](docs/PROJECT-CHARTER.md) |
| 游戏概念、卖点、支柱、MDA | [docs/concept.md](docs/concept.md) |
| 核心玩法、异常系统、多人合作、MVP 验收 | [docs/gdd/core-systems.md](docs/gdd/core-systems.md) |
| 技术选型与架构 | [docs/architecture/tech-selection.md](docs/architecture/tech-selection.md) · [overview.md](docs/architecture/overview.md) |
| 多人通信协议（v3） | [docs/protocol.md](docs/protocol.md) |
| 美术与视觉方向 | [docs/art/visual-direction.md](docs/art/visual-direction.md) |
| 开发路线 / 决策记录 / 测试方法 / 任务 | [ROADMAP](docs/ROADMAP.md) · [DECISIONS](docs/DECISIONS.md) · [TESTING](docs/TESTING.md) · [TASKS](docs/TASKS.md) |
| 智能体协作规范 | [AGENTS.md](AGENTS.md) |

## 环境要求

- **Godot 4.8 stable**（本机安装于 winget 包目录，`godot --version` 应输出 `4.8.stable.official`；若 shell PATH 未刷新，用 console exe 绝对路径或设置 `GODOT_BIN`）
- **Python 3.13**（结算旁路 `tools/persistence/settle.py` 用标准库 sqlite3，无第三方依赖）
- 可选：桌面显示环境（窗口客户端与光照/视觉测试需要；headless 服务端与机器人不需要）

> 本机实测 Godot 路径：`C:/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe`（下文以 `godot` 代称）。

## 运行方法（手动：本地联机灰盒）

默认时间线是 300s 开窗 / 540s 关窗。想快速体验可加测试覆盖参数（服务端日志会打印 `TEST_OVERRIDE`）。日常玩请优先用上面的 `play.bat` / `play.sh`。

```bash
# 终端 1：服务端（权威模拟 30Hz；默认端口 8920，默认 seed=1）
godot --headless --path . -s res://game/server/raid_room_server.gd -- --port=8920 --seed=7
#   快速体验可加： --window-open=30 --window-close=180 --enemy-count=1
#   其他调试参数：--rejoin-grace=30 --force-blackout=<roomIndex> --battery-init=150 --tick-limit=0 --db=<sqlite 路径>
#   传输通道：--transport=enet（默认）| --transport=ws（WebSocket：客户端/机器人同样加 --transport=ws）

# 终端 2..5：窗口客户端（每个玩家一个，最多 4 人）
godot --path . -- --default-host=127.0.0.1 --default-port=8920 --default-nick=me   # 打开主菜单（已预填地址/昵称），点开始
#   也可跳过菜单直连：godot --path . res://game/client/game_client.tscn -- --host=127.0.0.1 --port=8920 --nickname=me

# 可选：headless 机器人（不占窗口，走真实 ENet 协议；role=A|B）
godot --headless --path . -s res://game/client/game_bot.gd -- --port=8920 --role=A --nickname=botA
```

### 键位（窗口客户端）

| 键 | 作用 |
|---|---|
| `W A S D` / 方向键 | 移动 |
| 鼠标 | 瞄准（决定手电朝向与攻击方向） |
| `Ctrl`（按住） | 潜行：移速 ×0.55，脚步 0.10（听伥听觉听不见），听伥视距 ×0.6；潜行优先于奔跑 |
| `Shift`（按住） | 奔跑：移速 ×1.5，脚步 0.55 很吵（听觉半径≈201u） |
| 鼠标左键 / `J` | 近战攻击（铁管 40 / 消防斧 75，±70° 扇形，0.55/0.85s 冷却） |
| 鼠标右键 / `K` | 远程射击（钉枪 22×6 发 / 霰弹枪 60×4 发，射线命中，耗弹） |
| `G` | 投掷（燃烧瓶 80×2 个 / 雷管罐 120×3 个，220/240u 落点范围 96/120） |
| `R` | 使用医疗用品（未倒地且未满血时回 1 档血，绷带 1 次 / 急救包 2 次） |
| `B` | 开关补给商店浮层：数字键 `1–9`、`0`（第 10 项）购买永久装备（下一局生效），`Esc`/`B` 关闭 |
| `E` | 回收最近可见的异常物品（`recover` 意图） |
| `Q` | 放下最后携带的物品（`drop`） |
| `F` | 手电开/关（耗电 0.4/s，4 档射程；电量客户端本地推算） |
| `1`–`6` | 预设手势：停 / 跟我走 / 危险 / 我没事 / 需救援 / 照这边（`gesture`） |
| `T` | 预设喊话（`speak`，产生 voice 信号） |
| `H` / `F1` | 开关操作帮助浮层（查看时不暂停；帮助开着时 `Esc` 先关帮助） |
| `M` | 开/关提示音与环境底噪（任何阶段含结算页；静音时 HUD 提示显示「已静音 M」） |
| 走进撤离区 | 窗口开启时自动请求撤离（`extract`，≤2Hz；服务端按登载协议裁决） |
| `Esc` | 行动中打开/关闭「退出确认」浮层（联机不暂停）：浮层内 `Enter` 确认退出（放弃本局，不结算）· `Esc` 返回 |
| 关窗（窗口关闭按钮） | 行动中同样被拦为退出确认浮层；已结算或未入局时直接退出 |
| `Enter` / `Esc` | 结算面板出现后退出客户端 |

HUD（最小）：相位/任务（目标类别中文名）/倒计时、左下自面板（姿态/手电电量/护甲/生命/医疗/远程弹药/投掷/近战/携带槽与负重）、撤离引导条（未开窗时红字警示「现在退出/关窗＝放弃本局，不结算」、开窗后提示进撤离区、登载中）、队友模糊状态、自身电量与携带、噪声字幕（只给方向档+类型，不给实体身份）、受击红晕（唯一由 `threatConfirmed` 触发：四边红晕 + 朝向箭头 + 受击方位，1.2s 衰减）、倒地救援提示、开局简报（prepare 阶段居中：目标/撤离/失败条件/键位，不剧透异常规则）、操作帮助浮层（`H`/`F1`）、补给商店浮层（`B`：钱包/高价值撤离次数/10 件目录/已拥有/价格/结果）、结算面板（带出清单/任务奖励/解锁/货币 +X（余额 Y）/里程碑奖励；落账失败/超时时显示「本局未写入账本」警示）。无小地图。

## 测试与证据

```bash
# 总回归（29 步，≈17 分钟；不含需显示环境的窗口类）
bash tests/integration/run_all.sh            # --skip-e2e 跳过 e2e+ws+fullroom 三个慢项
# 10 人排期自动玩家彩排（≈16 分钟；非真人验收样本，见 playtest/README.md §8）
bash tests/integration/run_tenplayer_rehearsal.sh --mode=standard --out=<空目录>
# 导出（需已安装 4.8.stable 导出模板；产物在 build/，不入库）
godot --headless --path . --export-release "Windows Desktop" build/windows/AnomalyRecoveryBureau.exe
godot --headless --path . --export-release "Web" build/web/index.html
# 一键启动器（无窗口路径：自动挑端口 + 起服 + 2 机器人短局）
bash tests/integration/run_launcher_smoke.sh
# 启动器解释器探测（Windows/Git Bash）：PATH 最前放假 python → play.bat/play.sh 应跳过并选中真 Python 3 跑通短局
bash tests/integration/run_play_bat_pick.sh
# 程序化占位音效层（PCM 合成单测 + 真服务端/headless 客户端事件接入；18 cue）
bash tests/integration/run_audio_poc.sh
# S12 姿态/装备/战斗/可击杀听伥模拟单测（纯 headless）
bash tests/integration/run_s12_sim_poc.sh
# S12 经济/商店持久化（Python 直调 settle.py：新兵装/入账/里程碑/购买扣款）
bash tests/integration/run_shop_econ_poc.sh
# S12 战斗/商店端到端（真服务端 + headless 客户端：中文昵称钱包/买斧/近战+远程击杀听伥/治疗被拒）
bash tests/integration/run_combat_shop_poc.sh
# 导出产物冒烟（先导出）：Windows exe 联机 + Web 构建 Chrome 真实点击主菜单入局（需 Chrome + playwright-core）
bash tests/integration/run_export_runtime_smoke.sh
# 启动器真窗口闭环（需桌面显示环境 + 已导出 exe）：单窗口经菜单+机器人+--loop 两轮 / 双窗口 3 人 / exe 客户端
bash tests/integration/run_launcher_live.sh
# gdUnit4 单元测试（tests/unit 3 套件 16 条）
bash tests/integration/run_gdunit4.sh
# 窗口类（需桌面显示环境）
bash tests/view_poc/run_view_poc.sh all                     # 视觉/光照模块 53 条断言 + 截图
bash tests/integration/run_graybox_client_smoke.sh          # 真实服务端 + 窗口客户端截图冒烟
```

| 测试脚本 | 覆盖 | 规模 |
|---|---|---|
| `tests/integration/run_all.sh` | schema→anomaly→prediction→pred_wall→net→intent_settle→silhouette→visibility→raid_sim→**s12_sim**→tide_secondary→unlock_persist→**shop_econ**→join_async→enemy_raid→**menu_boot**→**audio**→**combat_shop**→**launcher_smoke**→**play_bat_pick**→settle_async→settle_timeout→sidecar_guard→settle_contention→exit_guard→e2e→ws_transport→fullroom→reconnect | 29 步 993s 全绿（Sprint12） |
| `run_menu_boot_poc.sh`（S9-1 / S10-5） | 真实 `main_client.tscn` + `game_client.tscn`（headless）+ 真服务端：菜单就绪、非法地址被拒、点开始切场景（from_menu）、入局收 state、设置落盘、H 开关帮助（HUD model 同步）、帮助开着 Esc 只关帮助；连接失败回菜单探针（CONNECT_TIMEOUT→RETURN_MENU→错误提示/预填/旧客户端释放）；**P3** 主场景 + `--menu-auto-start=1`（保留菜单、LAYOUT、走真实开始回调、from_menu=true 入局退出 0） | 41 断言 |
| `run_launcher_smoke.sh`（S9-2） | `play_launcher.py` 无窗口路径（`--players 0 --bots 2`）：自动挑端口、起服 READY、2 机器人 A/B、短窗关窗失败结算、SERVER_DONE（settled_hold/failed）、BYE joined=2、机器人 DONE code=0 settled=true；空客户端配置立即失败 | 12 断言 |
| `run_play_bat_pick.sh`（S10 修订，ADR-019；Windows/Git Bash，其它平台 SKIP） | `play.bat` / `play.sh` 解释器探测：PATH 最前放伪 python（模拟旧 2.7/坏解释器）→ 被跳过不执行、选中真 Python 3；短局机器人跑通且服务端结算旁路 `settle.py` 用 Python 3 成功落账（`SETTLE rows=1`、无 `SETTLE_ERROR`/`SyntaxError`/编码错误） | 16 断言（P1 11 / P2 5） |
| `run_audio_poc.sh`（S11/S12，ADR-020/022） | A1 `game_audio.gd` 单测：18 cue 流格式/时长/RMS>0.003/峰值不削波/逐字节确定性/播放池赋值/静音不播放/环境循环无缝（`stream_paused` 静音）/未知 cue；A2 真服务端 + headless 客户端（`--window-open 2 --window-close 8 --quit-after=27`）：`READY cues=18`、`F→CUE torch`、`M→MUTE true/false`、`T→ACK ok→CUE speak`、`extract_open`/`extract_warn`/`settle_fail`、`QUIT code=0`、无 `UNKNOWN`/脚本错误 | 22 断言（A1 18 cue 检查、A2 14 检查） |
| `run_s12_sim_poc.sh`（S12，ADR-022） | 共享模拟纯 headless：姿态移速 ×0.55/×1.50（潜行优先）/脚步 6·4·9 次及强度 0.25·0.10·0.55；听伥视觉 230u 行走 chase vs 潜行 patrol、听觉 0.10 不响应/0.55 150u investigate/230u 不响应；best_loadout/apply_loadout/self；护甲吸收 2 次后掉血；铁管 3 击/钉枪 6 发/燃烧瓶 2 个击杀与冷却/耗尽/背后不中/噪声；绷带回血；dead 冻结与 payload dead | 46 断言 |
| `run_shop_econ_poc.sh`（S12，ADR-022/023） | `settle.py` 直调：新兵装 starter 首次入库/不重复；余额不足/门槛/非法输入拒绝；成功撤离同事务入账（35/hv1/里程碑雷管罐）；幂等键不重复入账；DB economy/gear；买斧 90 扣款、重复 alreadyOwned；第 2 次高价值发急救包、已拥有不重复发；昵称隔离；旧口径 settle 不入账 | 29 断言 |
| `run_combat_shop_poc.sh`（S12，ADR-022/023） | 真服务端（seed=7，听伥在 s_01 左侧 60u）+ 真 `game_client.tscn` headless（中文昵称「试玩员」预置钱包 200，`--aim-dir=-1,0`）：welcome profile/新兵装 5 件/self 初始装备；按住 Ctrl/Shift → stance=1/2 回落 0；B+4 买消防斧（货币 110、CUE buy）；Esc 关店；J 近战命中 + K×4 击杀听伥（dead、ammo 6→2、CUE swing/shot）；满血 R 被拒 invalidState；关窗失败结算不入账；sqlite 落库；跨服务端 DONE 后 QUIT 0 | 29 断言（探针 19 检查；含 Ctrl/Shift 姿态入 state） |
| `run_launcher_live.sh`（S10-3，桌面会话） | 启动器**真窗口**闭环：L1 单窗口经菜单（`--menu-auto-start`）+ 1 机器人 + `--loop` 两轮（新种子、2×SETTLED/QUIT 0/BYE exit=0、settings 落盘）；L2 双窗口（玩家1/玩家2）+ 1 机器人=3 人、独立设置文件；L3 导出 exe 经菜单进入结算 | 45 断言（L1 26 / L2 11 / L3 8） |
| `run_raid_sim_poc.sh` | 共享模拟：地图/异常/AI（含听伥静态灯不钉死/不抖振）/任务/结算数值 | 129 断言 |
| `run_graybox_e2e.sh` | 1 服务端 + 2 bot 真实协议全流程（band 0→1→2、登载协议、结算、ledger 幂等、无泄漏） | 99 断言 |
| `run_reconnect_poc.sh` | 宽限内重连同 session/携带保留；过期新 session | 17 断言 |
| `run_silhouette_poc.sh` | 剪影姿态/手势/徽记 + `[WINDOW]` 滑窗 13 条 | 双客户端 |
| `run_gdunit4.sh` | RNG / step 确定性 / visibility 纯函数单测 | 16/16 |
| `run_view_poc.sh all` + `run_graybox_client_smoke.sh` | 光照三档量化/假光源/可访问性/客户端截图 | 53 断言 + 截图 |
| `run_export_runtime_smoke.sh`（S3-6 / S10-2） | Windows 导出 exe 联机运行（ENet，截图非全黑）；Web 构建 Chrome 真实加载：主菜单就绪（未被 AUTO_START 跳过）→ 按 LAYOUT 坐标真实鼠标点击「开始游戏」→ ws 联机入局（from_menu=true / CONNECTED / WELCOME / STATE_FIRST）+ 主菜单与对局双截图 | 18 断言 |
| `run_tide_secondary_poc.sh`（S4-1） | 回声潮二次放大：异常内部噪声 ×2/失真/重播/阈值/豁免/上限/确定性 | 11 断言 |
| `run_settle_async_poc.sh`（S4-2） | 异步结算：关窗失败 SETTLED（total=0/lost_cargo）、落账 1 行、SETTLE 先于 PHASE_SETTLED、DONE | 8 断言 |
| `run_settle_timeout_poc.sh`（S5-1） | 结算 sidecar 挂起（代理夹具）：超时降级 SETTLED+`settleError`、SETTLE_ERROR、孤儿回收、收尾不被阻塞 | 17 断言 |
| `run_exit_guard_poc.sh`（S5-2） | 真实 `game_client.tscn` headless 驱动：关窗被拦、Esc 浮层开/关、取消后行动继续、Enter 确认退出且不结算 | 15 断言 |
| `run_fullroom_poc.sh`（S5-3） | 1 服务端 + 4 机器人（2A+2B）满员整局：同 tick 登载、4 路并行结算串行落账、解锁落库、无 AUDIT/ERROR、节拍偏差 | 25 断言 |
| `run_settle_contention_poc.sh`（S6-2） | 多进程共用一本账：3 轮 × 26 并发 `settle.py` + 已落账键并发幂等重放 + 12 路并发 `unlock_grant` | 8 断言 |
| `run_join_async_poc.sh`（S7-1） | 入房读档异步化（慢解锁代理）：读档期间 tick 与他人的入房照常推进、读档完 welcome `batteryInit=150`、读档中掉线取消不分配 session | 15 断言 |
| `run_sidecar_guard_poc.sh`（S7-2） | 旁路进程级硬超时守卫：守门先于看门狗 kill 挂起进程走普通失败降级（无孤儿/无 SETTLE_TIMEOUT）；`--sidecar-guard-timeout-s=0` 回纯看门狗 | 13 断言 |
| `run_enemy_raid_poc.sh`（S8） | 1 服务端 + 听伥 1 只（`--enemy-count=1`，TEST_OVERRIDE 摆位）+ 2 机器人（victim 站桩开手电 / rescuer 走近救援）：受击 `threatConfirmed` 专发不广播、倒地→3s 救起→无敌、转追救援者、团灭失败结算与账本 | 33 断言（墙钟 ≈52s） |
| `run_tenplayer_rehearsal.sh`（S6-3） | 10 个自动玩家按 `seed_book.json` 3 波（10/10/6 人）实跑 15 场共用一本账：排期/种子差异/逐场落账/跨局解锁 150 | 32 断言（≈16 分钟，不入 CI） |

> 本机 git-bash 直启 Godot console exe 偶发 `rc=127 (No such file or directory)`；脚本支持 `GODOT_BIN=<路径或 shim>` 覆盖。**CI（GitHub Actions）实况（2026-12-20 查 API：最近 6 次 push 全部 success）**：`schema-contract`（协议字段白名单等）在 GitHub runner 真实执行并通过；`godot-checks`（逐脚本语法门 + gdUnit4 + e2e 等全部 Godot 步骤，已含 menu_boot / launcher_smoke / **audio** / **s12_sim** / **shop_econ** / **combat_shop** / ws_transport）因仓库变量 `vars.GODOT_4_8_URL` 未配置而 `skipped`（`godot-prerequisite` 打 warning）——**Godot 诸步骤仍未在 GitHub runner 实跑**，待配置该变量。窗口类测试因无显示环境不入 CI（`run_launcher_live.sh`、`run_export_runtime_smoke.sh`、`run_graybox_client_smoke.sh` 等，需桌面会话/Chrome），10 人彩排（≈16 分钟整局）也不入 CI。

## 技术栈（D1=B：Godot 4.8 原生）

- 客户端：Godot 4.8 `gl_compatibility`，GDScript 强类型；渲染 `game/client/view/`（`ArbLightingLayer` SubViewport 半分辨率遮罩 + 全屏 shader 三档量化 + `LightOccluder2D`；`ArbGrayboxDraw` 灰盒绘制）；HUD `game_hud.gd`。
- 服务端：`game/server/raid_room_server.gd`（dedicated/headless，30Hz `_physics_process` 固定步长），权威核心 `game/shared/raid_sim.gd`；网络层 Godot 内置 ENet（`SceneMultiplayer.send_bytes` 逐客户端 payload，ADR-001）。
- 共享层：`game/shared/` 纯 GDScript（deterministic RNG、`mapgen`、`step`、`visibility`、`signal_bus`、`anomaly_engine`、`env_anomalies`、`enemy_ai`、`mission_flow`、`balance` 常量表），客户端与服务端共用。
- 持久化：`tools/persistence/settle.py`（Python 标准库 sqlite3，WAL + `UNIQUE(session_id, extraction_id)` + `BEGIN IMMEDIATE`）。
- 测试：`tests/integration/*.sh`（PoC/集成）+ `addons/gdUnit4`（vendored v7.0.0/master，CLI 模式）+ `tools/ci/schema_validate.py`（协议契约 69 项）。

## 目录结构

```
play.bat / play.sh  # 一键开局入口：调 tools/launcher/play_launcher.py
game/           # Godot 工程（project.godot 的 main_scene = game/client/main_client.tscn 主菜单）
  shared/       # 纯规则核心（确定性；客户端/服务端共用；含 equipment.gd 装备/商店目录）
  server/       # 正式服务端 raid_room_server.gd + Sprint1 PoC 服务端
  client/       # main_client.tscn 主菜单 / game_client.tscn 对局 / game_hud.gd / game_audio.gd / game_bot.gd / view/
  audio/        # 占位（音效现为客户端程序化合成，无外部音频资产）
tests/          # unit/（gdUnit4）、integration/（PoC 与 e2e 脚本）、view_poc/、lighting_poc/
tools/          # ci/schema_validate.py、persistence/settle.py、launcher/play_launcher.py
addons/gdUnit4/ # vendored 测试框架（v7.0.0/master，CLI 用）
docs/           # 立项、GDD、架构、协议、美术、路线、决策、任务、测试
```

## 已知限制与未验证（如实）

- **10 名外部真人试玩未做**（阶段④ Go/No-Go 核心）：`docs/gdd/graybox-mvp-spec.md` §8 待执行。作者本人 2026-12-19 试玩 2 场（01 空局作废；02 中途退出：2:08、1 件浮石、未到撤离窗、未结算）仅为内部冒烟，**非盲测、不计入验收样本**，记录见 `playtest/sessions/`。10 人排期已用 **10 个自动玩家彩排**实跑通过（`playtest/rehearsals/2026-12-19_tenplayer_rehearsal.md`，32/32 PASS，15 场 26 人次共用一本账、跨局解锁 150 生效）；**彩排是流程验证，不是真人数据，不产出 Go/No-Go 结论**——真人场次材料（种子册 `playtest/seed_book.md`、主持手册 `playtest/README.md` §7）已备齐，仍待组织。
- 灰盒简化：无门/无 toggleLight/无普通物资/无敌意共鸣与空间漂移/单只敌人/双人运输改为登载协议（Δ1–Δ22 见 spec §10.2）。
- 本地预测已接入（S3-1），但真人键鼠手感未验证（作者短局只测到拾取/手势/喊话/丢弃，未到撤离与结算）。
- `settle.py` 已移出 tick（S4-2，WorkerThreadPool 异步 + `_sidecar_mutex` 串行写库）；有 10s 看门狗与降级结算（S5-1，`--settle-timeout-s`）与 4 人满员/长局压测（S5-3）。tick 路径已无同步子进程调用：入房读 `profile_unlocks` 自 S7-1 起异步（`JOIN_DEFER`→工作线程→`JOIN_RESUME`；读档中掉线 `JOIN_CANCELLED`）；旁路调用自 S7-2 起默认外包进程级守卫 `sidecar_guard.py`（阈值=看门狗+2s，超时 kill 子进程并返回 `guard_timeout after Ts (sidecar killed)`，可用 `--sidecar-guard-timeout-s=0` 关闭）——守卫只 kill 直接子进程、不杀孙进程，若守卫自身卡死仍由看门狗降级兜底。多人多进程共用一本 sqlite 在 Windows WAL 下偶发 `readonly/locked`：已加 busy_timeout + 12 次瞬时错误退避重试（S6-2，`run_settle_contention_poc.sh` 8/8、10 人彩排 0 次 `SETTLE_ERROR`）——属应用层缓解，重试耗尽仍会降级。异步入房使 `sessionId`/徽记按读档完成顺序分配（非 hello 到达顺序），同刻进房的昵称↔序号不固定；守卫给每次 sidecar 调用增加一层 python 进程开销（入房/结算单次墙钟约 0.6–0.9s，均在主线程之外，低配机未标定）。
- **听伥联机路径（默认 `--enemy-count=1`）自 S8 起才真正跑通**：此前所有联机测试都带 `--enemy-count=0`。首跑暴露并修复：听伥出生点常与房间灯重合 → 激活后逐 tick investigate↔search 振荡、永不出生点（约一半种子；修复后不再对同一静态刺激重复 investigate，sim 129/129）；服务端首次下发 `threatConfirmed`（仅受击者，HUD 红晕）；`run_enemy_raid_poc.sh` 33/33（2 人脚本化 bot：两击倒地→救起→无敌→转追→团灭）。**未验证**：4 人满员 + 听伥联机、真人躲敌手感与红晕可读性、修复后听伥「逐灯调查」的难度/节奏（需真人调平）、红晕像素级自动断言；`--enemy-at` 仅测试后门。
- 回声潮已覆盖异常内部噪声二次放大（S4-1：`emit_filter`）；潮期内部重播增多后的听感/强度平衡未做真人试玩调平。
- 导出模板已安装；Windows exe 与 Web 构建均已用当前代码重导出实测可加载并联机（`run_export_runtime_smoke.sh` 18/18，Chrome headless + 软件 WebGL；Web 走「主菜单 → 真实点击开始 → ws 入局」）；**未验证**：Firefox/Safari、移动端浏览器、HTTPS 页面的 `wss://` 线上反代部署（代码已按页面协议自动选 ws/wss 并默认连页面同主机 8920 端口）。
- HUD 已内嵌 `NotoSansSC-Regular.otf`（8.3MB，OFL）：SystemFont 在 Web 拿不到系统中文字体，曾导致整片方框（已修）。
- 光照 GPU 分项耗时未测（仅 CPU wall-clock 参考）；4 光源极限/4 人满员长时稳定性未测。
- **S12 姿态/装备/商店的验证边界**：已自动实测 `run_s12_sim_poc.sh` 46/46、`run_shop_econ_poc.sh` 29/29、`run_combat_shop_poc.sh` 29/29（中文昵称真服务端：Ctrl/Shift 姿态入 state、买斧/近战/4 发击杀听伥/满血治疗拒绝/失败不入账/跨 DONE `QUIT 0`；探针 19 检查）与窗口截图目检（简报/对局/帮助/商店/失败结算；成功结算货币+里程碑用 HUD 夹具渲染）；已按 v3 重导出 exe（113,116,272 B）/Web（index.pck 8,571,492 B）并复跑 `run_export_runtime_smoke.sh` 18/18（Chrome 主菜单真实点击→ws 入局，未点商店）、`run_launcher_live.sh` 45/45、`run_graybox_client_smoke.sh` PASS（mean=0.0649）；`run_all.sh` 993s 全量跑在探针补姿态检查之前（随后单独复跑 `run_combat_shop_poc.sh` 29/29）；10 人自动玩家彩排未在协议 v3 下复跑（检查脚本版本号已同步为 3）。**未验证**：全部新数值（姿态速度与噪声、潜行听觉盲区、听伥 HP 与武器伤害、护甲吸收、高价值阈值 15、价格/里程碑）未真人试玩调平；真实鼠标左/右键点击（自动化只走键盘等价位 J/K）与窗口手点 G/R/B/数字键；多听伥（`--enemy-count≥2`）/4 人满员战斗压测；商店购买在服务端主线程同步调用旁路（单次阻塞 tick ~0.1–0.3s，未异步化、并发购买未压测）；Web 构建里商店/中文昵称钱包显示；设计取舍——装备永久拥有不因倒地/失败丢失、每槽自动最高阶（无手动配装）、弹药/投掷/医疗不可单独购买（按装备每局补满）、投掷即时落点无飞行引信、远程射线无弹道；`--aim-dir` 为 QA 参数（正式体验靠鼠标瞄准，鼠标左右键点击未自动测）。
- **S11 验证边界（含 ADR-021）**：修复后 `run_launcher_live.sh` 45/45（L2 双窗口+机器人恢复同刻入房）、`run_export_runtime_smoke.sh` 18/18（重导出 exe/Web 后）、`run_all.sh` 26 步全绿；**声音层**只验证了 PCM 数学量（时长/RMS/峰值/不削波/逐字节确定性/环境循环接缝）+ 播放池/静音/环境暂停状态 + 真实服务端下的事件接线日志（`run_audio_poc.sh` 22/22）；**未验证**：真人戴耳机的主观听感与音量平衡（是否悦耳/是否够紧张）、真实声卡输出、`--mute=1` 的集成断言（仅手测 READY muted=true 与单测覆盖）、`threat/downed/revive` 的端到端触发（A2 关敌人且无受击）、静音偏好持久化、独立音量滑杆/音量键。音色是程序化合成的占位音效（正弦/三角/低通噪声），不是最终音频资产，待 Vertical Slice 由音频正式设计替换。
- **S9/S10 可玩入口的验证边界**：S10 已用真机自动实测——真窗口经主菜单入局并结算（`run_launcher_live.sh` 45/45：单窗口+1 机器人+`--loop` 两轮新种子、双窗口 3 人、导出 exe 经菜单；`--menu-auto-start=1` 走真实「开始游戏」回调而非人手鼠标）、浏览器（Chrome headless + 软件 WebGL）真实鼠标点击主菜单入局（`run_export_runtime_smoke.sh` 18/18，主菜单/对局双截图）；主菜单 headless 驱动与失败回菜单共 41 断言（含主场景 P3）。**S10 修订（ADR-019）**：已按资源管理器真实 PATH（`E://CADD//autodock4.2.6//python.exe` 2.7.11 排最前）实测修复——`play.bat` 选中 `E://PYMOL//python.exe` 3.10.20 → READY → `SETTLE rows=1.0` → `BYE exit=0`，窗口路径到 `[MENU] READY/LAYOUT`（`run_play_bat_pick.sh` 16/16、`run_launcher_smoke.sh` 12/12、`run_launcher_live.sh` 45/45）；**仍未验证**：无任何 Python 3 的机器的 `:no_python` 提示、`py -3` 成功分支、macOS/Linux 真机 `play.sh`。**仍未验证**：~~真人手点一遍 `play.bat`~~（**2026-12-20 用户本人实机试玩后确认「可以正常游玩」**——非盲测、非第三方，只作「双击入口可用」的口头冒烟证据，不计入 10 人 Go/No-Go）、桌面窗口的真实键鼠注入、`--bots` 是脚本化 A/B 机器人（非真人队友）、多显示器/DPI 缩放；菜单/简报/帮助截图仅目检，无像素级断言。
- Web 构建（已用当前代码重导出）：打开即主菜单（预填页面主机:8920、网页版说明），Chrome 里真实点击「开始游戏」→ ws 入局已验证；**未验证**：Firefox/Safari、移动端触屏、HTTPS/wss 线上反代部署、Web 输入框的 IME/剪贴板（昵称默认「回收员」，设置写 IndexedDB）。
- Web 通道（D2'）传输层 `--transport=ws`（含 bot 完整结算局）与浏览器真实加载均已实测；Web 构建默认即 ws，页面为 https 时自动 wss。线上 HTTPS/wss 部署层未验证。
- 产品负责人已授权（2026-12-19）：除真人试玩外，后续普通技术/设计决策由主理人按最优判断推进，不再逐项请示。

## 版本控制

- 远端：`https://github.com/LOAFER288/Anomaly-Recovery-Bureau`（origin 已关联），分支 `master`
- 提交规范：说明动机而非仅描述改动；每个 Story 附测试证据路径。

## 开发原则

先在灰盒下验证核心乐趣（多人同世界、探索—回收—撤离闭环、异常改变决策、合作有意义、紧张与重复价值），通过后才扩大规模。详见 [docs/ROADMAP.md](docs/ROADMAP.md) 的 Go/No-Go 关卡。
