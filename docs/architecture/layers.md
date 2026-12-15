# 分层：框架在下，应用在上

这一页只回答一个问题：Majiwari 进程由哪些模块组成，边界落在哪里。

延伸阅读：

- 一个会话怎么跑：[session.md](session.md)
- 上游怎么接：[upstream.md](upstream.md)
- 模块允许的依赖边：[../../AGENTS.md](../../AGENTS.md)
- 术语：[../reference/glossary.md](../reference/glossary.md)

## 功能：框架在下，应用在上

- 框架负责机制：会话怎么开、事件怎么路由、任务怎么排队执行、权限怎么仲裁、输出怎么呈现。
- 应用负责面：工具叫什么、描述怎么写、受理怎么回话、播报怎么措辞、助手是谁。
- 应用层依赖框架层；框架层永远不 import 应用层，接缝是 `ports/` 里的 `ApplicationProfile`。
- 逻辑会话与所有泵在 `session/`，它的依赖图里没有 HTTP、WebSocket 或 socket。

```mermaid
flowchart TB
  subgraph L_APP["应用层"]
    APP["app/ 人设 · 工具面 · 回执与播报措辞"]
  end
  subgraph L_FRAME["框架层（不含传输）"]
    SESSION["session/ 逻辑会话 · 握手 · 泵 · 语义入口"]
    LS["livesched/ 任务调度 · 权限仲裁 · 播报队列"]
    PRES["presentation/ 呈现层 · 单在播源仲裁 · 北向映射"]
    ASM["assembly/ 按能力域装配管线与输出"]
    OUT["outputs/ 输出部件：TTS · 文本/字幕"]
    PORTS["ports/ 中立接口 trait<br/>能力域 · 输出端口 · NorthboundChannel"]
  end
  subgraph L_TRANS["传输与可替换实现"]
    GW["gateway/ HTTP 路由 · WS 接入 · WebSocketNorthbound"]
    RT["realtime/ 直通实时模型"]
    SEG["segmented/ ASR→LLM→TTS 分段编排"]
    ADAPTERS["asr/ · tts/ · llm/ · planner/ · backend/"]
  end
  PR["protocol/ 北向 wire"]
  CLI["client/ 北向事件视图 · 状态机"]
  APP -->|"cmd/ 注入 ApplicationProfile"| GW
  APP --> PORTS
  GW --> SESSION
  GW --> PORTS
  SESSION --> PORTS
  SESSION --> LS
  SESSION --> PRES
  SESSION --> ASM
  PRES --> PORTS
  PRES --> PR
  LS --> PORTS
  LS --> PR
  ASM --> PORTS
  OUT --> PORTS
  SEG --> PORTS
  SEG --> PRES
  SEG --> OUT
  RT --> PORTS
  ADAPTERS --> PORTS
  CLI --> PR
```

机制与面的分界不是风格问题：换一个人设、换一套工具名、换一种播报语气，都不该改框架代码。决定见 [0015](../decisions/0015-framework-application-layer.md)。

## 功能：两端都只经过统一出口

- 客户端一侧只有一套协议与事件；`gateway/` 只是分离式部署下的一种传输实现，不假设对面是浏览器。
- 传输会话（socket、握手前升级、WebSocket 帧）只在 `gateway/`；逻辑会话在 `session/`，经 `NorthboundChannel` 收发北向 JSON 文本帧。
- 上游一侧只有 `ports/` 这一层接口，实时模型、ASR→LLM→TTS 分段管线、手语识别器都是可替换实现。
- 采集、播放、重采样都在客户端，会话核心与网关都不碰媒体内容。

```mermaid
flowchart TB
  CLI["web/ · 未来桌面外壳"]
  CLIENT["client/ 共享协议视图与状态机"]
  GW["gateway/ 传输会话<br/>HTTP 路由 · WS 接入 · WebSocketNorthbound"]
  CORE["session/ 逻辑会话<br/>握手 · 泵 · 装配 · 语义入口"]
  RT["realtime/<br/>直通实时模型"]
  SEG["segmented/ + asr/ + llm/ + tts/<br/>ASR→LLM→TTS 分段管线"]
  SIGN["手语识别<br/>语义通道 · 规划中"]
  CLI --> CLIENT
  CLIENT -->|"北向协议，不绑定上游"| GW
  GW -->|"NorthboundChannel 文本帧"| CORE
  CORE -->|"经呈现层输出北向事件"| GW
  CORE -->|"归一化事件"| RT
  CORE --> SEG
  CORE -.-> SIGN
```

嵌入式部署跳过 `gateway/`，由宿主进程直接给 `session/` 一个进程内通道，事件编解码与形状不变。

## 功能：调度独立成一层

- 任务生命周期、权限仲裁与播报调度归 livesched，它不碰 socket、不碰音频。
- 模型推理与工具执行留在上游；livesched 是调度器，不是 agent runtime。
- 客户端连接只在 `session/` 经 `NorthboundChannel` 进出；上游连接由各适配器自己持有。呈现层是北向音频与文本的唯一出口，仲裁同一时刻只有一个在播源。

```mermaid
flowchart LR
  CLI["客户端"] -->|"WS"| GW["gateway/"]
  GW -->|"文本帧"| SE["session/ 逻辑会话"]
  SE -->|"调度动作"| LS["livesched/"]
  LS -->|"BackendPort"| BK["backend/"]
  BK -->|"后端事件"| LS
  LS -->|"状态与公告"| SE
  SE -->|"北向事件（经 presentation/）"| GW
  GW -->|"北向事件"| CLI
```

## 功能：一个事实一个位置

架构页只回答「怎么搭的」，不重复别处的承诺。

| 问题 | 权威位置 |
| --- | --- |
| 客户端能依赖什么 | [../contract/](../contract/) |
| 上游 wire 到底长什么样 | [../measured/](../measured/) |
| 配置键、默认值、术语 | [../reference/](../reference/) |
| 为什么这么定 | [../decisions/](../decisions/) |
| 还没建成的部分 | [../plan/](../plan/) |

## 边界速查

| 层 | 目录 | 不做什么 |
| --- | --- | --- |
| 北向协议 | `protocol/` | 不含传输、厂商名与业务逻辑 |
| 中立接口 | `ports/` | 不含任何实现；含 `NorthboundChannel`、能力域与输出端口 |
| 逻辑会话 | `session/` | 不含 socket、HTTP、WebSocket 与上游实现；只经端口和北向接缝进出 |
| 呈现层 | `presentation/` | 不生产内容、不碰传输与上游 wire；所有输出经它映射为北向事件 |
| 输出部件 | `outputs/` | 不直接构造北向事件、不持有客户端连接；只产内部 `OutputEvent` |
| 装配 | `assembly/` | 不含厂商名、形态名分支与具体实现；只读能力声明做选择 |
| 应用层 | `app/` | 不含会话、调度与传输；实现 `ApplicationProfile` 的工具面与措辞钩子 |
| 网关 | `gateway/` | 不含任务状态、上游实现与逻辑会话；只做 HTTP 路由、WS 接入与北向通道适配 |
| 调度 | `livesched/` | 不含 socket、音频、推理与播报措辞 |
| 上游适配器 | `realtime/`、`segmented/`、`asr/`、`tts/`、`llm/`、`backend/` | 各自封装上游 wire，不构造北向事件，不持有客户端连接 |
| 接线 | `cmd/` | 不含业务逻辑，只装配与注入 |

模块允许的依赖边写在根 [AGENTS.md](../../AGENTS.md) 的架构边界表里，违规是编译错误。
