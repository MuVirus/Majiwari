# livesched：会话里的任务调度器

livesched（`MuVirus/livesched`）把一次会话里的任务生命周期、权限仲裁与播报调度收进一个不碰传输和音频的独立模块。

用户说「帮我把这个 bug 修了」：实时模型登记任务，立刻回一句「收到」，任务进有界队列后由后台慢慢执行；进度先攒着，到点合并成一句播报；要改文件时先向用户问一次权限。这条链上除了模型推理和工具执行，其余都是调度，归 livesched。

现在任务记录表、任务状态机、权限状态、播报队列和几条泵都挤在 `gateway/server.mbt` 共用的 `SessionFlow` 里（见 [workflows.md](workflows.md) 的「会话内的协程」），网关既做传输又做调度。拆开后，gateway 只保留 WS 握手、事件解码与写出；模型推理与工具执行仍在上游，livesched 是调度器，不是 agent runtime，见根 [AGENTS.md](../../AGENTS.md) 的「Current phase」。

## 它在进程里的位置

livesched 夹在 gateway（WS 与事件路由）和 backend（ACP 执行）之间，依赖方向固定为 `gateway → livesched → ports → protocol`：它只依赖 `protocol/` 的归一化事件类型和 `ports/` 的 `BackendPort` 等接口，不 import gateway，也不碰 websocket 或 http；gateway 是唯一持有 socket 的一层，gateway 与 realtime 仍是互不依赖的兄弟模块，见根 [AGENTS.md](../../AGENTS.md) 的架构边界表。

这张图给出调度在进程里的位置：客户端经 gateway 进入 livesched，再交给 backend / ACP agent 执行。

```text
客户端 ──WS──▶ gateway ──调度──▶ livesched ──BackendPort──▶ backend / ACP agent
   ▲              ▲                 ▲                          │
   └──北向事件────┴─────────────────┴──────────────────────────┘
```

livesched 不碰音频：上行音频由 `client_pump` 直连 provider，下行音频经网关的有界队列写出。实时性来自几条既定行为：受理即回执，语音不等执行；队列满直接报错，不阻塞实时连接；权限一次只问一个，串行仲裁；播报经队列合并，多条进展只说一次。这些都是调度职责，不是传输职责，所以能整体搬走，见 [workflows.md](workflows.md) 的任务派发与 [next-steps.md](../plan/next-steps.md)。

## 它管什么

livesched 管的是调度状态：任务记录表（`TaskRecord`，按受理顺序可查最近任务，取消时保留现场摘要与模式；术语见 [glossary.md](../reference/glossary.md)）、任务状态机（`queued` → `running` → 终态，取消优先）、目标记录与 plan revision、权限状态与审计、播报队列与合并，以及 `run_task` 的调度逻辑和 `status_json` / `cancel_json` 两个供语音工具使用的结果构造。

五条生命周期行为定义了它的职责：

- 受理回执：`provider_pump` 受理后立刻回执，模型马上说一句「正在处理」；真正的执行在后台协程里，语音环完全不等待。
- 队列有界：任务队列容量就是排队上限（默认 4，配置键见 [configuration.md](../reference/configuration.md)），满了直接回错误结果，不阻塞实时连接。
- 权限串行：权限用 `permission_lock` 串行化，一次只显示一个对话框，第二个需要批准的任务排队等待；`ask_permission` 与权限审计一并搬入。取消任务会把它挂起的权限请求按拒绝结算并释放锁，等待锁期间被取消的任务拿到锁后不再弹出过期提示。
- 进度合并：运行中的增量只标脏并 stage 进按任务 id 去重的进度窗口（`Scheduler::progress_buffer`），同一任务后来者覆盖前者，多步增量不重复。flusher 仍合并成至多一条 `task.updated`；`progress_ticker` 是唯一的播报时钟，窗口到期时 `take_progress_summary` 把整个窗口合成一条 `progress` 播报（多个任务/步骤合成一条，指令只写一次），不再逐条或逐任务新建 response。结果类保持自己的一轮播报：任务进入终态（completed/failed/cancelled）时，终态 emit 清掉该任务的 staged progress，`take_progress_summary` 也过滤终态任务，短任务在首个窗口到期前完成、结果之后都不再补播一句过期的「仍在后台执行」。单任务与多任务都取窗口里的最新 staged 文本，单任务沿用原有口播文案，多任务用合并摘要。
- 终态播报：`Scheduler` 保留任务的终态快照，`drain` 只丢音频与转写类事件，保留终态与 `blocked` 的 `TaskUpdated`，不改契约；即使 `interrupt` 前已入队，它们仍会在排空后回写客户端，界面不会停在 `running`，等待前置的节点也仍有 `blockedBy`。播报队列按 `kind` 区分 `progress` / `result` / `plan`：打断只丢弃进度类；进度文案明确写「这是进展，不是完成」，只有结果类才给「最终结果」措辞；`plan` 类不触发语音。

取消优先于完成或失败：状态表拒绝 `cancelled` 之后继续改写任务的正常更新，`all = true` 覆盖运行中、排队中与等待前置的任务，排队中的任务到达 runner 时被直接跳过。取消时立即封存现场：先把任务置为 `cancelled`，再按 goal/plan 与任务状态推导摘要写进 `text`（复用 `task.updated.text`，不加 wire 字段、不升版本），最后一次后端文本保留在 `TaskRecord.scene_text`，`step` 保留原动作；被中断的当前步记为「已中断」而不是「剩余」，事件与查询读到同一份快照。graceful 与 forced 都不等待收尾窗口、不接受迟到补写，取消后到达的后端文本事件一律不写 `scene_text`。`force` 只改变记录上的 `cancel_mode` 与回执措辞（立即封存、残留未知），不关闭会话后端、不杀进程，同一会话后续任务照常执行。取消不进入播报队列，摘要只通过状态查询读出。内部字段 `cancel_mode`、`cancel_reason`、`cancelled_at`、`completed_steps`、`remaining_steps` 记录模式与推导结果，查询工具可读，wire 不变。cancelled 记录随会话的 `TaskStore` 存活并在断线时一起丢弃，活跃期另按显式上限淘汰没有在等它的最旧归档。

## 接收 Plan：端口、投影与整图提交

规划不归 livesched，但它接收一张 Plan 并把它投影成任务。Plan 的跨边界类型与 `PlannerPort` 在 `ports/planner.mbt`；`planner/` 模块提供默认的 `TextPlanner`，只负责把目标拼成提示词、解析回复，并复用 `normalize_plan` 做形状校验。`submit_plan` 与 `normalize_plan` 只是库/测试可选的受理路径，不随二进制发布：`cmd/main` 只装配 `TextPlanner`，不提供 normalizer，网关因此不注册 `submit_plan`。规划不在受理路径上等待：`delegate_task` 直接登记任务并投影出隐式视图，`submit_plan` 只做同步归一化与校验，显式 revision 只来自它。

- **单步交办**：`delegate_task` 的受理只登记目标与一条任务，不产生 plan revision；`TaskRecord` 的 `plan_step_id` 取任务 id，`goal_id` 与 `depends_on` 仍是门控的唯一依据。事件形状、时序、播报与取消不变。
- **每步可选 target**：`PlanStep`、`TaskRecord` 与 `TaskJob` 带一个可选 `target`（空串为会话默认），由 `submit_plan` 步骤参数或规划器产出，经 `validate_plan` / `commit_plan` 原样传到任务记录与 job；门控和结果注入只看 `depends_on`，不解释 target。livesched 不认识路由后端：网关在 job 入队前把 `task_id → target` 登记到 `RoutingBackend`，由后者按 task id 把后端调用送到对应进程，见 [backend.md](backend.md)。target 不进北向事件、`status_json` 或契约。
- **整图提交**：`submit_plan` 是模型工具，不是北向能力。网关把参数收成 `Plan` 后先过规划者的形状校验，再交给 `Scheduler::validate_plan`：重复 `step_id` 或 `task_id`、空 instruction、指向本次提交之外或未知的依赖、环、与已有任务 id 冲突、超出准入名额都整单拒绝，不留任务记录，也不消耗 task id。全部通过后一次登记并只放行根步骤（无依赖进 `queued`，其余停在 `blocked`）。
- **回指与 revision**：目标记录保存 `goal_id`、描述和 `submit_plan` 的 plan revision 列表；只有整图提交与它受理的修订版追加 revision，当前 revision 指向正在执行的版本。`delegate_task` 只登记任务；同一目标由多次交办拼成时，`current_plan` 从现有任务投影出单步/多步视图（revision 记为 0），不写进历史，`plan_revision_count` 也只计显式提交。终止的任务经 `plan_step_id` 回指节点；`plan_step_id` 随 `task.updated` 发给客户端，也出现在 `status_json` 的步骤里。Plan 只存在于会话状态，随会话结束丢弃，不跨重连恢复。
- **目标大纲可见**：目标从受理起就是北向对象。`Scheduler::emit_goal_updated` 在目标状态或任一步骤变化时构造一份全量 `goal.updated`（`goalId`、`state`、`text`、`planVersion`、`steps[]`），并按目标记录上一次发送的签名去重，避免整图提交时每个步骤各发一遍。`planning` 的 `steps` 为空；`planned`/`running` 携带全部步骤的 `stepId`、`taskId`、`instruction` 摘要、`status` 与 `dependsOn`，层级由客户端按依赖推导。只有协商了 `realtime.plan-graph` 的会话才构造与发送：`Scheduler::new` 的 `expose_goals` 为假时整条路径不执行，旧客户端的事件流与时序保持 `v0.8.0`。终态由任务聚合：任一 `cancelled` → `cancelled`，否则任一 `failed` → `failed`，否则 `completed`；规划中取消目标会发一次 `cancelled`，迟到的 Plan 被规划泵丢弃。网关对 `goal.updated` 用非阻塞投递：下行队列满时把该目标最新一份快照存进待发槽，writer 每取走一条就补发，因此终态快照不会因背压丢失，provider 读循环也不会被阻塞。
- **失败重规划**：一个目标的所有任务都到终态且至少一个失败（或由失败级联取消）、且目标没有被用户取消过时，livesched 向 gateway 报内部信号（`GoalStalled`），gateway 拿目标、当前 revision（没有显式 revision 时是任务投影）与全部 `StepStatus` 调 `planner.replan`。用户主动取消（`cancel_agent_task`，含其下游级联）会在目标记录上置位 user-stop 标记：即使同一目标还有更早的失败任务，也不再报信号，避免重规划复活用户取消的工作。第一版 `model` 的 `replan` 返回 `None`，目标照旧以失败收场；返回 `Some(plan)` 时按同一套校验受理修订版，revision 必须为正且严格大于当前值，已 completed 的步骤跳过并保留为依赖，failed/cancelled 的步骤不能复用或被新步骤依赖，否则整单拒绝。修订版提交成功后与首次提交一样生成 `plan` 公告注入；第一版恒返回 `None`，因此重规划注入当前不可达。
- **计划就绪注入**：后台规划、`submit_plan` 的成功提交或单步退化完成后，`TaskStore::plan_ready_text` 生成一条 `plan` 类内部消息，列出编号步骤、`stepId`、instruction 摘要、依赖与当前可执行步骤；它由 gateway 放进播报队列，`announcer` 通过 `inject_context` 追加到模型上下文，不伴随 `response.create`，因此不触发语音回复。`inject_context` 先等当前 response 结束（至多 20 秒）再写 `conversation.item.create`，避免服务端拒绝 active response 期间的 item；等待超时后它仍可能被服务端拒绝，网关按 provider error 上报，注入不保证成功，但计划仍可由状态查询读到。`[内部提示]` 前缀只由这一层添加。计划只在就绪时注入一次，步骤变化不重发整份计划。


留在 gateway 的只有 socket 与 WS 握手、`client_pump` 的 decode、`writer_pump` 的写出，以及 bridge 的 task group；bridge 只负责把泵接起来，不持有任务状态。

## 它对 gateway 暴露什么

gateway 通过一组动作调用 livesched：每个动作都有明确的调用方和目的，接口只复用现有类型；新增的北向视图只有 `goal.updated` 这一个快照。

| 动作 | 谁调用 | 为什么 |
| --- | --- | --- |
| `submit` | gateway 收到工具调用时 | 受理一个任务，队列满时直接报错，不阻塞语音回路 |
| `next_job` | `tool_runner` | 取下一个任务，无任务时等待 |
| `on_backend_event` | backend 事件循环 | 把 backend 事件翻译成状态变化、北向事件或播报文本 |
| `handle_client_event` | `client_pump` | 处理权限回答、查询与取消这类调度相关事件 |
| `next_event` | `writer_pump` | 取下一个待写出的北向事件；音频事件不经过这里 |
| `await_permission` | 权限流程 | 等待权限决定，超时按拒绝处理 |
| `next_announcement` | `announcer` | 取下一个待注入语音对话的播报文本；`plan` 类走上下文注入，不触发回复 |
| `status_json` / `cancel_json` | 语音查询与取消工具 | 读同一张任务/目标表；查询接受 `goal_id`，无 id 时优先活动目标，返回编号步骤、当前步与剩余步；语音口播紧凑（目标状态 + 当前步 + 剩余步数 + 最多 3 个步骤标题），机器查询仍完整（`goal.steps[]` 保留完整大纲）；工具结果瘦身未完成；`planning` 只说「正在规划」，`cancelled` 沿用取消摘要不拉长；取消支持 `force` 参数（默认 graceful），回执区分「已取消」与「已强制取消（立即封存）」，查询读出摘要、已完成/剩余步骤与模式；取消不播报 |
| `emit_goal_updated` | gateway 受理、提交、退化和取消路径 | 发一份目标与大纲的全量快照；`expose_goals=false` 时直接返回 |

全程使用 core async，不引入 `moonbitlang/async`。签名草图与读法见[附录：接口草图](#附录接口草图)。

## 不做的事与未定问题

规划已外置到端口，路由也已落地但不搬进本模块：Plan 由 `planner/` 的实现产生，livesched 只校验、投影与执行——`blocked` 门控、级联取消、结果注入与状态暴露都在本模块内完成；按需分派给多个子 agent 由网关的 `RoutingBackend` 门面承担，livesched 只携带 `target` 值，见 [backend.md](backend.md) 与 [roadmap.md](../plan/roadmap.md) 的「编排器演进」。其余限制（任务不跨重连恢复）保持现状，见 [workflows.md](workflows.md) 与 [contract/](../contract/)。

终态修复已完成：打断排空会丢掉队列里尚未发送的终态 `task.updated`、让客户端界面停在 `running` 的问题已在本次迁移中解决；`blocked` 更新与终态同样保留，做法见「它管什么」的终态播报。

接口还有三处标「需确认」：`handle_client_event` 只收调度相关事件还是收全部客户端事件；`Scheduler` 实例由 gateway 持有还是经接口注入；livesched 是否在内部建 task group——嵌套调度有风险，倾向不建，由 gateway 的 bridge 继续托管泵。接口定稿前以附录草图为准，不写进契约。

## 附录：接口草图

下面是对外接口的 MoonBit 签名草图；它复用现有类型，不新增任何 wire 类型。

```moonbit
// 草图：会话一个实例，状态为任务记录表、任务队列、播报队列与权限状态。
pub struct Scheduler {
  // 任务记录表、任务队列、播报队列、权限状态
}

// 受理一个任务；队列满时直接报错，不阻塞语音回路。
pub async fn Scheduler::submit(self : Scheduler, task_id : String, instruction : String) -> Unit
// tool_runner 取下一个任务；无任务时等待。
pub async fn Scheduler::next_job(self : Scheduler) -> TaskJob?
// backend 事件翻译成状态变化、北向事件或播报文本。
pub async fn Scheduler::on_backend_event(self : Scheduler, event : @ports.BackendEvent) -> Unit
// 客户端事件里与调度有关的部分（权限回答、查询与取消）。
pub async fn Scheduler::handle_client_event(self : Scheduler, event : @protocol.ClientEvent) -> Unit
// 下一个待写出的北向事件；音频事件不经过这里。
pub async fn Scheduler::next_event(self : Scheduler) -> @protocol.ServerEvent?
// 等待权限决定；超时按拒绝处理。
pub async fn Scheduler::await_permission(self : Scheduler, request_id : String) -> @ports.PermissionDecision
// 下一个待注入语音对话的播报文本。
pub async fn Scheduler::next_announcement(self : Scheduler) -> String?
// 语音查询与取消工具的结果构造。
pub fn Scheduler::status_json(self : Scheduler, task_id : String?) -> String
pub fn Scheduler::cancel_json(self : Scheduler, task_id : String?, all : Bool) -> String
```

读法：`Scheduler` 一个会话一个实例，取代原先散在 `SessionFlow` 里的调度部分；`TaskJob`、`TaskRecord`、`@ports.BackendEvent`、`@ports.PermissionDecision`、`@protocol.ClientEvent` 与 `@protocol.ServerEvent` 都是现有类型的搬家或复用，wire 形状不变。上表按「谁调用、为什么」列出这些签名，签名本身不是契约，定稿后才进 [contract/](../contract/)。

## 附录：模块声明

根 `moon.work` 的 `members` 增加 `./livesched`；新建 `livesched/moon.mod`，`gateway/moon.mod` 增加对新模块的依赖：

```toml
# livesched/moon.mod
name = "MuVirus/livesched"
version = "0.1.1"
preferred_target = "native"
supported_targets = "native"
description = "In-session realtime task scheduling"

import {
  "MuVirus/ports@0.1.1",
  "MuVirus/protocol@0.1.1",
}

# gateway/moon.mod 的 import 增加一行
"MuVirus/livesched@0.1.1",
```

livesched 拆分本身没有 wire 变化，按 [根 AGENTS.md](../../AGENTS.md) 的 0.x 协议规则只做 patch 级版本处理；根架构表增加 livesched 一行，owns 写「会话内实时任务调度」，may depend on 写 `MuVirus/protocol` 与 `MuVirus/ports`。目标大纲可见是后续的 `0.9.0` minor 变更：新增 `goal.updated`、能力 `realtime.plan-graph` 与 `task.updated.planStepId`，契约表与锁定测试同步更新。
