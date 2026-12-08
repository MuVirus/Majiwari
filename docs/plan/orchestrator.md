# 主 agent 设计（目标）

要建成的主 agent 能把一次交办拆成带依赖的任务图、按依赖放行，并把上游结果交给下游；本页写目标形态，并如实标出哪些点已经落地、今天还差什么。

场景：用户说「帮我把登录页和支付回调都改一下，先改接口再改页面」。上游规划者把这句话拆成三个有依赖的任务——改接口、改页面、跑回归——并标明后两个等前一个完成；livesched（会话调度器，见[术语表](../reference/glossary.md)）收到依赖图后不重新规划，只在前置任务到终态后放行下游，并把上游结果写进下游指令。用户中途问「到哪一步了」，语音和客户端看到同一张目标视图。

主 agent 自身要补的是四件事：目标归属、依赖门控、结果注入、状态暴露；规划与调度分开——规划由上游规划者经端口产生，调度由 livesched 执行。这条分工决定后面的字段与状态机，也决定哪些能力不在本期。

## 规划归属：上游出依赖图，livesched 只校验和执行

规划由上游规划者产生依赖图（DAG，有向无环图），livesched 只校验并执行它，永不作 planner，也不作 agent runtime。

规划者的接入方式是 `ports/` 里可替换的端口：实时模型是当前实现。只要产出同一张 Plan，livesched 不关心规划来自实时模型、独立组件还是子 agent。

livesched 对规划只做两件事：校验和调度。校验拒绝环依赖、未知前置和跨目标前置；`goal_id` 只是分组标签，不承载路由或优先级。调度按依赖与并发上限放行任务。它不替规划者补任务、不重写 instruction 的意图、不决定「这个目标还差什么」。把「怎么拆」塞进 livesched，等于让调度器理解自然语言和目标语义，在调度器里长出一个 agent runtime，违反根 [AGENTS.md](../../AGENTS.md) 对 livesched 的定位。

## 规划者：可替换的拆解端口

目标态下，规划是 `ports/` 里的一个端口（取舍见 [0012](../decisions/0012-planner-port.md)），产出的 Plan 是会话内的一等产物；livesched 收到 Plan 后只校验与调度，不持有任何规划逻辑。

### 端口只回答 Plan 从哪来

规划者端口把「怎么拆」收成一个 trait：输入目标，输出一张待受理的 Plan，不做调度、不写任务状态、不碰 wire。

```moonbit
// 草图，未实现：ports/planner.mbt 的形状。
pub(all) struct Goal {
  goal_id : String
  /// 用户原话或已归一化的目标描述，规划者的唯一输入。
  instruction : String
}

pub(all) struct PlanStep {
  /// 同一次规划内稳定的步骤 id，任务终态经它回指 plan 节点。
  step_id : String
  instruction : String
  /// 同一次规划内的前置 step_id；空表示无依赖。
  depends_on : Array[String]
}

pub(all) struct Plan {
  goal_id : String
  /// 已提交 revision 从 1 起单调递增；0 表示由目标任务临时投影出的隐式视图。
  revision : Int32
  steps : Array[PlanStep]
}

pub(all) struct StepStatus {
  step_id : String
  status : String
  text : String
}

pub(open) trait PlannerPort {
  /// 失败后只重算未到终态的部分；None 表示不重规划。
  async fn replan(
    Self,
    goal : Goal,
    plan : Plan,
    statuses : Array[StepStatus],
  ) -> Result[Plan?, String]
}
```

端口只保留 `replan`：显式 Plan 由 `submit_plan` 整图提交并经同步归一化产生，`delegate_task` 直接登记任务、不经过规划器。`replan` 用 `async` 是因为将来的规划实现可能等待子 agent 回话，网关只在失败收尾后调用它，不阻塞实时读循环。`replan` 收全量 `StepStatus`，让实现自己决定哪些步骤还能改，livesched 不解释状态含义。

### Plan 存在目标上

目标态下 Plan 与目标记录一起存在 livesched 的会话状态里，随会话结束消失；每个任务带 `plan_step_id`，终态因此能回指 plan 节点。

目标记录至少包含 `goal_id`、目标描述和 plan 的 revision 列表；只有 `submit_plan`（以及它受理的修订版）会追加 revision，当前 revision 指向正在执行的那一版。`delegate_task` 只登记目标与任务，不产生 revision：同一目标由多次交办拼成时，`current_plan` 从现有任务投影出单步/多步视图，供 `replan` 读取，`plan_revision_count` 仍只计显式提交的版本。

任务与 Plan 的关系在一次投影里定下：受理时把 `PlanStep` 写成 `TaskRecord`，`task_id` 由服务端分配，`plan_step_id` 保留作者给的 `step_id`，`depends_on` 由步骤依赖映射成任务依赖。投影之后，`goal_id` 与 `depends_on` 仍是门控的唯一依据，Plan 只作来源，不参与放行判断。

生命周期固定为四段：目标首次受理时创建；`submit_plan` 受理后 Plan 不可变；重规划追加新 revision 并整份替换当前版本；所有步骤到终态后 Plan 仍保留，供状态查询和后续重规划读取。没有显式 revision 的目标由任务投影出隐式视图，投影不写进历史。Plan 不跨重连恢复。

### 默认 model，不保留 single 回退

目标态下默认装配 `model`：实时模型经 `submit_plan` 把目标拆成步骤；适配器把工具参数收成 `Plan`，归一化只做形状校验，不自己调模型，也不需要工具目录。

`delegate_task` 的受理不经过规划器：它只登记目标与任务，目标没有显式 revision，`current_plan` 按需投影出单步/多步视图。`submit_plan` 返回非法图时整单报错，不存在「退回单步」的可达路径，因此没有 `single` 实现；`cmd/` 只注入 `model` 的 `replan` 与归一化。这里不引入环境变量或配置键，也不按会话选择。

以后加 `subagent`（子 agent 先出 plan）或 `tool_aware`（把工具目录作为规划输入）只新增一个实现并在 `cmd/` 装配，`livesched/` 不改；`replan` 需要额外上下文时只扩端口参数，也不改调度。

### 整图提交复用现有校验与门控

目标态下 `submit_plan` 一次受理多步骤与依赖，校验通过后整张图原子入表，只有根步骤进有界队列。

参数是目标描述加 `steps[]`，每个步骤带 `step_id`、`instruction`、`depends_on`。受理分两阶段：先对临时投影跑现有 `validate_dependency`，再补步骤级检查（重复 `step_id`、空 instruction、步骤依赖指向本次提交之外）；全部通过才注册任务并入队，任一失败整单拒绝，不留半张图。

门控、级联取消、结果注入与播报全部沿用 `depends_on` 路径，Plan 不新增执行语义。根步骤之外的步骤停在 `blocked`，不占 runner 也不进入排队名额；根步骤超过排队上限时整单拒绝，不做部分受理。

`submit_plan` 是模型工具，不是北向能力，v1 不升协议版本。若以后把 plan 暴露给客户端，按根 [AGENTS.md](../../AGENTS.md) 的协议规则升 minor 并新增能力，不在本设计里改契约。

### 失败重规划只重算剩余

目标态下失败任务的直接与间接下游先按现有规则级联取消，gateway 再向规划者要一版只覆盖未完成部分的 Plan，已完成任务不重跑。

触发点固定在 gateway 的 backend 事件循环：livesched 推完失败终态与级联后返回 `GoalStalled(goal_id)`，gateway 拿目标、当前 revision（没有显式 revision 时是任务投影）和所有步骤的 `StepStatus` 调用 `replan`。livesched 不持有规划器，只报告「这个目标停住了」，调用端口不等于规划；用户主动取消不触发这个信号。

规划者只能改写未到终态的步骤，已 completed 的 `step_id` 原样保留为可依赖节点；failed/cancelled 的步骤既不能复用，也不能被新步骤依赖，否则整单拒绝。修订版按整图提交的同一套校验受理，已终态任务跳过，新步骤只对剩余部分生效。返回 `None`、报错或超过每个目标的 revision 上限时不重试，目标以失败收场，今天的行为不变。

第一版只落接口与触发点：`model` 的 `replan` 先返回 `None`，失败路径与今天一致；模型重规划接入时不用再改调度路径。

### 第一版不做

多子 agent 路由、`Decision` 接口与工具目录注入都不在规划者端口的第一版里。路由要放开「一会话一个子进程」的约束，`Decision` 是模型侧的另一类能力，工具目录是 `tool_aware` 的输入而不是端口本身；三者都不阻塞单节点退化与整图提交。

## 缺口已补：规划经端口接入

这一段记录「规划还挂在受理路径上」的缺口曾经是什么。现在 `ports/planner.mbt` 已提供 `PlannerPort`，`TaskRecord` 带 `plan_step_id`，目标记录保存 `submit_plan` 的 plan revision，整图提交与失败重规划触发点都已落地；`delegate_task` 只登记任务、不产生 revision，`current_plan` 按需投影出单步/多步视图，事件与时序不变。实现见 `planner/`、`livesched/plan.mbt` 与 `gateway/server.mbt`，验收结果见下面的「落地步骤」。

## 起点：一条 instruction 表达不了依赖图

起点是 `delegate_task` 只接受一条 `instruction`，没有 `depends_on`，依赖图还表达不出来；数据形状、门控、注入与暴露已按「落地步骤」补齐，这一段保留为设计起点，不代表现状。

起点处的任务表按单任务设计：`task_id`、`status`、`text`、`step`、`announced` 足够跑「受理—排队—执行—播报」，但没有字段说明「这三个任务属于同一个目标」或「B 要等 A」。起点处的北向 `task.updated` 也只带单任务状态，`status_json` 只按任务返回 `taskId`、`state`、`text`、`step`。先把数据形状补齐，门控与注入才有地方落；这些已在落地步骤中完成。

缺口要用目标态补，不要用当前形状反推设计：单任务路径今天能跑，不代表目标编排只需要把多个单任务排队。依赖是任务之间的关系，必须在受理时就进入任务记录，而不是等执行侧发现顺序不对再串起来。

## 任务模型：目标、依赖与结果引用

目标态下 `TaskRecord` 从「一条孤立任务」变成「某个目标下的一步」，在现有字段上新增目标归属、前置依赖和结果引用。

| 字段 | 用途 |
| --- | --- |
| `task_id` | 任务在本会话内的唯一标识，沿用现状。 |
| `goal_id` | 这个任务属于哪个目标；同一目标的任务共享它，用于聚合查询、整体取消和播报归并。 |
| `depends_on` | 前置任务的 `task_id` 列表；空列表表示没有依赖，行为与今天的单任务一致。 |
| `result_ref` | 指向该任务终态结果的引用，下游通过它读上游结果，不复制全文。 |
| `status` / `text` / `step` / `announced` | 沿用现状：状态、结果摘要、当前步骤、上次播报快照。 |

目标（goal）是一次交办要达成的结果，`goal_id` 只做分组，不承载路由或优先级。依赖图以 `depends_on` 表达：任务只能依赖同一目标内、先于它受理的任务，livesched 在受理时校验，环和未知前置直接拒绝。

## 依赖门控与级联取消

依赖不是串行等待，而是状态机里的一个 `blocked` 前态：前置没到终态，任务不进待运行队列。

```text
blocked ──前置全部 completed──▶ queued ──有空闲 runner──▶ running ──▶ completed / failed
   │                              │                         │
   │ 任一前置 failed 或 cancelled  │ 取消                     │ 取消
   ▼                              ▼                         ▼
cancelled ◀───────────────────────┴─────────────────────────┘
```

前置全部 `completed` 才把任务从 `blocked` 提升为 `queued`；任一前置进入 `failed` 或 `cancelled`，它的所有直接与间接下游从 `blocked` 直接进 `cancelled`，不再执行。已经 `running` 的任务不因兄弟分支失败而回滚，按自己的终态收尾。

门控按并发设计，不按串行设计。当前默认同时运行 2 个任务（`gateway/health.mbt` 的 `default_max_running_tasks`），提升到 `queued` 的任务由空闲的 runner（执行任务的协程）取走，两条互不依赖的分支可以同时 `running`。`blocked` 任务不占 runner，只有转为 `queued` 才进入待运行队列，因此不会提前消耗并发名额；门控只回答「依赖是否满足」，并发上限仍由 runner 数量决定。

## 结果注入：下游起跑前写入上游结论

ACP（见[术语表](../reference/glossary.md)）子任务之间互不可见，上游结果必须由 livesched 在下游起跑前显式写进它的 instruction。

一个任务一个 ACP session，会话历史不跨任务共享（见 [backend.md](../design/backend.md) 与术语表「子 agent」词条）。即使两个任务落在同一个子 agent 进程里，下游也看不到上游说过什么、改过哪些文件；「它应该知道」在 ACP 里不成立。

注入发生在 `blocked` 转 `queued` 之后、`submit` 之前，由 livesched 从同一张任务表读取上游 `text` 的结论摘要，并带上 `task:<task_id>` 结果引用，格式化成下游 instruction 的一部分。只注入三类东西：上游任务的 `task_id`、completed 的结论摘要、结果引用 `task:<task_id>`（不是文件产物或改动清单）。不注入流式增量、工具调用细节、权限对话和原始日志——它们不稳定、无界，会把下游 instruction 撑爆；也不注入其他并行分支的结果，避免任务之间形成隐式耦合。

注入有长度上限，超出截断并保留引用；下游需要更多细节时，仍通过结果引用回查同一张任务表。注入是一次性的：任务起跑后不再追加，保证下游看到的前置事实在它执行期间不变。

## 状态暴露：客户端与语音读同一张任务表

目标、依赖状态和结果都从 livesched 的同一份状态读出，客户端和语音不会各说各话。

`status_json` 按任务在 `taskId`、`state`、`text`、`step` 之上输出 `goalId`、`dependsOn`、`dependencies[]`、`blockedBy`、`resultRef`：目标归属、前置列表与每个前置的满足状态（`blocked` 及仍未完成的前置）、终态结果摘要或引用。语音工具 `get_agent_task_status` 读同一份表，所以「到哪一步了」和界面上的进度不会各说各话。

北向 wire 已按根 AGENTS.md 的协议规则落地：版本升到 `0.8.0`，新增能力 `realtime.task-graph`，`task.updated` 携带 goal、依赖状态和结果引用。没有声明该能力的客户端不会收到 `blocked`，网关把该状态降级为 `queued` 并清空 `blockedBy`；声明了能力的客户端看到完整的前态。

## 路由延后，Decision 属上层

编排本身只到目标、依赖、门控与结果注入，规划经端口外置；路由与 Decision 不进这一层。

按任务路由的多子 agent 仍是延后项，`target` 字段尚未实现。今天一个会话只有一个 agent 子进程（见 [backend.md](../design/backend.md) 的「一个会话一个子进程」），所有任务都落到会话选定的那个 backend；要按任务换 agent，必须先放开「一会话一个子进程」的约束，那是另一层设计，落地时再补字段和校验。

`Decision` 接口（模型侧的高频小判断，见 [roadmap.md](roadmap.md) 的「决策与视觉」）同样不在本期。livesched 将来可以经 `ports/` 消费它，但目标编排不依赖它，也不把「判断该不该放行」交给模型；放行规则只由依赖与并发决定。

## 落地步骤

已完成数据形状、门控、注入与暴露之后，按规划者端口、Plan 落表、整图提交、失败重规划的顺序推进；每步都能单独验证，单任务路径全程保持今天的行为。

- [x] *任务模型补字段*: `TaskRecord` 增加 `goal_id`、`depends_on`、`result_ref`，`delegate_task` 接受依赖声明并在受理时校验。
  - 判据：受理带 `depends_on` 的任务时能拒绝环、未知前置和跨目标依赖；不带依赖的任务事件与时序不变。
  - 为什么：没有数据形状，门控和注入都无处落。
- [x] *blocked 门控与级联取消*: 前置未到终态的任务停在 `blocked`，任一前置失败或取消时级联取消下游。
  - 判据：两条互不依赖的分支可同时运行；前置失败后其下游不再执行，`running` 的兄弟分支正常收尾。
  - 为什么：依赖决定能不能跑，不能靠串行牺牲并发。
- [x] *结果注入*: `blocked` 转 `queued` 后、`submit` 前，把上游终态结果按上限写进下游 instruction。
  - 判据：下游 instruction 能读到上游 `task_id`、结论摘要和 `task:<task_id>` 结果引用；并行分支的结果不会混入。
  - 为什么：ACP 子任务之间没有共享上下文，不注入就等于下游从零开始。
- [x] *状态暴露*: `status_json` 与 `task.updated` 补齐目标、前置是否满足和结果引用。
  - 判据：语音查询与客户端进度显示同一份状态；旧客户端遇到新字段或新事件能降级。
  - 为什么：目标视图必须只有一个来源，否则语音和界面会各说各话。
- [x] *规划者端口与隐式投影*: 新增 `ports/planner.mbt` 的 `PlannerPort` 与 `Goal` / `PlanStep` / `Plan` / `StepStatus`，`cmd/` 只装配 `model` 的 `replan` 与归一化；`delegate_task` 只建目标与任务，`current_plan` 按需投影。
  - 判据：`delegate_task` 的事件与时序不变；换一个 `replan` 实现不改 `livesched/`，实时读循环里不等待规划。
  - 为什么：规划要可替换，但不能挂在语音读循环上；交办直接登记任务，视图按需投影。
- [x] *Plan 落在目标上*: livesched 保存目标记录与 `submit_plan` 的 plan revision，`TaskRecord` 增加 `plan_step_id` 与 `instruction`，受理时把步骤投影成任务记录；没有 revision 的目标由任务投影出隐式视图。
  - 判据：任一步骤的终态都能经 `plan_step_id` 回指 plan 节点；同一目标多次 `delegate_task` 后 `current_plan` 包含全部任务，`plan_revision_count` 只计 `submit_plan`。
  - 为什么：没有回指和完整投影，重规划与状态展示就只能看到最后一次交办。
- [x] *整图提交*: 新增 `submit_plan` 工具，一次受理多步骤与依赖，复用现有依赖校验与门控。
  - 判据：含两条互不依赖分支和一条汇合边的 plan 能原子受理并正确收尾；非法图整单拒绝，不留任务记录。
  - 为什么：逐条 `delegate_task` 既表达不了「先定整张图再执行」，也无法在受理前发现图错误。
- [x] *失败重规划接口*: 定义 `replan` 的触发点与修订版受理规则，第一版两种实现都返回 `None`。
  - 判据：失败时已完成前置不被重跑；failed/cancelled 的步骤不能被复用或被新步骤依赖；`replan` 返回 `None` 时目标收场与今天一致，用户主动取消不触发重规划。
  - 为什么：先把接口和触发点钉住，接模型重规划时不用再改调度路径。
