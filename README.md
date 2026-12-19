# 异常回收局（Anomaly Recovery Bureau）

2D 俯视角 · 多人合作（1–4 人）· PvE · 搜打撤 · 恐怖探索

> 项目状态：**立项阶段**，方案待产品负责人总体确认。当前产出为设计/技术/美术文档，尚无运行中的游戏。
> 首次交付物：[《项目立项与开发方案》](docs/PROJECT-CHARTER.md)

## 项目简介

玩家是异常现象调查机构的成员，进入废弃研究所、地下设施、医院、工厂等异常区域，靠观察、实验与团队沟通理解异常规则，在光、声、电、敌意互相耦合的连锁危机中权衡贪婪与撤离，活着带回有研究价值的异常物品。

核心体验：未知、紧张、贪婪、合作、混乱、风险与收益。核心设计原则见 [AGENTS.md](AGENTS.md) §5。

## 快速导航

| 想了解 | 看这里 |
|---|---|
| 项目整体方案与执行计划 | [docs/PROJECT-CHARTER.md](docs/PROJECT-CHARTER.md) |
| 游戏概念、卖点、支柱、MDA、范围分层 | [docs/concept.md](docs/concept.md) |
| 核心玩法、异常系统、多人合作、MVP 验收 | [docs/gdd/core-systems.md](docs/gdd/core-systems.md) |
| 技术选型与理由、替代方案 | [docs/architecture/tech-selection.md](docs/architecture/tech-selection.md) |
| 软件架构初步设计 | [docs/architecture/overview.md](docs/architecture/overview.md) |
| 多人通信协议 | [docs/protocol.md](docs/protocol.md) |
| 技术风险登记册 | [docs/architecture/risks.md](docs/architecture/risks.md) |
| 美术与视觉方向 | [docs/art/visual-direction.md](docs/art/visual-direction.md) |
| 开发路线与阶段验收 | [docs/ROADMAP.md](docs/ROADMAP.md) |
| 重要决策记录 | [docs/DECISIONS.md](docs/DECISIONS.md) |
| 测试方法与验收标准 | [docs/TESTING.md](docs/TESTING.md) |
| 当前任务与完成情况 | [docs/TASKS.md](docs/TASKS.md) |
| 智能体协作规范 | [AGENTS.md](AGENTS.md) |

## 技术栈（D1 已拍板：B 方案 Godot 4.8 原生）

Godot 4.8 原生客户端 + dedicated server 权威服务端 · Godot 内置 ENet 网络层（可见性裁剪自建）· 语言与持久化方案详见 `docs/architecture/tech-selection.md`（正按 B 路线重写）。原 A 方案（TS + Phaser 4 + Colyseus）转为备选，保留于 Git 历史。全开源自托管，不依赖付费服务。

## 环境要求与运行方法

> 尚未到可运行阶段。第③阶段技术搭建完成后，本节将补充：Node.js 版本、安装命令、本地开发与联机启动步骤、测试命令。

当前环境实测可用：git 2.55.0 · Node.js 22.23.4 · npm 10.9.9 · Python 3.13.14。

## 版本控制

- 远端：`https://github.com/LOAFER288/Anomaly-Recovery-Bureau`（origin 已关联）
- 分支：`master`
- 提交规范：说明动机而非仅描述改动；每个 Story 附测试证据路径。

## 开发原则

先在灰盒下验证核心乐趣（多人同世界、探索—回收—撤离闭环、异常改变决策、合作有意义、紧张与重复价值），通过后才扩大规模。详见 [docs/ROADMAP.md](docs/ROADMAP.md) 的 Go/No-Go 关卡。
