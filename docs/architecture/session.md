# 一个会话怎么跑

这一页只回答一个问题：一个客户端会话从握手到结束，中间发生了什么。

延伸阅读：

- 分层与边界：[layers.md](layers.md)
- 任务怎么调度：[scheduling.md](scheduling.md)
- 上游怎么接：[upstream.md](upstream.md)
- 客户端承诺：[../contract/README.md](../contract/README.md)
- 上游实测 wire：[../measured/](../measured/)

## 功能：逻辑会话与传输会话

- 逻辑会话在 `session/`：握手、能力协商、各项泵、任务与语义路由都在这里，依赖图里没有 HTTP、WebSocket 或 socket。
- 传输会话只在分离式部署的 `gateway/`：HTTP 路由、WS 升级、`WebSocketNorthbound` 适配器与静态资源；它通过 `pub using @session` 保留原有公开 API。
- 两者只经 `ports/northbound.mbt` 的 `NorthboundChannel`（`recv_text` / `send_text` / `close`）交接同形 JSON 文本帧；嵌入式宿主可直接用 `session/inprocess.mbt` 的 `InProcessChannel`，不需要 socket。

```mermaid
flowchart LR
  CLI["客户端"] -->|"WS /api/realtime"| GW["gateway/<br/>WS 接入 · HTTP 路由"]
  GW -->|"WebSocketNorthbound"| SE["session/run_session<br/>握手 · 泵 · 路由"]
  SE -->|"北向帧"| GW
  GW -->|"北向帧"| CLI
  EMB["嵌入式宿主"] -->|"InProcessChannel"| SE
```

## 功能：会话内的协程

- 会话建立时，`session/run_session` 启动一组常驻协程（泵），上述工作流都是它们之间的协作。
- 协程之间共享一份会话状态：出站队列、任务与目标记录、播报队列、权限状态、注入的规划器与共享的任务序号。
- 如果 provider 自带后台泵，`bridge` 在启动下列泵之前调用 `provider.start(group)`，让它们加入同一个会话任务组并随会话结束而停止；拉取式 provider 用默认空实现。

| 协程 | 职责 |
| --- | --- |
| client 泵 | 读客户端事件：音频直通上游；打断时经呈现层取消在播源并排空旧音频 |
| provider 泵 | 读上游事件：转写先进入 livesched 语义入口，再经内建实时输出部件与呈现层映射成北向事件；受理工具调用 |
| writer 泵 | 把出站队列发给客户端；队列有界，慢客户端反过来压住上游读取 |
| 任务 runner ×N | 从任务队列取任务，驱动后端跑到终态 |
| announcer | 逐轮注入语音对话：结果各一轮，同一窗口的进展合成一条；计划类走独立上下文注入 |
| 进展 flusher | 把运行中任务的脏进度合并成至多一条状态事件 |
| 进展 ticker | 唯一的播报时钟：把进度窗口合成一条进展播报 |
| 规划泵 | 从后台取规划请求，调用规划器产出计划图并提交 |
| 停滞泵 | 目标停住后取内部信号，请规划器重排；第一版规划器不重排 |

```mermaid
flowchart LR
  CP["client 泵"] -->|"音频"| UP["上游"]
  UP -->|"事件"| PP["provider 泵"]
  PP --> WQ["有界出站队列"]
  WQ --> WP["writer 泵"]
  WP --> CLI["客户端"]
  CP -->|"打断"| CANCEL["取消上游 + 排空旧音频"]
  RUNNER["任务 runner ×N"] -->|"提交"| BK["后端"]
  BK -->|"事件"| PP
  PP --> ST["状态表 / 播报队列"]
  ANN["announcer"] --> ST
  ST -->|"注入上游"| UP
```

- 上行音频不排队：client 泵直接交给上游，靠 TCP 背压；下行经有界队列，写得慢的客户端阻塞上游读取，而不是无限占内存。
- 协程在 await 点交错；跨多条帧或多个 await 的序列（写上游、审计行、权限对话框）用互斥锁串行化，其余共享状态靠协作式调度的让出点保证。

## 功能：语音实时交互

- 打断有两条触发路径：上游 VAD 判定用户开口，或客户端主动请求打断。
- 会话关闭即关闭上游，不留孤儿会话；上游断开上报可重试错误，重连是新会话。

```mermaid
sequenceDiagram
  participant CLI as 客户端
  participant GW as 网关传输
  participant SE as 会话核心
  participant UP as 上游
  CLI->>GW: WS 帧（握手）
  GW->>SE: recv_text
  SE->>SE: 校验版本 / backend / 工作目录 / 限额
  SE->>UP: 打开上游、注册任务工具、预热
  SE-->>GW: send_text（就绪）
  GW-->>CLI: session.ready
  CLI->>GW: 音频帧 ×N
  GW->>SE: recv_text
  SE->>UP: 交给上游（不排队，TCP 背压）
  UP-->>SE: 用户开口（上游判定）
  SE-->>GW: playback.clear（reason=用户打断）
  GW-->>CLI: 清空播放
  UP-->>SE: 累计转写
  SE-->>GW: transcript.partial
  GW-->>CLI: 转写片段
  UP-->>SE: 音频增量 ×N
  SE-->>GW: audio.delta ×N（经有界出站队列）
  GW-->>CLI: 音频增量 ×N
  UP-->>SE: 转写终稿
  SE-->>GW: transcript.final
  GW-->>CLI: 转写终稿
  CLI->>GW: 主动打断
  GW->>SE: session.interrupt
  SE->>UP: 取消上游当前回复（经在播输出部件）
  SE->>SE: 排空队列中该回复的旧音频
  SE-->>GW: playback.clear（reason=客户端打断）
  GW-->>CLI: 清空播放
```

会话侧的打断顺序固定：

```mermaid
flowchart TB
  S1["1. 经呈现层取消在播输出源（上游 provider 被中断）"] --> S2["2. 排空队列中该回复的旧音频"]
  S2 --> S3["3. 回清空播放"]
  S3 --> S4["附带：丢掉进度类播报，保留结果类播报<br/>后台任务不受影响"]
  TRIG["打断触发：上游判定用户开口 / 客户端主动打断"] --> S1
```

- 同一轮回复的助手转写只保留一路，上游哪一路为空才取另一路；同一轮的终稿只发一次。
- 清空播放之后迟到的终稿直接丢弃，不新开一行。上游是否真的双路发送尚未用日志确认，去重按幂等实现。
- 所有下行音频与文本都经呈现层唯一出口：直通实时模型被包成内建输出部件，音频、转写、清空播放与错误先翻成内部 `OutputEvent`，由 `presentation/OutputPresenter` 仲裁与映射后再写北向队列；任务与目标状态等透传事件保持原形状。

## 功能：语义入口与类型化播报

- 转写进入北向之前先写入 livesched 的唯一语义入口 `ingest_semantic`，记录轮次状态；livesched 只看得见模态无关的语义事件，不碰音频也不跑模型。
- 播报按类型区分：进展、结果、计划。进展与结果经 `OutputContent` 送入呈现层，再由内建实时输出部件以新的一轮语音讲出；计划走独立的上下文注入通道，不触发语音。措辞来自 `ApplicationProfile`，不写在调度器里。

## 功能：任务派发

- 客户端不能直接派任务：用户说出目标，实时模型调用交办工具，只带一句目标描述。
- 会话核心立即回执并把目标登记为「规划中」，后台规划泵经文本模型产出一张计划图，再交给整图校验与提交路径；实时回路从不等待规划。

```mermaid
sequenceDiagram
  participant RM as 实时模型
  participant PP as provider 泵
  participant Q as 任务队列
  participant RUN as 任务 runner
  participant BK as 后端
  RM->>PP: 交办
  PP->>PP: 解析目标
  PP->>Q: 入队
  PP-->>RM: 受理回执
  PP-->>RM: 状态事件（排队）
  RM-->>PP: 口头确认
  Q->>RUN: 取任务
  RUN->>BK: 提交
  BK-->>RUN: 事件流
```

- provider 泵受理后立刻回执，模型马上说一句「正在处理」或「正在规划」；真正的规划在后台协程里进行，语音环完全不等待。
- 带前置的步骤要等计划入表后才出现，模型不会把规划中的目标说成正在处理。
- 规划结果决定后续：成功就整图提交并发一份完整大纲；失败、超时、未配置文本模型或图不合法都退化为单步任务并发一份单步大纲；连准入名额都没有时目标按失败收场。

| 规划结果 | 会话动作 |
| --- | --- |
| 成功 | 整图提交，发完整大纲 |
| 失败、超时、未配置文本模型、非法图 | 退化为单步任务，发单步大纲 |
| 退化后连准入名额都没有 | 目标按失败收场 |

- 计划就绪后，会话核心向实时模型注入一条内部消息：编号步骤、摘要与依赖。

```mermaid
flowchart TB
  INJ["计划注入（不触发语音）<br/>编号步骤 + 当前可执行步骤"]
  INJ --> APP["追加到模型上下文，不开启新回复"]
  APP --> WAIT["先等当前回复结束（上限 20 秒），再写"]
```

- 计划只注入一次，不随每次步骤变化重发。等待超时后仍可能被上游拒绝，注入不保证成功；计划本身保留在会话状态里，仍可由状态查询读到。

## 功能：打断不碰后台任务

- 打断只作用于语音：当前回复被打断、播放被清空。
- 排队和运行中的任务继续执行，结果照常播报；要停任务必须显式说「把任务取消了」。
- 打断排空时丢掉音频与转写类事件，但保留终态与等待前置的状态事件；即使打断前已入队，排空后仍会回写客户端，界面不会停在「运行中」，等待前置的节点也不会从计划图上消失。

## 已知限制

- 任务与状态只属于当前会话，重连不恢复；这是 [../contract/README.md](../contract/README.md) 的承诺而不是缺陷。
- 一个会话一个 agent 子进程，任务并发受默认参数限制（排队 4、同时执行 2）；并发上限与进展间隔都可用配置键调整，见 [../reference/configuration.md](../reference/configuration.md)。
- 重排那条路当前不可达：第一版规划器的重排恒返回「不重排」，目标以失败收场。
