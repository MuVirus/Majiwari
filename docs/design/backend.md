# backend：ACP agent 与语音-only 降级

所有 backend 实现同一个 `BackendPort`（`submit` / `cancel` / `respond_tool` / `respond_permission` / `respond_permission_for` / `finish_task` / `next_event` / `close`），网关只看端口。后两个是带默认实现的端口方法：单后端直接回写/空操作，路由门面覆写它们以按任务消歧和清理。

延伸阅读：

- ACP wire：[acp.md](acp.md)
- 系统总览：[README.md](README.md)

## ACP：真的会干活的 agent

ACP（Agent Client Protocol）是编辑器与编码 agent 之间的 JSON-RPC 协议。Majiwari 扮演 **client**：启动 agent 进程、创建会话、发送指令，把输出与权限请求翻译成 `BackendEvent`。客户端是工作区内的 fork `MuVirus/acp`（`acp/`）：为什么 fork、评测过哪些库见 [0007](../decisions/0007-acp-client-fork.md)，本地改动见 [`acp/PATCHES.md`](../../acp/PATCHES.md)，wire 行为见 [acp.md](acp.md)。

默认路径仍是一个会话一个子进程，一个任务一个 ACP session——任务间互不可见，指令必须自包含；stderr 必须排空，否则管道写满卡死；进程意外退出时在途请求全部报错，下次任务重拉新进程。按任务路由时，同一会话会按目标 agent 拥有多个子进程，但进程内仍是一任务一 session，规则不变。

## 按任务路由：`RoutingBackend` 门面

`gateway/routing.mbt` 的 `RoutingBackend` 实现同一个 `BackendPort`，替代注入 bridge 的单一后端；下游（livesched、provider pump、runner）看到的签名一字未变。内部持有会话原后端（`target=""`）和一张 `target → &BackendPort` 表：默认目标复用原后端，不额外建进程；非空目标由注入的 `BackendFactory` 用该目标作为 agent id 懒建一个独立 ACP 后端，各自按 profile 得到 command/model 与工作目录、各自的子进程和事件队列。

受理任务时网关在**同一个无 `await` 的区间**把 `task_id → backend 句柄` 绑定到门面，再让 job 入队：`BackendFactory` 同步，登记即按需建好目标进程。`submit` 与 `next_event` 都读这个已绑定句柄，不再临时解析或回退——否则 runner 的后台 `submit` 尚未建好后端时，先到的 `next_event` 会把事件挂到默认队列，目标进程无人消费而任务挂死。`cancel` 也按绑定句柄发送。

权限答复按 **(task id, request id) 复合键**回写：ACP 的 id 是 `"p-" + runtime_request_id_text(id)`，不同子进程都会发 `"p-1"`，单用 request id 会互相覆盖、把答复投错进程并让原权限永不结算。`next_event` 收到 `PermissionRequest` 时记下 `(task_id, request_id) → 产出它的后端`；livesched 的 `handle_tool_call` 调 `respond_permission_for(task_id, request_id, decision)`，答复后删路由项。北向 `permission.respond` 仍只有 request id（不改 wire），task id 来自 livesched 已有的任务上下文，不经模型工具参数或客户端事件。`finish_task` 在每个终态（完成/失败/取消）清掉该任务的路由与待答项，不等 `close()`，长会话不累积陈旧绑定。`respond_tool` 在 ACP 里是 no-op，安全但不路由。`close()` 关闭原后端与所有已建后端并清空全部路由表。

`target` 只能是握手时公布的 agent profile id（`GET /api/backends` 的 agent 列表）。未知 id、超过 `MAJIWARI_MAX_BACKENDS`（默认 4）、`factory` 失败，以及会话已关闭后的登记，都降级到会话默认后端：不新建进程、不报错也不崩，但会写服务端日志（仅含 `task_id`、`target` 与稳定原因 token，不含用户输入或 payload），并由 `degradations` 测试缝锁住。已在使用的目标不受后续超限影响。目标来自 `submit_plan` 步骤的可选 `target` 参数或规划器产出的 `PlanStep.target`，是模型侧/内部字段，不进北向 wire。门控、结果注入、取消与播报仍由 livesched 按依赖处理，门面只负责把一次后端调用送到正确的进程。详见 [../reference/configuration.md](../reference/configuration.md) 与 [livesched.md](livesched.md)。

## 默认与降级

默认 backend 是 `acp`：客户端不传 `session.hello.backend`、`MAJIWARI_BACKEND` 也未设置时选它。探测不到 ACP agent 命令时，这个**隐式默认**降级为 `none`（纯语音，不注册 `delegate_task`）；显式配置 `MAJIWARI_BACKEND=acp` 而命令不可用则拒绝启动，保留可用性门控。可用 id 由 `GET /api/backends` 公布，客户端按 id 选择，不传命令或参数。详见 [../contract/](../contract/) 与 [../reference/configuration.md](../reference/configuration.md)。

早期用于证明 `BackendPort` 形状的文本 LLM 基线已在实验阶段移除，理由见 [0009](../decisions/0009-remove-llm-backend.md)。

## 预热

会话建立就后台启动进程并完成 `initialize`，把 1–2 秒冷启动藏进用户说第一句话的时间里；失败不打扰，下次任务重试。

## 取消与现场封存

`cancel_agent_task` 的两种模式都只调 `BackendPort::cancel(task_id)`：ACP 侧对目标 session 发 `session/cancel`、把待批权限回答为 `cancelled`，子进程继续运行，其他任务不受影响。网关在取消瞬间封存最后已知 text/step，从目标与计划推导摘要，不等待收尾窗口。显式 `force = true` 只表示立即封存、不等收尾；会话后端与任务队列保持可用，同一会话后续任务照常执行，摘要标注残留未知。`close()` 只用于会话关闭（断线或进程退出），不是取消工具的一部分。这是模型工具参数，不是北向 wire 字段；真正的按需杀进程另议，见 [../plan/roadmap.md](../plan/roadmap.md)。

## 权限只翻译，不决策

网关把 `session/request_permission` 翻译成北向 `permission.request`：`toolCall.kind → operation`、`title → description`；`requestId` 由网关生成，不泄漏 ACP 细节。agent 没提供匹配选项就回 cancelled，绝不替用户批准。「记住」由 agent 自己实现，与网关侧 `allow_task` / `allow_session` 抑制相互独立。

## MCP 立场

`session/new` 的 `mcpServers` 固定为 `[]`，不注入不代理；agent 自己配置的 MCP 照常可用——首个任务可能暂时看不到 MCP 工具，下次任务恢复。agent 的权限策略也由它自己的配置决定，Majiwari 只在 agent 发来请求时询问用户。

## 工作目录

一个会话一个目录，握手选定、会话内不可换、不创建目录；agent 目录独立于 Majiwari 启动目录。**不是安全边界**——agent 以网关进程身份运行，要强隔离就上独立进程或容器。客户端怎么选目录由 [../contract/](../contract/) 的「工作目录选择」承诺，配置键见 [../reference/configuration.md](../reference/configuration.md)。
