# TESTING — 测试方法与验收标准

> 原则：验证驱动开发（先写测试再实现）；工程测试通过 ≠ 游戏体验已验证。
> 若环境不支持实际运行/多人测试，相关项明确标注"未验证"，不以代码存在冒充功能完成。

## 测试分层（B 路线 / Godot 4.8，装好引擎后）

| 层 | 工具 | 覆盖范围 | 证据路径 |
|---|---|---|---|
| 语法门 | `godot --headless --script X --check-only` | 逐脚本语法检查 | CI 输出 |
| 协议校验 | `tools/ci/schema_validate.py` | 协议字段一致性、stub 字段无隐藏项 | CI 输出 |
| 单元 | gdUnit4 v6.2.3（headless） | 异常规则、经济结算、RNG 确定性、`step()` 纯函数、band 计算纯函数 | `tests/unit/**` |
| 集成 | 自建 headless 双客户端夹具 | 房间加入/离开、双客户端同步、意图校验、可见性裁剪、结算幂等、剪影契约 | `tests/integration/**` |
| 视觉/性能 | 有显示环境实测（art-director） | 光照分项计时、剪影六手势可辨识度、截图证据 | 截图与采样文件 |

CI 强制：语法门 + 协议校验 + 单元 + 集成全绿，失败即阻断。禁止删除测试掩盖错误（AGENTS.md §4）。**本机未安装 Godot，所有引擎运行时结论未实测。**

## 基线测试（立项→MVP 前必做，对应 risks.md §3）

1. `tests/unit/world/determinism.test.ts`（gdUnit4）：同输入序列两端 `step()` 结果逐字段一致。
2. `tests/integration/two-client-sync.test.ts`：两客户端加入 → 各自移动 → 状态收敛；一人断线 → 清理。
3. `tests/unit/economy/idempotency.test.ts`：同一 `extractionId` 提交两次只产生一条流水。
4. `tests/integration/visibility.test.ts`：双 `MultiplayerSynchronizer` + spawner 下 L0 客户端节点树无实体、无字段包；L1 只有 stub；band 同 tick 变化有 `visibilityChanged` 事件。
5. `tests/integration/intent-validation.test.ts`：伪造越距回收、越权交易、重复结算被拒且记审计。
6. 视觉/性能实测：光照分项计时与目标预算对照、剪影六手势在 L1 可辨识度截图（**未实测不承诺**，art-director 在可视环境完成）。

## 知识缺口 PoC（K1–K10，见 protocol.md §7）

双同步器 + spawner 在 4.8 stable 下 band=0 不下发、可见性时序、`VISIBILITY_PROCESS_NONE` 行为、30Hz 对齐、gdUnit4 对 4.8 stable 兼容性、Web 通道吞吐等——每台需最小 PoC 给出结论或明确标注"未验证"。

## 关键验证点

- **多人同步**：2–4 人稳定进入同一世界、移动/交互无明显同步错误；RTT ≤120ms 手感良好、≤250ms 可接受。
- **防作弊**：客户端永不发送结果值；改客户端无法在 L0 透视、无法只开灯不付代价、无法关闪烁作弊。
- **可见性一致性**：`band` 服务端判定，画面遮罩不承担保密职责；L1 实体无隐藏字段。
- **L1 合作硬依赖**：倒地姿态与预设信号手势剪影在 L1 下随 stub 下发且可辨（否则救援与噤声偶机制失效）。
- **结算幂等**：断线重连不重复发奖。
- **性能**：SubViewport 离屏遮罩 + LightOccluder2D 在目标预算内，有分项计时证据（**未实测不承诺**）；有降级路径。

## 体验验证（不可由工程测试替代）

必须在阶段 ④ 灰盒与阶段 ⑥ 打磨做真实玩家试玩，按 MVP 7 条验收标准（见 `gdd/core-systems.md` §6.4）：

| # | 验收项 | 通过条件 |
|---|---|---|
| 1 | 多人同世界 | 4 人稳定同图移动/交互 |
| 2 | 闭环成立 | 10 人测试中 ≥8 人完成整局 |
| 3 | **异常改变决策**（硬门槛） | 观察到玩家因异常改变原计划 |
| 4 | **合作有意义**（硬门槛） | 单人成功率显著低于 ≥2 人队伍 |
| 5 | 紧张感 | 问卷 affirmative ≥70% |
| 6 | 重复价值 | 同队连玩 2 局出现不同情境 |
| 7 | 知识驱动 | 第 2 局因上局经验采取不同策略 |

门槛：1–4 硬性；5–7 方向性。3 或 4 不达标不得进入 Vertical Slice。

## 版本与工具事实

git 2.55.0 · Node.js 22.23.4 · npm 10.9.9 · Python 3.13.14（已实测）。Godot 4.8 stable + 导出模板需安装（本机未安装，免费下载无账号）；gdUnit4 v6.2.3 供 headless 单测。

## 环境限制声明

截至立项阶段，尚未运行任何游戏（无可运行客户端/服务端），上述测试结果均为"待执行"。本文件定义方法与标准，不代表已验证的功能。
