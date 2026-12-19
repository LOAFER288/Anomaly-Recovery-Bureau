# 真人试玩手册（阶段④ Go/No-Go）

> 验收规格唯一口径：`docs/gdd/graybox-mvp-spec.md` §8（10 人：A 单人组 2 人×3 局、B 双人组 4 对×2 局、C 四人加测 1 局）。
> 本文是主持执行版：怎么起服、怎么讲、怎么记、怎么判。

## 1. 快速开始（本机单人规范时长）

服务端默认值即规范口径：准备 10s；撤离窗口 300s 开启、540s 关闭；默认 1 只听伥；默认 1–4 人；超时未撤离 → `windowExpired` 失败。

**推荐由主理人先起服务端、再让玩家双击客户端**（服务端从启动即计时）：

```bash
# 服务端（项目根目录执行；日志与 sqlite 落到独立场次目录）
mkdir -p playtest/out/2026-12-19_solo_01
"/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe" \
  --headless --path . -s res://game/server/raid_room_server.gd -- \
  --port=8920 --seed=20261219 \
  --db="E:/my_game_gpt/Anomaly Recovery Bureau/playtest/out/2026-12-19_solo_01/settle.sqlite3" \
  > "playtest/out/2026-12-19_solo_01/server.log" 2>&1
```

- **Windows 玩家客户端（免安装）**：双击 `build/windows/AnomalyRecoveryBureau.exe`（默认连 `127.0.0.1:8920`，直接进局）。首次打开先点一下游戏窗口再按键。
- 编辑器内运行：`godot --path . res://game/client/game_client.tscn -- --port=8920 --nickname=玩家名`
- 浏览器（局域网/免安装）：`build/web/` 需带 COOP/COEP 的静态服务（`tests/integration/export_smoke/coi_server.py`）+ `--transport=ws` 的 ws 服务端；Web 构建默认连页面同主机 8920 端口。
- 服务端日志关键行：`JOIN` / `INTENT ... kind=recover|drop|extract|gesture|speak` / `PHASE_SETTLED outcome=...` / `SETTLE ...` / `UNLOCK_GRANT`。

## 2. 每局前 5 分钟操作教学（§8.1）

**只讲**：移动/瞄准/手电/拾取/放下/手势/喊话/撤离区自动登载/结算退出（发 `playtest/solo-player-card.md` 即可）。
**不透露**：任何异常的名称、触发条件、效果、应对方法，也不提示策略与路线。玩家问「这个怪是什么」→ 回答「局内自己观察，结束后可以聊」。

## 3. 观察记录（§8.2 / §8.5）

- 录屏/语音（若条件允许）＋ 服务端日志；每局结束由主理人导出时间线，和玩家一起复盘（§8.2 `DEC-*` 编码：只有「能说出具体线索」才计归因）。
- 记录表：复制 `playtest/record-sheet-template.md` 为 `playtest/out/<场次ID>/record.md`。
- 关键行为编码：`DEC-DROP / DEC-REROUTE / DEC-LIGHT / DEC-VOICE / DEC-RESCUE / DEC-DECOY / DEC-COOP`，每类需可观察证据 + 访谈确认。

## 4. 每局后 3 分钟问卷（§8.3）

Q1 犹豫过要不要继续深入/现在就走；Q2 因怕暴露/怕吵放弃过行动；Q3 队友让我更有安全感/更有用（单人 N/A）；Q4 有些时刻不确定那是什么/发生了什么；Q5 能用上一局学到的东西；Q6 还想再玩一局；Q7 你记得的异常线索/规则、哪一步判断错；Q8（单人）一个人最难的是什么。Likert 1–5，≥4 记 affirmative。

## 5. 验收口径（§8.4，10 人样本）

1. 多人同世界：4 人局 ×2，0 违例 0 非预期断线，完成 ≥8min。
2. 闭环：≥8/10 至少完成 1 整局（看到结算屏）。
3. 异常改变决策：≥70% 局次有 ≥1 条可编码决策；≥50% 能归因具体异常线索。
4. 合作有意义：单人成功率 ≤33%，双人 ≥75%，差值 ≥40 个百分点。
5. 紧张感：≥70% 受试者 Q1 或 Q2 affirmative。
6. 重复价值：≥75% 复玩队出现不同情境+不同决策；Q6 ≥50%。
7. 知识驱动：≥50% 复玩队/受试者出现 ≥1 例可归因的第 2 局策略变化。

## 6. 样本纪律（如实声明）

- 产品负责人（项目作者）本人的局 = **内部冒烟 / 手感校准**：作者已知全部规则，不是盲测，**不计入 10 人验收样本**；场次 ID 带 `owner` 前缀单独归档。
- 只有事先不知道异常规则的外部真人受试者才计入 §8.4 统计；Go/No-Go 结论须基于 10 人样本数据，不用作者自测替代。

## 7. 10 人排期执行表与种子册（§8.1）

逐场可执行的排期见 **[seed_book.md](seed_book.md)**（机器可读：[seed_book.json](seed_book.json)；由 `python tools/playtest/make_seed_book.py` 自动生成，固定随机源可复现）。

- **名单（10 人）**：A 单人组 `A1`、`A2`（各 3 局单人）；B 双人组 4 对 `P1=B1a+B1b`、`P2=B2a+B2b`、`P3=B3a+B3b`、`P4=B4a+B4b`（各 2 局）；C 四人加测 1 局复用 `B3a/B3b/B4a/B4b`（排在 P3/P4 的双人局之后）。共 **15 场 / 26 人次**。
- **种子**：15 场 seed 互不重复；每对搭档两局、每个单人相邻两局在 §8.4 #6 的六项派生（房间数/拓扑/异常房/目标类别/停电起点/敌出生房）上至少 4 项不同（规格门槛 ≥3）；15 场目标类别分布 3–5 场/类。表内「目标类别/停电起点/敌出生房」等属局内秘密，**不要发给受试者**。
- **共用一本账**：15 场共用同一个 `settle.sqlite3`（跨局解锁 `battery_pack` 才能带进后续场次：首登 100 → 解锁后 150）。每场用表里**不同的 `--session-start` 段**（`s_101…`、`s_201…` … `s_1501…`），保证 26 个 `sessionId` 全局唯一、账本幂等键 `(sessionId, extractionId)` 跨场不碰撞；请求文件带 PID，秒级并发多房间也不互相覆盖。
- **每场开跑前**（以 A1_r1 为例，seed/段号查表）：

```bash
RUN_DIR="E:/my_game_gpt/Anomaly Recovery Bureau/playtest/out/2026-12-20_tenplayer"
mkdir -p "$RUN_DIR"
python tools/persistence/settle.py --db "$RUN_DIR/settle.sqlite3" --json '{"op":"init"}'   # 整场 run 只需一次
godot --headless --path . -s res://game/server/raid_room_server.gd -- \
  --port=8920 --seed=9500 --session-start=101 \
  --db="$RUN_DIR/settle.sqlite3" > "$RUN_DIR/server_A1_r1.log" 2>&1
```

- **玩家端**：局域网内双击 `build/windows/AnomalyRecoveryBureau.exe -- --host=<主持机IP> --port=8920 --nickname=<受试者ID>`（昵称用受试者 ID，跨局解锁按昵称生效；本机默认 127.0.0.1）。主持机需放行 8920/UDP 入站；双人局只让 2 人连同一端口，4 人局上限 4 人。
- **每场收尾**：确认服务端日志有 `DONE … reason=settled_hold outcome=extracted`；账本行数增加 = 当场人数（`python tools/persistence/settle.py --db <…> --json '{"op":"count"}'`）；随后做 §2 访谈/§8.2 编码/§8.5 记录，归档 `playtest/sessions/<日期>_<场次ID>.md`（原始日志留在 `playtest/out/`，不入库）。
- **不要**给服务端加 `--window-open/--window-close/--enemy-count/--tick-limit` 等测试覆盖参数——默认值即规范口径（准备 10s、300s 开窗、540s 关窗、听伥 1 只）。

## 8. 自动玩家彩排（**不计入** §8.4 人工验收样本）

在 10 名真人到场前，用 10 个自动玩家把 §8.1 的整张排期跑一遍，验证「排期/并发/共用账本/跨局解锁/种子设计」这套流水线本身：

```bash
bash tests/integration/run_tenplayer_rehearsal.sh --mode=standard --out=<空目录>   # ≈18 分钟；quick 模式仅调试调度器
```

- 做法：按 `seed_book.json` 的 3 波分波并发（波 1/2/3 = 10/10/6 人同刻在线，5/6/4 个服务端进程同时跑，每人每波至多一场）；15 场共用一本账、各自独立 `--session-start` 段；时序与真人场一致（仅 `--enemy-count=0` 保证确定性——bot 不会躲敌/救援）。
- 断言器 `tests/integration/tenplayer_check.py` 检查：26 人次全部成功撤离并落账、SETTLE 无重复、`rows` 恰为 1..26、账本与机器人 SETTLED 合计一致、无 `AUDIT/SETTLE_ERROR/…`、解锁过的受试者后续场次首登电量 150。
- 彩排**替代不了**真人：bot 不做 `DEC-*` 决策、不填问卷，因此 §8.4 #3/#4/#5/#6（不同决策部分）/#7 的结论仍只能来自 10 名外部真人。最近一次标准彩排记录：[rehearsals/2026-12-19_tenplayer_rehearsal.md](rehearsals/2026-12-19_tenplayer_rehearsal.md)。
- **最近一次彩排结果（2026-12-19，`--mode=standard`；Sprint7 异步入房 + 进程级守卫后复跑）**：**32/32 PASS**，三波墙钟 323.98/323.89/323.24s、总墙钟 971.3s；15 场 26 人次全部撤离落账（机器人 rc 全 0、`SETTLE` 无重复、`rows` 1..26），共用账本 26 行合计 782，解锁 `battery_pack` 6 人（A1、A2、B1a、B2a、B3a、B4a），后续场次以 `batteryInit=150` 登录 8 人次、100 登录 18 人次（物品归属逐局随机，故合计/人次与上一版略有不同）。更早一轮（Sprint6，968.6s）暴露并修复了 `settle.py` 在多进程共用账本下的 `readonly/locked` 瞬时失败与断言器对逐会话 `extractionId` 的误设。**这不改变「10 名外部真人试玩仍待组织」**。
