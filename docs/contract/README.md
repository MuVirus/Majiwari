# Gateway contract

本文件是外部客户端（Web、桌面、CLI、第三方集成）**唯一**可以依赖的承诺清单。未列出的内容——内部模块路径、数据库结构、配置目录里的文件、日志格式——都不是契约，可以随时改变。

状态：`v0.14.0`。之后的协议变更必须升版本并更新此表；项目进度见 [../plan/roadmap.md](../plan/roadmap.md)。

范围：当前契约只覆盖实时音频。视频复用同一会话与事件模型，尚未进入契约。

每条承诺都由测试锁定。`Locked by` 写测试文件；没有测试的行为不算承诺—— 想新增承诺，就在同一次改动里加上测试。

## 版本与能力协商

`GET /api/health` 返回：

```json
{
  "protocolVersion": "0.14.0",
  "capabilities": ["realtime.audio-in", "realtime.audio-out", "realtime.model-select", "realtime.pipeline-select", "realtime.segmented-select"],
  "status": "ok",
  "sessions": 1,
  "maxSessions": 16,
  "realtimeModels": [
    { "id": "qwen-audio-3.1-realtime-plus", "voices": ["longanqian_v3.1"], "supportsTools": true },
    { "id": "qwen3.5-omni-flash-realtime", "voices": ["Ethan"], "supportsTools": true }
  ],
  "realtimeDefault": {
    "model": "qwen-audio-3.1-realtime-plus",
    "voice": "longanqian_v3.1",
    "supportsTools": true
  },
  "acpModels": ["opencode/deepseek-v4.1-flash-free"],
  "voicePipeline": "realtime",
  "voicePipelines": ["realtime", "segmented"],
  "asrModels": ["qwen3-asr-flash-realtime"],
  "ttsModels": ["qwen3-tts-flash-realtime"],
  "ttsVoices": ["Cherry"],
  "segmentedDefault": {
    "asrModel": "qwen3-asr-flash-realtime",
    "ttsModel": "qwen3-tts-flash-realtime",
    "ttsVoice": "Cherry"
  }
}
```

- `sessions` 是当前已准入的客户端会话数，`maxSessions` 是本次进程的并发上限。两者都是聚合值，不包含会话 ID、用户或来源信息。
- 0.x 阶段的版本策略：patch 是内部修复、不产生 wire 变化；minor 是任何客户端可见变化，包括破坏性移除，迁移路径写在本文件；major 只在宣布稳定 1.0 时升。
- `v0.14.0` 的迁移：`GET /api/health` 新增 `acpModelDefault`（string），表示客户端不发送 `acpModel` 时服务端实际使用的 agent 模型；未选择 `acpModel` 的会话不再回落到 agent CLI 自身的默认模型。这是纯增量变更：不读该字段的旧客户端继续工作，只是不再自己预选。任务长时间没有任何后台进展时会被标记为 `failed` 并播报原因（默认 180 秒无任何事件，`MAJIWARI_TASK_SILENCE_MS` 可调，`0` 关闭），不再无限期停在 `running`。协议版本常量从 `0.13.0` 升到 `0.14.0`。由 `gateway/gateway_test.mbt`、`gateway/integration_test.mbt`、`livesched/scheduler_wbtest.mbt` 锁定。
- `v0.13.0` 的迁移：新增能力 `realtime.segmented-select` 与 `session.hello` 的可选字段 `asrModel`、`ttsModel`、`ttsVoice`，客户端可声明能力后按会话覆盖分段管线的 ASR 模型、TTS 模型与 TTS 音色；`GET /api/health` 新增 `asrModels` / `ttsModels` / `ttsVoices`（建议值，不是白名单）与 `segmentedDefault`（进程默认）。这是纯增量变更：旧客户端不发这些字段或未声明能力时继续使用进程默认，行为与 `0.12.0` 相同；字段值只做保守字符集校验（字母、数字、`.`、`_`、`-`），非法字符返回 `invalid_event`，不创建会话，白名单外的合法值交给上游、由其按 provider 失败上报。协议版本常量从 `0.12.0` 升到 `0.13.0`。由 `protocol/codec_test.mbt`、`client/encode_test.mbt`、`gateway/gateway_test.mbt`、`gateway/integration_test.mbt` 锁定。
- `v0.12.0` 的迁移：新增能力 `realtime.pipeline-select` 与 `session.hello` 的可选字段 `voicePipeline`（`"realtime"` 或 `"segmented"`），客户端可声明能力后按会话选择语音管线；`GET /api/health` 新增 `voicePipelines` 数组，只列出本部署实际装配成立的管线（空数组表示旧网关/未知，客户端按只有 `voicePipeline` 默认值处理）。这是纯增量变更：旧客户端不发 `voicePipeline` 或未声明能力时继续使用服务端默认管线，行为与 `0.11.0` 相同；未知管线值返回 `invalid_event`，不创建会话。协议版本常量从 `0.11.0` 升到 `0.12.0`。由 `protocol/codec_test.mbt`、`client/encode_test.mbt`、`gateway/gateway_test.mbt`、`gateway/integration_test.mbt`、`cmd/main/main_wbtest.mbt` 锁定。
- `v0.11.0` 的迁移：`GET /api/health` 新增 `voicePipeline` 字段，取值 `"realtime"`（直通实时模型）或 `"segmented"`（分段 ASR→文本模型→TTS）。这是纯增量变更：旧客户端忽略未知字段即可，旧部署可能省略该字段或返回空串，客户端应把未知值当作"未提供"而不是报错。协议版本常量从 `0.10.0` 升到 `0.11.0`。由 `gateway/gateway_test.mbt`、`cmd/main/main_wbtest.mbt` 锁定。
- `v0.10.0` 的迁移：`session.ready.capabilities` 现在按**本次会话实际使用的实时模型**过滤。模型不支持工具时，握手不再协商 `realtime.task`、`realtime.task-graph`、`realtime.plan-graph`、`realtime.permission`，因此客户端收不到任务、目标与权限事件，相关 UI 自动留空；语音、文本、打断与重连照旧。`GET /api/health` 的 `realtimeModels[]` 新增 `supportsTools`，`realtimeDefault` 新增 `supportsTools`，默认是 `true`；旧客户端忽略这两个新字段即可，未知能力仍须降级。`realtimeModels` 默认只列出支持工具的模型；显式配置 tool-less 模型仍可启动，但不会出现在可选列表，只在 `realtimeDefault.supportsTools = false` 标明纯语音模式。由 `gateway/integration_test.mbt`、`gateway/gateway_test.mbt`、`cmd/main/main_wbtest.mbt` 锁定。
- `v0.9.0` 的迁移：新增服务端事件 `goal.updated`、能力 `realtime.plan-graph`，以及 `task.updated` 的可选 `planStepId`。未声明 `realtime.plan-graph` 的旧客户端完全收不到 `goal.updated`，规划期间只有语音回执，其余行为回到 `v0.8.0`；`planStepId` 是纯增量字段，旧客户端忽略即可，网关始终发送（不按能力省略），这样声明大纲能力但未声明任务图能力的客户端也能把任务正文挂回节点。未知事件仍须忽略，未知能力仍须降级。
- `v0.8.0` 的迁移：`task.updated` 新增可选的 `goalId`、`dependsOn`、`blockedBy`、`resultRef` 字段和 `blocked` 状态值，并新增能力 `realtime.task-graph`。这是纯增量变更：旧客户端忽略未知字段即可；未声明 `realtime.task-graph` 的客户端不会收到 `blocked`，网关把该状态降级为 `queued` 并清空 `blockedBy`。终态 `completed` / `failed` / `cancelled` 和既有字段语义不变。
- 客户端按 **能力 ID** 分支，不比较产品版本号。未知能力必须降级，不能崩溃。
- 未知事件类型必须忽略，不能断开连接。

| Capability | 含义 | Locked by |
| --- | --- | --- |
| `realtime.session` | `WS /api/realtime` 接受 `session.hello` 并返回 `session.ready` | `gateway/integration_test.mbt` |
| `realtime.audio-in` | 客户端可推送 PCM16 单声道 16 kHz 音频 | `gateway/integration_test.mbt` |
| `realtime.audio-out` | 服务端推送 PCM16 单声道 24 kHz 音频 | `gateway/integration_test.mbt` |
| `realtime.text-in` | 客户端可发送文本输入 | `gateway/integration_test.mbt` |
| `realtime.interrupt` | 客户端可打断当前回复并清空播放 | `gateway/integration_test.mbt` |
| `realtime.playback-clear` | 服务端可要求客户端停止播放已缓冲音频 | `protocol/codec_test.mbt` |
| `realtime.task` | 服务端可推送 `task.updated` 背景任务进度 | `gateway/integration_test.mbt` |
| `realtime.task-graph` | `task.updated` 携带 `goalId`、`dependsOn`、`blockedBy`、`resultRef`，并可报告 `blocked` 前态 | `protocol/codec_test.mbt`、`gateway/integration_test.mbt` |
| `realtime.plan-graph` | 服务端推送 `goal.updated` 目标状态与全量大纲；步骤状态可直接出现 `blocked`，不要求同时声明 `realtime.task-graph` | `protocol/codec_test.mbt`、`gateway/integration_test.mbt` |
| `realtime.permission` | 服务端可要求客户端批准后台操作 | `gateway/integration_test.mbt` |
| `realtime.workspace` | 客户端可在 `session.hello` 中选择 agent 工作目录，并通过 `GET /api/fs/*` 浏览目录 | `gateway/integration_test.mbt` |
| `realtime.backend` | 客户端可在 `session.hello` 中从 `GET /api/backends` 选择后端 | `gateway/integration_test.mbt` |
| `realtime.agent-select` | 客户端可在 `session.hello.agent` 中从 `GET /api/backends` 选择 ACP agent profile | `gateway/integration_test.mbt` |
| `realtime.model-select` | 客户端可在 `session.hello` 中按会话选择实时模型、音色和 ACP 模型 | `protocol/codec_test.mbt`、`gateway/integration_test.mbt` |
| `realtime.pipeline-select` | 客户端可在 `session.hello.voicePipeline` 中按会话选择语音管线，可选列表来自 `GET /api/health.voicePipelines` | `protocol/codec_test.mbt`、`client/encode_test.mbt`、`gateway/integration_test.mbt` |
| `realtime.segmented-select` | 客户端可在 `session.hello` 中按会话覆盖分段管线的 `asrModel`、`ttsModel`、`ttsVoice`；建议值来自 `GET /api/health` 的 `asrModels` / `ttsModels` / `ttsVoices`，默认值来自 `segmentedDefault` | `protocol/codec_test.mbt`、`client/encode_test.mbt`、`gateway/integration_test.mbt` |

`realtime.task`、`realtime.task-graph`、`realtime.plan-graph`、`realtime.permission` 只在会话的实时模型支持工具时出现在 `session.ready.capabilities`；tool-less 模型下即使客户端声明了这些能力也不会协商进来。`GET /api/health.capabilities` 列的是协议支持的全部能力，不按会话过滤，客户端必须以握手结果为准。由 `gateway/gateway_test.mbt`、`gateway/integration_test.mbt` 锁定。

事件的 JSON 形状由 `protocol/codec_test.mbt` 锁定（含 `session.hello.agent`、`task.updated` 的 `goalId`/`dependsOn`/`blockedBy`/`resultRef`/`planStepId` 与缺省字段降级，以及 `goal.updated` 的全量大纲与缺省字段）；`GET /api/health` 的响应形状（含 `sessions` / `maxSessions`、`voicePipeline`、`voicePipelines`、`asrModels` / `ttsModels` / `ttsVoices` 与 `segmentedDefault`）由 `gateway/gateway_test.mbt` 锁定；token 解析与 `SessionLimiter` 由 `gateway/server_wbtest.mbt` 锁定，超限拒绝对端的行为由 `gateway/integration_test.mbt` 锁定。工作目录的路径解析与目录枚举由 `gateway/server_wbtest.mbt` 锁定，agent id 的校验与 `GET /api/backends` 的 agent 列表由 `gateway/server_wbtest.mbt` 锁定，`GET /api/backends`、`GET /api/fs/roots` 与 `GET /api/fs/list` 的鉴权、响应和错误码由 `gateway/integration_test.mbt` 锁定。默认后端 `acp` 与无 agent 时降级 `none` 由 `cmd/main/main_wbtest.mbt` 和 `gateway/server_wbtest.mbt` 锁定。选择字段的编解码（含缺失与空串归一化为未提供、`voicePipeline` 与能力门控）由 `protocol/codec_test.mbt` 与 `client/encode_test.mbt` 锁定，`GET /api/health` 的枚举和未知模型/音色/管线的 `invalid_event` 拒绝由 `gateway/gateway_test.mbt` 与 `gateway/integration_test.mbt` 锁定。

## 端点

### `GET /api/health`

无需认证。返回 `protocolVersion`、`capabilities`、`status`、`sessions`、`maxSessions`，以及 `realtimeModels`（`{id, voices, supportsTools}[]`）、`realtimeDefault`（`{model, voice, supportsTools}`）、`acpModels`（`string[]`）、`acpModelDefault`（string，未发送 `acpModel` 时实际使用的 agent 模型）、`voicePipeline`（`"realtime"` 或 `"segmented"`）与 `voicePipelines`（`string[]`，本部署实际可打开的管线，例如 `["realtime", "segmented"]`；旧部署可能省略或为空数组，客户端按只有默认管线处理），以及分段管线的 `asrModels` / `ttsModels` / `ttsVoices`（`string[]`，输入建议，不是校验白名单）与 `segmentedDefault`（`{asrModel, ttsModel, ttsVoice}`，客户端不发送覆盖值时实际使用的进程默认）。`voicePipeline` 是本进程默认管线：`"segmented"` 时实时模型/音色选择会被忽略，客户端不应把实时模型/音色选择器当作生效配置展示；客户端声明 `realtime.pipeline-select` 后可用 `voicePipelines` 做会话级选择。`realtimeDefault` 是本进程在客户端不发送覆盖值时实际使用的模型与音色，客户端应据此预选，不能拿 `realtimeModels[0]` 当默认。`supportsTools` 为 `false` 的模型是纯语音模式：后台任务、规划与权限不可用，客户端应隐藏相关入口；缺省时按 `true` 处理。`realtimeModels` 只列出支持工具的模型，显式配置的 tool-less 默认模型只在 `realtimeDefault.supportsTools = false` 标明，不作为可选项。用于客户端启动时探测，不能用于判断某个具体会话的功能是否可用——那要看 `session.ready.capabilities`。枚举只含 id；不含 API key、上游地址、ACP 命令/参数或工作目录。`acpModels` 只是建议值，不是校验白名单；旧部署可能省略枚举字段，客户端应降级为空数组/空串。

### `GET /api/backends`

返回本部署可选的 backend 列表和默认值，供任何客户端（Web、桌面、TUI）实现后端选择。设置了 `MAJIWARI_AUTH_TOKEN` 时同样需要鉴权。

```json
{
  "default": "acp",
  "backends": [
    { "id": "acp", "label": "ACP", "requiresWorkspace": true },
    { "id": "none", "label": "无后台代理（仅语音对话）", "requiresWorkspace": false }
  ],
  "agentDefault": "opencode",
  "agents": [
    { "id": "opencode", "label": "opencode" },
    { "id": "codebuddy", "label": "codebuddy" }
  ]
}
```

- `id` 是稳定标识，客户端只传这个值，不能传命令或参数。
- `label` 只用于展示，可能随部署变化。
- `requiresWorkspace` 为 `true` 时，该 backend 需要工作目录；为 `false` 时不使用。
- `default` 是 `session.hello` 不传 `backend` 时使用的 id。
- `agents` 列出可选择的 ACP agent profile id，来自服务端的 profile 注册表；命令不可用的 profile 不出现。`agentDefault` 是 `session.hello` 不传 `agent` 时使用的 id。旧部署可能省略这两个字段，客户端必须降级为不发送 `agent`。
- 命令不可用的 backend 不会出现在列表里；`none` 始终存在。

### `GET /api/fs/roots`

返回文件系统浏览的起点和默认工作目录，供任何客户端（Web、桌面、TUI）实现目录选择。设置了 `MAJIWARI_AUTH_TOKEN` 时，本端点与 `WS /api/realtime` 使用同一个 token（`Authorization: Bearer <token>` 或 `?token=<token>`），缺失或不匹配返回 HTTP `401`。响应里是文件系统路径，不能对未准入的调用者公开。

```json
{
  "default": "D:\\work\\alpha",
  "enabled": true,
  "roots": [
    { "name": "C:\\", "path": "C:\\" },
    { "name": "D:\\", "path": "D:\\" }
  ]
}
```

- `roots` 是可浏览的起点：Windows 为存在的盘符，其他系统为 `/`。
- `default` 是 `session.hello` 不传 `workspace` 时使用的目录。
- `enabled` 表示本部署是否有 backend 需要工作目录；为 `false` 时客户端不应发送非空 `workspace`。具体某个 backend 是否需要目录，以 `/api/backends` 的 `requiresWorkspace` 为准。
- 响应不含 key、会话或用户信息。

### `GET /api/fs/list?path=<path>`

列出 `path` 下的一级子目录。`path` 必须是绝对路径，并按 query 规则做百分号解码（浏览器会把 `D:\work` 编码成 `D%3A%5Cwork`）。只返回目录，不返回文件。

```json
{
  "path": "D:\\work",
  "parent": "D:\\",
  "entries": [
    { "name": "alpha", "path": "D:\\work\\alpha" },
    { "name": "beta", "path": "D:\\work\\beta" }
  ],
  "truncated": false
}
```

- `path` 是规范化后的绝对路径；`parent` 在文件系统根处为 `null`。
- `entries` 按名称排序，最多 1000 项；超出时 `truncated = true`，客户端应提示用户选择更具体的目录。
- 错误：缺少 `path` 或不是绝对路径 → HTTP `400`；不存在或不是目录 → `404`；无权限读取 → `403`；错误体为 `{"error":"..."}`。
- 浏览范围是整个文件系统，没有配置白名单。这是部署决策：只应向可信客户端开放，并用 `MAJIWARI_AUTH_TOKEN` 或只监听回环地址来限制访问。

### `WS /api/realtime`

一条连接承载一个会话。文本帧是 JSON；音频只出现在 JSON 的 `data` 字段里（base64），不混用二进制帧，保证浏览器和原生客户端行为一致。

部署可以设置 `MAJIWARI_AUTH_TOKEN` 打开鉴权。开启后，客户端必须在升级前提供同一个 token，二选一：

- `Authorization: Bearer <token>`（原生客户端）
- `?token=<token>`（浏览器无法在 WebSocket 上设置请求头）

`?token=` 形式不做百分号解码，token 应只使用 URL 安全字符（字母、数字、`-`、`_`、`.`、`~`）。

缺失或不匹配时，网关在升级前返回 HTTP `401`，不创建会话，也不连接上游。token 不进入日志、错误消息或 `GET /api/health` 的响应。

### 并发与准入

`MAJIWARI_MAX_SESSIONS` 控制同一进程的并发会话数，默认 `16`。每个会话占用归自己独占的上游连接，不与其他会话共享；使用 ACP backend 时还会占用一个 agent 子进程。名额在 `session.hello` 通过校验后占用，直到连接关闭。达到上限后，新的连接仍可建立，但发送 `session.hello` 后会收到 `error`（`code = "session_limit"`，`retryable = true`）然后关闭，不会创建会话。已有会话不受影响；一个会话关闭后才释放名额。

客户端应用指数退避重试，不要忙轮询。

### `GET /`

参考浏览器客户端。网关从配置的静态根目录（默认 `web/dist`）提供生成的资源（`index.html`、`index.js`、`pcm-worklet.js`、`styles.css`），其他路径返回 404。静态资源不是契约的一部分，客户端可以完全不用它。

## 握手

客户端连接后必须首先发送：

```json
{
  "type": "session.hello",
  "requestId": "c-1",
  "protocolVersion": "0.14.0",
  "capabilities": ["realtime.audio-in", "realtime.audio-out", "realtime.task-graph", "realtime.plan-graph"],
  "backend": "acp",
  "workspace": "D:\\work\\beta",
  "agent": "codebuddy",
  "realtimeModel": "qwen3.5-omni-flash-realtime",
  "realtimeVoice": "Ethan",
  "acpModel": "opencode/deepseek-v4.1-flash-free",
  "voicePipeline": "segmented",
  "asrModel": "qwen3-asr-flash-realtime",
  "ttsModel": "qwen3-tts-flash-realtime",
  "ttsVoice": "Cherry"
}
```

`backend` 可以省略或为空字符串，表示使用 `GET /api/backends` 的 `default`。`workspace` 同样可以省略，表示使用 `GET /api/fs/roots` 的 `default`。`agent` 可以省略或为空字符串，表示使用 `GET /api/backends` 的 `agentDefault`；旧客户端不发送该字段时，继续使用服务端配置的默认 profile。`realtimeModel`、`realtimeVoice` 可以省略或为空字符串，表示使用进程默认；`acpModel` 省略或为空字符串时使用 `GET /api/health` 的 `acpModelDefault`。它们只在客户端声明 `realtime.model-select` 时被读取。`voicePipeline` 可以省略或为空字符串，表示使用服务端默认管线；它只在客户端声明 `realtime.pipeline-select` 时被读取。`asrModel`、`ttsModel`、`ttsVoice` 可以省略或为空字符串，表示使用分段管线的进程默认；它们只在客户端声明 `realtime.segmented-select` 时被读取，且只对 `"segmented"` 管线生效。服务端回复：

```json
{
  "type": "session.ready",
  "requestId": "c-1",
  "sessionId": "s-1",
  "protocolVersion": "0.14.0",
  "capabilities": ["realtime.audio-in", "realtime.audio-out", "realtime.plan-graph"],
  "backend": "acp",
  "workspace": "D:\\work\\beta"
}
```

规则：

- 握手前收到其他事件 → `error`，`code = "handshake_required"`。
- 双方能力取交集；服务端只发送交集内的能力事件。会话实际使用的实时模型不支持工具时，`realtime.task`、`realtime.task-graph`、`realtime.plan-graph`、`realtime.permission` 从交集中移除；该会话不会收到任务、目标或权限事件。能力判断按本次会话的模型，不是进程默认模型。
- `requestId` 原样回传，仅用于关联，不参与业务语义。
- `backend` 必须是 `/api/backends` 列出的 id；否则收到 `error`（`code = "backend_unavailable"`，`retryable = false`）并关闭。
- `workspace` 只在所选 backend 的 `requiresWorkspace = true` 时使用。此时它必须是绝对路径、存在且是目录，否则收到 `error`（`code = "workspace_denied"`，`retryable = false`）并关闭。其他 backend 会忽略该字段并在 `session.ready` 回传 `""`。
- `session.ready.backend` 和 `session.ready.workspace` 是服务端**解析后**的值。未请求时应使用这里的值，而不是假设它们为空。
- `agent` 只在 `backend = "acp"` 时有意义；其他 backend 忽略它。服务端公布了 agent 列表时，未知 id 收到 `error`（`code = "invalid_event"`，`retryable = false`）并关闭；未公布列表的部署忽略该字段，保持旧行为。
- `realtimeModel` / `realtimeVoice` / `acpModel` 只在客户端声明 `realtime.model-select` 时生效；未声明时服务端完全忽略这三个字段，行为与旧版本一致。未知的实时模型、不属于该模型的音色、以及只给音色不给模型，均返回 `error`（`code = "invalid_event"`，`retryable = false`），不创建会话。
- `voicePipeline` 只在客户端声明 `realtime.pipeline-select` 时生效；未声明时服务端忽略该字段并使用默认管线，行为与 `v0.11.0` 一致。值必须是 `GET /api/health.voicePipelines` 列出的管线之一；未知或本部署不可用的管线返回 `error`（`code = "invalid_event"`，`retryable = false`），不创建会话。`voicePipelines` 为空（旧网关或自定义部署）时字段原样交给服务端工厂判断。显式环境变量只决定默认管线，客户端选择可用管线时以客户端为准；被选管线不可用时打开上游返回 `provider_unavailable`，不回退到另一条管线。
- `asrModel` / `ttsModel` / `ttsVoice` 只在客户端声明 `realtime.segmented-select` 时生效；未声明时服务端完全忽略这三个字段，行为与旧版本一致。非空值只做保守字符集校验（字母、数字、`.`、`_`、`-`），含其他字符返回 `error`（`code = "invalid_event"`，`retryable = false`），不创建会话；校验通过的值不查目录，交由上游打开时判断，未知模型或音色按 provider 失败上报。这三个字段只对 `"segmented"` 管线生效，`"realtime"` 管线忽略它们。
- `session.ready` 不回传这些选择值；它们只影响本次会话的上游连接。进程默认仍由配置决定，见 [../reference/configuration.md](../reference/configuration.md)。

### 后端选择

后端决定一个会话的工具由谁执行，但会话实际使用的实时模型必须支持工具，工具才会注册；tool-less 模型即使选了 `acp` 也只做语音对话。选择发生在握手时，一个会话固定一个后端；要换后端就关闭当前连接重连。

- 客户端通过 `GET /api/backends` 获取可用 id 和默认值，把选中的 id 放进 `session.hello.backend`。
- `id` 对应服务端配置，客户端不能传命令或参数。命令不可用的 ACP 不会出现在列表里。
- `none` 表示只要语音对话，不注册 `delegate_task`；`acp` 启动真实的 agent 进程。
- `MAJIWARI_BACKEND` 只设置默认值，不限制客户端选择。可用 backend 仍由部署配置决定；未设置时默认 `acp`，没有可用 ACP agent 时回退为 `none`。
- 迁移（`v0.6.7`）：`llm` 已移除。硬编码该 id 的旧客户端会收到 `backend_unavailable`；应从 `GET /api/backends` 重新取 id，或改用 `acp` / `none`。默认后端同时从 `llm` 变为 `acp`（无 agent 时为 `none`），客户端应使用 `session.ready.backend` 的回传值。
- `/api/backends` 与实时连接使用同一个 token。

### ACP agent 选择

ACP agent profile 决定启动哪个 agent、用什么命令与模型。选择发生在握手时，一个会话固定一个 profile；要换 agent 就关闭当前连接重连。

- 客户端通过 `GET /api/backends` 的 `agents` 获取可选 id 和 `agentDefault`，把选中的 id 放进 `session.hello.agent`。只传 id，不传命令或参数。
- 只有 `acp` backend 使用该字段；`agentDefault` 对应服务端 `MAJIWARI_ACP_AGENT` 的默认值，环境变量仍决定每个 profile 的命令、模式与模型覆盖。
- `MAJIWARI_ACP_AGENT` 只设置默认值，不限制客户端选择。
- 未知 id 返回 `invalid_event`，不创建会话；省略字段的旧客户端继续使用默认 profile。
- 由 `gateway/integration_test.mbt` 的 “hello selects an ACP agent and rejects an unknown profile” 锁定。

### 模型与音色选择

客户端声明 `realtime.model-select` 后，可在 `session.hello` 按会话选择实时模型、音色和 ACP 模型；一个会话固定一组值，要换就关闭重连。

- `GET /api/health` 的 `realtimeModels` 列出可选实时模型及其已验证音色，`realtimeDefault` 给出进程默认的模型与音色。`realtimeModel` 必须是其中一个 id，`realtimeVoice` 必须是所选模型的 `voices` 之一；不合法时返回 `invalid_event`。默认目录只收录 `supportsTools = true` 的模型；显式配置为默认的 tool-less 模型仍可启动并进入纯语音模式，但不在可选列表里，只在 `realtimeDefault.supportsTools = false` 标明。
- 省略或空字符串使用进程默认。客户端未修改选择时不应发送这两个字段；用户显式选择后才发送覆盖值。切换模型时，客户端应把音色重置为该模型列出的值，避免把旧模型的音色发给新模型。
- `acpModel` 直接传给 ACP 的 `session/set_config_option`（`config_id = "model"`）。没有可校验的 ACP 模型目录，`acpModels` 只是输入建议，不校验也不拒绝其他值；省略或为空时服务端使用 `GET /api/health` 的 `acpModelDefault`，而不是 agent CLI 自身的默认模型。
- 当前只有 DashScope 有实时适配器，提供商不可按会话选择；API key、上游地址、ACP 命令/参数/工作目录、任务上限与提示词都是进程级配置，不上 wire。
- 由 `protocol/codec_test.mbt`、`gateway/gateway_test.mbt`、`gateway/integration_test.mbt` 锁定。

### 语音管线选择

客户端声明 `realtime.pipeline-select` 后，可在 `session.hello.voicePipeline` 按会话选择语音管线；一个会话固定一条管线，要换就关闭重连。

- `GET /api/health` 的 `voicePipelines` 列出本部署实际装配成立的管线（当前可为 `"realtime"` 与 `"segmented"`），`voicePipeline` 是默认管线。空数组表示旧部署未公布可选列表，客户端只按默认管线展示、不提供选择。
- `voicePipeline` 省略或空串使用默认管线；非空值必须在 `voicePipelines` 中，否则返回 `invalid_event`。客户端未修改选择时可以不发送；用户显式选择后发送覆盖值，重连后沿用。
- `"segmented"` 走 ASR → 文本模型 → TTS，始终支持工具，`realtimeModel` / `realtimeVoice` 对本次会话不生效；`"realtime"` 直通实时模型，工具支持按所选实时模型判断。管线选择与模型、音色、backend 等设置正交，仍由服务端决定可用集合。
- 密钥、上游地址与进程命令仍是进程级配置，不上 wire，也不能由客户端传入。
- 由 `protocol/codec_test.mbt`、`client/encode_test.mbt`、`gateway/gateway_test.mbt`、`gateway/integration_test.mbt`、`cmd/main/main_wbtest.mbt` 锁定。

### 分段语音选择

客户端声明 `realtime.segmented-select` 后，可在 `session.hello` 按会话覆盖分段管线的 ASR 模型（`asrModel`）、TTS 模型（`ttsModel`）与 TTS 音色（`ttsVoice`）；一个会话固定一组值，要换就关闭重连。

- `GET /api/health` 的 `asrModels` / `ttsModels` / `ttsVoices` 是输入建议，不是校验白名单；`segmentedDefault` 给出客户端不发送覆盖值时实际使用的进程默认，客户端应把它作为占位提示展示。
- 省略或空字符串使用进程默认。客户端未修改选择时不应发送这三个字段；用户显式选择后才发送覆盖值，重连后沿用。
- 三个字段只做保守字符集校验（字母、数字、`.`、`_`、`-`）：非法字符返回 `invalid_event`，不创建会话；白名单外的合法值不拒绝，由上游打开时判断，未知模型或音色按 provider 失败上报。
- 覆盖只对 `"segmented"` 管线生效；本会话走 `"realtime"` 管线时服务端忽略这三个字段。
- 进程默认仍由 `ASR_MODEL`、`TTS_MODEL`、`TTS_VOICE` 等环境变量决定，见 [../reference/configuration.md](../reference/configuration.md)；本节只覆盖这三个键的会话级覆盖语义。
- 由 `protocol/codec_test.mbt`、`client/encode_test.mbt`、`gateway/gateway_test.mbt`、`gateway/integration_test.mbt` 锁定。

### 工作目录选择

工作目录决定 ACP agent 在哪个目录里读写文件、执行命令。选择发生在握手时，一个会话一个目录，会话内不能更换；要换目录就关闭当前连接，用新地址重连。

- 只有 `requiresWorkspace = true` 的 backend（当前是 `acp`）使用工作目录。选择 `none` 时，`workspace` 被忽略并回传 `""`。
- 浏览范围是整个文件系统，没有配置白名单。客户端通过 `GET /api/fs/roots` 获取起点，再用 `GET /api/fs/list` 逐级进入目录，把选中的绝对路径放进 `session.hello.workspace`。
- 服务端在握手时校验：绝对路径、存在、是目录。通过后使用 `realpath` 规范化，并把它作为 `session.ready.workspace` 返回。
- `MAJIWARI_ACP_CWD` 是 agent 的默认目录，与 Majiwari 自身的启动目录无关；它必须是绝对路径且启动时存在，否则拒绝启动。未设置时才回退到启动目录。
- 工作目录属于会话状态，不跨重连继承；重连后用新会话的 `workspace` 重新解析。
- 目录不会被创建。不同会话可以选择不同目录，各自启动一个 agent 进程。
- 这不是安全边界：agent 以网关进程的身份运行，能访问该身份可访问的一切。`MAJIWARI_AUTH_TOKEN` 只是准入 token，不是多租户身份；需要强隔离时用独立进程或容器。

## 客户端事件

| `type` | 字段 | 含义 |
| --- | --- | --- |
| `input.audio.append` | `data`, `format`, `sampleRate`, `channels` | 追加一段音频 |
| `input.text` | `text` | 发送一条文本输入 |
| `input.image.append` | `data`, `mimeType` | 追加一帧图像（已预留，尚未实现） |
| `session.interrupt` | — | 打断当前回复并清空待播放音频；后台任务不受影响，取消任务用 `cancel_agent_task` |
| `permission.respond` | `requestId`, `decision` | 批准或拒绝一次后台操作 |
| `session.close` | — | 正常关闭会话 |

`format` 目前只允许 `pcm16`。单次音频块建议 20–100 ms；服务端不得假设固定块大小。

## 服务端事件

| `type` | 字段 | 含义 |
| --- | --- | --- |
| `session.ready` | `requestId`, `sessionId`, `protocolVersion`, `capabilities`, `backend`, `workspace` | 握手完成 |
| `transcript.partial` | `role`, `text` | 当前片段的累计文本（不是增量） |
| `transcript.final` | `role`, `text` | 一段话的最终转写 |
| `audio.delta` | `data`, `format`, `sampleRate`, `channels` | 一段可播放音频 |
| `playback.clear` | `reason` | 立即停止播放并丢弃已缓冲音频 |
| `task.updated` | `taskId`, `status`, `text`, `step`, `goalId`, `dependsOn`, `blockedBy`, `resultRef`, `planStepId` | 背景任务进度、目标归属、依赖与结果引用 |
| `goal.updated` | `goalId`, `state`, `text`, `planVersion`, `steps[]` | 目标状态与全量大纲；`steps[]` 每项含 `stepId`、`taskId`、`instruction`、`status`、`dependsOn` |
| `permission.request` | `requestId`, `taskId`, `operation`, `description`, `timeoutMs` | 请求批准一次后台操作 |
| `permission.resolved` | `requestId`, `decision`, `source` | 该请求已有结果，客户端应关闭等待界面 |
| `error` | `code`, `message`, `retryable` | 可恢复或不可恢复错误 |

所有服务端事件都带 `type`；除 `error` 外都带 `sessionId`。事件不保证跨会话有序，同一会话内按发送顺序处理。

`transcript.partial` 的 `text` 是**当前片段的累计文本**，不是增量：客户端应直接替换整行，而不是追加。用户和助手两个方向规则相同，即使上游对两者使用了不同的编码（用户侧累计、助手侧增量），网关也会统一成累计值。`transcript.final` 是该片段结束时的完整文本；新片段开始时角色行会重新开始，客户端可以用 `playback.clear` 作为切分点。

`playback.clear` 的 `reason` 是稳定 token，客户端不得依赖自由文本：

| `reason` | 含义 |
| --- | --- |
| `user_interruption` | 服务端 VAD 检测到用户开始说话 |
| `client_interrupt` | 服务端已处理 `session.interrupt`，这是打断确认 |

收到 `playback.clear` 后，客户端必须丢弃本地待播放缓冲，不能只暂停。

`task.updated` 的 `status` 是稳定 token：

| `status` | 含义 |
| --- | --- |
| `blocked` | 任务已受理，但前置任务尚未全部完成；不占用执行 runner，`blockedBy` 列出未完成的前置。只有声明 `realtime.task-graph` 的客户端会收到该状态，其他客户端收到等价的 `queued` |
| `queued` | 任务已受理但还没开始执行，`text` 和 `step` 为空 |
| `running` | 任务进行中，`text` 是当前已产生的文本，可能为空 |
| `completed` | 任务完成，`text` 是完整结果 |
| `failed` | 任务失败，`text` 是错误信息 |
| `cancelled` | 用户显式取消，或任一前置失败/取消导致下游级联取消；不能当作失败播报 |

`step` 是一行人类可读的进度（例如“正在执行 git status”），可能为空，只能用于展示。后端提供 `step` 时，`text` 仍然只表示回答正文，两者不能混用。

`goalId` 是这次交办的目标标识，独立任务为空字符串。`dependsOn` 是同一目标内的前置 `taskId` 列表，空数组表示没有依赖。`blockedBy` 是尚未完成的前置，任务不在 `blocked` 时为空数组。`resultRef` 在任务 `completed` 后指向同一会话任务表里的终态结果（当前格式为 `task:<taskId>`），其他状态为空字符串。

同一个 `taskId` 先收到一条 `blocked` 或 `queued`，再收到若干 `running`，最后收到一个终态。前置全部 `completed` 时任务从 `blocked` 提升为 `queued`；任一前置 `failed` 或 `cancelled` 时，它的所有直接与间接下游从 `blocked` 直接变为 `cancelled`，不会执行，也不会有结果播报。已经 `running` 的兄弟分支按自己的终态收尾。`cancelled` 是终态：它只出现一次，之后该 `taskId` 不再有任何更新。`running` 的 `text`/`step` 更新按固定节奏合并推送（每秒至多一条），客户端不能假设每个后端增量都对应一条事件。客户端应在 `running` 时显示进度，但不能把增量 `text` 当作最终答案。`task.updated` 只是进度展示。

一个会话可以同时执行多个任务。同时执行中的任务数由部署配置限制（默认 `2`），超出的任务保持 `queued`，前面的任务结束后自动开始。互不依赖的任务彼此独立：取消一个不影响其他任务，一个失败也不影响其他任务；带依赖的任务按前置状态放行或级联取消。由 `gateway/integration_test.mbt` 的“two tasks run concurrently”、“a dependent task waits for its prerequisite and receives its result”、“a failed prerequisite cancels its downstream without running it” 锁定。

`goal.updated` 是目标级全量快照，只发送给声明了 `realtime.plan-graph` 的客户端；未声明的客户端收不到任何目标事件，行为回到 `v0.8.0`。客户端按 `goalId` 整份替换，与 `transcript.partial` 的整行替换同一语义。`steps` 的顺序是规划顺序，层级由 `dependsOn` 推导，不额外发送 `depth`；步骤的 `status` 复用 `task.updated` 的稳定 token，因此可以直接出现 `blocked`，不要求客户端同时声明 `realtime.task-graph`。

`goal.updated` 的 `state` 是稳定 token：

| `state` | 含义 |
| --- | --- |
| `planning` | 目标已受理，Plan 尚未产出；`steps` 为空，客户端只显示“规划中” |
| `planned` | Plan 已入表或退化为单步；`steps` 为完整大纲，根步骤已排队或等待前置 |
| `running` | 至少一个步骤正在执行 |
| `completed` | 全部步骤 `completed` |
| `failed` | 至少一个步骤 `failed`，且没有步骤被取消 |
| `cancelled` | 任一 `cancelled` 步骤优先聚合为 `cancelled`；用户取消规划中的目标时也为 `cancelled` |

`planVersion` 是显式 Plan 的 revision，从 `1` 起；单步退化或由任务临时投影出的隐式视图为 `0`，客户端不需要为退化路径特判。步骤的 `taskId` 在投影成任务前为空字符串，投影后指向 `task.updated.taskId`；`instruction` 是截断摘要，只用于展示，正文仍以 `task.updated.text` 为准。

`task.updated` 的 `planStepId` 把任务正文挂回大纲节点，客户端用 `goalId` + `planStepId` 关联两层视图。它是增量字段，网关始终发送（不按能力省略）：声明 `realtime.plan-graph` 但未声明 `realtime.task-graph` 的客户端同样需要它，而旧客户端会忽略未知字段。规划中取消目标后不再提交迟到的 Plan，也不会产生新任务。

`goal.updated` 是状态而不是语音：下行队列满时网关保留该目标最新一份快照，writer 腾出空位后补发，终态快照不会因背压丢失。由 `gateway/server_wbtest.mbt` 的“a terminal goal snapshot survives a full outbound queue” 锁定。

由 `protocol/codec_test.mbt` 的 goal/schema 测试与 `gateway/integration_test.mbt` 的“goal.updated reports planning, outline, running, and completion”、“an old client never receives goal.updated”、“a degraded goal emits a one-step outline with planVersion 0” 锁定；`livesched/plan_wbtest.mbt` 锁定终态聚合（含 `cancelled` 优先于 `failed`）。

`delegate_task` 受理后，网关立即让实时模型回一句简短的受理确认；任务完成后，网关再以一个新的语音轮次播报结果。因此最终答案通常出现在 `task.updated(status=completed)` 之后的 `audio.delta` / `transcript.final` 中，而不是受理那一轮。任务失败时同样会有一个语音轮次说明原因；用户显式取消导致 `cancelled` 时不再播报。客户端不能假设受理确认和最终结果是同一个回复。

任务长时间运行时，网关按固定间隔（部署配置，默认 60 秒，可关闭）把该任务的最新进展作为一条背景消息注入语音对话，模型会用一句话转达进展。进展注入与结果播报共用同一条通道，不会同时发生；有未回答的权限提示时暂停注入。由 `gateway/integration_test.mbt` 的“running tasks get periodic progress announcements” 锁定。

任务长时间没有任何后台事件（默认 180 秒，`MAJIWARI_TASK_SILENCE_MS` 可调，`0` 关闭）时，网关把它标记为 `failed`、请求 agent 停止，并按失败播报原因，因此一个卡住的后台代理不会让任务无限期停在 `running`，也不会有无声的永久等待。由 `livesched/scheduler_wbtest.mbt` 的 “a silent agent is failed after the silence bound and told to stop” 锁定。

配置了 backend 时，网关还向实时模型提供两个工具：

- `get_agent_task_status`：查询本会话最近的任务或指定 `taskId` 的状态，也可以列出最近的任务。
- `cancel_agent_task`：取消指定任务或最近的未完成任务；`all = true` 取消本会话全部运行中、排队中和等待前置的任务。

工具的名字与描述属于应用层，不属于北向契约：标准应用用上表里的名字，换一套名字不改变任何北向事件与能力。网关按能力路由，模型叫哪个名字都落到同一个能力上。由 `gateway/server_wbtest.mbt` 的 “a renamed tool is registered under its new name” 锁定。

它们和 `delegate_task` 一样只在网关与实时模型之间使用，不新增北向事件。用户问“刚才那个任务怎么样了”或“算了别做了”时，模型通过这些工具得到真实状态再回答。取消会让该任务进入 `cancelled` 终态，并且不会产生迟到的结果播报。由 `gateway/integration_test.mbt` 的“cancel all covers running, queued, and blocked tasks”锁定。

`session.interrupt` 只作用于语音：它打断当前回复、清空播放，不影响任何后台任务——排队和运行中的任务都继续执行，结果照常播报。要停止任务，必须显式调用 `cancel_agent_task`。由 `gateway/integration_test.mbt` 的“interrupt does not cancel running tasks” 锁定。

任务状态只保留在当前会话内，不跨重连恢复；重连后的新会话看不到旧任务。每个会话排队中与等待前置的任务总数受部署配置限制（默认 `4`），达到上限时 `delegate_task` 立即返回错误结果，而不是阻塞实时连接。

## 权限请求

只有客户端在 `session.hello` 里声明了 `realtime.permission`，网关才会发送 `permission.request`。没声明的客户端按“一律拒绝”处理：网关不会发请求，也不会等待超时。

```json
{
  "type": "permission.request",
  "sessionId": "s-1",
  "requestId": "p-3",
  "taskId": "t-1",
  "operation": "execute",
  "description": "echo hello",
  "timeoutMs": 60000
}
```

- `operation` 是稳定 token：`read`、`edit`、`delete`、`move`、`search`、`execute`、`think`、`fetch`、`switch_mode`、`other`。客户端按它选择图标和措辞。
- `description` 由后端撰写，可能包含命令或路径，**只能展示，不能用于判断**。
- `timeoutMs` 是网关等待客户端回答的时间；超时后网关按 `deny` 处理并发送 `permission.resolved`。

客户端回答：

```json
{
  "type": "permission.respond",
  "requestId": "p-3",
  "decision": "allow_once"
}
```

| `decision` | 含义 |
| --- | --- |
| `allow_once` | 只批准这一次请求 |
| `allow_task` | 当前任务内不再询问 |
| `allow_session` | 当前会话内不再询问 |
| `deny` | 拒绝这一次请求 |

未知 `decision` 值是错误（`invalid_event`），不能按批准处理。网关随后用同一个 `requestId` 发送 `permission.resolved`：

| 字段 | 含义 |
| --- | --- |
| `requestId` | 被解决的请求 |
| `decision` | 最终生效的 `decision` |
| `source` | `client`、`timeout`、`policy`（客户端未声明能力或命中会话授权）、`cancelled`（任务被取消，挂起请求按拒绝结算） |

取消任务时，该任务挂起的权限请求不再等超时：网关立即发送同 `requestId` 的 `permission.resolved`，`decision = "deny"`、`source = "cancelled"`，并释放权限锁让下一个任务提问。由 `livesched/scheduler_wbtest.mbt` 的 “cancelling a running task settles its pending permission” 锁定。

`allow_task` / `allow_session` 是网关侧的承诺：后续同类请求由网关直接按同一决定回答，客户端不会再看到 `permission.request`，但会看到 `source = "policy"` 的 `permission.resolved`。授权范围只影响当前连接；重连后的新会话重新询问。

被拒绝的操作会作为工具结果返回给实时模型，由模型向用户解释；网关不会替用户执行任何操作，也不会把拒绝当成批准。

## 断线与重连

- 上游断开时，网关先发 `error`（`code = "provider_unavailable"`，`retryable = true`），再关闭 WS。
- 不可恢复的错误（如 `provider_auth_failed`）`retryable = false`，客户端不应重试。
- 网关不做透明重放：重连是一条新连接、新会话、新 `sessionId`，之前的未播放音频和未完成回复都会丢失。
- 客户端自行 `session.close` 或主动断开时，服务端不保证发出 `error`。
- 网关为一个 WS 连接建立的上游连接只归该连接独占使用，不与其他会话或客户端共享；客户端断开时，这些上游连接必须关闭。

以上承诺由 `gateway/integration_test.mbt` 锁定（上游关闭、客户端关闭、打断顺序）。

## 音频约定

| 方向 | 编码 | 采样率 | 声道 | 分块 |
| --- | --- | --- | --- | --- |
| 上行 | PCM16 little-endian | 16 kHz | 1 | 20–100 ms |
| 下行 | PCM16 little-endian | 24 kHz | 1 | 由服务端决定 |

- 浏览器客户端负责用 WebAudio 重采样；网关不做隐式重采样。
- 网关必须在 `error.message` 中说明格式不匹配的具体字段，不能只说“invalid audio”。
- 打断后，服务端必须停止发送旧回复的 `audio.delta`；客户端收到 `session.interrupt` 的确认前可以丢弃本地待播放缓冲。
- 16 kHz / 24 kHz 常量由 `realtime/dashscope_test.mbt` 锁定；上游 wire 细节见 [../measured/dashscope.md](../measured/dashscope.md)，不属于本契约。

## 错误码

| `code` | 可重试 | 含义 |
| --- | --- | --- |
| `handshake_required` | 否 | 握手前发送了业务事件 |
| `unsupported_version` | 否 | 主版本不兼容 |
| `invalid_event` | 否 | JSON 或字段不合法 |
| `audio_format_unsupported` | 否 | 采样率/编码/声道不支持 |
| `provider_unavailable` | 是 | 上游实时服务不可用 |
| `provider_auth_failed` | 否 | 上游鉴权失败 |
| `session_limit` | 是 | 并发会话超限 |
| `workspace_denied` | 否 | 请求的工作目录不是绝对路径、不存在或不是目录 |
| `backend_unavailable` | 否 | 请求的 backend 不在 `/api/backends` 列表里 |
| `internal_error` | 是 | 未分类的服务端错误 |

## 明确不在契约内

- 内部包名、模块划分、文件布局。
- 上游 provider 的原始 JSON、事件名、错误文本。
- 日志格式、指标名称、追踪字段。
- 视频编解码、传输与渲染细节（视频进入契约之前）。
- 桌面壳、移动端、原生回声消除（等真实需求出现再评估）。
