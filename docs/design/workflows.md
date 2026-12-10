# 端到端工作流

一次交互走四条工作流：语音实时交互、任务派发、任务状态与播报、ACP 执行，全部由会话内的协程模型驱动。系统为什么分层见 [README.md](README.md)；事件的 JSON 形状与字段承诺见 [../contract/README.md](../contract/README.md)；provider wire 见 [dashscope.md](dashscope.md)，ACP wire 见 [acp.md](acp.md)，backend 设计理由见 [backend.md](backend.md)，provider 适配理由见 [realtime.md](realtime.md)。

## 会话内的协程

一个 WS 会话由 `gateway/server.mbt` 的 `bridge` 启动一组常驻协程（泵，pump），四条工作流都是它们之间的协作：

```text
client_pump       读客户端事件：音频直通 provider；interrupt 取消上游并排空旧音频
provider_pump     读上游事件：归一化事件进出站队列；受理 delegate_task 等工具调用
writer_pump       把出站队列发给客户端；队列有界 256 条，慢客户端反压 provider 读取
tool_runner ×N    从任务队列取任务，驱动 backend.submit 直到终态（默认 N=2）
announcer         逐轮注入语音对话：结果各一轮，同一窗口的进展合成一轮
progress_flusher  每 1 秒把运行中任务的脏进度合并成至多一条 task.updated
progress_ticker   每 60 秒把进度窗口合成一条进展播报放进队列
goal_stall_pump   目标停住后取内部 GoalStalled 信号，调用 planner.replan；第一版返回 None
backend.warmup/run  会话建立即预热 backend；run 托管 backend 内部循环直到会话结束
```

泵之间共享一个 `SessionFlow`：出站队列、任务记录表（`TaskRecord`，按受理顺序可查最近任务）、目标与 plan revision、播报队列、权限状态，以及注入的 planner 与共享的 task 序号。这些调度状态是要搬进 livesched 的部分（见 [livesched.md](livesched.md)）；MoonBit 协程在 await 点交错，跨多条帧或多个 await 的序列（写上游、审计行、权限对话框）用互斥锁串行化，其余共享状态依赖协作式调度的让出点保证。

## 工作流一：语音实时交互

```text
客户端                    网关                              上游 provider
  │ session.hello          │                                 │
  │───────────────────────▶│ 校验版本/backend/工作目录/限额      │
  │                        │ 打开 provider、注册任务工具、预热    │
  │ ◀───session.ready─────│                                 │
  │                        │                                 │
  │ input.audio.append ×N  │                                 │
  │───────────────────────▶│ send_audio（不排队，TCP 背压）      │
  │                        │────────────────────────────────▶│
  │                        │ ◀── Interrupted ────────────────│ 服务端 VAD：用户开始说话
  │ ◀──playback.clear─────│     reason=user_interruption    │
  │ ◀─transcript.partial──│ ◀── TranscriptPartial ──────────│ 累计值，客户端整行替换
  │                        │ ◀── AudioDelta ×N ──────────────│
  │ ◀───audio.delta ×N────│      经 256 条有界出站队列           │
  │ ◀─transcript.final───│ ◀── TranscriptFinal ────────────│
  │                        │                                 │
  │ session.interrupt      │                                 │
  │───────────────────────▶│ provider.interrupt()            │
  │                        │ 排空出站队列中旧回复的音频           │
  │ ◀──playback.clear─────│     reason=client_interrupt     │
```

- 上行不排队：`client_pump` 把音频直接交给 provider，靠 TCP 背压；下行经有界队列，写慢的客户端阻塞 provider 读取而不是无限占内存。
- 打断有两条触发路径：服务端 VAD 判定用户开口（`user_interruption`），或客户端主动发 `session.interrupt`（`client_interrupt`）。网关侧顺序固定：取消上游当前回复 → 排空队列中该回复的旧 `audio.delta` → 回 `playback.clear`。排空同时丢掉播报队列里的进度类播报（它们属于被打断的回复），结果类播报保留；后台任务不受影响，见工作流三。
- 会话关闭即关闭上游，不留孤儿会话；上游断开发 `provider_unavailable`（`retryable = true`），重连是新会话，见 [../contract/README.md](../contract/README.md) 的「断线与重连」。
- 适配器层面为什么转写统一为累计值、打断为什么只看适配器自己的状态，见 [realtime.md](realtime.md)。
- 同一 response 的 assistant 转写只保留一路：`response.audio_transcript.*` 优先，为空时才取 `response.text.*`，同一 response id 的 final 只发一次。`playback.clear` 之后迟到的 final 直接丢弃，不新开一行。上游是否真的双路发送尚未用日志确认，去重按幂等实现。

## 工作流二：任务派发

客户端不能直接派任务：用户说出目标，实时模型调用默认工具 `delegate_goal`，只带一句目标描述。网关立即回执并把目标登记为 `planning`，后台规划泵经文本模型产出一张 Plan，再交给与 `submit_plan` 相同的整图校验与提交路径；实时回路从不等待规划。`delegate_task` 不再是模型工具，只作内部受理路径供测试与单步退化复用；`submit_plan` 与 normalizer 只在库/测试装配里出现，不随二进制发布。

```text
实时模型           provider_pump          任务队列(4)      tool_runner ×2        backend
  │ delegate_task    │                       │                │                   │
  │─────────────────▶│ 解析 instruction        │                │                   │
  │                  │ try_put(t-N) ────────▶│                │                   │
  │ ◀──受理回执───────│ task_updated(queued)  │                │                   │
  │ ◀──口头确认───────│                       │     get()      │                   │
  │                  │                       │───────────────▶│ task_updated(running)
  │                  │                       │                │ submit() ────────▶│
  │                  │                       │                │ ◀──事件流─────────│
```

- `provider_pump` 受理后立刻回执，模型马上说一句「目标已受理，正在规划」或「将直接执行」；真正的规划在 `plan_pump` 协程里进行，语音环完全不等待。带前置的步骤要等 Plan 入表后才出现，模型不会把规划中的目标说成正在处理。
- `delegate_goal` 先发 `goal.updated(planning, steps=[])`，再让后台规划；规划成功时提交整图并发 `planned` 的全量大纲，失败、超时、未配置文本模型或非法图时退化为单步任务，发一份 `planVersion = 0` 的一步大纲。退化后连准入名额都没有时目标标为 `failed`，并按失败任务的播报路径说明原因。
- 计划就绪后，网关向实时模型注入一条 `plan` 类内部消息：编号步骤（stepId、instruction 摘要、依赖）与当前可执行步骤。后台规划、`submit_plan` 的成功提交与单步退化共用这一路径；`goal_stall_pump` 的 replan 返回新 Plan 时也走同一路径，但第一版 `model` 的 `replan` 恒为 `None`，所以重规划实际暂未注入。消息经 `inject_context` 走 `conversation.item.create` 而不伴随 `response.create`，因此不触发语音回复；`inject_context` 会先等当前 response 结束再写，避免被服务端拒绝，等待上限 20 秒。超时后仍可能被服务端以 active response 拒绝，网关把它作为 provider error 上报，因此注入不保证成功；计划本身保留在会话状态里，仍可由状态查询读到。只在计划就绪时注入一次，不随每次步骤变化重发。
- `delegate_task` 只登记目标与一条任务，不产生 plan revision，也不等待规划模型：任务带 `plan_step_id`，`goal_id` 与 `depends_on` 不变。它不注册给实时模型，事件形状与时序与旧的单任务路径一致；内部测试与单步退化直接复用它。
- `submit_plan` 是整图受理：根步骤（无依赖）进 `queued`，其余停在 `blocked`，不占 runner；根步骤超过准入名额时整单拒绝，不做部分受理。步骤 id 由作者给出，任务 id 由服务端分配，任务经 `plan_step_id` 回指节点；Plan revision 只留在会话状态里，大纲经 `goal.updated` 上 wire。受理回执按投影区分：全部根步骤才说「开始执行」，含等待前置的步骤时说「部分步骤在等待前置」。
- 目标记录在首次受理时创建；只有显式 Plan（`submit_plan` 或后台规划结果，含其修订版）追加 revision，当前 revision 指向正在执行的版本。`delegate_task` 与单步退化不产生 revision；没有显式 revision 的目标由现有任务投影出单步/多步视图，投影不写进历史；所有步骤到终态后 Plan 仍保留，供状态查询和后续重规划读取。
- `goal.updated` 是目标级全量快照，只有协商了 `realtime.plan-graph` 的客户端会收到。它带 `goalId`、`state`、`text`、`planVersion` 与全量 `steps[]`（每步 `stepId`、`taskId`、`instruction` 摘要、`status`、`dependsOn`）；客户端按 `goalId` 整份替换，层级由依赖推导。`task.updated` 的 `planStepId` 把任务正文挂回节点。未声明能力的旧客户端行为回到 `v0.8.0`，规划期间只有语音回执。下行有界队列满时，网关按 `goalId` 暂存该目标最新一份快照，writer 腾出空位后补发；终态快照不会因背压丢失，provider 读循环也不被阻塞。
- 任务队列容量就是排队上限（默认 4，配置键见 [../reference/configuration.md](../reference/configuration.md)）：满了直接回错误结果，模型向用户解释，不阻塞实时连接。等待前置的任务也占用同一准入名额，但不进入 runner 队列。
- 运行中的任务与语音完全解耦：用户照样说话、打断、派新任务；被打断的只是语音回复，任务照常执行。
- 带 `depends_on` 的任务先停在 `blocked`：不占 runner、不进入待运行队列。前置全部 `completed` 后提升为 `queued`；任一前置 `failed` 或 `cancelled` 时，它的直接与间接下游从 `blocked` 直接 `cancelled`，不再执行。已经 `running` 的兄弟分支不回滚，按自己的终态收尾。门控只按依赖决定放行，不按串行牺牲并发。
- 提升为 `queued` 后、`submit` 之前，livesched 按依赖读取上游终态结果，把上游 `task_id`、截断后的结论摘要和 `result_ref` 写进下游 instruction；流式增量、工具细节、权限对话、原始日志和其他并行分支的结果都不注入。注入有长度上限，超出截断但保留引用，且只在起跑前做一次。
- `instruction` 仍需自包含：ACP 任务之间互不可见，见 [backend.md](backend.md)；livesched 只补前置任务的终态结论，不替模型补业务上下文。

## 工作流三：任务状态与播报

```text
blocked ──前置全部 completed──▶ queued ──▶ running ──▶ completed / failed
   │                              │           │
   │ 任一前置 failed/cancelled     │ 取消       │ 取消
   ▼                              ▼           ▼
cancelled ◀───────────────────────┴───────────┘
```

- 状态存在 `TaskRecord` 表里。生命周期转换（`blocked`/`queued`/`running` 开始/终态）立刻发 `task.updated`；运行中的增量只标脏，由 `progress_flusher` 每秒合并成至多一条——客户端不能假设每个后端增量对应一条事件。同一增量同时 stage 进按任务 id 去重的进度窗口：同一任务后来者覆盖前者，不同任务各占一行，直到窗口到期才合成一条进展播报。
- 目标视图存在同一张表的目标记录里。每次步骤状态变化，livesched 重算目标状态并发一份全量 `goal.updated`：`planning` 时 `steps` 为空，`planned`/`running` 带完整大纲，全部步骤到终态后聚合为 `cancelled`（任一取消）、`failed`（否则任一失败）或 `completed`。整图提交会为每个步骤发 `task.updated`，目标快照按签名去重，只发一次。
- `task.updated` 同时携带目标归属、前置列表、仍未完成的前置（`blockedBy`）、终态结果引用（`resultRef`）和回指大纲的 `planStepId`，客户端与 `status_json` 从同一张表读出同一份状态。
- `get_agent_task_status` 读同一张表，接受 `task_id` 或 `goal_id`。无 id 时优先最近的活动目标（`planning`/`planned`/`running`），避免旧任务遮住新目标；`list_all` 返回最近 20 条任务。任务视图带 `goalId`、每条前置的 `state` 与 `satisfied`、`blockedBy` 和 `resultRef`；cancelled 任务额外带摘要（`text`）、`cancelMode`、`cancelReason`、`cancelledAt`、`completedSteps`、`remainingSteps` 与保留的 `sceneText`，所以「做到哪、留下什么」能直接读出。目标视图返回 `planVersion`、编号步骤、每步状态、当前步与剩余步，取消的目标另有 `cancelSummary` 与 `cancelMode`；规划中明确回答「正在规划，尚未拆步」，而不是只回一个状态词。给模型朗读的 `message` 是紧凑摘要：目标状态 + 当前步 + 剩余步数 + 最多 3 个步骤标题，不再逐条念完整大纲；机器字段 `goal.steps[]` 仍保留全部步骤，客户端与语音查询读到的是同一份状态但不同详略。用户语音问「拆成几步」「到哪一步了」时，模型拿到的是与客户端同一份状态。
- `cancel_agent_task` 先把任务标记为 `cancelled`，再调 `backend.cancel`：状态表拒绝 `cancelled` 之后继续改写任务的正常更新，所以完成或失败永远竞争不过取消。取消瞬间即封存：先置终态再按 goal/plan 推导摘要，当前步记为「已中断」而不是「剩余」，同一份快照进 `task.updated.text` 与状态查询；graceful 与 `force = true` 都只发一次 ACP `session/cancel`、不等收尾窗口、不接受迟到补写，取消后到达的文本事件不写 `scene_text`。`force` 只是立即封存并标注「残留未知/可能留下部分产物」，不关闭会话后端，同一会话后续任务照常执行；回执分别写「已取消」与「已强制取消（立即封存）」。两种模式由内部 `cancel_mode` 区分，摘要复用 `task.updated.text`，不改北向 wire。`all = true` 覆盖运行中、排队中和等待前置的任务；排队中的任务到达 runner 时被直接跳过，等待前置的任务从 `blocked` 直接改为 `cancelled`，其下游同样级联取消并各自写摘要——摘要按编号列出每步状态，所以「等待的前置已消失」不会被一个光秃秃的 `cancelled` 掩盖。规划中的目标取消后仍可读到「尚未拆步」。取消同时置位目标级 user-stop 标记：该目标即使还有一个更早的失败任务，也不再报 `GoalStalled`，避免重规划复活用户取消的工作。被取消任务的未回答权限请求按拒绝结算（`permission.resolved` 的 `source = "cancelled"`），`permission_lock` 立即释放，下一个任务的权限提示不必等 60 秒超时；取消发生在等待锁期间时，拿到锁后先发现任务已取消，不再弹出过期对话框。取消不进入播报队列，摘要只通过 `get_agent_task_status` 等状态查询读出。
- 失败收尾后 livesched 检查目标：所有任务都到终态且至少一个失败（或由失败级联取消）、且目标没有被用户取消过时，向 gateway 发内部 `GoalStalled` 信号。`goal_stall_pump` 拿目标、当前 revision（没有显式 revision 时是任务投影）与全部 `StepStatus` 调 `planner.replan`；第一版 `model` 的 `replan` 返回 `None`，目标以失败收场，行为与今天一致。返回修订版时按整图提交同一套校验受理，revision 必须为正且严格大于当前值，已 completed 的步骤不重跑并保留为依赖；failed/cancelled 的步骤不能复用或被新步骤依赖，否则整单拒绝。修订版提交成功后与首次提交一样生成 `plan` 公告注入；由于第一版恒返回 `None`，这条注入路径当前不可达。
- 结果播报走播报队列：`announcer` 逐条取出，排队期间同一类别的多条合并成一条注入；`send_background_result` 等当前 response 结束（至多等 20 秒）后，以普通 message 加专用 instructions 注入，并带 `tool_choice = "none"`，防止播报本身又触发一轮工具调用。`plan` 类消息改走 `inject_context`，不触发语音，同样先等当前 response 结束（至多 20 秒）再注入。为什么分两条注入路径，见 [realtime.md](realtime.md)。
- 周期进展：`progress_ticker` 每 60 秒（唯一播报时钟）把整个进度窗口合成一条进展播报放进同一队列；多个任务/步骤合并成一条，同一任务不重复，合并后的提示指令只写一次；有未回答的权限提示时暂停注入，避免盖住对话框。进展文案取 plan step（stepId/instruction/状态），不把 ACP 工具标题当成步骤；单任务沿用原有文案，注入指令明确写「这是进展，不是完成，不得声称任务已完成」，只有结果注入才带「最终结果」措辞。结果不参与窗口：短任务在首个窗口到期前完成，仍只播报结果，不会多说一句过期的进展。
- 可观测计数：gateway 在会话边界用 `CountingProvider` 包住 provider，按会话累计 `contextInjections`（上下文注入次数）、`spokenAnnouncements`（合并后的播报轮数）、`toolOutputs`（工具输出次数）与 `injectedChars`（注入文本字符数），会话结束时写一行 stderr 日志。上游归一化事件流不带 token 用量（DashScope 的 `response.done` 只当轮次边界），所以这四个都是代理计数，**不是 token 计数**；只记数量与字符数，不记用户输入、密钥、音频或注入文本本身。
- 打断排空（工作流一）只丢音频与转写类事件，终态与 `blocked` 的 `task.updated` 保留：即使 `interrupt` 前已入队，它们仍会在 `drain` 后回写客户端，界面不会停在 `running`，等待前置的节点也不会从计划图上消失（`blocked` 是唯一携带 `blockedBy` 的事件）。状态表与结果播报照常，进度类播报则在打断时清掉；取舍见 [livesched.md](livesched.md) 的「不做的事与未定问题」。

## 工作流四：ACP 执行

一个会话一个 agent 子进程，一个任务一个 ACP session；wire 细节与字段见 [acp.md](acp.md)。

```text
gateway（backend/ACP 适配器）                 agent 子进程（如 opencode acp）
  │ initialize（20 秒超时）                    │
  │─────────────────────────────────────────▶│   每个进程一次
  │ session/new {cwd=会话工作目录}（30 秒）      │
  │─────────────────────────────────────────▶│   每个任务一次
  │ session/set_config_option（15 秒）        │   仅当配置了 MAJIWARI_ACP_MODEL
  │─────────────────────────────────────────▶│
  │ session/prompt（无超时，可跑数分钟）         │
  │─────────────────────────────────────────▶│
  │ ◀── session/update: agent_message_chunk ──│   → TextDelta → 进度合并/累积
  │ ◀── session/update: tool_call 的 title ───│   → Progress → task.updated 的 step
  │ ◀── session/request_permission ───────────│   → 北向 permission.request → 用户
  │ ◀── response {stopReason} ────────────────│   → TextDone + Completed
```

- 进程生命周期由 `run` 托管：`warmup` 在会话建立时后台启动进程并完成 `initialize`，把 1–2 秒冷启动藏进用户说第一句话的时间里；子进程的 stdout/stderr 由 fork 读取并排空，stderr 写满会卡死。
- 通知按 `sessionId` 反查所属任务后分发；未知 session 的通知忽略，未知的 `sessionUpdate` 类型忽略——ACP 会加新类型，旧客户端必须继续工作。
- 权限请求由 `permission_lock` 串行化：一次只显示一个对话框，第二个需要批准的任务排队等待，其余照常运行。回答按 decision 依次尝试 agent 提供的选项，没有匹配项回 `cancelled`，绝不默认批准。取消任务时，该任务未回答的权限请求按 ACP 要求回 `cancelled`；北向对应一条 `permission.resolved`（`decision = deny`、`source = cancelled`），客户端据此关闭对话框，锁随之释放。
- 子进程意外退出不结束会话：在途请求全部以错误结束，下一个任务重新拉起新进程。会话关闭时取消所有 turn、关掉子进程 stdin 等它读到 EOF 自行退出、关闭所有任务队列。
- 定位与理由（为什么 fork ACP 客户端、MCP 立场、权限只翻译不决策）见 [backend.md](backend.md)。

## 已知限制

- 任务与状态只属于当前会话，重连不恢复；这是 [../contract/README.md](../contract/README.md) 的承诺而不是缺陷。
- 打断排空丢弃终态 `task.updated` 的限制已解决：livesched 保留终态快照，终态与 `blocked` 事件经 `drain` 后仍回写客户端，见工作流三与 [livesched.md](livesched.md)。
- 一个会话一个 agent 子进程，任务并发受默认参数限制（排队 4、同时执行 2）；并发上限与进度间隔都可用配置键调整。任务按依赖门控，但还没有按任务选择子 agent 的路由：所有任务交给会话选定的那个 backend。
