# Godot 4.8 引擎参考与知识缺口（T5-S1-SCAFFOLD 建立）

- 钉定版本：Godot 4.8 stable（`4.8.stable.official.6b1d9928d`）
- 建立日期：2026-12-19
- 标记约定：**[文档核实]** = 来源为 `docs/architecture/tech-selection.md` §7.1 的公开资料核对；
  **[本机实测]** = 本任务在 Windows + Godot 4.8 console 版实际执行命令所得；
  **[未实测]** = 尚无运行证据，一律按"设计意图"处理，不得当作已验证事实。

---

## 1. 本机实测记录（2026-12-19）

可执行文件（winget 安装，当前 shell PATH 未刷新，必须用绝对路径）：

```
/c/Users/12491/AppData/Local/Microsoft/WinGet/Packages/GodotEngine.GodotEngine_Microsoft.Winget.Source_8wekyb3d8bbwe/Godot_v4.8-stable_win64_console.exe
```

| 命令 | 结果 |
|---|---|
| `<GODOT> --version` | `4.8.stable.official.6b1d9928d`，exit 0 |
| `<GODOT> --headless --path . --editor --quit` | exit 0；完成首次文件系统扫描并注册 5 个全局类（ArbProtocol/ArbRng/ArbStep/ArbVisibility/ArbWorldState） |
| `<GODOT> --headless --path . --script res://<file>.gd --check-only` | 共享层 5 个脚本 + 客户端脚本均 exit 0 |

**实测得到的工程约束**：新建工程后必须先跑一次 `--editor --quit` 注册 `class_name`，
否则 `rng.gd` 中 `fork()` 的 `ArbRng.new()` 会报 `Identifier not found: ArbRng`。
CI 已按此顺序编排（先导入，后逐脚本 `--check-only`）。

**未实测**：gdUnit4 v6.2.3 未能安装（本机代理 502、直连 github.com 失败），
`tests/unit/*.gd` 的 `assert_int().is_equal()` 等 fluent API 与 CI 命令行参数尚未经真实运行验证。
替代验证：使用临时 `SceneTree` 脚本对共享层做了 17 项等价断言（全部通过），脚本已删除，
不作为 gdUnit4 通过证据。

---

## 2. 已核实 API（[文档核实]，来源 tech-selection.md §7.1，核对时间 2026-12-19）

- **dedicated server 导出**：导出预设 "Export as dedicated server" 自动加 `dedicated_server` feature tag；Godot 4.0 起任意二进制支持 `--headless`。来源：Godot 官方导出文档。
- **高层多人 API**：`ENetMultiplayerPeer.create_server(port, max_clients)` / `create_client(address, port)`、`multiplayer.multiplayer_peer`、server ID = 1、`@rpc`、`rpc()` / `rpc_id()`、`peer_connected` 等信号。
- **`MultiplayerSynchronizer` 逐 peer 可见性**：`public_visibility`、`set_visibility_for(peer, visible)`、`add_visibility_filter(Callable)`、`update_visibility(for_peer=0)`、`visibility_update_mode`；`MultiplayerSpawner` 按同步器可见性生成/消失节点；Object/Resource 类型属性不支持同步。
- **`SceneMultiplayer`**：认证钩子 `send_auth` / `complete_auth` / `peer_authenticating` / `peer_authentication_failed`、`send_bytes(bytes, id, mode, channel)`、`server_relay`。
- **`WebSocketMultiplayerPeer`**：`create_client(url, tls_client_options=null)`、`create_server(port, bind_address="*", tls_server_options=null)`（4.8 类参考）。
- **Web 导出不能跑 ENet/UDP**：浏览器不暴露原生 UDP，需 WebSocket/WebRTC。
- **gdUnit4 v6.2.3** 发布 2026-11-01，支持 CI 命令行/JUnit XML。
  **[本次新增核实，2026-12-19]** 官方 README 兼容性表写明：v6.2.x 兼容 Godot 4.5–4.7.1，
  **4.8 由 master(v7.0.0) 支持（其 CI 用 4.8.dev7）**。
  → 与 `docs/architecture/tech-selection.md` §3.6 钉的 v6.2.3 存在**版本冲突风险**，
  需团队拍板（升级到 v7.0.0 或先实测 v6.2.3 在 4.8 stable 能否运行）；未核实前不得宣称单测通过。
- **gdUnit4 CLI 形态**（[文档核实]，官方 README/社区参考）：
  `godot --headless --path . -s -d res://addons/gdUnit4/bin/GdUnitCmdTool.gd -a res://tests/unit --ignoreHeadlessMode`；
  headless 下必须带 `--ignoreHeadlessMode`，否则退出码 103。退出码：0 全过 / 100 失败 / 101 带警告通过。
- **C# 平台限制**：Godot 4.2 起 C# 仅桌面/移动，Web 不支持（故 MVP 选 GDScript）。

上述条目均为**文档级核实**，除 `--version`、`--editor --quit`、`--check-only` 外，本机未运行验证。

---

## 3. 知识缺口（摘自 docs/protocol.md §7；K1/K2 已于 2026-12-19 实测，见 §4）

| # | 项 | 当前状态 | 核实方式 |
|---|---|---|---|
| K1 | `MultiplayerSpawner` + 双 `MultiplayerSynchronizer` 在 4.8 stable 下 band=0 是否真正不下发、无残留 | **[已实测，部分失败]** band=0 不下发/无残留成立；但 band=1 泄露 L2 字段，stub-only 不成立，详见 §4 | 双 headless 客户端抓节点树与字段；回退方案已实测 PASS |
| K2 | `set_visibility_for` / `update_visibility` 与 30Hz tick 的精确时序、`visibility_update_mode=VISIBILITY_PROCESS_NONE` | **[已实测]** `update_visibility()` 在无 filter 时不改变 `set_visibility_for` 的结果；`VISIBILITY_PROCESS_NONE` 下只 call `set_visibility_for` 不触发 spawner 生成，必须配合 `update_visibility()`；详见 §4 | PoC 打点 + 双客户端节点树断言 |
| K3 | `SceneMultiplayer` 认证钩子在 4.8 的时序与重连 peer ID 绑定 | 未实测 | 4.8 类参考 + 双客户端重连测试 |
| K4 | `server_relay=false` 是否确实阻断客户端间转发；另含 gdUnit4 v6.2.3 对 4.8 stable 的兼容性（官方表显示 v6.2.x 只到 4.7.1，4.8 由 master/v7.0.0 支持） | 未实测（本 Sprint 因无网络未装 addon）；版本冲突已核实 | 4.8 实跑 + 抓包；安装 addon 后跑空套件并决定升级 v7.0.0 与否 |
| K5 | RPC 动态节点 `add_child(..., force_read_name)` 的 4.8 精确签名 | 未实测 | 4.8 类参考 + 实跑 |
| K6 | `replication_interval` / `delta_interval` 与 30Hz 网络处理帧的关系 | 未实测 | PoC 计时 |
| K7 | 预测/和解回调挂点（signal vs 帧序） | 未实测 | headless 双客户端夹具 |
| K8 | ENet 加密/认证增强方案（DTLS 或应用层） | 未实测 | 安全评审 + 实测 |
| K9 | `HTTPClient` 在 headless 下调用本机 Python 旁路服务的行为 | 未实测 | 最小连通测试 |
| K10 | `WebSocketMultiplayerPeer` 实际吞吐与延迟（D2 未拍板） | 未实测 | 若 D2 要求 Web 再做专项 PoC |

> 除 K1/K2 外，其余 K 项在核实前一律按设计意图处理；任何实现不得声称"已验证"。
> 核实后更新本表并在此文件留档。版本/协议变更须同步 `docs/protocol.md` §7。

---

## 4. K1/K2 实测结论（T5-S1-VIS，2026-12-19）

**PoC 文件**：`game/server/visibility_poc.gd` + `game/server/visibility_entity.gd` +
`tests/integration/vp_entity.tscn` + `tests/integration/visibility_poc_client.gd` +
`tests/integration/run_visibility_poc.sh`。真实 ENet localhost:8910，1 个 headless 服务端 + 2 个 headless 客户端，
band 由 `ArbVisibility.compute_band()` 计算（0→1→2→0），客户端抓真实节点树与真实复制字段/字节包。

### 4.1 双同步器方案（`--use-update-visibility`）：**部分通过，L1 泄露 → 不可作为安全边界**

实测输出摘录（服务端）：
```
[SERVER] PHASE 1 computed_band=1 walls=0
[SERVER] UPDATE_VIS peer=... L1 false->false L2 false->false
[SERVER] VIS peer=... band=1 L1=true L2=false
```
实测输出摘录（客户端，band=1 窗口）：
```
[CLIENT] SAMPLE t=5.43 present=true nodes=5 band=1 stub_x=300 surface=L2_SURFACE_MARKER x=123
[CLIENT] EVAL samples=69 first_present=25 last_present=44 saw_b1=10 saw_b2=10 bad_b1=10 bad_b2=0
[CLIENT] PASS L0(band=0)：客户端节点树无实体节点、无字段包
[CLIENT] FAIL L1(band=1)：仅 stub 七字段，L2 完整字段未泄露
[CLIENT] PASS L2(band=2)：拿到完整可观察字段
[CLIENT] PASS band 2→0：实体节点被 despawn，无旧状态残留
```
结论：
- **K1 部分成立**：band=0 时实体节点确实不在客户端节点树（nodes=2，无字段），2→0 时节点被 despawn 且无残留。
- **K1 关键失败**：服务端 `L2Sync` 对该 peer 为不可见，但客户端在 band=1 仍收到了 L2 完整字段
  （`surface=L2_SURFACE_MARKER`、`x=123`）。**双同步器无法保证 L1 stub-only**，不能作为信息保密边界。
- **K2**：`visibility_update_mode=VISIBILITY_PROCESS_NONE` 下只 `set_visibility_for()` 不调用
  `update_visibility()` 时，客户端节点始终不生成；调用后节点按 band 生成/despawn。
  无 visibility filter 时 `update_visibility(peer)` **不会**改写 `set_visibility_for()` 设的值
  （实测 `false->false`、`true->true`），故正确顺序是 `update_visibility(peer)` 后再
  `set_visibility_for(peer, bool)`；本 PoC 采用该顺序。
- 两客户端结果一致，非偶发。

### 4.2 回退方案（`--fallback`，`SceneMultiplayer.send_bytes` 逐客户端 payload）：**四条断言全 PASS**

服务端按 band 构造 payload 并 `send_bytes(bytes, peer_id, TRANSFER_MODE_RELIABLE, 0)`；
band=0 时**一个字节都不发**；客户端由 `peer_packet(id, bytes)` 收包，超时 0.6s 无包即清空状态。
实测输出摘录（服务端）：
```
[SERVER] PAYLOAD peer=... band=0 bytes=0 (L0 不发任何包)
[SERVER] PAYLOAD peer=... band=1 bytes=133 keys=["t","tick","band","id","stub_x","stub_y","silhouetteId","facingBand","identityMark"]
[SERVER] PAYLOAD peer=... band=2 bytes=268 keys=[...,"x","y","surface","cue","healthBand","flashlightOn","alertBand","carrying"]
```
实测输出摘录（两个客户端各自）：
```
[CLIENT] PACKET#1 bytes=133 keys=["band","facingBand","id","identityMark","silhouetteId","stub_x","stub_y","t","tick"]
[CLIENT] EVAL samples=69 first_present=27 last_present=48 saw_b1=9 saw_b2=13 bad_b1=0 bad_b2=0
[CLIENT] PASS L0(band=0)：客户端节点树无实体节点、无字段包
[CLIENT] PASS L1(band=1)：仅 stub 七字段，L2 完整字段未泄露
[CLIENT] PASS L2(band=2)：拿到完整可观察字段
[CLIENT] PASS band 2→0：实体节点被 despawn，无旧状态残留
[CLIENT] RESULT PASS
```
结论：**回退方案满足全部三条数据授权断言且无残留**，应作为正式实现路线；
双同步器方案不得用于保密判定。已知工程代价：需自研增量/序列化/时序（PoC 用 5Hz JSON 快照，
正式实现应改为二进制紧凑编码 + 差量），客户端需处理"无包=不可见"的超时清理。
退出时服务端出现 1 个 CanvasItem RID / ObjectDB 泄漏警告（PoC 中 fallback 实体未 `free()`），
属 PoC 清理问题，正式实现需修复。

### 4.3 复现命令

```
K1/K2 双同步器（预期 FAIL）：bash tests/integration/run_visibility_poc.sh sync
回退方案（预期 PASS）：    bash tests/integration/run_visibility_poc.sh fallback
```
服务端/客户端脚本也可分别手工运行；`--fallback` 必须同时传给服务端与客户端。

---

## 5. 预测 / 和解 / 插值实测记录（T5-S1-PRED，2026-12-19）

**文件**：`game/client/prediction.gd`、`game/client/remote_interpolator.gd`、
`game/client/prediction_client.gd`、`tests/integration/run_prediction_poc.sh`；
复用 `game/server/raid_server.gd`（state payload 增加 `ackSeq` 与 `angle`，welcome 增加 `spawnX/spawnY`）。

**实测结论（[本机实测]）**：
- 30Hz 固定 tick 用 `SceneTree._physics_process` 可行：`project.godot` 设 30，服务端日志
  `[SERVER] PHYSICS delta=0.03333 expected=0.03333`，135 tick 约 4.5 秒。
- 同输入序列两次调用同一 `ArbStep.step` 路径的预测结果逐点一致：`DETERMINISM PASS`。
- 人为延迟 3 tick 处理权威快照 + 注入 10 单位预测误差：正常路径 `diff=0.0000 mode=smooth`
  134 次；注入误差下一次 `diff=10.0000 mode=hard` 被拉回；输入停止后 `pending=0`、
  `final_pred_vs_auth=0.00000`（阈值 0.05）。
- 远端插值（100ms 缓冲）：客户端 `_process` 高频采样得到严格中间值
  `strict_between=220/213`、`out_of_range=0`、相邻 tick 最大位移 `2.0000`（等于远端速度，
  无跳变）。headless 下 `_process` 帧率远高于 30Hz，足够产生非 0/1 的 lerp alpha。
- `Time.get_ticks_msec()` 在 headless 可用，用于插值缓冲的到达时间戳。
- 回归：`run_net_poc.sh` 仍 PASS；`schema_validate.py` 51/51 PASS；预测客户端无服务端时 exit 1。

**复现命令**：
```
SKIP_REGRESSION=1 bash tests/integration/run_prediction_poc.sh   # 仅预测 PoC
bash tests/integration/run_prediction_poc.sh                     # 含 net PoC + schema 回归
```

**仍未验证**：真实网络抖动/丢包下的预测表现；输入重发窗口；预测回滚时的 RNG 状态同步
（当前 step 移动阶段不消费 rng）；渲染帧率的真实视觉平滑（headless 无显示）。

---

## 6. 异常规则引擎 PoC 实测记录（T5-S1-ANOMALY，2026-12-19）

**文件**：`game/shared/signal_bus.gd`、`game/shared/anomaly/anomaly_engine.gd`、
`game/shared/anomaly/anomaly_constants.gd`、`game/shared/anomaly/definitions/{echo_canister,hush_doll,registry}.gd`、
`tests/integration/{anomaly_poc,anomaly_test_stub}.gd`、`tests/integration/run_anomaly_poc.sh`。

**实测结果（[本机实测]，28/28 断言 PASS，exit 0）**：
- SignalBus：每 tick 100 条 → 接受 64、截断 36；70 条 → 接受 64、截断 6；同 tick 按 seq 稳定排序。
- 级联有界：自触发测试桩在 maxCascadeDepth=8 下处理 9 层（depth 0..8），depth 9 被截断 1 次，无无限递归。
- 回声罐：8m（256 世界单位）内 20 条噪声被记录、400 单位外不记录；30s 冷却到点回放 1 次，
  `type=noise / origin=echo1 / intensity=0.4（=1.0×(1-0.6)）/ 位置=自身`。
- 噤声偶：5m 内 noise 强度 1.0→0.1、范围外保持 1.0；范围内 voice 被抑制（`suppressed_voice=1`，日志无 voice）；
  60s 吸收一段声音并在随机 5..15s 后释放 `kind=burst / intensity=1.0` 爆音（RNG 注入，同种子同结果）。
- 共享冷却：两个回声罐相距 400 单位时，30s 到点仅 c1 回放；第二个 30s 轮到 c2（`["c1","c2"]`），不重复刷 c1。
- 脱离区域：移出 active_area 5s 后 active=false 且不再记录；移回后恢复记录。
- 确定性：同种子同输入两次运行 `log_signature` / `state_signature` 完全一致；改变输入序列后签名不同。
- 可扩展：仅在定义数组追加 `stub_cascade`（不改引擎代码）即被注册并调用回调。
- 回归：`run_prediction_poc.sh`（含 net PoC 与 schema）仍 PASS；schema 51/51。

**复现命令**：
```
bash tests/integration/run_anomaly_poc.sh
```

**与定稿文档的数值差异（已上报，待对齐）**：
- `maxCascadeDepth`：本 PoC 按指派用 **8**（`anomaly_constants.gd`），`overview.md` §5 写起点 64。
- 1m = 32 世界单位：`UNITS_PER_METER=32.0` 为占位，待与 `roomStatic.cellSize` / tileset 对齐。
- 数值（8m/10s/30s、5m/10%/60s/5..15s）均来自 GDD §2.3 占位值，未调平。

**未验证 / 未实现**：组合规则（synergies/conflicts、冲突优先）、异常与 AI/电力/物品的联动消费者、
真实地图尺度下的数值手感、跨房间多实例性能、网络复制（异常真实规则永不下发，仅可观察线索由后续 Story 接入）。

---

## 7. 意图防作弊 / 结算幂等 / sqlite 旁路实测记录（T5-S1-INTENT，2026-12-19）

**文件**：`game/server/intents.gd`、`game/server/intent_server.gd`、`game/client/intent_client.gd`、
`tools/persistence/settle.py`、`tests/integration/run_intent_settle_poc.sh`；
协议新增 `protocol.gd::FIELD_INTENT/FIELD_ACK/FIELD_SETTLEMENT*`，CI 契约镜像同步（63/63 通过）。

**实测结果（[本机实测]，exit 0）**：
- 合法 `recover e_near` → `ok:true`，广播 `recovered` 事件；`e_s02` 同样成功。
- 非法原因码由真实分支返回：`cooldown`（冷却内二次回收）、`rateLimited`（重复 seq / 同 tick 第二条）、
  `outOfRange`（越距 e_far / 不可见 e_hidden / 不存在 e_missing / 越区 extract）、`notOwner`（e_owned 归 s_02）、
  `invalidState`（结算后 phase=settled 再发意图）。
- 不可见物品（e_hidden）与不存在物品（e_missing）返回**同一** `outOfRange`：无存在性 oracle。
- `extract z1` → 生成 `extractionId=x_s_02_<tick>_1`，`SettlementSummary total=10`；重放同一 intent id/seq
  返回缓存 ack（同 extractionId，客户端 `count=2`，服务端 `INTENT_REPLAY`），未二次结算。
- sqlite：`settlement_ledger` 唯一约束 `(session_id, extraction_id)`；直接以同一幂等键重放 `settle.py`
  → `duplicate=true, rows=1`；ledger 计数 1 条（session=s_02, total=10）。WAL + `BEGIN IMMEDIATE` 事务。
- 回归：anomaly PoC、prediction/net PoC、schema 63/63 全部 PASS。

**Godot 4.8 / 环境实测事实**：
- `OS.execute("python", PackedStringArray([...]), output, true)` 在 headless 可用；成功时 `output.size()==1`，
  `output[0]` 为完整 stdout（stderr 非空时可能追加在数组后续元素，本实现拼接全部元素后解析）。
- `OS.execute` 无 stdin 参数：服务端把请求写入 `<db>.req.json`，以 `--json-file` 传给 Python（避开 Windows
  命令行引号/中文转义问题）。
- 同步调用子进程每次约几十毫秒，会阻塞 tick；仅 PoC 可接受，正式实现应移到线程或常驻 loopback 服务（TODO）。

**环境/配置（新增，仅 docs 记录）**：
- 依赖 `python` 在 PATH（本机 Python 3.13.14）。
- 服务端参数：`-- --db=<sqlite 路径>`（默认 `%TEMP%/arb_intent_poc/settle.sqlite3`）、
  `--settle-script=<py 路径>`（默认 `res://tools/persistence/settle.py` 的全局路径）。
- 测试脚本每次运行使用唯一 DB 文件名（`settle_<pid>.sqlite3`），避免 Windows TMPDIR 反斜杠路径下 `rm` 清理失败。

**未验证 / 未实现**：transfer / toggleLight / gesture 意图、重连令牌与宽限期、正式服务器把 sidecar 调用移出
tick、多进程并发写同一 sqlite 的锁竞争压测、公开部署的认证/加密（K8）。

---

## 8. L1 剪影合作机制实测记录（T5-S1-SILHOUETTE，2026-12-19）

**文件**：`game/server/silhouette.gd`（服务端权威状态：姿态、手势、冷却、seq 去重、伪造字段拒绝）、
`game/server/silhouette_server.gd`（ENet 8940，tick 上限 200，逐客户端 payload）、
`game/client/silhouette_client.gd`（同一脚本启两份，由服务端 WELCOME 分配 s_01=演员 / s_02=观察者后各走一套断言）、
`tests/integration/run_silhouette_poc.sh`。
协议：`protocol.gd::FIELD_INTENT` 增加 `gesture`（§7 遗留的 gesture 意图在本 PoC 落地），新增
`POSE_IDS=["pose_stand","pose_down","pose_trapped"]`、`GESTURE_IDS=[gesture_stop/follow/danger/ok/rescue/look]`；
CI 契约镜像同步，`schema_validate.py` **65/65 通过**。

**权威边界（不变量）**：
- 姿态只由服务端 `set_pose` 写入（PoC 用 tick 30-44 s_01=down、45-59 trapped、其余 stand 的时间线驱动，客户端无入口）。
- `silhouetteId` 只由 `silhouette_for()` 按权威状态生成：有手势返回手势键，否则 `pose_<姿态>`；倒地/被困时清空手势（姿态优先）。
- `identityMark`（1..4）独立于姿态/手势，全程恒定。
- `compute_band` 参数：站位 (-60,0)/(60,0) 相距 120，`farRadius=60`，`aimRange=160`/`aimConeDeg=60`，手电关闭 → 双方互为 band=1（stub）。

**实测结果（[本机实测]，exit 0；连续 3 次独立运行均 PASS）**：
- 观察者 client_b（7 条断言全 PASS）：s_01 的 stub 每帧恰好 7 字段（`id/x/y/silhouetteId/facingBand/identityMark/band`，加信封 `t/tick` 共 9 键，**199 个样本**）且 `band==1`，无任何 L2 字段；`identityMark` 恒为 1；`facingBand` ∈ 0..7；姿态时间线 stand→down→trapped→stand；六类手势逐一出现；伪造的 `pose_down`（id=461）从未写入 stub；down/trapped 相位被拒的 `gesture_rescue/follow` 未泄露到 stub。
- 演员 client_a（18 条 ack 断言 + 1 条汇总断言全 PASS）：
  - down 相位发 `gesture_rescue`(id 301) → `invalidState`；trapped 相位发 `gesture_rescue`(id 302) → `invalidState`；
  - 六类合法手势 id 400..405 → 全部 `ok:true`（服务端 `accepted=6`），每次紧跟一条 id 450..455 `gesture_stop` → `cooldown`；
  - 非法手势键 `gesture_dance`(id 460) → `invalidState`；
  - 伪造字段（intent 自带 `silhouetteId:"pose_down"`，id 461）→ `invalidState`，服务端 `forged=true`、`forged_rejected=1`；
  - 重复 seq 的刷屏重放（id 470 seq 32 落 `invalidState` 后 id 471 复用 seq 32）→ `rateLimited`。
- 服务端 DONE 行：`tick=200 accepted=6 forged_rejected=1 silhouette_s01=pose_stand silhouette_s02=pose_stand`。
- 回归（全量运行时）：intent/settle（含 sqlite 幂等 rows=1）、anomaly、prediction/net、schema 65/65 全部 PASS。

**Godot 4.8 / 环境实测事实**：
- 两个客户端可在同一 headless 进程外的独立进程连同一 ENet 服务端；按 session 区分角色，避免两份脚本漂移导致断言口径不一致。
- 同 tick 发两条 intent 不保证被服务器分到同一 tick（ENet 分包/调度），「每 tick 限 1 条」的测试不可依赖此；跨 tick 确定性用**重复 seq** 触发 `rateLimited`（首轮曾用新 seq + 非法手势，偶发落到下一 tick 返回 `invalidState`，已改为重复 seq 消除竞态）。
- 每 tick 的 intent 计数在 `begin_tick` 清空；`seen_seqs` 是会话级累积（PoC 未做窗口回收，正式实现需按 tick 窗口裁剪，TODO）。

**与设计文档的差异 / 待复核**：
- `GESTURE_HOLD_TICKS=8`（约 0.27s @30Hz）、`GESTURE_COOLDOWN_TICKS=10`（约 0.33s）为 PoC 占位值，GDD §3.8 未钉具体数值，需设计确认手感。
- 伪造字段返回 `invalidState`（归入已有 5 原因码，未新增 `forged` 码）；若遥测需要区分，建议独立计数 `forged_rejected`（已实现）而非扩原因码。
- stub 的 7 字段与 `docs/protocol.md` §3.3 L1 字段表一致；本 PoC 只断言「观察者看 s_01」的 band=1 路径，未验证「L1 观察者看 L0 实体」「L2 观察者看 L1 实体」等混合降级组合（band 计算本身由 visibility PoC §4 覆盖，但未被剪影 PoC 重新断言）。

**未验证 / 未实现**：真实二值化剪影的**美术可辨识度**（本 PoC 只验证字段与状态机，不渲染像素；需美术截图评审）、L1 观察 L0 降级组合、`identityMark` 1..4 的分配策略（当前 = 会话序号）、手势持续窗的客户端表现层插值、重连后姿态恢复、多演员（>2）下的 stub 带宽实测。

**复现命令**：
```
bash tests/integration/run_silhouette_poc.sh            # 含回归，PASS→exit 0
SKIP_REGRESSION=1 bash tests/integration/run_silhouette_poc.sh   # 仅剪影
```
