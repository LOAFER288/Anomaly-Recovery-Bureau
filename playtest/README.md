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
