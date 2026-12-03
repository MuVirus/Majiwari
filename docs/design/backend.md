# backend：从 LLM 基线到 ACP agent

所有 backend 实现同一个 `BackendPort`（`submit` / `cancel` / `respond_tool` / `respond_permission` / `next_event` / `close`），网关只看端口。

延伸阅读：

- LLM wire：[llm.md](llm.md)
- ACP wire：[acp.md](acp.md)
- 系统总览：[README.md](README.md)

## LLM：一致性基线，不是 agent

LLM backend 刻意最小——不拼对话历史（每次 `submit` 只发 system + 一条 user 消息，多轮上下文属于网关）、无工具、不重试，用来证明端口形状对、可离线用假 HTTP server 测。工具调用和权限流程由 ACP backend 承担。换 base URL 就是换 provider。

## ACP：真的会干活的 agent

ACP（Agent Client Protocol）是编辑器与编码 agent 之间的 JSON-RPC 协议。Majiwari 扮演 **client**：启动 agent 进程、创建会话、发送指令，把输出与权限请求翻译成 `BackendEvent`。客户端是工作区内的 fork `MuVirus/acp`（`acp/`）：为什么 fork、评测过哪些库见 [0007](../decisions/0007-acp-client-fork.md)，本地改动见 [`acp/PATCHES.md`](../../acp/PATCHES.md)，wire 行为见 [acp.md](acp.md)。

一个会话一个子进程，一个任务一个 ACP session——任务间互不可见，指令必须自包含；stderr 必须排空，否则管道写满卡死；进程意外退出时在途请求全部报错，下次任务重拉新进程。

## 预热

会话建立就后台启动进程并完成 `initialize`，把 1–2 秒冷启动藏进用户说第一句话的时间里；失败不打扰，下次任务重试。

## 权限只翻译，不决策

网关把 `session/request_permission` 翻译成北向 `permission.request`：`toolCall.kind → operation`、`title → description`；`requestId` 由网关生成，不泄漏 ACP 细节。agent 没提供匹配选项就回 cancelled，绝不替用户批准。「记住」由 agent 自己实现，与网关侧 `allow_task` / `allow_session` 抑制相互独立。

## MCP 立场

`session/new` 的 `mcpServers` 固定为 `[]`，不注入不代理；agent 自己配置的 MCP 照常可用——首个任务可能暂时看不到 MCP 工具，下次任务恢复。agent 的权限策略也由它自己的配置决定，Majiwari 只在 agent 发来请求时询问用户。

## 工作目录

一个会话一个目录，握手选定、会话内不可换、不创建目录；agent 目录独立于 Majiwari 启动目录。**不是安全边界**——agent 以网关进程身份运行，要强隔离就上独立进程或容器。客户端怎么选目录由 [../contract/](../contract/) 的「工作目录选择」承诺，配置键见 [../reference/configuration.md](../reference/configuration.md)。
