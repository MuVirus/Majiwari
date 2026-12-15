# 统一模态框架：输入收敛，输出分发

这一页只回答一个问题：输入与输出两侧怎么共用同一种部件模型，让加一种形态是加一个部件，而不是加一条管线。

延伸阅读：

- 能力域与三段级联的决策：[0014](../decisions/0014-segmented-asr-tts-voice.md)
- 框架与应用的分界：[0015](../decisions/0015-framework-application-layer.md)
- 输入侧的目标设计：[realtime-input.md](realtime-input.md)
- 一个会话怎么跑：[../architecture/session.md](../architecture/session.md)
- 任务怎么调度：[../architecture/scheduling.md](../architecture/scheduling.md)
- 上游怎么接：[../architecture/upstream.md](../architecture/upstream.md)
- 分层与依赖边：[../architecture/layers.md](../architecture/layers.md)
- 客户端承诺：[../contract/README.md](../contract/README.md)
- 术语：[../reference/glossary.md](../reference/glossary.md)

## 背景

输入侧的目标设计已经成形：一种输入是一个自报能力的部件，装配器读声明把它补成一条完整会话，各形态收敛成同一种语义事件进 livesched。输出侧没有对应的形状。起点时只有一个出口——实时模型自己产音频、自己产转写，provider 泵把归一化事件直接写进出站队列，客户端看到的每一段声音与每一行文字都来自这一跳。下面四个缺口是本页要解决的问题；现在能力域、呈现层、输出端口与输出装配都已落地，内置路径见 [../architecture/session.md](../architecture/session.md) 与 [../architecture/layers.md](../architecture/layers.md)。

四个缺口让它长不出第二种形态。

- 起点时出口的唯一性靠约定而不是结构。出站队列只有一个，写它的入口却可以有很多；TTS 一旦接进来，实时模型的 `audio.delta` 与 TTS 的音频就是两个源，打断与排空要在两处各对齐一次，对齐一旦漂移，用户听到的就是两段声音叠在一起。
- 起点时能力域没有方向。[ports/capability.mbt](../../ports/capability.mbt) 的 `ModelCapability` 只描述「模型读什么、写什么」，媒体格式只有 `AudioFormat`；输出侧的特征——能否累计替换、可否渲字幕、是结构化还是自由文本、是否带标注——没有地方声明，装配器就算想按能力挑输出部件，也没有声明可读。
- 起点时播报绕过输出。livesched 的公告是 `kind` 加一段自由文本，取出来之后经 `send_background_result` 与 `inject_context` 直接注入实时模型，呈现形态只有「模型朗读」一种；播报想变成字幕或别的形态，只能改注入它的那一跳。
- 起点时装配只有输入槽位。`assembly/assembly.mbt` 的 `PartRole` 是 AudioInput、Dialogue、AudioOutput、Vad，`Deficit` 只列输入侧缺什么。输出侧缺什么、缺的是哪种呈现形态，没有对应的表达。

这四处缺口凑到一起，才让输出侧需要一份与输入侧同构的设计。0014 已把默认语音管线定成 ASR → 文本模型 → TTS；TTS 若以「特例」的身份写进网关，字幕、手语、屏幕标注每一种都要再开一次特例。把输出侧定成与输入侧对称的部件模型，加形态才是加部件；否则每加一种输出，都要在网关里多一段只有它走的分支。

2026-12-14 至 15，OpenAI 在 ChatGPT 的 macOS 客户端上线 Skydive（GPT-6.1 Terra）：整屏视频流与原始音频持续输入、边看边听边操作，带两阶段安全检测、用户可接管与屏幕标注。它是产品功能，不是公开协议或 API，所以这里不照它设计接口。它说明的方向是屏幕与视频迟早会成为完整的实时输入，输出侧也会出现标注这类内容形态。按根 [AGENTS.md](../../AGENTS.md) 的约定，视频要等传输与编解码 ADR，本页只预留 `Modality::Video`、`Modality::Sign` 的能力声明与输出槽位形状，不建 `video/`、不实现。

## 决定

输入侧的形状已写在 [realtime-input.md](realtime-input.md)，这里补同一张图的另一半，以及两侧共用的声明。

```mermaid
flowchart LR
  IN["输入部件：ASR / 手语 / 文本 / 实时模型<br/>自报能力"] --> IA["输入装配器<br/>多→一"]
  IA --> EV["语义事件"]
  EV --> LS["livesched<br/>只产语义内容"]
  LS --> CT["OutputContent<br/>回复 / 公告 / 结构化事件"]
  CT --> OA["输出装配器<br/>一→多"]
  OA --> VO["语音输出部件"]
  OA --> TO["文字/字幕输出部件"]
  OA --> SO["手语/视觉输出部件"]
  VO --> OUT["北向事件 / 客户端渲染"]
  TO --> OUT
  SO --> OUT
```

### 一个能力域，两个方向

把 `ModelCapability` 扩展成带方向的统一 `Capability`：`direction`（Input、Output、Duplex）、`modality`、`streaming`、`interruptible`、媒体格式，再加两侧各自的专属字段。输入专属仍是 `vad_owner`、`interim_results`、`timestamps`；输出专属是能否累计替换、可否渲字幕、结构化还是自由文本、是否带标注或可渲染形式。`AudioFormat` 泛化为媒体格式：音频、图像、视频各用同一套显式字段，今天「采样率、声道、编码、分块都不许推断」的原则原样保留。

理由只有一条：装配器按声明匹配，前提是两侧的声明在同一把尺子上。今天 `AsrPort`、`TtsPort`、`RealtimeProvider` 都报 `capability()`，字段却只覆盖输入与音频；输出部件报不出「我能接什么内容」，装配就无从判断，只能靠部署配置写死。字段的取值与首批实现的能力声明见 [0014](../decisions/0014-segmented-asr-tts-voice.md)，本页只改形状，不另立一套取值。

### 输出侧的内容是语义内容，不是音频块

上游只产生语义内容 `OutputContent`，它描述「要表达什么」，不描述音频块或 wire 事件：`kind`（助手回复、公告〔进展、结果、计划〕、结构化事件、动作提示）、`stream_id` 与 `turn_id`、文本或结构化 payload、优先级与生命周期、关联的任务 / 目标 / 权限标识、语言、是否可打断。

每个输出部件实现 `OutputPort`：`present(content)` 送入内容，`interrupt(stream)` 取消在播的一段，`close` 释放资源，`next_event` 返回内部事件 `OutputEvent`（Delta、Done、Cancelled、Failed）。`OutputPort` 不产出 `ServerEvent`：呈现层读 `OutputEvent`，再映射成北向事件；`protocol/` 只认自己的类型，输出端口的内部类型不进 `protocol/`。

理由：音频块与 wire 事件都是「怎么呈现」的结果，不是内容本身。只有把内容抬到语义层，同一份回复才能同时交给语音部件（内部封装 `TtsPort`）、文字 / 字幕部件，以及未来的手语与视觉标注部件；让上游直接产北向事件，等于把呈现形态焊死在产生内容的地方，加一种形态就要改上游。

### 输出装配是分发，不是接力

装配器在 `PartRole` 上增加输出与呈现的槽位，按「内容需求 × 部件能力」把一份内容分给一个或多个输出部件，并新增输出侧的 `Deficit`：没有部件能呈现这类内容时，报缺的是哪种形态，而不是笼统的「装配失败」。默认允许一份内容扇出到多个部件——语音与字幕同时消费同一段回复是正常形状，串行接力只会把延迟叠起来。装配器仍然只读声明：出现厂商名，或「如果是 TTS 就……」这类按形态判断的代码，就是越界。

理由：输入侧是「多归一」，输出侧是它的镜像「一分为多」。两侧用同一套匹配逻辑，才能共用一份能力域与一套测试；另写一套输出专用装配，等于把「形态越多分叉越多」的问题挪到另一侧重演。输入侧的多归一装配按 [realtime-input.md](realtime-input.md) 的设计不重写，改动只落在它读的那份声明上。

### 直通的实时模型是一个内建输出部件

实时模型自带 `audio.delta` 与转写，放任它和输出部件各自写出站队列，就会出现第二个音频源。默认做法是把直通实时模型包成内建的 Duplex 输出部件适配器：它的输出经同一个呈现出口，用 `turn_id` / epoch 加优先级保证同一时刻只有一个在播源，打断统一由呈现层取消并清空。`RealtimeProvider` 的契约保持不变，它仍是「音频进、事件出」的实时会话，只是外面多了一层把它当部件看的适配器。

理由：出站音频源必须只有一个，否则打断要么漏停一处、要么两处规则各写一份。包成部件之后，直通与分段是同一套装配的两种结果，不是两条代码路径。

### 播报与助手文本是同一份内容

livesched 只产生类型化的公告内容（进展、结果、计划），交给输出装配器选呈现形态，不再自己决定「注入给模型朗读」。计划若只给模型看、不面向用户，走独立的 context 注入通道，不混入呈现内容；措辞仍由应用层给，按 [0015](../decisions/0015-framework-application-layer.md) 的方向上移。分段对话部件（`LlmPort`）产出 `OutputContent(Text)`，扇出到 TTS 输出部件与文字 / 字幕输出部件；助手文本回复走同一份内容到文本事件，由客户端渲染，不是另一条管线。

理由：今天公告的 `kind` 与「怎么呈现」绑在注入那一跳上，`progress` 与 `result` 的差别还部分靠文案维持。把公告变成类型化内容之后，三类的语义差别由类型保证，呈现形态由装配决定，加字幕或加口播都不必动调度逻辑。

### 北向仍由呈现层映射

现有 `audio.delta`、`transcript.partial` / `transcript.final`、`task.updated`、`goal.updated`、`permission.request` 的形状不变，本次是内部传输重构。未来新增输出形态时才新增能力 ID 并升 minor，未知能力必须降级；`OutputPort` 的内部类型不得进 `protocol/`。

理由：客户端不该为内部重构付费。而输出形态是客户端可见的变化，必须按 0.x 协议规则升 minor 并写迁移，不能夹在一次重构里顺手改掉。

## 设计原则

只写有张力的取舍，每条给一个边界。

- 宁可所有呈现经唯一出口排队与仲裁，也不让实时 provider 和输出部件各写一份音频。边界：出站音频源只能有一个——出现第二条直接写北向音频的路径，就是越界。
- 宁可内容先归一成语义内容再由部件翻译，也不让任何上游直接产出北向事件。边界：`protocol/` 的事件只能由呈现层构造；上游或部件里出现 `@protocol.ServerEvent` 的构造，就是越界。
- 宁可装配器只按内容需求与能力声明匹配，也不维护厂商 / 形态判断表。边界：装配器里出现厂商名，或「如果是 TTS 就……」这类按实现种类分支的代码，就是越界；要区分就加能力字段。
- 宁可把实时模型保留为内建输出部件，也不为它开第二套事件模型或音频旁路。边界：直通路径与分段路径共用同一个呈现出口与同一套事件形状，直通不得拥有专属的北向通道。
- 宁可新输出形态新增能力 ID 与新部件，也不改既有事件形状或提前升 major。边界：新增形态只能加能力与字段，删改既有字段一律按客户端可见变化升 minor 并写迁移。

## 与现有架构的关系

### 不动的

- 北向 wire 与契约：事件形状、能力 ID、握手内容都不变，本轮不新增事件与能力，[../contract/README.md](../contract/README.md) 仍是唯一承诺清单。
- `protocol/` 仍只描述 wire，不含传输、厂商名与业务逻辑。
- livesched 仍只做调度：不碰音频、不跑模型、不持 socket。它只发语义内容，呈现形态收敛在它之外，职责没有扩大。
- 执行仍归 `BackendPort`。操控电脑不升为输出端口：执行是副作用，不是呈现；其文本、进度与权限确认作为结构化内容呈现，屏幕标注与指针是未来的输出形态，不是新的执行通道。
- 视频与手语不建 `video/` 包、不越 ADR；`OutputPort` 不是绕过 ADR 的入口。
- Invariant 1 仍成立：输出部件只产内部事件，wire 中立由呈现层与网关映射。
- Invariant 6 不变：每一种呈现形态的承诺都要有测试，扇出、打断与单源仲裁都属于要锁的行为。

### 要动的

- 已落地：能力域换形状——`ModelCapability` 统一为带 `direction` 的 `Capability`，`AudioFormat` 泛化为 `MediaFormat{Audio,Image,Video}`，输入专属与输出专属字段分开。Invariant 4 仍是「格式显式」，只是从音频扩到全部媒体。
- 已落地：装配层补输出槽位——`PartRole` 增加输出与呈现角色，`Deficit` 增加输出侧，`plan_output` 按「内容需求 × 部件能力」把内容分给一个或多个输出部件；装配器仍不按厂商名或形态名分支。
- 已落地：新增输出端口 `OutputPort` 与呈现层 `presentation/`（`OutputPresenter`、`map_output_event`、`BuiltinRealtimeOutput`），`outputs/` 提供 TTS 与文字/字幕部件；出站音频源收敛为一处。
- 已落地：livesched 的公告去文本化——`Announcement.kind` 类型化为 `AnnouncementKind`，计划类走独立 `inject_context` 通道；措辞按 [0015](../decisions/0015-framework-application-layer.md) 的同一套办法上移到 `ApplicationProfile`。
- 已对齐：0014 的口径——TTS 落为输出部件的一种实现（`TtsOutputPart` 包装 `TtsPort`），「网关只依赖端口」从输入扩到输出；0015 的口径——类型化公告纳入 `OutputContent`，措辞仍留在应用层；播报从「调度器写句子」变成「调度器给内容、应用层给措辞」。
- 已更新：Invariant 2 已改为「每个会话独占自己的上游连接（可多于一条），不跨会话共享；重连创建新的上游会话」，0014 的 ASR / 文本模型 / TTS 归属在同一处说明。
- 已更新：Invariant 7 已扩写为双向：输入侧多模态收敛为语义事件进 livesched，输出侧 livesched 只发语义内容、呈现形态收敛在它之外，livesched 仍不碰音频。

## 开放问题

- 同一份内容是否允许并行分给多个输出部件（语音加字幕）。已按「允许」落地，`plan_output` 与 `OutputPresenter` 会扇出到多个部件；某一部件失败时是否拖累其他部件仍待确认。
- 实时模型是「包成内建 Duplex 输出部件」，还是「只产语义内容、由外置 TTS 呈现」。已按前者落地为 `BuiltinRealtimeOutput`；若改后者，实时模型自带的转写也要重新找位置。
- `OutputContent` 的类型粒度：`kind` 是否要细分到「权限已拒绝」「任务失败」这类子类，还是由结构化 payload 表达。
- 打断、优先级与排空的归属：已由呈现层执行、会话触发；需要确认打断后已入队的终态内容是否仍要呈现。
- 屏幕标注与动作确认是否进契约。它们既是新的输出形态，也涉及「谁在执行」，是否要独立的能力 ID 与确认流程尚未定。

## 方向与优先级

四个前置步骤都已落地：能力域形状、呈现层与内建实时输出部件、类型化公告与措辞上移、分段对话扇出到 TTS 与字幕。实现边界见 [../architecture/session.md](../architecture/session.md)。

后续扩展仍从本页的部件模型出发：视频与手语排在最后，而且不是靠本页推进：它们等传输与编解码 ADR，本页只留能力声明与槽位形状，接口形状可以随时对齐，实现不能提前。

全程的约束是北向不退：每一步都不以改事件形状为代价，能力 ID 只在真的新增呈现形态时才加，未知能力始终降级。
