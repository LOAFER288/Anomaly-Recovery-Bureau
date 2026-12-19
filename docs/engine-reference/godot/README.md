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

## 3. 知识缺口（摘自 docs/protocol.md §7，全部 [未实测]）

| # | 项 | 当前状态 | 核实方式 |
|---|---|---|---|
| K1 | `MultiplayerSpawner` + 双 `MultiplayerSynchronizer` 在 4.8 stable 下 band=0 是否真正不下发、无残留 | 未实测 | 装 4.8 后最小 headless PoC，抓客户端节点树与包 |
| K2 | `set_visibility_for` / `update_visibility` 与 30Hz tick 的精确时序、`visibility_update_mode=VISIBILITY_PROCESS_NONE` | 未实测 | PoC 打点 + gdUnit4 断言 |
| K3 | `SceneMultiplayer` 认证钩子在 4.8 的时序与重连 peer ID 绑定 | 未实测 | 4.8 类参考 + 双客户端重连测试 |
| K4 | `server_relay=false` 是否确实阻断客户端间转发；另含 gdUnit4 v6.2.3 对 4.8 stable 的兼容性（官方表显示 v6.2.x 只到 4.7.1，4.8 由 master/v7.0.0 支持） | 未实测（本 Sprint 因无网络未装 addon）；版本冲突已核实 | 4.8 实跑 + 抓包；安装 addon 后跑空套件并决定升级 v7.0.0 与否 |
| K5 | RPC 动态节点 `add_child(..., force_read_name)` 的 4.8 精确签名 | 未实测 | 4.8 类参考 + 实跑 |
| K6 | `replication_interval` / `delta_interval` 与 30Hz 网络处理帧的关系 | 未实测 | PoC 计时 |
| K7 | 预测/和解回调挂点（signal vs 帧序） | 未实测 | headless 双客户端夹具 |
| K8 | ENet 加密/认证增强方案（DTLS 或应用层） | 未实测 | 安全评审 + 实测 |
| K9 | `HTTPClient` 在 headless 下调用本机 Python 旁路服务的行为 | 未实测 | 最小连通测试 |
| K10 | `WebSocketMultiplayerPeer` 实际吞吐与延迟（D2 未拍板） | 未实测 | 若 D2 要求 Web 再做专项 PoC |

> 上述 K 项在核实前一律按设计意图处理；任何实现不得声称"已验证"。
> 核实后更新本表并在此文件留档。版本/协议变更须同步 `docs/protocol.md` §7。
