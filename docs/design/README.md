# 设计总览

Majiwari 为什么建成这样，分两层读：本篇是系统总览，[workflows.md](workflows.md) 把一次交互拆成四条工作流逐步讲解，[realtime.md](realtime.md) 讲 provider 适配设计，[backend.md](backend.md) 讲 backend 设计；已验证的 wire 行为也在本目录：[dashscope.md](dashscope.md)、[acp.md](acp.md)、[llm.md](llm.md)。术语见 [../reference/glossary.md](../reference/glossary.md)；客户端承诺在 [../contract/](../contract/)；配置键在 [../reference/configuration.md](../reference/configuration.md)；怎么跑起来见 [../guides/getting-started.md](../guides/getting-started.md)。

## 一句话

Majiwari 以单个网关进程交付 agent 编排框架：一个 MoonBit 原生进程托管静态页面与 `WS /api/realtime`，客户端的音频、文本（以及未来的视频）归一成事件，交给可替换的实时 provider 与 backend，结果归一化后推回客户端。按 [术语表](../reference/glossary.md) 的判据，它是应用层网关而不是媒体网关——管边界，不管内容。

```text
Browser / Native client
        │  WS JSON (provider-neutral)
        ▼
┌──────────────────────────────────────────────┐
│ gateway/                                     │
│  HTTP static + /api/health + /api/realtime   │
│  session lifecycle · capability negotiation  │
│  event routing · backpressure · reconnect    │
└───────────────┬──────────────────────────────┘
                │ normalized events
       ┌────────┴─────────┐
       ▼                  ▼
┌──────────────┐   ┌──────────────┐
│ realtime/    │   │ backend/     │
│ DashScope    │   │ LLM / ACP    │
│ OpenAI …     │   │ MCP tools    │
└──────┬───────┘   └──────┬───────┘
       │ provider wire     │ tool calls
       ▼                  ▼
   Upstream APIs      Agent runtimes
```

## 包边界

各层在根 `moon.work` 中是独立模块：`MuVirus/protocol`、`MuVirus/ports`、`MuVirus/gateway`、`MuVirus/realtime`、`MuVirus/backend`、`MuVirus/config`、`MuVirus/cmd`。

| 包 | 职责 | 禁止 |
| --- | --- | --- |
| `protocol/` | 事件类型、JSON 编解码、版本与能力常量、错误码 | 网络、文件、provider、backend |
| `ports/` | 连接 `gateway/` 与 provider/backend 的 trait | 具体实现、网络 |
| `gateway/` | 连接、会话、路由、静态资源、健康检查 | 直接拼接 provider 报文 |
| `realtime/` | provider 适配器与事件映射 | 感知客户端 wire 细节 |
| `backend/` | `BackendPort` 与 LLM/ACP/MCP 适配器 | 感知音频传输 |
| `audio/` | 采集、播放、重采样 | 感知会话业务 |
| `config/` | 配置目录发现、dotenv 解析、上限解析 | 网络、会话、provider |
| `cmd/` | 组装依赖、读配置、启动 | 业务分支 |

依赖方向：`cmd → gateway/realtime/backend/audio → ports → protocol`。`gateway/` 与 `realtime/` 是兄弟包，互不 import，只共享 `ports/`——provider 的 wire 细节才没有机会渗进网关（论证见 [../decisions/0002-ports-package.md](../decisions/0002-ports-package.md)）。`protocol/` 不含 IO，所以能同时编译到 native 和 wasm。

## 配置与准入

- 配置根：`MAJIWARI_CONFIG_DIR` > 当前目录 `.majiwari` > 用户目录，只读 `config.env`，进程环境变量最高。`config/` 只负责解析；`cmd/main` 解释成 provider、backend、上限和鉴权参数，并在监听前自检——非法配置直接退出。
- `SessionLimiter` 控制并发会话：握手通过占名额，连接关闭释放，超限收 `session_limit`。backend 是「目录 + 工厂」，`GET /api/backends` 是唯一发现入口。
- 鉴权在 WS 升级前完成，同一 token；只做准入，不是用户身份。

## 会话与后台任务

```text
connect → session.hello → session.ready → streaming → session.close
                │                            │
                └── unsupported_version ─────┘
                                             └── provider_unavailable → 关闭或重连
```

- 一个 WS 连接一个会话一个上游；客户端断开必须关闭上游，不留孤儿会话。
- 上游断开发 `provider_unavailable`（`retryable = true`），重连与否客户端决定；网关不做透明重放，避免重复计费。重连就是新会话。
- 下行 `audio.delta` 走 256 条有界队列；上行不排队，靠 TCP 背压。
- 语音与后台任务解耦：`session.interrupt` 只打断语音回复并清空播放；`delegate_task` 受理的任务在后台执行，完成后另起一轮语音播报，状态查询与取消用 `get_agent_task_status` / `cancel_agent_task` 语音操作。任务只属于当前会话，重连不恢复。
- 逐步的流程拆解（会话内协程、四条工作流、打断顺序、任务状态机）见 [workflows.md](workflows.md)。

## 主编排 agent

网关内核是一个编排 agent，不是模型本身。用户说出目标，实时模型决定要不要委派；编排器负责排队、执行、跟踪任务状态与进度、仲裁权限、调度播报。推理与工具执行都在上游——实时模型和 backend——网关只持有任务事件与会话状态。

当前边界：一个会话选定一个子 agent，任务串行执行；可以语音查询任务状态与取消；结果另起一轮播报。尚未实现：把一个目标拆成有依赖的多个任务、跨任务共享上下文、在多个子 agent 之间路由。能力本身见 [../plan/roadmap.md](../plan/roadmap.md) 第 2 项，前置是先把编排核心拆成独立单元（第 1 项）。

这个定位解释了一批看起来超出「转发」职责的行为：任务状态、权限流、受理即确认、结果播报。它们是编排 agent 的职责，不是媒体处理的职责。

## 视频与平台

- 音视频共用一套会话与事件模型；视频尚未进契约，进入前先写 ADR，不提前建 `video/` 包、不提前引编解码依赖。
- 手语识别按语义通道处理：视频帧进独立识别端口，出来的是与 ASR 转写同级、带时间戳的文本或 gloss；编排器不区分来源，关闭该能力不影响语音。
- 主目标 native；采集、播放与重采样是客户端职责，浏览器只是当前唯一的参考客户端（native-first 论证见 [../decisions/0001-native-first.md](../decisions/0001-native-first.md)），来源与去处由客户端决定；网关不做隐式重采样。原生回声消除等真实需求出现再评估。

## 失败处理原则

能降级就降级；`error.retryable` 是客户端唯一的重试依据；`internal_error` 带可检索的日志 ID；日志不出现 API key、Authorization 和完整音频。
