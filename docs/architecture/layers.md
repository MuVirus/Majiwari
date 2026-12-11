# 分层：框架在下，应用在上

这一页只回答一个问题：Majiwari 进程由哪些模块组成，边界落在哪里。

延伸阅读：

- 一个会话怎么跑：[session.md](session.md)
- 上游怎么接：[upstream.md](upstream.md)
- 模块允许的依赖边：[../../AGENTS.md](../../AGENTS.md)
- 术语：[../reference/glossary.md](../reference/glossary.md)

## 功能：框架在下，应用在上

- 框架负责机制：会话怎么开、事件怎么路由、任务怎么排队执行、权限怎么仲裁。
- 应用负责面：工具叫什么、描述怎么写、受理怎么回话、助手是谁。
- 应用层依赖框架层；框架层永远不 import 应用层，接缝是 `ports/` 里的 `ApplicationProfile`。

```mermaid
flowchart TB
  subgraph L_APP["应用层"]
    APP["app/ 人设 · 工具面 · 回执措辞"]
  end
  subgraph L_FRAME["框架层"]
    GW["gateway/ 会话 · 能力协商 · 事件路由"]
    LS["livesched/ 任务调度 · 权限仲裁 · 播报队列"]
  end
  PORTS["ports/ 中立接口 trait<br/>框架与应用层的唯一接缝"]
  subgraph L_IMPL["可替换实现"]
    RT["realtime/ 实时模型"]
    PL["planner/ 文本规划"]
    BK["backend/ ACP 后端"]
  end
  PR["protocol/ 北向 wire"]
  CLI["client/ 北向事件视图 · 状态机"]
  L_APP -->|"cmd/ 装配并注入 ApplicationProfile"| GW
  L_APP --> PORTS
  GW --> PORTS
  GW --> PR
  GW --> LS
  LS --> PORTS
  LS --> PR
  L_IMPL --> PORTS
  CLI --> PR
```

机制与面的分界不是风格问题：换一个人设、换一套工具名、换一种播报语气，都不该改框架代码。决定见 [0015](../decisions/0015-framework-application-layer.md)。

## 功能：两端都只经过网关

- 客户端一侧只有一套协议与事件，网关不假设对面是浏览器。
- 上游一侧只有 `ports/` 这一层接口，实时模型、ASR→LLM 管线、手语识别器都是可替换实现。
- 采集、播放、重采样都在客户端，网关不碰媒体。

```mermaid
flowchart TB
  CLI["web/ · 未来桌面外壳"]
  CLIENT["client/ 共享协议视图与状态机"]
  GW["gateway/ + ports/<br/>会话 · 能力协商 · 事件路由"]
  RT["实时模型<br/>当前实例"]
  SEG["ASR→LLM 管线<br/>可选路径"]
  SIGN["手语识别<br/>语义通道"]
  CLI --> CLIENT
  CLIENT -->|"北向协议，不绑定上游"| GW
  GW -->|"统一成语义事件"| RT
  GW --> SEG
  GW --> SIGN
```

## 功能：调度独立成一层

- 任务生命周期、权限仲裁与播报调度归 livesched，它不碰 socket、不碰音频。
- 模型推理与工具执行留在上游；livesched 是调度器，不是 agent runtime。
- gateway 是唯一持有 socket 的一层；上行音频从 gateway 直连 provider。

```mermaid
flowchart LR
  CLI["客户端"] -->|"WS"| GW["gateway/"]
  GW -->|"调度"| LS["livesched/"]
  LS -->|"BackendPort"| BK["backend/"]
  BK -->|"后端事件"| LS
  LS -->|"北向事件"| GW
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
| 中立接口 | `ports/` | 不含任何实现 |
| 应用层 | `app/` | 不含会话、调度与传输 |
| 网关 | `gateway/` | 不含任务状态与上游实现 |
| 调度 | `livesched/` | 不含 socket、音频与推理 |
| 装配 | `cmd/` | 不含业务逻辑，只接线 |

模块允许的依赖边写在根 [AGENTS.md](../../AGENTS.md) 的架构边界表里，违规是编译错误。
