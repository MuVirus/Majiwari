# 0013 — 规划默认由文本模型异步产出

- 状态：生效｜影响：../plan/orchestrator.md、../plan/roadmap.md、../plan/next-steps.md、../reference/glossary.md、../reference/configuration.md、../contract/、../architecture/scheduling.md、../architecture/session.md、../../ports/、../../gateway/、../../cmd/
- 日期：2026-12-08
- 相关：[0012-planner-port.md](0012-planner-port.md)、[0009-remove-llm-backend.md](0009-remove-llm-backend.md)、[0006-model-interface-layers.md](0006-model-interface-layers.md)

## 背景

让实时语音模型经 `submit_plan` 出 Plan，把拆解的 token 成本和多轮往返都绑在对话回路上；规划结果也只活在网关内部，用户看不到目标被拆成了什么。实时模型只该判断「用户要办一件事」，拆解交给便宜的文本模型在后台完成，livesched 拿到 Plan 再执行，用户和客户端能看见目标与规划大纲。

场景：用户说「先改接口再改页面，最后跑回归」。实时模型只调用 `delegate_goal` 交办整句；目标进入 `planning`，文本模型在后台产出三步依赖图；实时回路立刻用一句「正在规划」回应，不等待任何模型调用；客户端收到 `goal.updated`，先显示「正在规划」，规划成功后按大纲列出三个步骤及依赖。

## 实测

先查清传输与运行时，再定方案。检查命令为 `moon version`、`grep -n "async/http" realtime/moon.pkg gateway/moon.pkg`，并阅读 `~/.moon/lib/core/async/http/request.mbt` 与 `gateway/server.mbt` 的 `bridge`。

- 本机 `moon 0.1.20261126` 的 core async 自带 `moonbitlang/core/async/http`；源码里 `request_json`、`post_json` 与 `Client` 都是公开接口，调用形状为 `@http.post_json(url, body, headers~=...)`，返回响应头与已收集的 body。`url` 是普通参数，适配器可以把 base URL 指向任意 OpenAI 兼容端点，不需要为每个厂商写一套传输。
- `realtime/moon.pkg` 与 `gateway/moon.pkg` 都已声明 `moonbitlang/core/async/http` 并打开 `allow-experimental-packages`；gateway 的集成测试已用同一包的 `@http.get` 与 `@http.Server` 跑真实回环。
- `acp/` 的 `colmugx/reader@0.4.0` 只提供 IO 与进程管道，没有 HTTP 客户端；`moonbitlang/async@0.22.11` 只允许留在 `acp/`，不能与 core async 的 task group 互相嵌套。
- `gateway/server.mbt` 的会话桥已经用 `@async.with_task_group()` 与 `group.spawn_bg(no_wait=true)` 常驻 client / provider / announcer / flusher / ticker / runner 等协程；新增规划协程与现有 `goal_stall_pump` 同层，不需要新运行时。
- core async 提供 `@async.with_timeout`，可以在调用侧把一次规划限制在固定毫秒数内。
- 非异步方案没有必要：子进程 `curl` 会引入额外进程、参数转义与平台差异，系统库也没有稳定的 MoonBit 绑定；core async HTTP 已在仓库内可用，直接复用。

## 决定

1. 规划默认由文本模型异步产出，不再占实时模型。实时模型只交目标；一个目标是单步还是多步由规划器决定，实时模型不参与，也没有「单步/多步」参数。简单目标产出单步 Plan，复杂目标产出多步 Plan，两者走同一条受理路径。
2. 目标与规划大纲是北向可见的一等视图。新增服务端事件 `goal.updated` 与能力 `realtime.plan-graph`，让声明了该能力的客户端看到目标状态与该目标下全部步骤的大纲。这是 0.x 的客户端可见变更：落地时按当时的版本升 minor（今天为 `0.8.0` → `0.9.0`），加能力 ID，更新 `docs/contract/` 与锁定测试；本设计不改契约，具体执行放在落地步骤。
3. `goal.updated` 是目标级全量快照，客户端按 `goalId` 整份替换，与 `transcript.partial` 整行替换同一语义。字段为 `goalId`、`state`、`text`（目标原文，可截断）、`planVersion`（显式 Plan 从 1 起，单步退化与隐式投影为 0）、`steps[]`；每个步骤含 `stepId`、`taskId`（投影成任务前为空串）、`instruction`（截断摘要，只用于展示）、`status`、`dependsOn[]`。`steps` 的顺序是规划器给出的顺序，层级由 `dependsOn` 推导，不额外发 `depth`。
4. 目标状态只有 `planning`、`planned`、`running`、`completed`、`failed`、`cancelled` 六个稳定值。受理后立即发 `planning`（`steps` 为空）；Plan 入表后发 `planned`（全量大纲）；至少一个步骤开始后发 `running`；全部步骤到终态后聚合：任一 `cancelled` 为 `cancelled`，否则任一 `failed` 为 `failed`，否则 `completed`。步骤的 `status` 复用 `task.updated` 的稳定 token，不另造一套词表。
5. 执行中的步骤状态变化也发 `goal.updated`，仍是全量快照，并与 `task.updated` 共用每秒至多一条的合并节奏。`task.updated` 增加可选的 `planStepId`，客户端用 `goalId` + `planStepId` 把任务正文映射回大纲节点；`goal.updated` 只负责目标与大纲，不重复任务的 `text` 正文字段，结果摘要仍只在 `task.updated`。
6. 未声明 `realtime.plan-graph` 的旧客户端收不到 `goal.updated`，行为回到 `v0.8.0`：规划期间没有目标事件，只有语音回执；`task.updated` 的既有字段与状态不变，新增的 `planStepId` 被忽略即可。能力协商失败只降级，不断连。`realtime.plan-graph` 自带大纲的依赖语义，步骤状态可以直接出现 `blocked`，不要求客户端同时声明 `realtime.task-graph`。
7. 规划实现是 `planner/` 里的 `TextPlanner`，实现 `PlannerPort` 新增的 `plan` 方法。它只把目标拼成提示词、把返回的 JSON 解析成 `Plan`，再交给现有的 `normalize_plan` 与整图受理路径；单步与多步都从这里产出，`llm/` 不认识 Plan，`planner/` 不认识 HTTP。
8. 目标受理后进入 `planning`：目标记录已存在、任务尚未创建、Plan 未就绪。规划成功走现有的整图校验与提交路径，目标转为 `planned`，根步骤进队列；规划失败、超时、未配置文本模型或返回非法图时退化为单步整包执行，把原目标直接登记成一个任务，同时发一份只有一步的 `planned` 大纲（`planVersion = 0`），客户端不需要区分退化与正常规划。超时由 gateway 用 `@async.with_timeout` 包住一次 `plan`，默认 20 秒（`serve` 的 `plan_timeout_ms` 参数，测试可缩短），不新增配置键。退化后连准入名额都没有时，目标标为 `failed` 并按失败任务的播报路径说明原因。
9. `delegate_goal` 成为实时模型的默认交办工具；默认工具集只有 `delegate_goal`、`get_agent_task_status`、`cancel_agent_task`。`delegate_task` 不注册给实时模型，保留为内部受理路径，供测试与单步退化复用；`submit_plan` 默认不注册，也不随二进制发布：`normalize_plan` 与网关的 normalizer 钩子只是库/测试可选的受理路径，`cmd/` 不装配它。不存在规划器选择键，也不按会话选择。
10. `get_agent_task_status` 扩展已有输出而不新增语音工具：规划中没有任务时，它返回目标状态与规划大纲；规划完成后同时给出大纲与各步骤对应的任务。`cancel_agent_task` 在规划中取消目标而不是任务，目标转 `cancelled`，迟到的 Plan 直接丢弃。
11. 文本模型端口厂商中立：`ports/llm.mbt` 的 `LlmPort` 只定义 OpenAI 兼容的 chat completions 抽象——消息、回复、失败与超时，不出现任何厂商名、端点或鉴权方式。端口方法是最小请求-响应：`async fn complete(Self, request) -> Result[LlmReply, LlmFailure]`。`LlmMessage` 只有角色枚举（`system` / `user` / `assistant`）与 `content`，`LlmReply` 只有 `text` 与可选 `model`；`LlmFailure` 只有 `code`、`message`、`retryable`，`timeout` 是 `code` 的一个稳定取值，与 `ProviderFailure` 同形。`code` 不上 wire，也不复用北向错误码。工具、流式输出与多轮会话都不进第一版。
12. 适配器放在新模块 `llm/`，只接受三个部署参数：base URL、API key、model id。OpenRouter、DashScope 兼容模式与其他 OpenAI 兼容端点都只是部署配置，不是代码分支；模块名、类型名与默认常量里不出现厂商名。
13. 配置键厂商中立：`LLM_API_KEY`、`LLM_BASE_URL`、`LLM_MODEL`。三者缺一即视为未配置文本模型，所有目标走单步退化；不内置默认 base URL，避免把某家厂商的地址写成默认常量。文档可以拿 OpenRouter 的地址作示例，但示例不是默认值。主键仍是 `LLM_*`，也不引入 `MAJIWARI_PLANNER` 之类的规划器选择键；为兼容既有配置，读取时每个键缺失或为空会回退到对应的 `OPENROUTER_*`（`LLM_*` 优先），见 [../reference/configuration.md](../reference/configuration.md)。
14. 传输用 core async 的 `moonbitlang/core/async/http`，放在 `llm/` 模块内；规划协程在 gateway 现有的 core async task group 里启动。根 [AGENTS.md](../../AGENTS.md) 的 async 规则不变：默认 core async，`moonbitlang/async` 仍只在 `acp/`。落地时在 `moon.work` 与 `cmd/moon.mod` 加入 `MuVirus/llm`，并在根 `AGENTS.md` 的架构表补一行，声明它依赖 `MuVirus/protocol`、`MuVirus/ports` 与 core async HTTP；这是模块清单变化，不是 async 规则变化。
15. 与 0009 的边界：本决定不恢复被删除的 `llm` backend、`backend/llm.mbt` 或 `MAJIWARI_BACKEND=llm`。文本模型只服务规划，不进 `GET /api/backends`，不执行任务，也不产生北向枚举。

## 后果

- 实时回路的首句延迟与 token 成本不再随拆解复杂度增长；拆解质量由文本模型承担，失败时可以单步退化，用户不必重说。
- 规划从「网关内部状态」变成「用户可见的目标大纲」：客户端能显示规划中、已规划与逐步执行，语音查询能复述同一份大纲；不需要为看进度再问一遍「拆成了什么」。
- 新增 `ports/llm.mbt`、`llm/` 模块与 `planner/text.mbt`；`cmd/` 成为装配点：读三个中立配置键、构造 OpenAI 兼容客户端、注入 `TextPlanner`。
- livesched 的目标记录多一个 `planning` 状态与取消语义；任务状态机不变，`blocked` / `queued` 仍在 Plan 入表后才出现。
- 落地时要做一次 minor 升版：新增 `goal.updated`、能力 `realtime.plan-graph`、`task.updated` 的可选 `planStepId`，更新 `docs/contract/` 的事件表与迁移段，并用 `protocol/codec_test.mbt` 与 `gateway/integration_test.mbt` 锁定；本决定本身不改契约。
- 风险：全量重发大纲会让事件量随步骤数增长，靠与 `task.updated` 相同的合并节奏限制；`instruction` 摘要截断后可能不够解释步骤，客户端仍可从对应任务的 `text` 读到正文。
- 放弃：文本模型的流式输出、工具调用、重规划（`TextPlanner` 第一版 `replan` 仍返回 `None`）、规划结果跨重连恢复。
- 未做：工具目录注入、多子 agent 路由、`Decision` 接口。
