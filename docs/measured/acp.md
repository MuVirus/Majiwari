# ACP backend：帧序列与事件翻译

这一页管 ACP 上游的实测事实：帧序列与超时、通知与 `sessionUpdate` 映射、权限翻译、`session/cancel` 行为、命令解析，以及与官方规范的逐项对照。

延伸阅读：

- 设计理由：[upstream.md](../architecture/upstream.md)
- 配置：[../reference/configuration.md](../reference/configuration.md)
- 契约：[../contract/](../contract/)
- 目录地图：[README.md](./README.md)

验证环境：opencode `2.4.3`，ACP 协议版本 `1`，MoonBit `0.1.20261126`。

## 功能：客户端实现与 fork

- ACP 客户端是工作区内的 fork `MuVirus/acp`，代码在 `acp/`；上游版本与逐条本地改动见 [`acp/PATCHES.md`](../../acp/PATCHES.md)。
- 为什么 fork、评测过哪些库见 [0007](../decisions/0007-acp-client-fork.md)。

```mermaid
flowchart TB
  BE["backend/acp.mbt"] --> EV["BackendEvent<br/>（连接事件 + 权限请求）"]
  EV -.->|"不处理 JSON-RPC 帧 / 进程启动 / 命令解析"| ACPC["MuVirus/acp（fork，acp/）"]
  ACPC -->|"stdio"| PROC["agent 子进程<br/>（opencode acp）"]
```

- `backend/acp.mbt` 只把连接事件和权限请求映射成 `BackendEvent`，不再自己处理 JSON-RPC 帧、进程启动或命令解析。
- agent profile（`MuVirus/acp/profiles`）以数据提供 command、args、默认 model 与 `session_info_update._meta` 进度键。
- `MAJIWARI_ACP_AGENT` 选择默认 profile，`MAJIWARI_ACP_COMMAND` / `MAJIWARI_ACP_MODE` / `MAJIWARI_ACP_MODEL` 覆盖对应默认值；变量覆盖始终优先于 profile 默认值。
- 网关从 profile 注册表生成 `GET /api/backends` 的 agent 列表，客户端在握手时通过 `session.hello.agent` 为单个会话选择 profile；`cmd/main` 按选中的 profile 重建 `AcpConfig`。
- 默认一个会话一个 agent 进程；按任务路由时，同一会话可为不同 `target` 各建一个进程（见 [upstream.md](../architecture/upstream.md)），每个进程仍由同一套 profile 规则装配。

选择规则与未知 id 的错误路径见[契约](../contract/)的 `realtime.agent-select`。

## 功能：帧序列与超时

- `initialize` 每个子进程一次，`session/new` 每个任务一次，`session/prompt` 承载本轮指令。
- 超时：initialize 20 秒 / session/new 30 秒 / set_config_option 15 秒 / prompt 不设超时。

```text
initialize        { protocolVersion: 1, clientCapabilities: { fs: {readTextFile:false, writeTextFile:false}, terminal:false } }   // 每个子进程一次
session/new       { cwd: <会话选择的工作目录>, mcpServers: [] }    // 每个任务一次
session/set_config_option  { sessionId, configId: "model", value: <模型> }   // 仅当配置了 MAJIWARI_ACP_MODEL，超时 15 秒
session/prompt    { sessionId, prompt: [{ type: "text", text: instruction }] }
session/cancel    { sessionId }                     // 通知，取消该任务的 turn
```

| 方法 | 超时 | 频次 |
| --- | --- | --- |
| `initialize` | 20 秒 | 每个子进程一次 |
| `session/new` | 30 秒 | 每个任务一次 |
| `session/set_config_option` | 15 秒 | 仅当配置了 `MAJIWARI_ACP_MODEL` |
| `session/prompt` | 不设超时 | 每个任务一次 |
| `session/cancel` | —（通知） | 取消该任务的 turn |

- `cwd` 来自本会话握手时选定的工作目录；子进程的启动目录与 `session/new` 的 `cwd` 始终是同一个值。
- 路由到其它 `target` 时，`BackendFactory` 以目标 agent id 重新解析 profile 与目录，因此不同目标可落在不同 cwd/model，但单个进程内两者始终一致。
- 模型按 `session.hello.acpModel` → `MAJIWARI_ACP_MODEL` → catalog 的 `acpModelDefault` 的顺序解析，解析结果非空时经 `session/set_config_option` 选择；三者都不存在才跳过这一步，使用 agent 自身的默认模型。
- `session/prompt` 不设超时：长任务可以跑几分钟，由用户显式取消（`cancel_agent_task`）结束。

## 功能：通知与 `sessionUpdate` 映射

- `session/update` 通知先按 `params.sessionId` 反查所属任务（session 归任务所有），再按 `update.sessionUpdate` 分发；未知 session 的通知直接忽略。

| ACP update | 后端事件 | 说明 |
| --- | --- | --- |
| `agent_message_chunk`（`content.type = "text"`） | `TextDelta(task_id, text)` | 累积成本轮回答 |
| `tool_call` / `tool_call_update` 的 `title` | `Progress(task_id, text)` | 网关转成 `task.updated.step`，只用于展示 |
| `session_info_update` 的 `_meta["opencode/retry"]` | `Progress(task_id, text)` | 模型调用失败并重试时显示「正在重试第 N 次」，避免长时间没有输出 |
| `agent_thought_chunk` | 忽略 | 思维链不进语音 |
| `plan`、`usage_update`、`available_commands_update`、`current_mode_update` | 忽略 | 客户端不需要 |
| 其他未知 `sessionUpdate` | 忽略 | ACP 会新增类型，旧客户端必须继续工作 |

```mermaid
flowchart TB
  NOTIF["session/update 通知"] --> SID["params.sessionId<br/>→ 所属任务（未知则忽略）"]
  SID --> SU["update.sessionUpdate<br/>→ BackendEvent"]
  SU --> TEXT["agent_message_chunk(text) → TextDelta"]
  SU --> PROG["tool_call.title → Progress"]
  SU --> IGN["未知类型 → 忽略"]
```

`agent_message_chunk` 的非文本内容（图片等）被忽略，不拼进回答。

## 功能：权限请求与答复

- `session/request_permission` 翻译成北向 `permission.request`，只翻译不决策。

```text
toolCall.kind  -> operation      (read/edit/execute/...，未知值按 other)
toolCall.title -> description    (只展示，不参与判断)
```

回答时按 `decision` 依次尝试 agent 提供的选项：

| 网关 decision | 依次尝试的 option kind |
| --- | --- |
| `allow_once` | `allow_once` |
| `allow_task` | `allow_always` → `allow_once` |
| `allow_session` | `allow_always` → `allow_once` |
| `deny` | `reject_once` → `reject_always` |

agent 没有提供匹配项时回 `{"outcome":{"outcome":"cancelled"}}`，绝不回「批准」。取消一个任务时，该任务 session 里未回答的权限请求都回 `cancelled`，这是 ACP 的要求；其他任务的提示不受影响。

ACP 的 `requestId` 由运行时流水号生成，每个子进程都会从 `"p-1"` 开始，所以多目标路由时同一个 id 会在不同进程重复。门面按 **(task id, request id)** 记录答复去向：`next_event` 收到权限请求时记住产出它的后端，`handle_tool_call` 用 `respond_permission_for(task_id, request_id, decision)` 回写并删路由项。

北向 `permission.respond` 仍只有 request id，不改 wire；task id 取 livesched 已有的任务上下文。两个目标同时发 `"p-1"` 时分别投到各自进程，不互相覆盖。

## 功能：`session/cancel` 行为

- 两种取消模式都只调 `BackendPort::cancel(task_id)` → 对该任务的 session 发 `session/cancel`，并把该 session 的待批权限回答为 `cancelled`。
- agent 用 `stopReason = "cancelled"` 结束 prompt；网关在取消瞬间封存现场，不等待收尾窗口，实时泵不被阻塞。

```mermaid
flowchart TB
  CANCEL["cancel_agent_task"] --> PORT["BackendPort::cancel(task_id)"]
  PORT --> SC["session/cancel { sessionId }（通知）"]
  PORT --> PERM["该 session 的待批权限 → cancelled"]
  PORT --> SCENE["网关封存现场（text / step 快照）<br/>迟到事件不再写 scene_text"]
```

- 被取消的 turn 仍然发出 `TextDone` + `Completed`，否则网关的消费循环会永远等待。
- 显式 `force = true` 只表示「立即封存、不等收尾」，仍走同一个 `session/cancel`：会话后端与任务队列保持可用，同一会话后续任务照常提交执行，摘要标注残留未知。
- `session.interrupt`（用户插话）**不会**取消任务：它只打断语音回复并清空播放。要停任务必须显式说「把任务取消了」。
- 子进程退出时，所有在途请求都以错误结束，网关不会挂死；下一次任务重新拉起子进程。

## 功能：命令解析

- `MAJIWARI_ACP_COMMAND` 在 Windows 上按 `PATH` + `PATHEXT` 解析，解析发生在库的 spawn 层，`backend/` 不参与。

| 命令后缀 | 启动方式 |
| --- | --- |
| `.exe` / `.com` | 直接启动 |
| npm 的 `.cmd` / `.bat` | 经 `cmd /c` 启动 |
| 其他 | 原样使用 |

因此 npm 安装的 `opencode`（`%APPDATA%\npm\opencode.cmd`）开箱即用，调用方只传普通命令名。命令不在 `PATH` 或想固定版本时，把 `MAJIWARI_ACP_COMMAND` 指到具体文件，例如 `$env:APPDATA\npm\node_modules\@opencode\cli\bin\opencode.exe`。

## 功能：与官方规范的对照

- 本节只对照规范语义，不描述实现。判定列中「一致」指本地 wire 与规范语义相同；「有意偏离」指 fork 的既定取舍，理由只说明规范层面的取舍。
- 来源固定如下，未跟踪 `main`：

| 来源 | 版本与文件 |
| --- | --- |
| `agentclientprotocol/rust-sdk` | tag `v5.6.1`（commit `4656755a625c6747ecde84b3358a0a9e8af9f9b0`）：`src/agent-client-protocol/src/v1.rs`、`src/agent-client-protocol/src/error.rs`、`src/agent-client-protocol/src/jsonrpc.rs` |
| `agentclientprotocol/typescript-sdk` | tag `v2.12.1`（commit `89a878b2319725fba8542b10e37d42c08d86a824`）：`src/v1/methods.ts`、`schema/v1/meta.json`、`schema/v1/schema.json` |
| 规范页面 | 无固定 tag，访问于 2026-12-05：[overview](https://agentclientprotocol.com/protocol/v1/overview)、[initialization](https://agentclientprotocol.com/protocol/v1/initialization)、[error](https://agentclientprotocol.com/protocol/v1/error)、[cancellation](https://agentclientprotocol.com/protocol/v1/cancellation)、[tool-calls](https://agentclientprotocol.com/protocol/v1/tool-calls) |

### 方法名与方向

方向以 `meta.json` 的 handler 侧为准：`agentMethods` 为 Client→Agent，`clientMethods` 为 Agent→Client，`protocolMethods` 为双向；类型由 `schema.json` 的 `x-method` / `x-side` 标注数量判定（一个标注为通知，两个为请求）。

| 方法 | 规范方向 / 类型 | 判定 |
| --- | --- | --- |
| `initialize` | Client→Agent / 请求 | 一致 |
| `authenticate` | Client→Agent / 请求 | 一致 |
| `logout` | Client→Agent / 请求 | 一致 |
| `session/new` | Client→Agent / 请求 | 一致 |
| `session/load` | Client→Agent / 请求 | 一致 |
| `session/resume` | Client→Agent / 请求 | 一致 |
| `session/list` | Client→Agent / 请求 | 一致 |
| `session/delete` | Client→Agent / 请求 | 一致 |
| `session/close` | Client→Agent / 请求 | 一致 |
| `session/set_mode` | Client→Agent / 请求 | 一致 |
| `session/set_config_option` | Client→Agent / 请求 | 一致 |
| `session/prompt` | Client→Agent / 请求 | 一致 |
| `session/cancel` | Client→Agent / 通知 | 一致 |
| `session/request_permission` | Agent→Client / 请求 | 一致 |
| `fs/read_text_file` | Agent→Client / 请求 | 一致 |
| `fs/write_text_file` | Agent→Client / 请求 | 一致 |
| `terminal/create` | Agent→Client / 请求 | 一致 |
| `terminal/output` | Agent→Client / 请求 | 一致 |
| `terminal/wait_for_exit` | Agent→Client / 请求 | 一致 |
| `terminal/kill` | Agent→Client / 请求 | 一致 |
| `terminal/release` | Agent→Client / 请求 | 一致 |
| `elicitation/create` | Agent→Client / 请求 | 一致 |
| `session/update` | Agent→Client / 通知 | 一致 |
| `elicitation/complete` | Agent→Client / 通知 | 一致 |
| `$/cancel_request` | 双向 / 通知 | 一致 |

共 25 个稳定方法，逐项与固定的 `meta.json` / `schema.json` 表相同。v2 与 unstable overlay 方法不在稳定集合内。

### 8 个错误码

| 码 | 规范含义 | 判定 |
| --- | --- | --- |
| `-32700` | Parse error | 一致 |
| `-32600` | Invalid request | 一致 |
| `-32601` | Method not found | 一致 |
| `-32602` | Invalid params | 一致 |
| `-32603` | Internal error | 一致 |
| `-32800` | Request cancelled | 一致 |
| `-32000` | Authentication required | 一致 |
| `-32002` | Resource not found | 一致 |

八个码值与官方 `error.rs` 的 `ErrorCode` 常量、规范页面表格逐项相同。默认文案中 `Invalid Request` 与规范表格的 `Invalid request` 只有大小写差异，不影响码值。

### initialize 字段

| 位置 | 规范字段 | 判定 |
| --- | --- | --- |
| 请求 `params` | `protocolVersion`（必填整数）、`clientCapabilities`、`clientInfo`（`name`/`title`/`version`）、`_meta` | 一致 |
| 结果 `result` | `protocolVersion`、`agentCapabilities`、`authMethods`、`agentInfo`、`_meta` | 一致 |
| 能力缺省 | 未提供的能力一律视为不支持 | 一致 |
| 版本协商 | Agent 返回选定版本；客户端不支持该版本时 **SHOULD** 关闭连接并告知用户 | 有意偏离：本项目只实现单一 v1，选择立即失败；关闭连接与用户告知属于 gateway 生命周期，不在本 fork 的规范范围 |
| 版本取值 | 单个 MAJOR 整数，当前为 `1` | 一致 |

### 权限选项

| 项 | 规范 | 判定 |
| --- | --- | --- |
| `PermissionOption` 字段 | `optionId`、`name`（必填）、`kind`（必填提示） | 一致 |
| `kind` 取值 | `allow_once` / `allow_always` / `reject_once` / `reject_always` | 一致 |
| `outcome` | `selected`（带 `optionId`）或 `cancelled` | 一致 |
| 取消时的权限回答 | prompt turn 被取消时 **MUST** 回 `cancelled` | 一致 |

`kind` 规范上只是 UI 提示，记住决定的范围由 Agent 负责；客户端按用户设置自动选择属于规范允许的策略。

### 取消与 `$/cancel_request`

| 项 | 规范 | 判定 |
| --- | --- | --- |
| `session/cancel` | Client→Agent 通知，无响应 | 一致 |
| `$/cancel_request` | 双向协议通知，参数 `requestId` 必填，可带 `_meta` | 一致 |
| 收到取消后的应答 | 原请求必须回有效结果（`cancelled` stop reason / `cancelled` outcome）或 `-32800` | 一致 |
| 内部取消 | 执行方 **SHOULD** 同样回 `-32800` | 一致 |

## 已知限制

- 同一会话并发执行的任务数由 `MAJIWARI_TASK_MAX_RUNNING` 控制（默认 `2`，上限 `8`）；超出的任务保持 `queued`。排队上限由 `MAJIWARI_MAX_TASKS` 控制（默认 `4`），满了会立即返回错误结果。
- 每个任务一个 ACP session，agent 内部不跨任务记忆；上一任务读过的文件、做过的决定不会自动带进下一任务，需要实时模型在指令里写清楚。
- 运行中任务的进展按 1 Hz 合并推给客户端；周期性口播进展的间隔由 `MAJIWARI_TASK_PROGRESS_SECONDS` 控制（默认 60 秒，0 关闭）。
- 经 `cmd /c` 启动 `.cmd`/`.bat` 垫片时，参数会经过 cmd 的二次解析；`MAJIWARI_ACP_MODE` 的值含空格或引号时不可靠。默认值 `acp` 不受影响。
- agent 的 JSON-RPC 错误文本不再透出，任务失败只带类型化类别；子进程写过 stderr 时附上它捕获到的末尾内容。
- `initialize` 校验 agent 的协议版本必须为 `1`，不匹配立即失败，不再接受其他版本继续跑。
- 关闭时只关子进程的 stdin，等 agent 读到 EOF 自行退出，不再有超时后强杀的兜底；忽略 EOF 的 agent 会一直留到 task group 被取消。取消（含 `force = true`）不调用 `close()`，因此不关 stdin、不结束任务队列；真正按需 kill 子进程尚未实现，见 [../plan/roadmap.md](../plan/roadmap.md)。
- 不支持 `session/load`、`session/resume`、客户端自带 MCP server、终端能力、文件系统能力。agent 自己配置的 MCP server 不受限制，立场见 [upstream.md](../architecture/upstream.md)。
- 只通过 `session/set_config_option` 设置模型；模式（mode）等其他配置选项不解析，使用 agent 自身的默认值。
- 文本按 ACP 的 chunk 转发，可能一块包含多句，也可能一句分多块；客户端不能假设边界。

## 锁定测试

| 行为 | 锁定位置 |
| --- | --- |
| 行协议、请求关联、取消、每请求超时 | `acp/connection/` 的测试（fork 内） |
| `initialize` 参数、update 映射、按 `sessionId` 路由到任务、权限请求解析、选项选择 | `backend/acp_wbtest.mbt` |
| Windows 命令解析：`PATH`+`PATHEXT` 顺序、`.cmd` 垫片经 `cmd /c`、显式路径、spawn 工作目录、stderr 有界捕获 | `acp/runtime/command_test.mbt`、`acp/runtime/process_test.mbt`（fork 内） |
| 权限请求 → 批准/拒绝/会话授权/超时降级、受理回执与后台结果播报、`send_tool_result` 的 `continue_turn` | `gateway/integration_test.mbt` |
| 并发任务、queued 状态、打断解耦、权限提示串行化、周期进展播报 | `gateway/integration_test.mbt` |
| `permission.request` / `permission.resolved` 的 JSON 形状 | `protocol/codec_test.mbt` |
| 工作目录路径解析、目录枚举、排序、百分号解码 | `gateway/server_wbtest.mbt` |
| 握手选择目录、默认目录、`workspace_denied`、`GET /api/fs/*` 鉴权与错误码 | `gateway/integration_test.mbt` |
| 握手选择 agent profile、未知 id 拒绝、agent 列表响应、id 校验 | `gateway/integration_test.mbt`、`gateway/server_wbtest.mbt` |
| `session.hello.agent` 的 JSON 往返 | `protocol/codec_test.mbt` |
