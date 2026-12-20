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

---

## 9. Sprint2 共享模拟层（T6-S2-SIM）实测记录（2026-12-19）

**口径**：`docs/gdd/graybox-mvp-spec.md`（§2–§6、§9.2 常量总表；主理人拍板 P1–P6 全部按规范执行）。
**新增/重写文件**：
- `game/shared/balance.gd`（规范 §9.2 全量常量表，`class_name ArbBalance`）
- `game/shared/mapgen.gd`（重写：6 类房型/三档尺寸/2 格宽 2–4 格长走廊/分支树·链·环拓扑/出口 ≥3 跳/archive 掩体/5 件异常与投放约束/fakeAnchor/房间灯/撤离区 128u/4 出生点/enemy_spawn/origin_room）
- `game/shared/env_anomalies.gd`（重写：连锁停电 12s/跳逐房间·不恢复·10s 应急灯 128u/0.6·powerOff+0.7 跳闸声；回声潮 N≥0.3 信号 ×20、衰减 1/s、上限 120、阈值 100、30s 放大 ×2/失真 +0.5/±2 档 + 2 条延迟重播 +0.25s/+0.75s 偏 64u kind=tide、`tide_replay` 豁免、60s 冷却）
- `game/shared/enemy_ai.gd`（重写：听伥 idle→patrol/investigate/chase/search、移速 45/80/105/60、听觉 `R=(96+192I)×M` 含 F/L、视距 288u、近身 48u、刺激基础分表 + `score=base/(1+dist/128)`、假光 0.90 可反超 player_seen 0.70、攻击 2.5s/40u、alertBand 三档）
- `game/shared/mission_flow.gd`（重写：prepare 10s→active；t=300s 开窗、t=540s 关窗；`m_recover2:<targetCategory>`；progress=在线携带件数上限 2；登载协议=全员在撤离区含倒地者 + ≥1 站立；同 tick 全员撤离；关窗未撤离/团灭失败）
- `game/shared/raid_sim.gd`（重写：phase 状态机 + 固定阶段顺序；手电 flags bit0/0.4/s/4 档 240·192·132·0；负重公式 `v=120×(1−0.35×clamp(W_eff,0,10)/10)×1.2持浮石`；3 槽/10kg；倒地掉落/不可动/6s 冷却外不再攻击；2m 持续 3s 救援 +4s 无敌 + rescue 声；告警/可见性 band_for/payload_for；P6 假光源对外 kind=fluorescent）
- `game/shared/anomaly/definitions/echo_canister.gd`（latch 单槽 recorded_latest，×0.4、distortion 0.6、共享冷却 30s 组）
- `game/shared/anomaly/definitions/mirror_moss.gd`（0.5s 蓄能/2s 余辉/6s 冷却/fakeAnchor≤64u/假光 160u·0.6 全向/只被真实光触发/携带强制灭）
- `game/shared/anomaly/definitions/negative_mass_stone.gd`（共振 0.30 起、每 5s +0.10、封顶 0.80、放下/换手清零）
- `game/shared/anomaly/anomaly_engine.gd`（向后兼容：`set_host()` 宿主钩子 + ctx["host"]；日志增加 distortion / tide_replay / dir_offset 字段；现有 28 条行为不变）
- `game/shared/protocol.gd`（**PROTOCOL_VERSION 1→2**：P1 `INTENT_KINDS += drop`；P2 `NOISE_KINDS = step/replay/burst/resonance/trip/tide/impact/rescue`；P3 `FIELD_SETTLEMENT += unlocks`；P6 `LIGHT_KINDS = flashlight/fluorescent/emergency`）
- `tools/ci/schema_validate.py`（镜像 CANONICAL 同步：版本 2、SETTLEMENT+unlocks、INTENT_KINDS/NOISE_KINDS/LIGHT_KINDS；69 项）
- `tools/persistence/settle.py`（可选 `unlocks` 字符串数组校验；summary 原样存储/返回，旧 summary 缺省兼容）
- `game/server/silhouette.gd` / `game/client/silhouette_client.gd`（规范 §9.2：`GESTURE_HOLD_TICKS=24`、`GESTURE_COOLDOWN_TICKS=15`、`seen_seqs` 300 条滑窗；客户端等待 +12→+16 tick）
- `tests/integration/anomaly_poc.gd`（回声罐 latch 口径适配 + 注册表 4 定义；31 条，较原 28 条增加）
- `tests/integration/raid_sim_poc.gd` + `tests/integration/run_raid_sim_poc.sh`（新增，127 条断言）

**本机实测（headless，Godot 4.8.stable.official.6b1d9928d）**：
- 语法门：`--editor --quit` 注册 class_name 后逐脚本 `--check-only` 全部 exit 0（balance/mapgen/raid_sim/env_anomalies/enemy_ai/mission_flow/anomaly_engine/mirror_moss/negative_mass_stone/protocol/world_state/step/silhouette/silhouette_client/raid_sim_poc）。
- `bash tests/integration/run_raid_sim_poc.sh`（SKIP_REGRESSION=1 首轮与全量均实测）：
  `[RAIDSIM] SUMMARY passed=127 failed=0` / `[RAIDSIM] RESULT PASS`；runner `RESULT PASS`。
  关键实测值摘录：地图 seed=20261220 → 7 房 6 类（entry/hall/lab/storage/exit）、走廊 7 条 2 格宽、targetCategory=echo_canister 5 件异常、栅格 BFS 全可达；手电 1s 耗电 0.40，高/中/低档射程 240/192/132；带回声罐 speedMult 0.86（单 tick 位移 3.440=120×0.86×dt）；浮石 1.20（位移 4.800）；静置浮石 64u 内 6kg→0.895；第 4 件 recover invalidState；浮石共振序列 0.30/0.40/0.50/0.60/0.70/0.80、间隔 5s、放下重拿回 0.30；镜苔暗处不亮→照 15→16 tick 蓄能点亮（fakeAnchor 位置精确、160u/0.6、payload 映射 fluorescent）、余辉 2s、冷却 6s、携带强制灭；假光把 chase 反超为 investigate（goal 距 anchor 0.00）；回声罐 latch 回放 intensity 0.40/distortion 0.6、仅 7 字段、诱敌 investigate（dist 0.00）；噤声偶 step 0.25→0.025、voice drop（无公开事件）、爆音 1.0 在 69.0s 释放并诱敌；停电 origin 同 tick 断电、1 跳房 Δt=11.97s、应急灯 Δt=10.03s（128u/0.6）、额外 20s 不恢复；band 灯亮 L1(1)→断电 L0(0)→应急灯 L1(1)；L0 不进 payload、L1 仅 7 字段、L2 stub+L2 字段；任务 progress 1→2→1、t=300s 开窗 countdown≈239.97、登载协议全员同 tick 撤离（2 人 extractionIds）、带出 2 件含 target → mission_complete=true、t=540s 未撤离 windowExpired、全队倒地 teamWiped；听伥 investigate→chase 2 击倒地（攻击间隔 Δt=2.50s，healthBand 2→1→0，impact 0.6 + threatConfirmed），倒地掉落/pose_down/carrying=[]，64u 持续 3s 救起（Δt=2.97s，invuln≈4s，rescue noise 0.3），离开 64u 不救起；回声潮 11×voice(0.5)→N=110 触发，放大 1.0/distortion 0.5，重播 tick 差 [8,23]（+0.25s/+0.75s）强度 1.0 失真 0.5 偏移 64u，潮 30.0s 结束 N=0 冷却 60.0，冷却内不触发、结束后可再触发。
- `python tools/ci/schema_validate.py --project-root .` → `69/69 项通过，失败 0 项`。
- 回归（逐项实跑，全部 PASS）：
  - `bash tests/integration/run_anomaly_poc.sh` → `SUMMARY passed=31 failed=0`，schema 69/69。
  - `bash tests/integration/run_prediction_poc.sh` → 确定性/和解/插值 PASS，schema 69/69。
  - `bash tests/integration/run_net_poc.sh` → 三端 tick=45 快照一致 PASS。
  - `bash tests/integration/run_visibility_poc.sh`（默认 fallback）→ 客户端 RESULT PASS。
  - `SKIP_REGRESSION=1 bash tests/integration/run_silhouette_poc.sh` → client_a/client_b RESULT PASS（新 24/15 手势常量下六手势逐一可见、冷却拒绝、七字段 200 样本）。
  - `bash tests/integration/run_intent_settle_poc.sh`（含 anomaly/prediction/schema 回归）→ RESULT PASS。
- `bash tests/integration/run_raid_sim_poc.sh`（全量回归模式）见交接记录，预期同一组 PASS。

**与规范对齐状态**：§10.5 表中旧占位（手电 5.0/s、槽 6、进度开窗/45s 窗口/各自撤离、停电 1.5s/25s 恢复、潮阈值 2.0、AI 55/75/100/60、听觉×640、无 idle/激活延迟 等）已全部替换为规范值；`supply` 普通物资已删除；规范已有值之外**无残留占位**。
**已知简化 / 待下一轮**：
- ring 拓扑余边：布局后仅补几何可行（同轴对齐 2–4 格）的 1 条余边，不可行回落连通树（仍满足连通与出口 ≥3 跳）。
- 回声潮放大/重播只作用于进入 SignalBus 前的显式噪声（sim/env）；异常引擎 on_tick 内部产出的 noise 在潮期间未二次放大（记为 TODO，见 raid_sim.gd）。
- 结算 `SettlementSummary`（含 unlocks 与 sqlite 幂等落账）、断线宽限/重连全量快照、`intents.gd` 的 drop/槽重校验/登载协议与 `silhouette` 层正式接入不在本轮共享层范围，下一轮 S2-RACE/HARDEN 处理。
- 镜苔假光源的对外 id 目前映射为 `light_<instId>`（P6 仅规范了 kind 映射；id 若需彻底匿名化由主理人拍板）。
- 假光源/回声罐方向失真等仅做逻辑与事件字段断言，未做真实渲染/听感验证（headless 无显示）。

---

## 10. Sprint2 正式房间服务端 / 可玩客户端 / 灰盒 e2e（T6-S2-RACE）实测记录（2026-12-19）

**口径**：`docs/gdd/graybox-mvp-spec.md` §9.2 + 主理人 T6-S2-RACE 派单（A 正式服务端 / B 可玩窗口客户端 / C headless bot e2e + 断线重连 / D 窗口冒烟 / E 回归）。
**新增文件**：
- `game/server/raid_room_server.gd`（`extends SceneTree`；`-s` 直接跑；旧 `intent_server.gd`/`raid_server.gd`/`silhouette_server.gd` 等 PoC 不动）：
  ENet ≤4 人 → `hello`(protocolVersion=2/nickname/可选 rejoinToken) → `welcome`{sessionId,identityMark,protocolVersion,tickRate,roomSeed,spawnX,spawnY,rejoinToken,rejoined,phase,batteryInit} → `roomStatic`（**仅几何**：t/protocolVersion/roomSeed/units/origin/cellSize/walls/blocksSight/silhouetteRegistryVersion/tickRate/rooms/colliders/extraction/size 共 14 字段）→ 每 tick（`_physics_process`，30Hz，实测 delta 0.03333）消费每玩家 1 条 input（seq 严格递增去重、越界 clamp 并 AUDIT 日志、FIFO 缓冲 64 满丢最旧；无输入时保持上次 flags/aim 并清零 move）→ `sim.step` → 剪影权威（healthBand≤0 → pose_down，手势键优先叠加到 `players[*].silhouetteId`）→ 意图队列（每 tick 1 条/会话、seq 去重、单会话同时在途仅 1 条由 ack 往返自然限速）→ 逐客户端 `sim.payload_for(sid)` + 信封 `t=state,tick,phase,ackSeq` 用 `send_bytes` RELIABLE JSON 定向下发。
  意图：`recover`/`drop`/`speak`/`extract`/`gesture`（`gesture` 走 `game/server/silhouette.gd::process_gesture`；伪造 `silhouetteId/pose/sessionId` → invalidState）；原因码 `outOfRange/cooldown/notOwner/invalidState/rateLimited`；**同 session 同 intent id 重放**命中 `processed_acks` 缓存回同一 ack（日志 `INTENT_REPLAY`，不二次结算）。
  撤离结算：`extract` 成功 → `extracted` 广播（每人含各自 `extractionId=x_<sid>_<tick>_1`）→ 逐人 `SettlementSummary`（`recovered[{itemId,value}]` 取 `sim.item_meta.economic`、`mission_complete` 时 +`MISSION_BONUS=20`、`penalties=[]`、`unlocks`：本人带出 ≥2 件 → `["battery_pack"]` 否则 `[]`）→ `OS.execute python tools/persistence/settle.py --db --json-file`（幂等）→ `settled` 定向。失败结局（windowExpired/teamWiped）给在线玩家/宽限停放者发 `settled`（total=0、`penalties=[{reason:"lost_cargo",value}]`、unlocks=[]）。
  断线宽限（`--rejoin-grace`，默认 30s）：断线 → `sim.export_player` 停放（实体摘出在线世界、携带物仍 carriedBy=原 session、identityMark 占用）+ `REJOIN_GRACE_OPEN` 广播 notice；宽限内 `hello` 带 token → `sim.import_player` → `REJOIN_OK`，welcome `rejoined=true` 同 sessionId/mark/位置/携带，随后 `roomStatic` → 当前 band 全量 state；过期 `_expire_grace` → `sim.discard_parked_player`（携带物落原地、释放 mark）+ `REJOIN_EXPIRED`。
  **sessionId 改为单调不复用**（`s_01, s_02, …`；并发上限 4 = 在线+宽限停放），用于证明宽限过期后回来的是新会话。
  CLI：`--port= --seed= --tick-limit= --window-open= --window-close= --rejoin-grace= --force-blackout= --battery-init= --db= --settle-script= --enemy-count=`；任何覆盖默认值的项日志打 `TEST_OVERRIDE`。
- `game/client/game_client.tscn` + `game_client.gd`（**project.godot `run/main_scene` 已改为它**；`[display] viewport 960×540`）：窗口 gl_compatibility 客户端。程序化加入 `ArbGrayboxDraw`（layer 0）→ `lighting_layer.tscn` 实例（ArbLightingLayer, layer 10）→ `Camera2D` → HUD CanvasLayer layer 20；`roomStatic` → `lighting.configure({rooms,walls,colliders,size,wall_thickness:16,blocksSight:true})`（厚度 16 与 mapgen colliders 同源，occluder 与灰盒墙零偏差）；每 state `lighting.set_lights(lights 数组, 弧度)`、组 `view_model` → `graybox.set_view_model`；每帧 `lighting.set_view(camera.position, 视口/zoom)`、相机 `lerp` 跟随本地玩家。输入 30Hz（WASD/方向 + 鼠标瞄准 + F 手电 flags bit0、E 最近可见物品 recover、Q drop、1–6 六手势、T speak、撤离区+开窗自动 extract 周期 0.5s）；HUD 见 `game_hud.gd`；`settled` → 结算面板，Enter/Esc 退出。CLI：`--host= --port= --nickname= [--shot-path= --shot-after= --quit-after=] [--auto-walk=1]`。
  **移动表现**：本地玩家 = 权威 state 自身位置（30Hz 直接跟随 + 相机平滑）；远端 = `remote_interpolator.gd` 100ms 插值。**`prediction.gd` 未接入**（原因：其 `on_authority` 重建的 base world 由 `WorldState.make_world` 生成不含 colliders，贴墙滑行时预测与权威无法收敛；需先在 prediction.gd 增加 colliders 注入接口）→ TODO(S3)。
- `game/client/game_hud.gd`（HUD Control，纯呈现）：相位/任务(target/progress/开窗/倒计时)、自身电量（本地推：welcome.batteryInit=100 或 150，开手电 0.4/s，4 档 高≥50/中≥20/低/空）、携带/槽(3)/重量(10kg)、队友（band2 才细节；band1 只「?」+ identityMark 形状徽记；倒地提示）、噪声字幕（directionBand 0..7→右/右下/下/左下/左/左上/上/右上 + kind 中文 + 失真「~…（失真）」；无身份）、结算面板（total/recovered/任务奖励/unlocks 名称、损失项）。字体用 `SystemFont`（Microsoft YaHei/SimHei/Noto CJK…），实测中文渲染正常。
- `game/client/bot_nav.gd`（只吃 roomStatic size/colliders 的 16u 栅格 + 外扩 11 阻挡 + 8 邻域 BFS + 视线拉直）与 `game/client/game_bot.gd`（headless 真实 ENet bot：`--mode=raid` 角色 A 只取 target 类别、B 只取非目标类别（互不争抢），扫描每房 4 个象限点（自转瞄准）→ 发现即 fetch → 近距 recover；`--mode=reconnect` 重连演练；产出 JSON 报告供断言）。
- `tests/integration/run_graybox_e2e.sh` + `graybox_e2e_check.py`（99 条）、`tests/integration/run_reconnect_poc.sh` + `graybox_reconnect_check.py`（17 条）、`tests/integration/run_graybox_client_smoke.sh`（窗口截图，PNG 落 `tests/graybox_poc/out/client_shot.png`）。
- 改动：`game/shared/protocol.gd`（`FIELD_ROOM_STATIC` += rooms/colliders/extraction/size；`INTENT_KINDS += "speak"`；`PROTOCOL_VERSION` 仍 2）、`tools/ci/schema_validate.py` 镜像同步（69 项）、`game/shared/mission_flow.gd`（opts 覆盖 `window_open_s/window_close_s`）、`game/shared/raid_sim.gd`（opts `enemy_count/battery_init/window_*` 透传；`export_player/import_player/discard_parked_player` 停放接口；玩家 `speedMult`）、`project.godot`（main_scene + 960×540）、`game/client/game_bot.gd` 等新脚本 `.uid`（`--editor --quit` 生成；另生成 `tests/integration/raid_sim_poc.gd.uid`）。

**本机实测（headless + 窗口，Godot 4.8.stable.official.6b1d9928d）**：
- 语法门：`--check-only` 逐脚本 exit 0（raid_room_server / bot_nav / game_bot / game_client / game_hud）。
- `bash tests/integration/run_graybox_e2e.sh` → `[CHECK] SUMMARY pass=99 fail=0` / `[RUNNER] RESULT PASS`（整轮约 2 分 31 秒，extract 在 tick 4090≈136s，`DONE tick=4420 reason=settled_hold`）。
  实测摘录：`JOIN s_01 mark=1 spawn=(208,144)` / `s_02 mark=2 spawn=(304,144)`（dist 96）；`roomStatic` 14 键、8 房、colliders 65、walls 89；物品 band1 键恰 7 stub（如 `item_echo_canister` firstBand=1 → band2 surface=`brass_canister`）、`band0Count=0`、`stub7Violations=0`、`noiseFieldViolations=0`；lightKinds=[emergency,flashlight,fluorescent]；noiseKinds=[burst,replay,step,trip]（+B 的 speak 产生 `voice`，见缺口）；A recover `item_echo_canister`(tick1203)+`item_echo_canister_2`(tick3169)，B `item_mirror_moss`（tick2242，drop→recover 后 2718）；服务端日志：`extract ok=false reason=invalidState`（窗口未开，tick302，A/B 各 1）、`extract ok=false invalidState`（B 单人在区 tick2719）、`GESTURE ok=false invalidState`（伪造 silhouetteId）+ `GESTURE ok=true gesture_ok`、`speak ok=true`、`recover outOfRange`×3（越距负例）；`EXTRACT s_01 id=106 extractionId=x_s_01_4090_1 missionComplete=true`；`SETTLE s_01 total=40.0 unlocks=["battery_pack"] rows=1.0`、`SETTLE s_02 total=24.0 unlocks=[] rows=2.0`（A=echo 10+10+奖励20；B=moss 4+奖励20）；`INTENT_REPLAY s_01 id=106 ok=true extractionId=x_s_01_4090_1`；sqlite `count` rows=2，keys `[(s_01,x_s_01_4090_1,40),(s_02,x_s_02_4090_1,24)]`，同摘要重放 `duplicate=true rows_after=2`。
- `bash tests/integration/run_reconnect_poc.sh` → `[CHECK] SUMMARY pass=17 fail=0` / `[RUNNER] RESULT PASS`（约 35 秒）：断线 0.8s 后重连 → welcome `rejoined=true` 同 `s_01`/mark=1、消息序 `[welcome, roomStatic, state, state]`、第一 state 携带 `["item_echo_canister"]`；再断线 3.0s（> grace 2s）后重连 → `rejoined=false`、新 `s_02`、携带空、`REJOIN_EXPIRED`。
- `bash tests/integration/run_graybox_client_smoke.sh` → `[RUNNER] RESULT PASS`：窗口客户端 exit 0，`SHOT path=…/tests/graybox_poc/out/client_shot.png rc=0 size=960x540 mean=0.0787 nonblack=1.0000 bytes=51505 phase=active tick=310 torch=true`；PNG 头魔数校验通过（已目视确认：HUD 中文/光照层径向灯光+手电锥/遮挡/灰盒玩家均在）。`--auto-walk=1` 走位 + 手电（电量 97/100 高 档）。
- 默认参数 sanity（无 TEST_OVERRIDE：enemy=1、window 300/540）：server READY `windowOpen=300.0 windowClose=540.0` + 1 bot 13s → 388 states、lightKinds 3、noiseKinds=[step]、band0=0、无 SCRIPT ERROR。
- 回归：anomaly(31)/prediction/net/intent_settle/silhouette/visibility/raid_sim(127) 全 `RESULT PASS`；`tests/view_poc/run_view_poc.sh all` → `RESULT PASS (53 PASS / 0 FAIL)`；`schema_validate.py` → `69/69`。

**实测坑 / 引擎注意**：
- 本机 git-bash 启动 `Godot_v4.8-stable_win64_console.exe` 偶发 `No such file or directory`（ENOENT，重试即成功）→ 三个新 runner 均为 服务端/bot 启动加了最多 3 次重试（以日志 `READY`/`BOT] START` 判成功）。
- `OS.execute("python", settle.py …)` 同步阻塞在 tick 内（2 人结算 ≈ 每调用 0.1–0.3s；实测 extract 前后 tick 间隔可见停顿），灰盒可接受；正式版应移后台（TODO）。
- 单帧 `_send_state_to` 里 JSON 序列化逐客户端（≤4 人）开销可忽略；`payload_for` 每客户端做全量 band 计算（可见性线段 O(walls)）实测 4 人规模无压力，未做大房间压力测试。
- e2e 实时预算：seed=7 共 8 房，bot 120u/s 真实寻路（每个扫描房 4 象限点 × 0.52s 自转），A 需扫 5 个房才集齐 2 件 target → 实测撤离在 raid≈136s。故 e2e 用 `--window-close=180 --tick-limit=6000`（并 `--enemy-count=0` 去听伥随机性）；**主理人派单建议的 close=45 / tick-limit≈1800 在真实移速下不够走完**。
- headless 渲染为空图 → 截图只在窗口模式做（`get_viewport().get_texture().get_image()` 窗口下可读，960×540 实测 51KB PNG）。

**协议 / 契约缺口（已上报，待主理人拍板）**：
- `speak` 产生的 voice(0.5) 信号经既有管道成为公开噪声事件，`kind="voice"` **不在 `NOISE_KINDS` 8 类**内（raid_sim_poc 既有断言也以 `kind=="voice"` 观测）。本轮**未改 `NOISE_KINDS`**（协议值集属契约，docs/protocol.md 与 GDD §9.2 均写 8 类）；e2e 对 kind 的断言放行 `voice` 并单独打印。建议：`NOISE_KINDS += "voice"`（protocol.gd/schema/protocol.md/GDD 同步，版本仍可保持 2）。
- `game/server/silhouette.gd`（S1 既有，未改）：`process_gesture` 内 `seen_order[session] = []` 每次无条件清空 → `SEEN_SEQ_WINDOW=300` 裁剪永不触发（`seen_seqs` 随会话增长）。去重功能正确，仅内存窗口失效；未动以免影响 S1 已验收语义，建议 S3 一并修。
- e2e 中 `A/B 各 1 条账本行`：`SettlementSummary` 为**每会话**一条（extractionId 每人一份 `x_<sid>_<tick>_1`），故一次全员撤离落 2 行（派单「行数=1」对应单会话口径）。

**启动命令**：
- 服务端：`godot --headless --path . -s res://game/server/raid_room_server.gd -- --port=8920 --seed=7 [--window-open=300 --window-close=540 --rejoin-grace=30 --tick-limit=0 --enemy-count=1 --db=<sqlite>]`
- 客户端（窗口）：`godot --path . res://game/client/game_client.tscn -- --host=127.0.0.1 --port=8920 --nickname=me`
- bot：`godot --headless --path . -s res://game/client/game_bot.gd -- --port=8920 --role=A --nickname=botA --report=<json>`

---

## 11. Sprint2 收尾：harden（T6-S2-HARDEN）实测记录（2026-12-19）

**本轮改动**：
- `game/shared/protocol.gd`：**`NOISE_KINDS` 8→9 类** `["step","replay","burst","resonance","trip","tide","impact","rescue","voice"]`（主理人拍板：`speak` 产生的 voice(0.5) 经既有管道成为公开噪声事件，`kind="voice"` 合法）；`PROTOCOL_VERSION` 仍 2。
- `tools/ci/schema_validate.py`：CANONICAL `NOISE_KINDS` 镜像同步（仍 69 项）。
- `tests/integration/graybox_e2e_check.py`：去掉 voice 特判，`noises[].kind` 断言改为严格 `∈ NOISE_KINDS`（9 类）；`run_graybox_e2e.sh` 头注释同步。
- `game/server/silhouette.gd`：**修 `seen_order` 滑窗 bug** —— `process_gesture` 里原为无条件 `seen_order[session] = []`（每次调用把顺序表清空 → `while order.size() > SEEN_SEQ_WINDOW: pop_front + seen_seqs.erase` 永不触发，`seen_seqs` 随会话增长）。改为 `if not seen_order.has(session): seen_order[session] = []`（仅缺失时初始化），保留 append + 裁剪逻辑。去重/冷却/每 tick 1 条等语义不变。
- `tests/integration/silhouette_window_poc.gd`（新增，纯核心无网络）+ `run_silhouette_poc.sh` 首步接入（`[WINDOW]` 前缀，失败计入 FAILED）。
- `tests/integration/run_all.sh`（新增，一键非窗口回归）。
- `addons/gdUnit4/`（**vendored**：上游 gdUnit4 `master` @ `0cd4eb79228fb36f61200905fa4c02afc8cfee10`，`plugin.cfg version=7.0.0`；只 vendor 运行所需 `bin/ src/ plugin.cfg plugin.gd LICENSE runtest.cmd runtest.sh`，未带 addon 自带 `test/`；275 文件 ≈1.8MB）。`tests/integration/run_gdunit4.sh`（新增，本地一键 CLI 跑 tests/unit）。
- `.github/workflows/ci.yml`：`gdUnit4` 步骤由"缺 addon 即 exit 1"改为实跑（`-a res://tests/unit -c -rd /tmp/gdunit_reports`）；Godot job 增加 `run_raid_sim_poc.sh`（`SKIP_REGRESSION=1`）、`run_graybox_e2e.sh`、`run_reconnect_poc.sh` 三步（`GODOT_BIN` 经 job env 传入；窗口类不跑）；`godot-prerequisite` 告警文案同步。
- `docs/protocol.md`/`docs/DECISIONS.md`（NOISE_KINDS 9 类/roomStatic 扩展）由主理人同步，见其提交。

**本机实测（Godot 4.8.stable.official.6b1d9928d）**：
- 滑窗断言 `run_silhouette_poc.sh`：`[WINDOW] SUMMARY passed=13 failed=0` / `RESULT PASS`（整脚本 `[RUNNER] RESULT PASS`，11s）。
  实测值：seq 1..300 受理后 `seen_seqs=300 / seen_order=300`、首元素=1；第 301 条后仍 300 且 `seen_seqs` 不含 1、首元素=2；305 条后恰保留 6..305（1..5 被逐出）；窗口内重放 seq=305 → rateLimited；被逐出的 seq=1 再到达按新 seq 受理并使 seq=6 出窗；新 session 滑窗独立 0/0；同 tick 第二条 rateLimited。
  **回归对照（把旧实现 `seen_order[session] = []` 临时放回再跑）**：`PASS seq 1..300 全部受理` 后出现 `FAIL 300 条后 seen_seqs=300 且 seen_order=300（实际 300 / 1）`、`FAIL 第 301 条后窗口仍为 300（实际 301 / 1）`、`FAIL 305 条后窗口=300 且恰保留 6..305` 等 → 断言确实能抓住该 bug（随后已恢复修复版）。注：未加索引保护前旧实现还会在 `seen_order[299]` 越界触发 SCRIPT ERROR，已加 size 保护（现旧实现会干净 FAIL）。
  写纯核心测试的坑：`process_gesture` 的「每 tick 1 条」依赖服务端主循环每 tick 调 `begin_tick(tick)` 清 `intents_this_tick`；不调则从第 2 条起全部 rateLimited（poc 已按 tick 调 begin_tick）。
- gdUnit4：`bash tests/integration/run_gdunit4.sh` → `Executed test suites: (3/3)`、`Executed test cases : (16/16)`、`Overall Summary: 16 test cases | 0 errors | 0 failures | 0 flaky | 0 skipped | 0 orphans |`、`rc=0`（test_rng 5、test_step_determinism 3、test_visibility 8）。**tests/unit 三个套件无需任何适配**（原写法 `assert_int(...).is_equal(...)`/`assert_bool(...).is_true()`/`assert_str(...).is_equal(...)` 在 v7.0.0 可用）。`--check-only` 对 `tests/unit/*.gd` 三个文件均 rc=0、0 error（需先 `--editor --quit` 让 `GdUnitTestSuite` 进 class 缓存）。
  版本取 master(v7.0.0) 而非 v6.2.3：上游 README 兼容表 v6.2.x 仅列到 4.7.1，master(v7.0.0) 列 v4.7/4.7.1/4.8.dev7；实测 4.8.stable 全绿。
- `bash tests/integration/run_all.sh`（全量，含 e2e+reconnect）：`[ALL] RESULT PASS (all steps green)`，**总耗时 249s**：
  schema 1s / anomaly 2s / prediction 8s / net 8s / intent_settle 10s / silhouette 11s / visibility 16s / raid_sim 4s / **e2e 152s** / reconnect 37s（`prediction/intent_settle/silhouette/raid_sim` 传 `SKIP_REGRESSION=1` 只跑本体，避免嵌套重复）。
  `--skip-e2e`：**总耗时 97s**，PASS（只跳过 e2e，reconnect 仍跑）。
  e2e 在 run_all 中复跑：`[CHECK] SUMMARY pass=99 fail=0`，其中 `8a.A/B 所有 noise kind ∈ NOISE_KINDS（9 类，含 voice）` PASS。
- 窗口类（不纳入 CI）：vendor gdUnit4 后复跑 `run_graybox_client_smoke.sh` → `[RUNNER] RESULT PASS`（`SHOT rc=0 size=960x540 mean=0.0785 nonblack=1.0000 bytes=51617 phase=active tick=316 torch=true`，客户端 exit 0）；`run_view_poc.sh check` → `RESULT OK (check)`（headless 仅语法门 3 脚本 rc=0/0 error，渲染断言 `UNVERIFIED_HEADLESS`，沿用 §10 窗口 diag 53/53 结论）；`run_view_poc.sh all`（窗口 diag）本轮未复跑。
- CI 变更未在 GitHub runner 上实跑（本地只做了 YAML 结构查看 + 各命令在本机等价执行）；`addons/gdUnit4` vendor 后 `--editor --quit` 正常（class 缓存新增 205 条 gdUnit4 类）。

**本机环境注记**：git-bash 直接 exec `Godot_v4.8-stable_win64_console.exe` 偶发（可连续多次）`No such file or directory`(rc=127)，而同一时刻 `cmd //c "<exe> --version"` 或一个 `exec "<exe>" "$@"` 的 bash shim 可成功；本轮回归用 `GODOT_BIN=<shim>` 跑（脚本均 `${GODOT_BIN:-…}` 可覆盖），三个 e2e/smoke runner 另有内置 3 次启动重试。CI（Linux）无此问题。

## §12 Sprint3 实测记录（2026-12-19）

- **K11 导出模板**：官方 `Godot_v4.8-stable_export_templates.tpz`（1,351,038,273 B，36 条目，`templates/version.txt`=`4.8.stable`）解压后复制到 `%APPDATA%/Godot/export_templates/4.8.stable/`（2.0GB）即可被编辑器识别；模板含 `windows_{debug,release}_{x86_64,x86_32,arm64}.exe`、`web_debug.zip`/`web_release.zip`/`web_nothreads_*.zip`/`web_dlink_*.zip` 等。
- **K12 headless 导出**：`godot --headless --path . --export-release "<preset>" <输出路径>` 可用（Windows 输出单文件 exe，`embed_pck=true`；Web 输出 html/js/wasm/pck 五件套）。`export_presets.cfg` 的 `exclude_filter` 生效（测试/文档/工具/addons 未进 pck：Web pck 仅 361KB）。导出日志含 `[ DONE ] savepack`，exit 0。
- **K13 WebSocketMultiplayerPeer**：`create_server(port)` / `create_client("ws://host:port")` 产生的 peer 可直接赋给 `SceneMultiplayer.multiplayer_peer`，`peer_packet`/`send_bytes(…, 1, TRANSFER_MODE_RELIABLE, 0)` 与 ENet 行为一致（4.8 实测：探针收 welcome、bot 跑完 4214 states 完整结算局）。端口号与 ENet 共用同一数值但协议不同，不能混连。
- **K14 SceneMultiplayer（脱离场景树脚本）**：自定义 `SceneMultiplayer.new()` 必须 `set_root_path(NodePath("/root"))` 后 `poll()`，否则 `peer_packet` 触发 "Multiplayer root was not initialized" 错误。测试探针 `tests/integration/unlock_join_probe.gd` 已按此写。
- **K15 预测与物理步长**：`project.godot` `physics_ticks_per_second=30` 已与 `Protocol.TICK_RATE=30` 一致；预测用 3 tick 延迟 + 900 tick 贴墙，diff=0.00000、hard=0；预测与权威位置差上限 = `PLAYER_SPEED×FLOAT_SPEED_MULT×LATENCY×dt`（12.48u），实测 12.05u。
- **未实测**：导出 exe 运行时启动、Web 构建在浏览器内加载并联机、GPU 分项耗时。

## §13 Sprint3 补测（S3-6，2026-12-19）

- **K16 Web 导出格式**：4.8 Web 导出 `Build configuration: Emscripten 6.0.12, single-threaded, no GDExtension support`，默认模板要求 COOP/COEP（`ensureCrossOriginIsolationHeaders:true`）；`index.pck` 随资源增长（嵌 8.3MB 字体后 361KB→7.96MB），`index.wasm` 固定 ≈32MB。
- **K17 Web 平台差异**：Web 导出下 `ENetMultiplayerPeer` 不可用，须用 `WebSocketMultiplayerPeer`；`SystemFont` 取不到系统中文字体（整片方框），必须内嵌 `.otf/.ttf`（`preload` 后 `draw_string` 直接可用，导入生成 `.import`）。`JavaScriptBridge.eval("window.location.hostname", true)` 可读页面主机；`OS.get_cmdline_user_args()` 在 Web 下未验证 URL 传参，客户端默认连页面同主机 8920 端口（https 页面自动 wss）。
- **K18 无头浏览器实测**：Playwright-Core 驱动本机 Chrome（`headless:true` + `--use-angle=swiftshader --enable-unsafe-swiftshader --ignore-gpu-blocklist`）可运行 WebGL2 游戏并截图；`--virtual-time-budget` 截图法会停在 Godot 启动画面（虚拟时钟不等异步加载），须用 CDP 实时等待（≈18s）再截图。
- **K19 导出 exe 参数**：导出后的 Windows exe 需 `-- --port=... --nickname=...`（`--` 后为用户参数）；不带 `--` 时全部落回默认值。

## §14 Sprint4 实测记录（2026-12-19）

- **K20 WorkerThreadPool + OS.execute**：4.8 中用 `WorkerThreadPool.add_task(callable, false, desc)` 在线程内 `OS.execute("python", args, output, true)` + `JSON.parse_string` 可行（不访问节点/场景树）；主线程 `is_task_completed(id)` → `wait_for_task_completion(id)` 收割，每 tick 轮询不阻塞（实测 e2e：EXTRACT tick 4327 → 2 条 SETTLE 落账 → PHASE_SETTLED tick 4361；失败局 SETTLE 行在 PHASE_SETTLED 之前）。闭包捕获的 `Dictionary`（box）可在线程与主线程间安全传回结果；多任务对同一 sqlite 用 `Mutex` 串行化。
- **K21 信号入总线前过滤器**：`anomaly_engine.step(..., emit_filter=Callable)` 对 `on_tick` 产出做入队前变换可行且不改旧调用（默认 null）；RNG 取数顺序保持与旧路径一致时既有 127 条确定性签名不变。
- **K22 进程退出与异步任务**：`SceneTree.quit()` 前若仍有 WorkerThreadPool 任务未完成，自行改为延后 `_finish`（待任务清空后再启动 `SETTLED_HOLD_S=10s` 保持计时）最稳妥；`WorkerThreadPool` 任务无取消接口，sidecar 挂起需在 Python 侧/看门狗处理（遗留）。
- **实测**：`run_all.sh` 15 步 446s 全绿（新增 tide_secondary 2s、settle_async 29s）；gdUnit4 16/16。


## §15 Sprint5 实测记录（2026-12-19）

- **K23 WorkerThreadPool 任务无取消/超时**：4.8 的 `WorkerThreadPool.add_task` 返回的 task id 只能 `is_task_completed` + `wait_for_task_completion`（恰好一次），没有 cancel/kill；`OS.execute` 也无超时参数。线程卡在 `OS.execute("python", …)` 时，主线程只能「不再等它」——看门狗降低为：超时即从 `_settle_jobs` 摘除并合成失败结果走原收尾（ADR-011），task id 记入 `_orphan_settle_tasks`，之后每 tick 用 `is_task_completed` 观察，完成了再 `wait_for_task_completion` 回收（否则任务条目泄漏）。线程仍被挂起的子进程占住并持有 `_sidecar_mutex`——后续结算任务会排队并逐个超时。
- **K24 `--settle-timeout-s=1` + 挂起 12s 的实测**：主循环收尾不等孤儿（`PHASE_SETTLED tick=452` → `DONE tick=751`，孤儿自然结束≈tick 782）；`DONE` 后 `_physics_process` 不再运行，孤儿不会被回收（`SETTLE_TIMEOUT_DONE` 不出现），进程退出时由引擎清理线程。孤儿在 `DONE` 之前自然结束的场景（挂起 4s）能正常看到 `SETTLE_TIMEOUT_DONE task=1 tick=552 timeouts=1`。
- **K25 玩家从 `world["players"]` 移除后输入仍会到达**：撤离结算后 `sim.extract` 会 erase 玩家，但客户端要到收到 `MSG_SETTLED`（4 路结算串行约 1.6–2s 后）才停发 30Hz 输入；旧 `_handle_input` 对无 world 玩家的会话仍 append 输入缓冲且无人消费，超过 `INPUT_BUFFER_MAX=64` 就刷 `AUDIT bufferOverflow`（4 人实测 s_04 ×7）。修法：`settled_sessions.has(sid) or not sim.world["players"].has(sid)` 时只推进 `last_seq` 直接 return。
- **K26 headless 下驱动真实 `game_client.tscn` 可行**：`-s` 脚本（`extends SceneTree`）里 `load("res://game/client/game_client.tscn").instantiate()` 并 `root.add_child()`，客户端 `_ready` 中 `get_multiplayer()` 即为树内 SceneMultiplayer（无需手动 `set_root_path`；`ArbLightingLayer` 等在 dummy 渲染器下不报错）。`Input.parse_input_event(InputEventKey{keycode, physical_keycode, pressed=true})` 经 `Input.flush_buffered_events` 正常送达 `_unhandled_input`（Esc/Enter 实测有效）；`client.notification(1006)`（`NOTIFICATION_WM_CLOSE_REQUEST`）可触发节点 `_notification`。另：`-s` 场景下 root 视口默认 64×64（`get_viewport_rect().size`），非 headless 窗口运行才是 960×540；HUD 假 model 截图需 `root.size = Vector2i(960, 540)`。
- **K27 机器人航点振荡**：`bot_nav` 返回的是 16u 格心连线拉直后的航点；`_goto` 以「距航点 < 16u 才推进」时，机器人在航点外绕圈（位移 >1.5u/0.5s 不触发旧「静止」卡住判定）会无限循环（4 人首轮 A1 绕 r5 一个扫描角 220s）。修正：推进阈值 18u + 「下一航点近 4u 以上即推进」+ 3s 无进展（距目标未拉近 6u）强制换路侧移；任务级再加取件 9s / 扫描点 7s 放弃。修正后 4 人局 164s 内全员到撤离区。


- **实测**：`run_all.sh` 18 步 **730s 全绿**（新增 settle_timeout 57s、exit_guard 32s、fullroom 192s；e2e 155s 中 96 条全 PASS，条数随本局观测物品数浮动）；intent_settle 第 1 次尝试 rc=1 重试后通过（既有本机启动抖动）；gdUnit4 16/16（经 bash shim 启动）；窗口冒烟 `run_graybox_client_smoke.sh` 复跑 PASS（`client_shot.png` 含新引导条，mean=0.0795）。
## §16 Sprint6 实测记录（2026-12-19）

- **K28 多进程共用一本 sqlite（Windows WAL）会偶发 `readonly`/`locked`**：10 个 Godot 进程（5–6 服务端 + bot）同刻起跑、26 路结算 fallback 时，`settle.py` 偶发 `sqlite3.OperationalError: attempt to write a readonly database`（WAL 最后一个连接关闭时删除 `-wal/-shm` 与另一进程新建连接竞争）与 `database is locked`。旧行为下退出码非 0、stdout 空 → `_exec_sidecar_raw` 的 `err_text` 取输出头部为空 → `SETTLE_ERROR detail=`（空）→ 该会话降级 `outcome=lost_cargo`。对策（应用层缓解）：`_connect` 加 `timeout=15.0` + `PRAGMA busy_timeout=15000`；`main()` 整段（连接+建表+分发 op）最多 12 次重试，仅对 `locked/busy/readonly` 三类退避 `min(0.35, 0.05*(attempt+1))` 秒，业务错误不重试；`_exec_sidecar_raw` 对「rc≠0 且 stdout 空」重试 ≤3 次（120/240ms），错误文本改取 stdout 尾部 400 字符（保留 traceback），空则 `sidecar_spawn_failed code=N`。复现/回归：`run_settle_contention_poc.sh`（3 轮 × 26 并发 + 重放 + unlock_grant）8/8 PASS。
- **K29 同机多服务端共用一本账时请求文件必须带 PID**：`<db>.req_<call>.json` 会被两个服务端进程同一调用序号互相覆盖（读到别人的请求或半截 JSON）；改 `<db>.req_<pid>_<call>.json` 后消除。临时请求文件留在 out 顶层，调度器收尾按 `settle.sqlite3.req_*.json` 清理。
- **K30 `OS.execute` 高并发下的瞬时启动失败**：本机同时拉起 10 个 Godot（各自再 `OS.execute("python", …)`）时出现 rc≠0 且输出为空的失败（python 未真正运行、无 stderr），非业务异常；`_exec_sidecar_raw` 重试 3 次后彩排全程 0 次 `SETTLE_ERROR`。判断此类故障的依据：stdout 为空（有 traceback 才是脚本内错误）。
- **K31 同 tick 多人登载时 `extractionId` 逐会话**：实测（P1_r1：`EXTRACT s_701 x_s_701_9301_1`，`s_702` 的行是 `x_s_702_9301_1`）`extractionId` 形如 `x_<sessionId>_<tick>_<seq>`，同 tick 登载各人不同；`EXTRACT` 日志行只打印发起者自己的 xid，但每名受试者机器人报告里的 `settled.extractionId` 与账本本人行一致。断言器不要假设「全员共用发起者 xid」。
- **K32 `-s` 脚本导出生成器**：`tools/playtest/seed_dump.gd`（`extends SceneTree`，`--from/--count/--out`）直接调 `MapGen.generate(seed)` 输出每 seed 的 JSONL 摘要（rooms/anomalyRooms/targetRooms/originRoom/enemyRoom/targetCategory），供 `make_seed_book.py` 搜索种子；注意 `layout` 字段实际为 `layout_type + "+ring_extra_edge"` 后缀（拼串时勿写错后缀名）。Windows 下 Python 找 Godot 用 `%LOCALAPPDATA%/Microsoft/WinGet/Packages/...` 拼路径，别硬编码 `/c/...`。
- **实测**：`run_all.sh` **19 步 696s 全绿**（新增 settle_contention 5s；settle_async 28s / settle_timeout 58s / exit_guard 32s / e2e 155s 96/96 / ws_transport 138s / fullroom 168s 25/25 / reconnect 38s 17/17；unlock_persist ops 12/12）；`run_tenplayer_rehearsal.sh --mode=standard` **32/32 PASS**（三波 323.47/322.73/322.42s，总墙钟 968.6s）。


## §17 Sprint7 实测记录（2026-12-19）

- **K33 异步入房（WorkerThreadPool 读档 + 主线程轮询收割）**：`hello` 内 `WorkerThreadPool.add_task(lambda: box["unlocks"] = _exec_sidecar_raw(args))` 可行（线程不碰场景树）；主线程每 tick `is_task_completed` → 完成才 `wait_for_task_completion`（恰好一次）→ 再 `_alloc_session_id()`/`sim.add_player()`/应用解锁/发 welcome。实测（`sidecar_slow_proxy.py` 把 vet 的 unlocks 延迟 1s）：`JOIN_DEFER tick=23 → JOIN_RESUME tick=81 waited_ticks=58`，期间另一玩家 late2 的 `JOIN tick=75` 落在窗口内（若阻塞则 ≥81）；晚到的读档结果在 `_finish_reason_pending` 置位后按 `JOIN_CANCELLED` 丢弃（不分配 session）。注意 GDScript 中 `"%g" % x` 不可靠（实测把字面 `%g` 传给 argparse 致 `invalid float`）→ 用 `"%.2f"`。
- **K34 每玩家入房读档的真实成本**：`OS.execute("python", …)` 冷启动 + guard 一层 python ≈ 0.15–0.3s/进程；测试机 guard+代理+settle 三进程解锁调用 waited≈26 tick（≈0.87s），延迟 1s 时为 58–60 tick。均发生在工作线程，tick 与其它玩家不受影响；低配机未标定。
- **K35 Python 侧硬超时守卫模式**：`subprocess.Popen([sys.executable, *child], stdout=PIPE, stderr=PIPE)` + `communicate(timeout=T)`；`TimeoutExpired` 后 `proc.kill()`（Windows=TerminateProcess）返回 JSON `guard_timeout after Ts (sidecar killed)` 并 exit 0；正常/业务失败把 child stdout+stderr 原样写给上层。注意服务端 `OS.execute(..., read_stderr=true)` 把两流合并，守卫若把 child stderr 写到自己的 stderr 会与 stdout JSON 混在一起导致 `_exec_sidecar_raw` 解析失败 → 必须由守卫合并后只写 stdout。实测：挂起 30s / 守卫 1.5s → 探针 SETTLED 墙钟 15525ms（无守卫走 10s 看门狗 ≈23–24s）；`(sidecar killed)` 等括号字面量在 bash `grep -E` 中按 ERE 处理，grep -q(BRE) 里 `0?` 不作量词（用 `grep -Eq`）。
- **K36 guard 默认开启对 S5-1 场景 B 的影响**：守卫阈值=看门狗+2s（`--settle-timeout-s=1` → 3s），挂起 12s 的孤儿在 tick 521–523 被 kill 并 `SETTLE_TIMEOUT_DONE`（原自然结束 ≈782，DONE 后不轮询故旧断言为「无 SETTLE_TIMEOUT_DONE」）；`DONE tick=751` 不变。`--sidecar-guard-timeout-s=0` 可回旧行为。
- **实测**：`run_all.sh` **21 步 750s 全绿**（新增 join_async 10s、sidecar_guard 55s；其余见 §16）；`run_tenplayer_rehearsal.sh --mode=standard` **32/32 PASS**（971.3s，三波 323.98/323.89/323.24s）。

## §18 Sprint8 实测记录（2026-12-19）

- **K37 用「纯 sim 探针」先定位状态机缺陷**：临时 `-s` 探针（`Sim.new(seed, {"enemy_count":1})` + 两玩家站桩输入，逐 tick 打印 enemy.state/goal/距离）发现听伥激活首 tick 后 `state` 每 tick 在 `investigate`/`search` 间切换（`goal=自身坐标 dgoal=0`、`state_history` 单调增长）。根因：investigate 到达（≤48u）转 search 时清空了刺激键记忆，下一 tick search 又把同一盏房间灯（键 `light:light_r2`）当新刺激转回 investigate。修复后探针显示 `investigate→search`（8s，goal 点变化、坐标在动）→`patrol`，随后逐灯/逐噪声正常迁移；`raid_sim_poc` 旧断言（镜苔假光源诱敌 `last_stimulus_kind=="fake_light"`）不受影响。
- **K38 纯 sim 时序可预演联机测试**：先用探针模拟「victim 站桩开手电 / rescuer 直走 30–40u 站定」在目标种子上跑通（听伥放置偏移 −80u），得到确定时间线（首击 active 20.4s、二击 22.9s、救起 26.2s、teamWiped 30.4s），再照此写联机脚本——实际联机结果与 sim 时间线逐事件一致（首击、间隔 2.50s、救起 Δ3.33s、团灭），墙钟 51.5s。
- **K39 机器人 elapsed 与服务器墙钟偏差**：bot 的 `elapsed` 自其进程启动起算（服务端 READY 后 0.5–1.5s），因此听伥首击在 bot 报告里是 `t≈29.7s`（服务器墙钟 ≈30.4s = prepare 10 + 激活 20 + 追击）；断言区间要留出这个启动偏移（25–36s）。
- **K40 `threatConfirmed` 逐受击者专发在测试里要按会话断言**：本场景救援者贴近倒地队友时会被听伥 `contact`（≤48u 不看光，基础分 1.00）转追并受击，故**两个 bot 都会各自收到 threatConfirmed**；正确断言是「每份报告的 id 序列 == 服务端发给该会话的行；两组 id 不相交且并集 == 全部行」，而不是「另一人一条都收不到」。
- **K41 GDScript 4 细节**：`Array.count(value)` 可用于统计消息类型（如 `msg_log.count("threatConfirmed")`）；`snappedf(x, 0.01)` 用于报告取整；`hud` 的 `_draw` 之前用 `draw_colored_polygon(PackedVector2Array([...]))` 画方向三角、`draw_rect(..., filled=true)` 叠边实现渐隐红晕（Node2D/Control `_draw` 里均可用）。
- **实测**：`run_raid_sim_poc` 129/129；`run_enemy_raid_poc.sh` **33/33 PASS**（墙钟 51.5s，连跑 3 次稳定）；`run_all.sh` **22 步 806s 全绿**（新增 enemy_raid 53s）。

## §19 Sprint9 实测记录（2026-12-19）

- **K42 主场景 `_ready` 里切场景必须延后**：把 `run/main_scene` 从对局客户端换成主菜单后，在菜单 `_ready()` 直接 `get_tree().root.add_child(game_client)` 会报 `Parent node is busy setting up children, add_child() failed`（随后 `current_scene = inst` 连带报 `p_scene && p_scene->get_parent() != root`）；改为 `call_deferred("_enter_game", …)` 即正常。自定义「菜单↔对局」切换用 `root.add_child(inst) + current_scene = inst + queue_free(self)` 一套写法，常规启动（`current_scene` 是菜单/对局）与 `-s` 探针手动挂载（`current_scene` 可能为 null 或探针首节点）都适用；返回菜单前把 `get_tree().get_multiplayer().multiplayer_peer = OfflineMultiplayerPeer.new()` 关闭旧 ENet 连接。
- **K43 `get_meta(key, default)` 缺键仍报 ERROR**：Godot 4.8 对 `Object.get_meta("arb_menu_error", null)`（SceneTree 的 meta 同样）在键不存在时向 stderr 打 `ERROR: The object does not have any 'meta' values with the key '…'`（功能返回默认值，但日志脏）。一律先 `has_meta(key)` 再 `get_meta(key)`。
- **K44 headless 驱动 Control 菜单**：`main_client.tscn`（Control 根 + `CenterContainer/PanelContainer/VBox/LineEdit/Button`）在 `--headless` 下可实例化并布局；探针里 `line_edit.text = …`、`button.emit_signal("pressed")` / `call("_on_start")`、`Input.parse_input_event(KeyEvent KEYS)` 均可驱动真实回调；headless 视口是 64×64，**断言只看状态与日志、排版必须窗口截图目检**。`--headless` 不渲染字体但主题 `default_font = preload(NotoSansSC.otf)` 加载正常。
- **K45 窗口截图目检小工具模式**：非 headless 的 `-s` 探针（`godot --path . -s …`，无 `--headless`）内 `await RenderingServer.frame_post_draw; root.get_texture().get_image().save_png(path)` 可截 960×540 菜单/对局；`menu` 与 `client` 可在同一探针里先后实例化（先目检菜单 → `queue_free` → 设 meta 实例化 client 看简报/帮助）。据图修了两处排版：菜单 status 文案过长换行、HUD 任务栏 `echo_canister` 英文 id 超出 344 宽面板（改中文类别名 `TARGET_NAMES`）。另：`timeout 5 godot --path .` 强杀窗口进程时 stderr 会出现 `BUG: Unreferenced static string…` / `RID allocations … leaked`（引擎退出清理噪声，不是脚本错误）。
- **K46 主场景 + 用户参数的分流**：`godot --path . -- --port=… --auto-walk=1 …` 现在先跑主菜单 `_ready`，菜单据「出现 `--host/--port/--nickname/--auto-walk/--shot-path/--quit-after` 或 `--auto-start=1` 或 Web」自动跳过并 `call_deferred` 进 `game_client`（实测 `[MENU] AUTO_START reason=cli_args` → CONNECTED/WELCOME/STATE_FIRST/SHOT/QUIT code=0，导出 exe 同口径）；`--default-host/--default-port/--default-nick/--settings-path` 不在跳过名单，只预填菜单（启动器用，实测 `[MENU] READY host=127.0.0.1 port=8991`）。WSL/git-bash 下启动器需把 Windows 路径传给 Godot（`ROOT` 用 `Path(__file__).resolve()` 得盘符路径，`cwd=ROOT` 的 `Popen` 管道日志用 UTF-8 读）。
- **实测**：`run_menu_boot_poc.sh` **29/29 PASS**；`run_launcher_smoke.sh` **12/12 PASS**；`run_exit_guard_poc.sh` 15/15 不变；窗口冒烟 `run_graybox_client_smoke.sh` PASS（mean=0.0626，截图含简报阶段）；三张 UI 目检截图（menu/briefing/help）；`run_all.sh` **24 步 859s 全绿**（menu_boot 9s、launcher_smoke 37s）。

## §20 Sprint10 实测记录（2026-12-20）

- **K47 容器内控件坐标要等一帧**：`_ready` 里 `add_child` + `custom_minimum_size` 之后立刻 `start_btn.get_global_rect()` 仍是未布局值；在 `_ready` 末尾 `await get_tree().process_frame`（回来先 `if not is_inside_tree(): return`）再取 `get_global_rect()` 即得真实布局——Web/窗口 960×540：`[MENU] LAYOUT view=960x540 start=192,347,200,43`（按钮 200×43，中心 292,368.5）；headless 64×64 时面板溢出：`view=64x64 start=42,298,200,43`。把 `print("[MENU] READY …")` 放在 await **之前**，旧探针（等 READY 再操作）语义不变。`await process_frame` 写在 `_ready`（协程）里即可，无需 `call_deferred`。
- **K48 「自动跳过菜单」与「显式从菜单开始」的参数优先级**：主场景里先扫全部用户参数收集 `auto_reason`，循环后 `if _menu_auto_start: auto_reason = ""` 即可让 `--menu-auto-start=1` 覆盖 `--auto-walk/--quit-after/--shot-path/--host/--port` 的跳过判定，同时这些参数仍原样透传给 `game_client`（它自己再解析）。实测主场景 `--menu-auto-start=1 --default-host=127.0.0.1 --default-port=P --default-nick=自动员 --auto-walk=1 --quit-after=7`：`MENU READY`（无 `AUTO_START reason=`）→ `LAYOUT` → `AUTO_START_MENU via=arg` → `SETTINGS_SAVED` → `MENU START` → `CLIENT START … nick=自动员 … auto_walk=true from_menu=true` → CONNECTED/WELCOME/STATE_FIRST → `QUIT code=0`。
- **K49 Web 构建默认进菜单**：删掉 `if OS.has_feature("web"): auto_reason = "web"` 后，浏览器里 `OS.get_cmdline_user_args()` 为空 → 走菜单；`JavaScriptBridge.eval("window.location.hostname", true)` 返回 `"127.0.0.1"` → 地址预填 `127.0.0.1:8920`；`[MENU] READY host=127.0.0.1 port=8920 nick=回收员 settings=user://arb_settings.cfg`。Web 仍是 `thread_support=false` 单线程导出（无需 COOP/COEP 也能跑，coi_server 只是保险）。重导出后 `index.pck` 8.25MB（含 NotoSansSC 与 main_client）。
- **K50 Playwright-Core 真实鼠标点击 canvas 里的 Godot Button**：从 console 捕获 `[MENU] LAYOUT view=WxH start=x,y,w,h`，再 `page.evaluate(() => document.querySelector('canvas').getBoundingClientRect())` 得 canvas 屏幕矩形（960×540 视口下为 0,0,960,540），换算 `css_x = rect.x + (bx+bw/2)/vw*rect.w`（得 292.0,368.5），`page.mouse.move → wait 120ms → down → wait 90ms → up` 即触发真实 Button `pressed`（Godot 由 canvas 的 pointer 事件收鼠标键，无需先 focus；`html/focus_canvas_on_start=true` 与点击无关）。用 `page.on('console')` 收集行 + 自写 `waitLine(regex, timeout)` 轮询（PLAYWRIGHT 的 `waitForEvent` 只给一次事件），比定长 `waitForTimeout` 稳定：等 `[MENU] READY` 最多 20s → 等 `LAYOUT` 5s → 等 `[CLIENT] STATE_FIRST` 18s。
- **K51 启动器 `--loop` 与管道 stdin**：`printf '\n' | python play_launcher.py --loop …` → 第 1 轮结算后 `input()` 消费换行进入第 2 轮（`START round=2 … seed=86901`，首轮 18453），第 2 轮后再 `input()` 遇 EOF 抛 `EOFError` 被捕获 `return 0`。`input(prompt)` 的提示串写 stdout 不带换行，日志里与下一行粘在一起，计次用 `grep -o '按 Enter 再来一局' | wc -l`。窗口客户端收到 settled **不会**自退（结算页等 Enter/Esc），自动测试靠 `--pass-arg=--quit-after=25` 到点自退（`--window-open 2 --window-close 8`：prepare 10s + 2s 开窗 + 6s 后关窗 ≈ Action 后 8s 结算，`CLIENT SETTLED` 在 t≈18–19s 到，留 6s 余量）；两轮窗口进程端口都复用 8920（首轮服务端已退）。
- **K52 导出 exe 经启动器 `--exe` 走菜单**：`play_launcher.py --exe build/windows/AnomalyRecoveryBureau.exe` 默认拼 `[exe, "--"] + --default-host/--default-port/--default-nick/--settings-path + --pass-arg…`；`export_presets.cfg` 的 `debug/export_console_wrapper=1` 使 GUI exe 重定向 stdout 仍能拿到全部 `[MENU]/[CLIENT]` print（与 S3-6 冒烟一致）。实测 exe 走 `MENU READY → MENU START → CLIENT START from_menu=true → SETTLED → QUIT code=0`；`--players 2` 在同一桌面会话可同时开两个窗口进程（`settings_p1.cfg`/`settings_p2.cfg`，昵称 玩家1/玩家2，服务端 3 条 JOIN 回收员/玩家1/玩家2 + 机器人1）。
- **实测**：`run_menu_boot_poc.sh` **41/41 PASS**（P3 12 条）；`run_launcher_live.sh` **45/45 PASS**（L1 26 / L2 11 / L3 8，约 2 分钟）；`run_export_runtime_smoke.sh` **18/18 PASS**（B 13 条：Chrome 点击 css=292.0,368.5、主菜单截图 55918 B、对局截图 105997 B）；`run_all.sh` **24 步 857s 全绿**（menu_boot 17s）。
- **K53 双击 .bat 的隐藏坑：`where python` 命中旧 Python 2 / 商店占位符**：本机资源管理器会话 PATH（从 `explorer.exe` 环境块确认）里 `where python` 依次是 `E://CADD//autodock4.2.6//python.exe`（AutoDockTools 的 **2.7.11**）、`E://PYMOL//python.exe`（3.10.20）、`WindowsApps\python.exe`（App Execution Alias 占位符，直接运行会弹微软商店）、`E://ananconda//python.exe`。只判 `where python` 是否成功 → 用 2.7 跑启动器 → `SyntaxError: Non-ASCII character … line 2`（exit 1）→ `if errorlevel 1 pause` 停在「请按任意键继续」——`pause` 只认键盘，鼠标点击无效，表现就是「双击后点继续没反应」。可靠选型：逐个执行 `-c "import sys; raise SystemExit(0 if sys.version_info>=(3,8) else 3)"`（2.7 也支持该条件表达式，返回 3）；跳过 `*\WindowsApps\*`；用 `call "%CAND%"` 调用（不加 `call` 直接跑 `.bat` 候选会转移控制并让 `>nul 2>nul` 泄漏吞掉脚本后面所有输出——本轮踩过）；`.bat` 必须**纯 ASCII**（UTF-8 中文注释在 cp936 下会被 cmd 解码吞行：实测报 `'ts' 不是内部或外部命令`、`'%P' …`）；Bash 测试里改了 PATH 后 `timeout` 会命中 `System32\timeout.exe`，要先记下 GNU `timeout` 绝对路径。
- **K54 服务端 `OS.execute("python", …)` 不认启动器的解释器**：服务端结算/读档旁路用裸 `"python"` 从 PATH 找 → 双击环境同样命中 2.7（即使启动器本身用对 Python 3）；且 `settle.py` 打印 `ensure_ascii=False` 的 JSON，Windows 管道默认局部编码（cp936）而 Godot 按 UTF-8 读 → 会 `invalid json from sidecar` 或乱码（之前测试在注入了 `PYTHONUTF8=1` 的 shell 里跑，问题被掩盖）。启动器给子进程统一 `env`：PATH 前置 `Path(sys.executable).resolve().parent` + `PYTHONIOENCODING=utf-8` + `PYTHONUTF8=1`；实测真实 PATH 下 `[SERVER] SETTLE session=s_01 … rows=1.0` 无错。
- **K55 启动器脚本验证要模拟真实 PATH**：从 `explorer.exe` 读环境块（ctypes `NtQueryInformationProcess`+`ReadProcessMemory`：PEB+0x20→ProcessParameters，+0x80 Environment / +0x3F0 EnvironmentSize，UTF-16 双 NUL 分隔）确认 PATH 顺序；测试里用 `PATH="$FAKE:$REAL_DIR:/c/Windows/system32:/c/Windows" cmd //c "play.bat …"` 复现「坏 python 排最前」。自写注意：`.bat` 里 `echo` 中文与 `%VAR%` 含中文在 cp936 下的坑同上；伪 `python.bat` 守卫需 `call` 才返回。
- **实测（S10 修订，ADR-019）**：`run_play_bat_pick.sh` **16/16 PASS**（P1 `play.bat` 11 条：伪 2.7 跳过、真 Python 3、短局 READY/SETTLE/BYE exit=0；P2 `play.sh` 5 条）；真实资源管理器 PATH 下手动复刻：修复前 `python --version` → 2.7.11 + `SyntaxError`，修复后 `[play] python: "E://PYMOL//python.exe"`(3.10.20) → READY → `SETTLE rows=1.0` → `BYE joined=1 exit=0`；`--players 1` 窗口路径到 `[MENU] READY`/`[MENU] LAYOUT view=960x540 start=192,345,200,43`；`run_launcher_smoke.sh` **12/12**；`run_launcher_live.sh` **45/45**；`run_all.sh` **25 步 935s 全绿**（play_bat_pick 64s）。

## §21 Sprint11 实测记录（2026-12-20）——程序化音效层

- **K56 零资产 PCM 合成（`AudioStreamWAV`）**：`AudioStreamWAV.new()` + `format = FORMAT_16_BITS`、`mix_rate = 16000`、`stereo = false`、`data = PackedByteArray`（`resize(n*2)` + `encode_s16(i*2, int(round(clampf(s,-0.9,0.9)*32767.0)))`）即可在 GDScript 里合成并播放；13 cue（总时长≈5.6s）+ 4s 环境循环全部合成实测 **153–160ms**（16000Hz、PackedFloat32Array 缓冲、逐采样三角函数），headless/dummy 驱动与窗口真实音频驱动均不报错。`play()` 后 dummy 驱动下 `AudioStreamPlayer.playing` 也为 true，但自动化应以「池 player 的 `stream` 是否被赋为该 cue 的流」为准更稳。
- **K57 确定性合成 + 循环无缝**：不用全局 `randf()`（会破坏两次实例化逐字节一致）；自实现 LCG（`state = (state*1103515245+12345) & 0x7fffffff`）每 cue 固定起始种子；循环环境噪用 `loop_mode = LOOP_FORWARD; loop_begin = 0; loop_end = 帧数`，嗡嗡声取整数周期（55/110Hz ×4s），首尾 0.25s 交叉淡化（`buf[i]=raw[i]*k+raw[N+i]*(1-k)`）→ 实测接缝跳变≈0.009、`avg_diff≈0.013`。`AudioStreamWAV` 的 `loop_end` 单位是**帧**（非秒）。
- **K58 客户端事件边沿与静音状态**：`_on_state` 读 `mission.extractionOpen/countdown` 做开/关边沿（短窗 `window-open 2/window-close 8` 开窗即 `countdown=6s` → 开窗瞬间同时 `extract_open` + `extract_warn`）；**关窗即失败结算时服务端 state 的 `extractionOpen` 不会再变 false**（`mission.update` 在非 active 提前 return），所以 `extract_close` 仅在「窗口关闭后仍 active」的流程可达；自身 `healthBand` 来自 sim `_entity_view`（自身 BAND_FULL 含该键）可做 downed/revive 边沿，首帧 `-1` 不触发。静音初值须在 `add_child` 前设 `audio.muted`，`_ready` 的 READY 行才会反映 `--mute=1` 且不重复打 `MUTE`；环境循环在 `_start_ambient()` 里 `play()` 后立刻按 `muted` 设 `stream_paused`。
- **K59 客户端 0.5s 重连循环会打断 ENet 握手并占满服务端槽位（S11 回归暴露）**：`game_client._process` 未连接时每 0.5s 调 `_connect()` 重建 `ENetMultiplayerPeer` 并替换 `multiplayer.multiplayer_peer`；被替换的握手在服务端 `create_server(port, MAX_CLIENTS=4)` 上留下半开连接（ENET 超时数秒~十几秒才释放）。启动首帧慢（实测 0.5s+）时第一次握手在 0.5s 内没完成就被打断 → 每次重试再占一个槽 → 4 个很快占满 → 第二窗口客户端 ~19s 连不上（settle 后才连上，回菜单循环到 wall-timeout）。修复：重试前查 `peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTING` 则跳过重建（注意枚举名是 `CONNECTION_CONNECTING`，不是 `CONNECTION_STATUS_CONNECTING`——写错直接 Parse Error）；状态转 DISCONNECTED（ENet 自身超时）后才再 `_connect()`。诊断手法：临时打印每次重试的 `elapsed/Engine.get_frames_per_second()/peer.get_connection_status()` + `git worktree add --detach` 建基线对照（新 worktree 无 `.godot` 缓存，先 `godot --headless --path . --editor --quit` 导入，否则 `ArbRaidSim.begin_tick on Nil`）。
- **实测**：`run_audio_poc.sh` **22/22 PASS**（32s；A1 单测 86 检查 `SYNTH_MS≈153–160`，A2 探针 14 检查 / 27s：`READY cues=13` → `torch`/`MUTE true`/`MUTE false`/`speak`/`extract_open`/`extract_warn`/`settle_fail` → `QUIT code=0`）；`run_menu_boot_poc.sh` 41/41；`run_exit_guard_poc.sh` 15/15；`run_launcher_smoke.sh` 12/12；`run_graybox_client_smoke.sh` PASS（窗口真实音频驱动，SHOT mean=0.0794 bytes=62679）；`run_launcher_live.sh` 45/45；`run_all.sh` **26 步 948s 全绿**（audio 33s）。

## §22 Sprint12 实测记录（2026-12-20）——姿态/装备/战斗/商店（协议 v3）

- **K60 协议 v3 仍走同一 `send_bytes(JSON)` 通道**：新增 state 顶层 `self`（逐客户端 16 字段）、players `stance/armorBand`、enemies `dead`、意图 `attack/heal/buy`、广播 `combat` 与单发 `profile` 均无需改动传输；`game_bot` 的 band1 七字段严格断言不受影响（L2 才多 `stance/armorBand/dead`）；因改了 `FIELD_STATE`/`FIELD_PLAYER`/`FIELD_ENEMY`/`FIELD_INTENT`/`INTENT_KINDS`，`PROTOCOL_VERSION` 2→3 且 `schema_validate.py` 镜像与 `docs/protocol.md` 同步（71/71）。
- **K61 姿态移速/噪声放在共享 `ArbStep.step` 直接读 `flags`**：`INPUT_FLAG_CROUCH=2`/`SPRINT=4`；预测 `prediction.gd` 复用同一 `step` 因此本地预测自动包含姿态移速；`player["stance"]` 由 sim 在 step 后按输入写回 state；旧测试 `flags=0/1` 行为逐字节不变（`raid_sim_poc` 129/129）。潜行脚步强度 0.10 < `ENEMY_HEAR_MIN_INTENSITY=0.15` 在 `enemy_ai` 听觉循环第一步就被过滤 → 听觉完全听不见；听伥视距对 `stance==CROUCH` 乘 0.6（仍要求 LOS + 光照）。
- **K62 装备/战斗与 `self` 视图**：`apply_loadout` 只在 server 入局时调用；`sim.add_player` 默认空装备保持旧单测；四类动作（melee/ranged/throw/heal）是 sim 方法，由服务端意图层在 `sim.step` 之后调用（同一 tick 的 `world`/冷却状态立即可见，state 在该 tick 末尾下发）；冷却计时在 `_tick_equipment` 中随 active tick 递减；`self` 冷却用 `snappedf(...,0.01)` 输出；护甲吸收在 `_apply_enemy_hit` 先于扣血档（timeline `armor_hit`，仍入 `threat_events` → threatConfirmed 继续由服务端专发）。
- **K63 服务端测试后门 `--starter-gear=0`**：默认按昵称 `op_unlocks` 响应里的 `gear` 走 `Equipment.best_loadout` 发装备；S8 听伥受击/救援用例需裸装（2 击倒地时序）→ 服务端加 `--starter-gear=0`（`TEST_OVERRIDE starter_gear=0`）关闭入局装备；既有 33/33 断言保持。`--enemy-at` 后门继续摆听伥；战斗端到端探针把听伥摆在 s_01 出生点 (208,144) 左侧 60u `(148,144)`（seed=7，line_clear 实测）。
- **K64 `settle.py` stdout 必须 ASCII（中文昵称踩坑）**：Godot `OS.execute("python", args, output, true)` 读 stdout 的子进程编码不受我们控制（Windows 管道默认 cp936）；`json.dumps(..., ensure_ascii=False)` 输出的中文昵称在 `JSON.parse_string(stdout)` 直接失败（`invalid json from sidecar`），表现为 `PERSIST_ERROR`/`PROFILE_ERROR`/`SHOP_BUY ok=false`、welcome 无 profile/LOADOUT 空；请求方向（Godot→Python）用 `--json-file`（Python `read_text(encoding='utf-8')`）不受影响。修复：`settle.py` 唯一 stdout 行改 `ensure_ascii=True`（Unicode 转义；调用方 JSON 解析自动还原中文）。测试务必用中文昵称走一遍真 sidecar（`combat_shop_probe` 昵称「试玩员」）。
- **K65 客户端连接重试状态机要区分「从未连上」与「已入局后断线」**：`_process` 的 `connect_wait` 超时分支原条件只是 `not connected`；收到 SETTLED 后服务端 `SETTLED_HOLD_S=10s` 退出使 `connected=false`，若客户端尚未退出会再次打印 `CONNECT_TIMEOUT … waited=28.6` 并 `_quit(1)`（from_menu 时更会 `_return_to_menu` 顶掉结算页）。修复条件为 `not connected and session_id == ""` + `_on_disconnected` 在 `settled_payload` 非空时保持结算面板。探针 `--quit-after=32` 跨过服务端 DONE（tick 870）后 `QUIT code=0` 可做回归。
- **K66 自动化按键注入与探针时序踩坑**：`Input.parse_input_event(InputEventKey{keycode,physical_keycode,pressed=true})` 可在 headless 驱动 `_unhandled_input`（J/K/B/4/Esc/R 实测有效），但 `_read_aim` 仍按 `get_viewport().get_mouse_position()` 重算 `last_aim`（headless 视口 64×64 结果不可控）→ 加 QA CLI `--aim-dir=x,y` 锁定瞄准（`_read_aim` 最前返回）。同一探针帧内多次 `_send_key(KEY_K)` 会被服务端「每会话每 tick 至多 1 条意图」限流（`rateLimited`）→ 探针发送后要重置 `step_t=0` 并按 >0.35s 冷却间隔重发；`settled_payload` 置位与 HUD model 刷新（0.1s 节流）有 0-1 帧差，截图探针需等 0.6–0.8s。
- **K67 窗口（960×540）HUD 排版实测**：自面板加高到 144（y=vs.y-156 起）后，引导条须上移到 `vs.y-156-8-46`，两行提示放 `vs.y-234/218`（否则与引导条/自面板重叠）；帮助浮层 700×488 九行（行距 23、双列 x+24/92/360/428）全部落入 540 高度窗口；商店浮层 700×466 十行（0 键=第 10 项）；结算面板有 `wallet` 时高度 330→356 容纳货币/里程碑两行。窗口截图用非 console `Godot_v4.8-stable_win64.exe` + `root.get_texture().get_image().save_png`（`await RenderingServer.frame_post_draw`）。
- **实测**：`run_s12_sim_poc.sh` 46/46；`run_shop_econ_poc.sh` 29/29；`run_combat_shop_poc.sh` 29/29（探针 19 检查，33s；含 Ctrl/Shift 注入 → state stance=1/2/0）；`run_audio_poc.sh` 22/22（18 cue）；`run_menu_boot_poc.sh` 41/41；`run_launcher_smoke.sh` 12/12；`run_play_bat_pick.sh` 16/16；`run_exit_guard_poc.sh` 15/15；`run_enemy_raid_poc.sh` 33/33（`--starter-gear=0`）；`run_all.sh` **29 步 993s 全绿**（s12_sim 2s / shop_econ 8s / combat_shop 37s / audio 33s；探针姿态检查为之后加入并单独复跑 29/29）；按 v3 重导出 exe 113,116,272 B / Web index.pck 8,571,492 B → `run_export_runtime_smoke.sh` 18/18、`run_launcher_live.sh` 45/45、`run_graybox_client_smoke.sh` PASS（mean=0.0649）。
