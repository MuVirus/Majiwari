# 0012 — 规划作为可替换端口，Plan 是一等产物

- 状态：生效｜影响：../plan/orchestrator.md、../reference/glossary.md、../../ports/
- 日期：2026-12-07
- 相关：[orchestrator.md](../plan/orchestrator.md)、[0002-ports-package.md](0002-ports-package.md)、[0013-async-text-planner.md](0013-async-text-planner.md)
- 后续：默认规划与 wire 可见性由 [0013](0013-async-text-planner.md) 取代——默认实现改为后台文本模型，目标大纲经 `goal.updated` 对客户端可见；本决定其余部分继续有效。

## 背景

主 agent 的拆解今天只有一条隐式路径：实时模型逐条调用 `delegate_task`，`goal_id` 与 `depends_on` 只是任务记录上的分组和边，没有「这次交办打算怎么做」的独立产物；换一种拆解方式——让子 agent 先出 plan，或让规划看到工具目录——只能改受理路径。要把「谁拆、拆成什么」从 livesched 的执行路径里剥出来，同时不引入第二个 agent runtime，就必须先决定 Plan 放在哪、规划从哪来。

## 决定

1. 规划是一个端口：`PlannerPort` 定义在 `ports/planner.mbt`，与 `BackendPort` 同级。端口只回答「这张 Plan 从哪来」，不调度、不写任务状态、不碰 wire；跨边界的 `Goal`、`PlanStep`、`Plan`、`StepStatus` 与 trait 放在同一包，沿用 [0002](0002-ports-package.md) 对 `ports/` 的定位。
2. Plan 是一等产物：显式 Plan 只来自 `submit_plan`，网关把参数收成 `Plan` 并归一化后存进目标记录，按 revision 管理（从 1 起单调递增），重规划追加新版本而不是原地改步骤；`delegate_task` 只登记目标与任务，不生成 revision，`current_plan` 需要时把这些任务投影成 revision 0 的隐式视图。
3. 任务回指 Plan：`TaskRecord` 增加 `plan_step_id`，受理时把 `PlanStep` 投影成任务记录，`step_id` 原样保留；`goal_id` 与 `depends_on` 仍是门控的唯一依据，Plan 只是它们的来源。
4. livesched 不规划：它只接收 Plan、校验并调度；重规划由 gateway 在收到 livesched 的 `GoalStalled` 信号后调用端口，livesched 既不持有规划器，也不改写步骤。
5. 默认 `model`，即思路 1：实时模型经 `submit_plan` 把目标拆成步骤，适配器把参数收成 `Plan` 并只做归一化与形状校验，不需要工具目录；`delegate_task` 的受理路径不经过规划器，只建目标与任务。没有单步回退：非法图整单拒绝，模型仍可逐条 `delegate_task`，但这条路径不产生隐式 revision。
6. 整图提交原子受理：`submit_plan` 一次接收多步骤与依赖，先对临时投影跑现有依赖校验，全部通过才注册任务并入队；任一失败整单拒绝，根步骤才进有界队列。
7. 失败重规划只重算剩余：失败任务的直接与间接下游按现有规则级联取消，规划者拿到所有步骤的 `StepStatus`，只能改写未到终态的步骤，已 completed 的步骤保留为可依赖节点；返回 `None` 或超过每个目标的 revision 上限时不重试。上限是 livesched 内的常量 `max_plan_revisions`（当前 8 版），超限的 revision 在校验阶段被拒，不写入也不入队。
8. 第一版不上 wire：Plan 与 `plan_step_id` 不进入 `task.updated`、`status_json` 或能力列表，客户端行为完全不变；将来暴露 plan 视图时按协议规则升 minor 并新增能力。

## 后果

- 新增 `ports/planner.mbt`；`cmd/` 装配 `model` 实现，它只提供 `replan` 与 `submit_plan` 的归一化，不提供「拆单个 `delegate_task`」的入口；不引入环境变量或配置键。
- `delegate_task` 的参数字形与受理结果不变，只登记目标与任务；`submit_plan` 只在 `model` 下注册，是模型工具而非北向能力，协议版本不动。
- livesched 新增目标记录与 plan revision 的纯状态，以及整图受理与修订版受理的入口；依赖门控、级联取消、结果注入、播报路径不改。
- `subagent`（子 agent 先出 plan）与 `tool_aware`（把工具目录作为规划输入）以后按同一端口追加，`cmd/` 装配与 `livesched/` 不改；若 `replan` 需要额外上下文，只扩端口参数，仍不进 livesched。
- 风险与放弃：Plan 不跨重连恢复，会话结束即丢弃；模型可能产出非法图，靠整单拒绝而不是部分受理兜底；重规划存在反复失败的可能，由目标级 revision 上限（`max_plan_revisions`）截止。
- 未做：多子 agent 路由、`Decision` 接口、工具目录注入，以及任何 plan 的北向可见性。
