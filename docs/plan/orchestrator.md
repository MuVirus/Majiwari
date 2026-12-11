# 主 agent 设计（目标）

要建成的主 agent 能把一次交办拆成带依赖的任务图、按依赖放行，并把上游结果交给下游；用户与客户端从受理起就能看见目标、规划大纲与执行进度。本页写目标形态，并如实标出哪些点已经落地、今天还差什么。

场景：用户说「帮我把登录页和支付回调都改一下，先改接口再改页面」。上游规划者把这句话拆成三个有依赖的任务——改接口、改页面、跑回归——并标明后两个等前一个完成；livesched（会话调度器，见[术语表](../reference/glossary.md)）收到依赖图后不重新规划，只在前置任务到终态后放行下游，并把上游结果写进下游指令。客户端先看到目标进入「规划中」，再按大纲列出三步与依赖；用户中途问「到哪一步了」，语音和客户端读同一张目标视图。

主 agent 自身要补的是四件事：目标归属、依赖门控、结果注入、状态暴露；规划与调度分开——规划由上游规划者经端口产生，调度由 livesched 执行。这条分工决定后面的字段与状态机，也决定哪些能力不在本期。

## 目标语音形态：实时语音框架（ASR+TTS 实现路径）

目标态下语音入口由 ASR → 文本模型 → TTS 三段流式级联组成，实时语音模型从默认语音路径降为可选；这是实时语音框架的实现路径，不是离线语音处理，实时性目标不变；这是目标形态，不是今天的现状。三段边到边传：ASR 流式出 partial / final 转写 → 文本模型流式出 token 与工具调用 → TTS 流式出音频按分句播放，回复不等全文，任一段都可被同一轮打断取消。

进 livesched 的语义事件不变：ASR 转写与语音转写同级进入，归一成同一套语义事件，livesched 不区分一句话来自麦克风还是文本，也不为语音改调度路径。模型侧把原来的 Voice 一段换成三段流式级联，文本模型复用已有的中立 `LlmPort`（见[文本模型适配](#文本模型适配端口中立端点是配置)），与后台规划共用同一套 chat completions 客户端与配置；落地时在 `LlmPort` 上补流式 token、工具调用参数与取消句柄，不另设对话端口，规划路径不变。

三段各自的可替换端口与适配器、语义事件对齐、成本来源与开放问题见 [roadmap.md「基建 / 模型侧 / 语音能力」](roadmap.md#语音能力) 与 [next-steps.md「实时语音框架（ASR+TTS 实现路径）」](next-steps.md#最优先)，这里不复述落地清单。

判据：一条中文语音有 partial 转写，回复边生成边播，打断立即停 ASR 在途、文本在途与 TTS 在播并清播放队列，三段延迟（ASR 尾点 / 文本首 token / TTS 首帧）可观测；不以「等 ASR 最终转写 → 等文本全文 → 再整段合成」的批处理为验收目标。

## 规划归属：上游出依赖图，livesched 只校验和执行

规划由上游规划者产生依赖图（DAG，有向无环图），livesched 只校验并执行它，永不作 planner，也不作 agent runtime。

目标态下，规划者的接入方式是 `ports/` 里可替换的端口：默认实现是后台[文本模型](../reference/glossary.md)，实时模型出 Plan 降为可选实现。只要产出同一张 Plan，livesched 不关心规划来自文本模型、独立组件还是子 agent。

livesched 对规划只做两件事：校验和调度。校验拒绝环依赖、未知前置和跨目标前置；`goal_id` 只是分组标签，不承载路由或优先级。调度按依赖与并发上限放行任务。它不替规划者补任务、不重写 instruction 的意图、不决定「这个目标还差什么」。把「怎么拆」塞进 livesched，等于让调度器理解自然语言和目标语义，在调度器里长出一个 agent runtime，违反根 [AGENTS.md](../../AGENTS.md) 对 livesched 的定位。

## 规划者：可替换的拆解端口

目标态下，规划是 `ports/` 里的一个端口（取舍见 [0012](../decisions/0012-planner-port.md)），产出的 Plan 是会话内的一等产物；livesched 收到 Plan 后只校验与调度，不持有任何规划逻辑。

### 端口只回答 Plan 从哪来

规划者端口把「怎么拆」收成一个 trait：输入目标，输出一张待受理的 Plan，不做调度、不写任务状态、不碰 wire。

```moonbit
// 目标态：ports/planner.mbt 的形状。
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
  /// 从目标产出一版初始 Plan；失败由调用方退化为单步。
  async fn plan(Self, goal : Goal) -> Result[Plan, String]
  /// 失败后只重算未到终态的部分；None 表示不重规划。
  async fn replan(
    Self,
    goal : Goal,
    plan : Plan,
    statuses : Array[StepStatus],
  ) -> Result[Plan?, String]
}
```

端口有两个方法：`plan` 产出初始图，`replan` 在失败后只重算未完成部分。两者都用 `async`，因为实现可能是等待子 agent 或文本模型；`plan` 由后台规划协程调用，`replan` 由 gateway 在失败收尾后调用，都不进实时读循环。`replan` 收全量 `StepStatus`，让实现自己决定哪些步骤还能改，livesched 不解释状态含义。

### Plan 存在目标上

目标态下 Plan 与目标记录一起存在 livesched 的会话状态里，随会话结束消失；每个任务带 `plan_step_id`，终态因此能回指 plan 节点。

目标记录至少包含 `goal_id`、目标描述和 plan 的 revision 列表；只有显式 Plan（`submit_plan` 或后台规划结果）会追加 revision，当前 revision 指向正在执行的那一版。`delegate_task` 与规划失败后的单步退化只登记目标与任务，不产生 revision：同一目标由多次交办拼成时，`current_plan` 从现有任务投影出单步/多步视图，供 `replan` 读取，`plan_revision_count` 仍只计显式提交的版本。

任务与 Plan 的关系在一次投影里定下：受理时把 `PlanStep` 写成 `TaskRecord`，`task_id` 由服务端分配，`plan_step_id` 保留作者给的 `step_id`，`depends_on` 由步骤依赖映射成任务依赖。投影之后，`goal_id` 与 `depends_on` 仍是门控的唯一依据，Plan 只作来源，不参与放行判断。

生命周期固定为四段：目标首次受理时创建；显式 Plan 受理后不可变；重规划追加新 revision 并整份替换当前版本；所有步骤到终态后 Plan 仍保留，供状态查询和后续重规划读取。没有显式 revision 的目标由任务投影出隐式视图，投影不写进历史。Plan 不跨重连恢复。

### 默认文本模型异步规划，单步与多步都由规划器判定

目标态下默认装配 `TextPlanner`：目标受理后进入 `planning`，后台文本模型经 `LlmPort` 产出一版 Plan，交给现有 `normalize_plan` 与整图受理路径；实时模型只调用 `delegate_goal`，不再产出 Plan（取舍见 [0013](../decisions/0013-async-text-planner.md)）。

一个目标拆成几步完全由规划器决定：简单目标返回只有一步的 Plan，复杂目标返回多步依赖图，实时模型不参与这个判断，也没有参数可以指定步数。下游受理路径对单步与多步一视同仁，`delegate_goal` 的调用形状不因目标难易而变化。

`planning`（[规划中](../reference/glossary.md)）是目标状态，不是任务状态。目标记录已存在、任务尚未创建，Plan 未就绪；`blocked` / `queued` 要等 Plan 入表才出现，实时回路在这段时间里照常处理语音、打断与状态查询。规划成功转 `planned`；用户取消时目标转 `cancelled`，迟到的 Plan 直接丢弃。

规划失败、超时、未配置文本模型或返回非法图时退化为单步整包执行：把原目标直接登记成一个任务，同时投影出只有一步的大纲，不阻塞用户，也不让目标停在无任务状态。退化不写 plan revision，`planVersion` 为 `0`，客户端不需要为退化路径特判。退化后连准入名额都没有时，目标标为 `failed`，并按失败任务的同一条播报路径说明原因，不静默消失。

已知限制：同一会话只有一个后台规划泵，规划串行。后到的目标在 `planning` 排队，等前一个目标规划结束或被取消后才开始；`delegate_goal` 的回执只说「规划将在后台进行」，不暗示已经并行规划多个目标。v1 接受这个限制。

`submit_plan` 与 `normalize_plan` 保留为库/测试可选的受理路径，不随二进制发布：`cmd/main` 只装配 `TextPlanner`，不注入 normalizer，网关因此不注册 `submit_plan`；也没有 `MAJIWARI_PLANNER` 之类的选择键。`delegate_task` 保留为内部受理路径，供测试与单步退化复用，不注册给实时模型，见[交办工具](#交办工具delegate_goal-交目标delegate_task-降为内部路径)。

以后加 `subagent`（子 agent 先出 plan）或 `tool_aware`（把工具目录作为规划输入）只新增一个实现并在 `cmd/` 装配，`livesched/` 不改；`replan` 需要额外上下文时只扩端口参数，也不改调度。

### 规划可见：goal.updated 与目标大纲

目标态下目标从受理起就是北向可见对象：`goal.updated` 用一条全量快照报告目标状态与该目标下所有步骤的大纲，声明能力 `realtime.plan-graph` 的客户端据此渲染，不再只能听到一句「正在规划」。

```text
目标 g-1 · running · 先改接口，再改页面，最后跑回归
├─ s1  改接口   completed
├─ s2  改页面   running   依赖 s1
└─ s3  跑回归   blocked   依赖 s2
```

大纲按规划器给出的顺序列出每个步骤的 `stepId`、`instruction` 摘要、状态、`taskId` 与 `dependsOn`；数组顺序即规划顺序，层级由依赖推导，网关不额外发缩进深度。字段与状态取值以 [0013](../decisions/0013-async-text-planner.md) 为准，`planVersion` 区分显式 Plan（从 1 起）与单步退化或隐式投影（0）。

`planning` 时 `steps` 为空，客户端只显示目标与「正在规划」，不预设步骤骨架；`planned` 时一次给出完整大纲；执行中每次步骤状态变化都重发全量快照，客户端整份替换，与 `transcript.partial` 的整行替换一致。目标终态按全部步骤聚合，结果正文仍通过 `task.updated` 的 `text` 展示，大纲只标状态。

`task.updated` 增加可选的 `planStepId`，客户端用 `goalId` + `planStepId` 把任务正文挂回大纲节点；网关始终发送 `planStepId`，其值等于任务 id，单步退化与独立任务也不例外，只有独立任务的 `goalId` 为空。大纲里的 `blocked` 不要求客户端同时声明 `realtime.task-graph`：`realtime.plan-graph` 已包含依赖语义。未声明 `realtime.plan-graph` 的客户端不收到 `goal.updated`，规划期间没有目标事件，行为回到 `v0.8.0`，只保留语音回执与 `task.updated`。

语音侧不新增工具：目标态下 `delegate_goal` 的受理回执在装配了规划器时说「正在规划」，未配置文本模型时说「将直接执行」，都不声称任务已开始；`get_agent_task_status` 在规划中没有任务时返回目标状态与大纲，规划完成后同时给出大纲和步骤对应的任务。用户问「拆成几步」与看客户端大纲读到的是同一份状态。当前缺口是模型收不到 Plan 就绪通知，真实语音仍读不到 outline，查询在旧任务存在时也会选错目标，见[语音侧闭环缺口](#语音侧闭环缺口)。

### 文本模型适配：端口中立，端点是配置

`LlmPort` 只描述 OpenAI 兼容的 chat completions：消息进、回复出、失败带 `code` / `message` / `retryable`，超时是失败码之一；端口里没有 URL、厂商名或鉴权字段。

`llm/` 适配器只接受 base URL、API key 与 model id 三个部署参数，OpenRouter、DashScope 兼容模式与其他 OpenAI 兼容端点都只是配置，不构成代码分支。模块名、类型名与默认常量不出现厂商名，也不内置默认 base URL。

配置键为 `LLM_API_KEY`、`LLM_BASE_URL`、`LLM_MODEL`，三者缺一即视为未配置文本模型，目标走单步退化。OpenRouter 的地址只作为文档示例出现，例如 `LLM_BASE_URL=https://openrouter.ai/api/v1`，换成其他 OpenAI 兼容端点只改这一行；它不是默认值。不使用 `OPENROUTER_*`，也不引入规划器选择键。落地时把三个键登记进 [configuration.md](../reference/configuration.md)。

### 交办工具：delegate_goal 交目标，delegate_task 降为内部路径

目标态下实时模型的默认工具集只有 `delegate_goal`、`get_agent_task_status`、`cancel_agent_task`：它只决定「用户要办什么」，不决定「怎么拆」，也不决定「拆成几步」。

`delegate_goal` 的参数只有目标描述，没有步骤、数量或依赖字段，`goal_id` 由服务端分配；受理回执只说「目标已受理」，并说明是「正在规划」还是「将直接执行」，不声称任务已经开始。规划器返回一步还是多步，对工具调用方不可见。

`delegate_task` 不注册给实时模型：它只接受一条 instruction，表达不了依赖图，也不该让模型绕过规划器直接下单步。它保留为内部受理路径，测试与单步退化直接复用它，行为与今天一致。`submit_plan` 也默认不注册，且不随二进制发布：只有注入 normalizer 的库/测试装配才提供它；默认工具集里没有它。

规划期间用户说停时，`cancel_agent_task` 取消目标而不是任务：目标标为 `cancelled`，后台规划结果到达后不再入表。否则用户已经叫停，几秒后仍会冒出任务。

### 整图提交复用现有校验与门控

目标态下后台规划结果与 `submit_plan` 共用同一条受理路径：一次接收多步骤与依赖，校验通过后整张图原子入表，只有根步骤进有界队列。

参数是目标描述加 `steps[]`，每个步骤带 `step_id`、`instruction`、`depends_on`。受理分两阶段：先对临时投影跑现有 `validate_dependency`，再补步骤级检查（重复 `step_id`、空 instruction、步骤依赖指向本次提交之外）；全部通过才注册任务并入队，任一失败整单拒绝，不留半张图。

门控、级联取消、结果注入与播报全部沿用 `depends_on` 路径，Plan 不新增执行语义。根步骤之外的步骤停在 `blocked`，不占 runner 也不进入排队名额；根步骤超过排队上限时整单拒绝，不做部分受理。

`submit_plan` 本身是模型工具，不是北向能力；但 Plan 的大纲已定为目标态可见的一部分，落地时按根 [AGENTS.md](../../AGENTS.md) 的协议规则升 minor、加能力 `realtime.plan-graph` 并更新契约，见 [0013](../decisions/0013-async-text-planner.md)。

### 失败重规划只重算剩余

目标态下失败任务的直接与间接下游先按现有规则级联取消，gateway 再向规划者要一版只覆盖未完成部分的 Plan，已完成任务不重跑。

触发点固定在 gateway 的 backend 事件循环：livesched 推完失败终态与级联后返回 `GoalStalled(goal_id)`，gateway 拿目标、当前 revision（没有显式 revision 时是任务投影）和所有步骤的 `StepStatus` 调用 `replan`。livesched 不持有规划器，只报告「这个目标停住了」，调用端口不等于规划；用户主动取消不触发这个信号。

规划者只能改写未到终态的步骤，已 completed 的 `step_id` 原样保留为可依赖节点；failed/cancelled 的步骤既不能复用，也不能被新步骤依赖，否则整单拒绝。修订版按整图提交的同一套校验受理，已终态任务跳过，新步骤只对剩余部分生效。返回 `None`、报错或超过每个目标的 revision 上限时不重试，目标以失败收场，今天的行为不变。

第一版只落接口与触发点：`model` 与 `TextPlanner` 的 `replan` 都先返回 `None`，失败路径与今天一致；重规划接入时不用再改调度路径。

### 第一版不做

多子 agent 路由、`Decision` 接口与工具目录注入都不在规划者端口的第一版里。路由要放开「一会话一个子进程」的约束，`Decision` 是模型侧的另一类能力，工具目录是 `tool_aware` 的输入而不是端口本身；三者都不阻塞异步规划与整图提交。规划可见性不在「不做」之列：`goal.updated` 与目标大纲是目标态的一部分；第一版仍不做的是重规划进度的可见性与 Plan 跨重连恢复。

## 缺口已补：规划经端口接入

这一段记录「规划还挂在受理路径上」的缺口曾经是什么。现在 `ports/planner.mbt` 已提供 `PlannerPort`，`TaskRecord` 带 `plan_step_id`，目标记录保存 `submit_plan` 的 plan revision，整图提交与失败重规划触发点都已落地；`delegate_task` 只登记任务、不产生 revision，`current_plan` 按需投影出单步/多步视图，事件与时序不变。实现见 `planner/`、`livesched/plan.mbt` 与 `gateway/server.mbt`，验收结果见下面的「落地步骤」。

## 缺口已补：规划可见

规划可见性已经落地：`cmd/main` 装配 `TextPlanner`，实时模型的工具集是 `delegate_goal`、`get_agent_task_status`、`cancel_agent_task`，目标在规划期间处于 `planning`；`submit_plan` 与 `delegate_task` 都不注册。声明 `realtime.plan-graph` 的客户端从受理起收到 `goal.updated`，先显示「规划中」，再按全量大纲显示步骤与依赖；未声明的旧客户端行为仍回到 `v0.8.0`。实现见 [0013](../decisions/0013-async-text-planner.md) 与 `gateway/server.mbt` 的规划泵，验收见下面的「落地步骤」。

## 语音侧闭环缺口

规划对客户端已经可见，对语音还没有闭环：模型收不到「Plan 已就绪」的通知，读不到完整大纲，还会把播报节奏和工具标题当成事实说给用户。

真实语音验证暴露了五类问题：追问「第一步第二步第三步」答不出；状态查询只答「执行中」；模型声称「场景已清空」「柱础完成」；向外解释「约 60 秒播报一次」；取消后说不清任务做到哪、留下什么。此外同一句回答会因双转写重复一遍。这些是今天的缺口，不是目标态。

### 计划就绪后模型收不到通知

计划就绪只发北向 `goal.updated`，不进 `announcements`，也不进模型上下文；`delegate_goal` 的回执只说「规划将在后台进行」。模型因此永远不知道 outline 已经就绪，用户追问步骤时没有可读的来源。

目标态下 Plan 就绪是一次模型可见的注入：与大纲事件同源，给出步骤序号、instruction 摘要和状态，只注入一次；后续步骤变化发增量，不再整份重讲。

### 状态查询选错目标

无 id 时先取最近任务、再取最近目标：旧目标仍有任务时，新的 `planning` 目标永远查不到；`planning` 的 `steps` 为空，`running` 只说「正在执行」或复述工具标题，不给出当前步序号与剩余步；工具描述还写着 `delegate_task`。

目标态下无 id 的查询优先当前活跃目标（`planning`，或含未终态任务的目标），返回当前步与剩余步，而不是只回一个状态词。

### progress 与 result 未分离

ticker 的进展与最终结果共用 `send_background_result`，注入时统一加「[后台任务结果]」并按「事实材料」处理；progress 的 `step` 实际是 ACP 工具标题，于是「清空场景」「柱础完成」被模型当成事实播报。

目标态下 progress 与 result 是两种注入 kind：progress 只描述「还在做、做到哪」，result 才携带结论；progress 永不被框定为事实，也不覆盖最终结果。

### 播报节奏被模型当成事实

「约 60 秒播报」来自 ticker 的默认间隔（`gateway/health.mbt` 的 `default_progress_announce_ms`），不是提示词里的约定；模型从播报时序推断出这个周期，并主动向用户解释。

目标态下内部节流是网关实现细节，模型只按「现在有什么可说」决定是否开口，不向用户解释轮询或间隔。

### 双转写重复

`response.audio_transcript.*` 与 `response.text.*` 都归一成 assistant partial/final，两路同时到达时同一句回答会翻倍；`done` 事件还把 `transcript` 与 `text` 相加，单路也可能重复。

目标态下同一 response 只保留一路转写，按 response id 去重；`PlaybackClear` 之后迟到的 final 直接丢弃。落地前先用日志确认上游是否真的双路发送。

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

```mermaid
stateDiagram-v2
  [*] --> blocked
  blocked --> queued: 前置全部 completed
  blocked --> cancelled: 任一前置 failed 或 cancelled
  queued --> running: 有空闲 runner
  queued --> cancelled: 取消
  running --> completed
  running --> failed
  running --> cancelled: 取消
  completed --> [*]
  failed --> [*]
  cancelled --> [*]
```

前置全部 `completed` 才把任务从 `blocked` 提升为 `queued`；任一前置进入 `failed` 或 `cancelled`，它的所有直接与间接下游从 `blocked` 直接进 `cancelled`，不再执行。已经 `running` 的任务不因兄弟分支失败而回滚，按自己的终态收尾。

门控按并发设计，不按串行设计。当前默认同时运行 2 个任务（`gateway/health.mbt` 的 `default_max_running_tasks`），提升到 `queued` 的任务由空闲的 runner（执行任务的协程）取走，两条互不依赖的分支可以同时 `running`。`blocked` 任务不占 runner，只有转为 `queued` 才进入待运行队列，因此不会提前消耗并发名额；门控只回答「依赖是否满足」，并发上限仍由 runner 数量决定。用户主动取消后的现场保留、graceful 与强制销毁的区分不在门控范围内，见 [roadmap.md](roadmap.md#编排器演进) 的「取消保留现场」；级联取消仍只回答依赖是否还成立。

## 结果注入：下游起跑前写入上游结论

ACP（见[术语表](../reference/glossary.md)）子任务之间互不可见，上游结果必须由 livesched 在下游起跑前显式写进它的 instruction。

一个任务一个 ACP session，会话历史不跨任务共享（见 [backend.md](../architecture/upstream.md) 与术语表「子 agent」词条）。即使两个任务落在同一个子 agent 进程里，下游也看不到上游说过什么、改过哪些文件；「它应该知道」在 ACP 里不成立。

注入发生在 `blocked` 转 `queued` 之后、`submit` 之前，由 livesched 从同一张任务表读取上游 `text` 的结论摘要，并带上 `task:<task_id>` 结果引用，格式化成下游 instruction 的一部分。只注入三类东西：上游任务的 `task_id`、completed 的结论摘要、结果引用 `task:<task_id>`（不是文件产物或改动清单）。不注入流式增量、工具调用细节、权限对话和原始日志——它们不稳定、无界，会把下游 instruction 撑爆；也不注入其他并行分支的结果，避免任务之间形成隐式耦合。

注入有长度上限，超出截断并保留引用；下游需要更多细节时，仍通过结果引用回查同一张任务表。注入是一次性的：任务起跑后不再追加，保证下游看到的前置事实在它执行期间不变。

## 状态暴露：目标大纲与任务细节是两层视图

目标、依赖状态和结果都从 livesched 的同一份状态读出，客户端和语音不会各说各话。

目标态下有两层北向视图：`goal.updated` 给目标与大纲，`task.updated` 给单任务正文与进度。两者用 `goalId` 与可选的 `planStepId` 关联：大纲只列步骤状态与 instruction 摘要，不复制任务正文；结果摘要仍只在 `task.updated`。客户端用大纲画层级，用任务事件填细节，语音查询读同一份状态。

`status_json` 按任务在 `taskId`、`state`、`text`、`step` 之上输出 `goalId`、`dependsOn`、`dependencies[]`、`blockedBy`、`resultRef`：目标归属、前置列表与每个前置的满足状态（`blocked` 及仍未完成的前置）、终态结果摘要或引用。语音工具 `get_agent_task_status` 读同一份表，所以「到哪一步了」和界面上的进度不会各说各话。

北向 wire 已按根 AGENTS.md 的协议规则落地：版本升到 `0.8.0`，新增能力 `realtime.task-graph`，`task.updated` 携带 goal、依赖状态和结果引用。没有声明该能力的客户端不会收到 `blocked`，网关把该状态降级为 `queued` 并清空 `blockedBy`；声明了能力的客户端看到完整的前态。

目标级的 `goal.updated` 与 `realtime.plan-graph` 已在 `v0.9.0` 落地，旧客户端继续只收 `task.updated`，规划期间只保留语音回执；见 [0013](../decisions/0013-async-text-planner.md) 与 [contract](../contract/README.md)。

## 路由由网关门面承担，Decision 属上层

编排本身只到目标、依赖、门控与结果注入，规划经端口外置；路由属于网关，Decision 不进这一层。

按任务路由的多子 agent 已经落地（见 [backend.md](../architecture/upstream.md) 的「按任务路由」）：`PlanStep`、`TaskRecord` 与 `TaskJob` 带可选 `target`，`submit_plan` 步骤可指定 agent profile id；网关受理时把 `task_id → target` 登记到 `RoutingBackend`，由门面按 task id、request id 把 `submit` / `next_event` / `cancel` / `respond_permission` 送到对应进程。默认目标仍是会话原有的单后端，行为不变；未知 profile 或超过 `MAJIWARI_MAX_BACKENDS` 的目标降级到默认后端。livesched 只携带 `target`，不路由、不认识子进程；target 不进北向 wire。

`Decision` 接口（模型侧的高频小判断，见 [roadmap.md](roadmap.md) 的「决策与视觉」）仍不在本期。livesched 将来可以经 `ports/` 消费它，但目标编排不依赖它，也不把「判断该不该放行」交给模型；放行规则只由依赖与并发决定。

## 落地步骤

已完成数据形状、门控、注入与暴露之后，按中立文本模型、规划中状态、交办工具面、目标大纲可见、客户端渲染、失败退化、配置装配的顺序推进；每步都能单独验证，单任务路径全程保持今天的行为。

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
- [x] *中立文本模型端口与适配器*: `ports/llm.mbt` 定义 `LlmPort` 与消息、回复、失败类型，端口与类型里不出现厂商名；新建 `llm/` 模块实现 OpenAI 兼容的 chat completions，只接受 base URL、API key 与 model id，`planner/` 的 `TextPlanner` 实现 `plan`。
  - 判据：同一适配器只改 base URL 就能分别指向两个 OpenAI 兼容端点；注入假的 `LlmPort` 能让 `TextPlanner` 产出经 `normalize_plan` 通过的 Plan；HTTP 适配器对非 2xx、超时、坏 JSON 与缺字段都返回 `LlmFailure`。
  - 为什么：换文本模型只换配置，端口、模块名与默认常量都不该绑死一家厂商。
- [x] *规划中状态与后台规划*: 目标受理后进入 `planning`，gateway 新增规划协程在后台调用 `plan`，成功走整图受理，不阻塞 provider 读循环；单步与多步都由规划器决定。
  - 判据：`delegate_goal` 的受理回执立即返回；简单目标产出单步 Plan，复杂目标产出多步 Plan，实时模型没有任何参数参与这个判断；规划期间打断照常工作；Plan 入表后任务事件与今天一致。
  - 为什么：实时回路一旦等待规划，就回到了用实时模型出 Plan 的延迟；把单步/多步交回实时模型，则等于把拆解重新挂回对话回路。
- [x] *delegate_goal 与默认工具面*: 新增只含目标描述的工具并默认注册，默认工具集只有 `delegate_goal`、`get_agent_task_status`、`cancel_agent_task`；`delegate_task` 与 `submit_plan` 都不注册。
  - 判据：默认工具集精确为这三个；`delegate_task` 仍能被测试与单步退化直接调用，行为不变；显式装配 `model` 时 `submit_plan` 才可用；不存在规划器选择开关。
  - 为什么：实时模型只该决定「要办什么」，不该决定「怎么拆」或「拆成几步」。
- [x] *目标大纲事件与能力*: 新增 `goal.updated` 与能力 `realtime.plan-graph`，覆盖 `planning` / `planned` / `running` / 终态，携带全量 `steps[]` 与 `planVersion`；`task.updated` 增加可选 `planStepId`。
  - 判据：`planning` 的 `steps` 为空，`planned` 一次给出完整大纲，步骤状态变化重发全量快照；未声明能力的客户端收不到 `goal.updated`，`task.updated` 行为回到 `v0.8.0`；协议 minor 升版、[contract](../contract/) 事件表与迁移段、`Locked by` 测试在同一次落地改动里完成。
  - 为什么：规划不可见时，用户只能听到一句「正在规划」，无法判断目标被拆成了什么。
- [x] *客户端大纲渲染*: `web/` 客户端按 `goal.updated` 渲染目标状态与大纲树，规划中显示「正在规划」，执行中按 `planStepId` 把任务正文挂回节点。
  - 判据：规划中、已规划、执行中与终态四种视图都能显示；步骤状态更新时整份替换列表即可，不需要重连；未协商能力的旧客户端不渲染该区域也不报错。
  - 为什么：事件只有被客户端画出来，用户才真正看到规划；只发事件不改参考客户端等于没做完。
- [ ] *语音查询扩展*: `get_agent_task_status` 在规划中没有任务时返回目标状态与大纲，规划完成后同时给出大纲与步骤对应的任务，不新增语音工具；当前只有库级读取，真实语音尚未读到 outline。
  - 判据：规划中问「拆成几步」能读出大纲；规划完成后问「到哪一步了」能读出当前步与剩余步及对应任务；与客户端显示同源。
  - 为什么：语音是主要入口，查询读不到大纲就等于规划只对图形界面可见。
- [x] *规划失败退化*: 规划超时、报错、非法图或未配置文本模型时，把原目标登记为单步任务，并投影出 `planVersion = 0` 的一步大纲。
  - 判据：三个 `LLM_*` 键缺一时网关仍能交办并执行单步任务，大纲只有一项；文本模型返回 500 或超时后用户不必重说；退化路径不写 plan revision。
  - 为什么：规划是优化，不能成为交办的必要条件；退化也要保持同一份可见视图。
- [x] *配置读取与装配*: `cmd/main` 读 `LLM_API_KEY`、`LLM_BASE_URL`、`LLM_MODEL`，构造 OpenAI 兼容客户端与 `TextPlanner`；三者缺一时退回单步并打印一次原因，不内置默认 base URL。
  - 判据：三个键只从 `.majiwari/config.env` 与进程环境读取，key 不进日志；代码里不出现 `OPENROUTER_*`、厂商名默认常量或规划器选择开关；落地后把三个键登记进 [configuration.md](../reference/configuration.md)，OpenRouter 地址只作示例。
  - 为什么：默认行为必须可预测，部署不该再选「用哪家厂商」或「用哪种规划」。
- [x] *规划中取消*: `cancel_agent_task` 能取消尚在 `planning` 的目标，迟到 Plan 被丢弃。
  - 判据：取消后不再出现新任务或任务事件；`goal.updated` 发出 `cancelled` 终态。
  - 为什么：用户说停之后不能再冒出工作。
