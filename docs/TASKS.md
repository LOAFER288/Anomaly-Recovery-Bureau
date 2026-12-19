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
| P0-9 | 美术与视觉方向 | ✅ | `docs/art/visual-direction.md`（v0.4，297 行） |
| P0-10 | 三方对齐（视觉/玩法/技术语义） | ✅ | L0/L1/L2 数据授权、灯状态权威、非颜色徽记、L1 合作硬依赖、三条视觉接口约定已落盘 |
| P0-11 | 立项方案汇编 | ✅ | `docs/PROJECT-CHARTER.md` |
| P0-12 | 知识管理文档（README/AGENTS/ROADMAP/DECISIONS/TESTING/TASKS） | ✅ | 本目录与仓库根目录 |
| P0-13 | Git 仓库初始化、远端关联、初始提交并推送 | ✅ | 2 次提交（516cf72、5057064），已推送至 origin/master，本地与远端 HEAD 一致 |
| P0-14 | **产品负责人总体确认** | ⬜ | 待用户确认立项方案与 D1–D9 决策 |

---

## 第一阶段执行计划（阶段 ②③，确认后启动）

| # | 任务 | 负责人 | 状态 | 验收证据 |
|---|---|---|---|---|
| S1-1 | 工程骨架（workspaces/tsconfig/CI/目录） | engineering-lead | ⬜ | CI 类型门可跑 |
| S1-2 | 钉版本 + Colyseus 0.18 参考留档 | engineering-lead | ⬜ | `docs/engine-reference/colyseus/` |
| S1-3 | 共享层协议 schema + 世界状态 + seeded RNG | engineering-lead | ⬜ | `tests/unit/world/determinism.test.ts` |
| S1-4 | RaidRoom 骨架：加入/离开/30Hz step/输入缓冲 | engineering-lead | ⬜ | 双客户端加入并移动状态收敛 |
| S1-5 | 移动预测 + 和解 + 远端插值最小实现 | engineering-lead | ⬜ | Playwright 双上下文最终一致 + 截图 |
| S1-6 | StateView 三档可见性裁剪 PoC | engineering-lead | ⬜ | L0 区域读不到实体数据的集成测试 |
| S1-7 | 光照遮罩 + raycasting 可见多边形 PoC | engineering-lead + art-director | ⬜ | 帧预算断言 + 视觉截图 |
| S1-8 | 异常规则引擎 PoC（数据驱动 + SignalBus + 2 异常） | engineering-lead | ⬜ | 规则快照 + 连锁深度限制测试 |
| S1-9 | 关键操作防作弊校验 | engineering-lead | ⬜ | 越权意图被拒且记审计 |
| S1-10 | **L1 剪影合作硬依赖**：倒地姿态 + 预设信号手势剪影 | 三方 | ⬜ | 剪影 id 清单定稿 + L1 下发集成测试 |

---

## 待确认项（不阻塞立项，须在对应阶段解决）

| # | 待确认 | 责任人 / 归属 | 期限 |
|---|---|---|---|
| Q1 | D1–D9 重大决策（见 `docs/DECISIONS.md`） | 产品负责人 | 见各决策期限 |
| Q2 | ~~`silhouetteId` 语义：姿态 or 类型？~~ **已定：可变的剪影资源键，非实体类型 ID**；同一实体可随服务端判定的姿态（站立/倒地/被困）与经校验的手势意图（停/跟我走/危险/我没事/需救援/照这边）切换；不新增字段、不泄露类型/血量/警觉度，`identityMark` 正交叠加；救援与噤声偶手势机制无需降级 | engineering-lead 已确认（写入 protocol.md / overview.md） → art-director 定剪影资产清单 | ✅ 已解决；资产清单待阶段③ |
| Q3 | "L2 才写入身份 / 位置重裁剪"的服务端实现成本 | engineering-lead | 阶段③ |
| Q4 | Colyseus 0.18 断线重连精确 API（官方文档 404，按设计意图标注） | engineering-lead | 落地编码前核对 llms.txt |
| Q5 | 滚动 UV 反光层在低配 PC 的实测开销 | engineering-lead | 阶段③ PoC |
| Q6 | 音效字幕文案（与音频侧协作） | audio-director | 阶段⑤ |
