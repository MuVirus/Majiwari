# backend：ACP agent 与语音-only 降级

所有 backend 实现同一个 `BackendPort`（`submit` / `cancel` / `respond_tool` / `respond_permission` / `next_event` / `close`），网关只看端口。

延伸阅读：

- ACP wire：[acp.md](acp.md)
- 系统总览：[README.md](README.md)

## ACP：真的会干活的 agent

ACP（Agent Client Protocol）是编辑器与编码 agent 之间的 JSON-RPC 协议。Majiwari 扮演 **client**：启动 agent 进程、创建会话、发送指令，把输出与权限请求翻译成 `BackendEvent`。客户端是工作区内的 fork `MuVirus/acp`（`acp/`）：为什么 fork、评测过哪些库见 [0007](../decisions/0007-acp-client-fork.md)，本地改动见 [`acp/PATCHES.md`](../../acp/PATCHES.md)，wire 行为见 [acp.md](acp.md)。

一个会话一个子进程，一个任务一个 ACP session——任务间互不可见，指令必须自包含；stderr 必须排空，否则管道写满卡死；进程意外退出时在途请求全部报错，下次任务重拉新进程。

## 默认与降级

默认 backend 是 `acp`：客户端不传 `session.hello.backend`、`MAJIWARI_BACKEND` 也未设置时选它。探测不到 ACP agent 命令时，这个**隐式默认**降级为 `none`（纯语音，不注册 `delegate_task`）；显式配置 `MAJIWARI_BACKEND=acp` 而命令不可用则拒绝启动，保留可用性门控。可用 id 由 `GET /api/backends` 公布，客户端按 id 选择，不传命令或参数。详见 [../contract/](../contract/) 与 [../reference/configuration.md](../reference/configuration.md)。

早期用于证明 `BackendPort` 形状的文本 LLM 基线已在实验阶段移除，理由见 [0009](../decisions/0009-remove-llm-backend.md)。

## 预热

会话建立就后台启动进程并完成 `initialize`，把 1–2 秒冷启动藏进用户说第一句话的时间里；失败不打扰，下次任务重试。

## 权限只翻译，不决策

网关把 `session/request_permission` 翻译成北向 `permission.request`：`toolCall.kind → operation`、`title → description`；`requestId` 由网关生成，不泄漏 ACP 细节。agent 没提供匹配选项就回 cancelled，绝不替用户批准。「记住」由 agent 自己实现，与网关侧 `allow_task` / `allow_session` 抑制相互独立。

## MCP 立场

`session/new` 的 `mcpServers` 固定为 `[]`，不注入不代理；agent 自己配置的 MCP 照常可用——首个任务可能暂时看不到 MCP 工具，下次任务恢复。agent 的权限策略也由它自己的配置决定，Majiwari 只在 agent 发来请求时询问用户。

## 工作目录

一个会话一个目录，握手选定、会话内不可换、不创建目录；agent 目录独立于 Majiwari 启动目录。**不是安全边界**——agent 以网关进程身份运行，要强隔离就上独立进程或容器。客户端怎么选目录由 [../contract/](../contract/) 的「工作目录选择」承诺，配置键见 [../reference/configuration.md](../reference/configuration.md)。
