# 上游怎么接

这一页只回答一个问题：上游（实时模型、分段管线的 ASR/文本模型/TTS，以及任务后端）怎么接进来，差异停在哪一层。

延伸阅读：

- 分层与边界：[layers.md](layers.md)
- 会话怎么跑：[session.md](session.md)
- 任务怎么调度：[scheduling.md](scheduling.md)
- 上游实测 wire：[../measured/](../measured/)
- 模型能力矩阵：[../reference/realtime-models.md](../reference/realtime-models.md)

## 功能：provider 差异止步于适配器

- provider 之间的差异（事件模型、音频格式、打断语义、保活方式）停在适配器内，会话核心不感知。
- 适配器只做翻译，provider 原始错误的原文只进日志。

| 输入 | 输出 |
| --- | --- |
| provider 原始 JSON | 归一化事件 |
| provider 原始错误 | 契约里的错误码 |

```mermaid
flowchart LR
  CLI["client"] -->|"北向协议"| GW["gateway"]
  GW -->|"归一化事件"| RA["realtime adapter"]
  RA -->|"provider JSON"| UP["upstream"]
  UP -->|"provider 原始错误"| RA
  RA -->|"契约错误码"| GW
```

provider 的差异若渗进 `session/`，每加一个 provider 就要改客户端协议；分层把这份差异关在适配器里。

- provider 的 `capability()` 返回统一的能力域（`Capability`：方向、模态、流式与增量、可打断、媒体格式，输入与输出专属字段），装配层只读这份声明选管线，见 [layers.md](layers.md) 与 [0014](../decisions/0014-segmented-asr-tts-voice.md)。
- `RealtimeProvider` 的 `start(group)` 是默认空实现的钩子：需要后台泵的实现（分段管线）在会话任务组里启动自己的协程，拉取式 provider 保持空操作。

## 功能：分段管线也是一种上游实现

- 语音上游有两种可装配的形态：直通的 `realtime/` 模型，或 `segmented/` 把 ASR、文本模型与 TTS 组成同一个 `RealtimeProvider`。
- `asr/` 与 `tts/` 分别在 `AsrPort` / `TtsPort` 后面封装流式识别与合成；`llm/` 在 `LlmPort` 上提供流式对话、工具调用与取消；装配器按能力声明决定走直通还是分段，缺件时打开会话返回 `provider_unavailable` 并列出缺项。
- 分段管线的回复扇出到 TTS 与流式文字/字幕两种输出部件，经同一呈现层出口映射为现有北向事件，不改 wire 形状。

```mermaid
flowchart LR
  SE["session/ 会话核心"] -->|"RealtimeProvider"| RT["realtime/ 直通实时模型"]
  SE -->|"RealtimeProvider"| SEG["segmented/ 分段编排"]
  SEG -->|"AsrPort"| ASR["asr/"]
  SEG -->|"LlmPort.stream"| LLM["llm/"]
  SEG -->|"TtsPort"| TTS["tts/"]
  ASR --> UP["上游 wire"]
  LLM --> UP
  TTS --> UP
  SEG -->|"OutputPort"| OUT["outputs/ TTS · 文字/字幕"]
  OUT --> PRES["presentation/ 呈现层"]
```

`VOICE_PIPELINE` 的默认、强制取值与配置键见 [../reference/configuration.md](../reference/configuration.md)；分段管线的配置与能力装配边界见 [layers.md](layers.md) 与 [session.md](session.md)。

## 功能：转写统一为累计值

- 上游两个方向的转写编码不同，适配器统一成累计值，北向只做替换、不追加。
- 用户侧本来就是累计值，助手侧是增量 delta。

| 方向 | 上游编码 | 北向编码 |
| --- | --- | --- |
| 用户转写 | 累计值 | 累计值 |
| 助手转写 | 增量 delta | 累计值（适配器累加） |

```mermaid
flowchart LR
  U["用户转写"] -->|"累计"| UT["转写片段（累计）"]
  A["助手转写"] -->|"适配器累加 delta"| AT["转写片段（累计）"]
  UT --> REPLACE["客户端：整行替换，不追加"]
  AT --> REPLACE
```

## 功能：两条结果注入路径

- 工具结果与后台任务结果走两条不同的注入路径，防止播报本身又变成一轮工具调用。
- 一个会话只有一个回复槽，注入前必须等当前回复结束。

| 来源 | 注入形状 |
| --- | --- |
| 工具结果 | 函数调用结果 |
| 后台任务结果 | 普通消息 + 专用指令 + 禁止再调工具 |
| 计划就绪 | 内部上下文消息（不开启新回复） |

后台任务的结果与进展公告先经类型化 `Announcement` 变成语义内容，由呈现层的输出部件落到 `send_background_result`；计划类公告直接走 `inject_context`。

```mermaid
flowchart LR
  TR["工具结果"] --> FC["函数调用结果"]
  BR["后台结果"] --> MSG["普通消息 + 禁止调工具"]
  FC --> WAIT["等当前回复结束"]
  MSG --> WAIT
  WAIT --> WRITE["写入上游"]
```

## 功能：打断只看适配器自己的状态

- 空闲时发取消请求会被服务端拒绝，并被误映射成「上游不可用」，让客户端误以为要重连。
- 所以只在「已创建回复」到「回复结束」之间才取消。

```mermaid
flowchart TB
  CREATED["回复已创建"] --> WINDOW["可取消区间"]
  WINDOW -->|"区间内取消 ✓"| CANCELED["已取消"]
  WINDOW --> END["回复结束"]
  CREATED -.->|"区间外取消"| ERR["服务端报错「没有进行中的回复」"]
  ERR -.->|"误映射"| DOWN["上游不可用 ✗"]
```

## 功能：按模型能力门控工具与提示词

- provider 丢弃工具列表只能让上游收不到工具，不能让网关停止广告能力，所以门控必须发生在网关装配层。
- 提示词仍要求交办时，模型会把工具调用念出来或谎称受理；客户端也还会协商计划能力，大纲区域永远空着。

```mermaid
flowchart TB
  RMP["resolve_model_profile"] --> SUPP["supports_tools"]
  SUPP --> CMD["cmd/ 健康目录<br/>（只收录支持工具的模型）"]
  CMD --> TOGW["交给 gateway"]
  SUPP --> GW["会话核心按本次会话解析出的模型决定"]
  GW --> G1["1) 不传任务工具（后端是 acp 也一样）"]
  GW --> G2["2) 向应用层要本次会话的提示词<br/>（不交办、不提工具的纯语音版）"]
  GW --> G3["3) 握手去掉任务 / 任务图 / 计划图 / 权限能力"]
```

- 能力判定只发生在适配器侧的一个函数里，其它地方都读同一份 profile，不会出现「上游丢弃了工具但网关还在广告能力」的漂移。
- 提示词归应用层：网关只判断能不能用工具，向应用层要本次会话的提示词；交办版与纯语音版由应用层决定，见 [layers.md](layers.md)。

## 功能：任务后端是一个端口

- 所有后端实现同一个端口，网关与调度器只看端口，不看具体是谁。
- 端口形状：预热、托管内部循环、跑完一个任务并发出带任务号的事件、让任务停下、回答工具调用、回答权限请求、取该任务的下一个事件、释放任务路由项、释放资源。

```mermaid
flowchart TB
  CALLERS["session/ / livesched / provider pump / runner"]
  CALLERS --> PORT["BackendPort（ports/backend.mbt）<br/>只有这一个接口"]
  PORT --> SINGLE["单后端实现<br/>（ACP adapter）"]
  PORT --> FACADE["路由门面<br/>（按 target 分发到多个进程）"]
```

## 功能：ACP 后端与进程归属

- ACP（Agent Client Protocol）是编辑器与编码 agent 之间的 JSON-RPC 协议，Majiwari 扮演 **client**：启动 agent 进程、创建会话、发送指令，把输出与权限请求翻译成后端事件。
- 默认路径是一个会话一个子进程，一个任务一个 ACP session。

| 规则 | 内容 |
| --- | --- |
| 进程与会话 | 一个会话一个子进程，一个任务一个 ACP session |
| 可见性 | 任务间互不可见，指令必须自包含 |
| stderr | 必须排空，否则管道写满卡死 |
| 进程意外退出 | 在途请求全部报错，下次任务重拉新进程 |

```mermaid
flowchart LR
  GW["session/"] -->|"提交任务"| ACP["ACP 客户端<br/>（fork MuVirus/acp）"]
  ACP -->|"JSON-RPC"| PROC["agent 子进程<br/>（如 opencode acp）"]
  PROC -->|"后端事件（文本 / 进度 / 权限请求）"| GW
```

- ACP 客户端是工作区内的 fork（`acp/`），为什么 fork 见 [0007](../decisions/0007-acp-client-fork.md)，本地改动见 [`acp/PATCHES.md`](../../acp/PATCHES.md)，实测 wire 见 [../measured/acp.md](../measured/acp.md)。
- 子进程预热在会话建立时后台完成，把一两秒冷启动藏进用户说第一句话的时间里；失败不打扰，下次任务重试。

## 功能：按任务路由的路由门面

- 门面实现同一个后端端口，替代注入的单一后端；下游看到的签名一字未变。
- 内部持有会话原后端和一张「目标 → 后端句柄」表：空目标是会话默认，非空目标是某个 agent profile id，由工厂懒建独立进程。

```mermaid
flowchart TB
  GW["session/"] -->|"提交任务（task_id）"| F["路由门面"]
  F -->|"目标为空"| DEF["原后端（默认）"]
  F -->|"目标为 X"| FAC["工厂"]
  FAC --> XP["X 的 ACP 后端（独立进程）"]
```

- 受理任务时，会话核心在**同一个无 await 的区间**把任务号绑定到后端句柄，再让任务入队。提交与取事件都读这个已绑定的句柄，不再临时解析或回退——否则 runner 的提交尚未建好后端时，先到的事件会挂到默认队列，目标进程无人消费而任务挂死。

## 功能：权限答复按复合键路由

- ACP 的权限 id 每个子进程都从 `"p-1"` 开始，不同进程会撞号；单用请求号会互相覆盖、把答复投错进程，并让原权限永不结算。
- 门面的键是 **(任务号, 请求号)**。

```mermaid
flowchart TB
  PA["进程 A"] -->|"请求号 p-1"| RA["权限请求（任务 7）"]
  RA --> KA["记 (7, p-1) → 后端 A"]
  PB["进程 B"] -->|"请求号 p-1"| RB["权限请求（任务 9）"]
  RB --> KB["记 (9, p-1) → 后端 B"]
  ANS["答复 (9, p-1)"] --> HIT["投到后端 B ✓<br/>（单用请求号会投错进程）"]
```

- 任务到终态就清掉该任务的路由与待答项，不等会话关闭，长会话不累积陈旧绑定。

## 功能：目标降级与默认后端

- 目标只能是握手时公布的 agent profile id。未知 id、超过后端数量上限、工厂失败、会话已关闭后的登记，都降级到会话默认后端。

| 触发 | 结果 |
| --- | --- |
| 未知目标 id | 落到会话默认后端 |
| 超过后端数量上限 | 落到会话默认后端 |
| 工厂失败 | 落到会话默认后端 |
| 会话已关闭后的登记 | 落到会话默认后端 |

降级时不新建进程、不报错也不崩，但会写服务端日志：只含任务号、目标与稳定原因 token，不含用户输入或 payload。

- 默认后端是 `acp`：客户端不选、`MAJIWARI_BACKEND` 也未设置时选它。探测不到 agent 命令时，这个**隐式默认**降级为 `none`（纯语音）。
- 显式配置而命令不可用时拒绝启动，保留可用性门控。可用 id 由健康接口公布，客户端按 id 选择，不传命令或参数。

## 功能：权限只翻译，不决策

- 会话核心把上游的权限请求翻译成北向权限请求，请求号由会话核心生成，不泄漏上游细节。
- agent 没提供匹配选项就回「取消」，绝不替用户批准。
- 「记住」由 agent 自己实现，与网关侧的一次性/按任务/按会话抑制相互独立。

```mermaid
flowchart LR
  REQ["上游权限请求"] --> K["kind → operation<br/>（read / edit / execute / ...）"]
  REQ --> T["title → description（只展示）"]
  REQ --> I["id → 网关生成的请求号"]
```

## 功能：MCP 立场与工作目录

- 创建会话时的 MCP 服务器列表固定为空，不注入不代理；agent 自己配置的 MCP 照常可用。
- 一个会话一个目录，握手选定、会话内不可换、不创建目录；agent 目录独立于 Majiwari 启动目录。
- **不是安全边界**：agent 以网关进程身份运行，要强隔离就上独立进程或容器。

## 已知限制

- provider 原始错误只映射成契约错误码，原文只进日志，客户端拿不到上游的具体报错文本。
- 上游归一化事件流不带 token 用量，网关侧的计数只是代理计数，不是 token 计数。
- 取消只发上游取消通知，不杀子进程；真正按需杀进程尚未实现，见 [../plan/roadmap.md](../plan/roadmap.md)。
- 后端里的工具回答是空操作：安全但不路由。
