# 实时输入接入与部署形态

这一页只回答一个问题：ASR 这类实时输入怎么作为可组合的部件接进同一个框架，并让同一份核心同时服务嵌入式与分离式两种部署。

延伸阅读：

- 能力域与三段级联的决策：[0014](../decisions/0014-segmented-asr-tts-voice.md)
- 输出侧与统一模态框架：[modalities.md](modalities.md)
- 框架与应用的分界：[0015](../decisions/0015-framework-application-layer.md)
- 一个会话怎么跑：[../architecture/session.md](../architecture/session.md)
- 分层与依赖边：[../architecture/layers.md](../architecture/layers.md)
- 客户端承诺：[../contract/README.md](../contract/README.md)
- 参照项目的读法：[../reference/notes/pipecat.md](../reference/notes/pipecat.md)、[../reference/notes/livekit-agents.md](../reference/notes/livekit-agents.md)

## 背景

起点时框架只有一个上游入口：`gateway/` 围绕 `ports/realtime.mbt` 的 `RealtimeProvider` 打开一个双工会话，音频进、音频出、转写都由这一个连接产生，client 泵与 provider 泵围着它转。这让「接一种新的实时输入」没有位置——要么换掉整个实时模型，要么在旁边另开一条管线。现在直通实时模型与分段管线都是同一接口的实现，由能力装配选择。

ASR 恰好属于后者：它只有音频进、转写出一条，没有对话、没有工具、也不一定自带 VAD。按「每种交互形式各开一条管线」接，轮次、打断、播报、权限会在每条管线上各写一遍，形态越多分叉越多，这正是要避免的结果。

起点有三处缺口：转写不进 livesched；`asr/`、`tts/` 不存在，`LlmPort` 只有一次性的 `complete`；核心与 HTTP/WS 服务写在同一个模块里，嵌入式没有位置。这三处与部署限制随后都已落地：转写经 `ports/semantic.mbt` 的 `SemanticEvent` 进入 livesched 的唯一语义入口，`asr/`、`tts/`、`LlmPort.stream` 与 `segmented/` 组成分段管线，`session/` 与 `ports/northbound.mbt` 把逻辑会话从传输里拆出，进程内通道测试在 `session/embedded_wbtest.mbt`。已建成的边界见 [../architecture/session.md](../architecture/session.md) 与 [../architecture/layers.md](../architecture/layers.md)。

两件事看着无关，约束却是同一条：编排不认形态，核心不认传输。前半句决定输入怎么进来，后半句决定核心跑在哪。

## 决定

### 输入是一组自报能力的部件，由装配器组合

一种输入不是一条管线，而是一个只声明「自己提供什么能力」的部件；装配器读这些声明，把缺的补上：纯 ASR 没有 VAD 就插 VAD，没有对话与合成就插文本模型与 TTS，实时模型自己够用就直通、不必拆开。手语是「帧进、带时间戳文本出」的又一个同形状部件，文字输入是「没有音频的转写源」，三者与其他部件共用同一个出口，不为其中任何一种单开 WS 路径。

能力域用声明表达，不查表。部件自报模态、流式与增量、VAD 归属、时间戳粒度、中间转写、是否支持工具、是否可打断、输入输出音频格式，字段与取值见 [0014](../decisions/0014-segmented-asr-tts-voice.md)；装配器只读这份声明做判断，不维护「哪种输入该配哪种实现」的硬编码表，也不按厂商名或形态名分支。这样加一种输入是加一个部件，而不是改一处装配逻辑。

能力域类型（`ports/capability.mbt` 的统一 `Capability` 与 `MediaFormat`）、`AsrPort` / `TtsPort` / `RealtimeProvider` 的 `capability()`、`assembly/` 装配器以及 `asr/`、`tts/`、`segmented/` 实现均已落地；直通的实时模型在自动装配下仍优先，装配细节见 [../architecture/upstream.md](../architecture/upstream.md)。

```mermaid
flowchart LR
  ASR["ASR 部件<br/>音频进 · 转写出"]
  VAD["VAD 部件"]
  LLM["对话部件"]
  TTS["TTS 部件"]
  SIGN["手语部件<br/>帧进 · 时间戳文本出"]
  ASM["装配器<br/>只读部件自报的能力域"]
  EV["语义事件出口"]
  LS["livesched"]
  ASR --> ASM
  VAD --> ASM
  LLM --> ASM
  TTS --> ASM
  SIGN --> ASM
  ASM --> EV
  EV --> LS
```

### 各模态在同一个语义入口汇合

`AGENTS.md` 的 Invariant 7 要求各模态进 livesched 前收敛成同一种语义事件——转写、图像、手语文本，各带自己的时间戳与置信度，livesched 只消费这一种，任何模态不得有私有编排路径。起点时转写从 provider 泵直接北向，livesched 只在排空过滤器里见到它；现在网关在转发转写前先写入 livesched 的 `ingest_semantic`，并保持北向事件形状不变。

转写就是语义事件的一种，无论来自实时模型、ASR、手语识别还是文字输入，都从同一个入口进来、进入 livesched，参与编排判断：轮次怎么判、要不要委派、打断时要丢哪一段，都由它按语义事件来定。livesched 只看见「有一段带时间戳的语义内容」，不学它来自麦克风还是摄像头，也不只是把它转手发给客户端。因此纯 ASR 也能走完整链路——转写进来、编排判断、交任务——不必依赖实时模型自带思考。

这条入口不改变 livesched 的职责边界：它仍是调度器，不跑模型、不碰音频、不做语义推理。「用户说了什么、该干什么」的推理仍在上游——planner、文本模型、实时模型；livesched 拿到转写是为了做编排层面的判断与路由，不是自己当大脑。一句话：语义入口让 livesched「看得见语义事件」，但「懂它」仍在上游。

这是统一框架的地基，理由不在美感：入口唯一，「加一种输入」才是加一个部件；入口分叉，打断排空、轮次判定与语义归一就得按形态各写一份，形态一多必然对不齐。

### 核心库化，北向接入抽象，网关降为一种传输实现

两种部署形态都要：嵌入式把核心跑在客户端进程里，进程内直接进出事件，没有 socket；分离式把核心跑在别的进程里，经传输连接。分离式不代表删掉网络服务——两种形态共存，网关保留。

真正的障碍不是编译产物。MoonBit 既能编可执行也能编库，`moon.work` 里每一层本来就是一个独立模块，所以「核心做成库」在产物上没有阻力；阻力在依赖方向——只要核心的依赖图里出现传输，它就再也装不进嵌入式。

核心库化因此指依赖图里没有 socket、也没有 HTTP/WS 服务端的那一部分：事件进出、编排、能力装配、适配器抽象。北向接入在核心这一侧变成一个「事件进出点」，谁持有连接由外壳决定，而不是核心自己必须持有 socket；这一点与客户端一侧已经成立的约定对称，`client/` 的 `Transport` 就明确写着核心不开 socket。

`gateway/` 随之降级为分离式部署下的一种传输实现，和 `realtime/`、`asr/`、`backend/` 一样是可替换实现之一，不再是「框架」这个名字的载体。依赖边在这个仓库是编译期强制的（见 [../../AGENTS.md](../../AGENTS.md) 的架构边界表），所以「核心不含传输」可以用依赖图锁死，不必靠约定。

| | 嵌入式 | 分离式 |
| --- | --- | --- |
| 核心位置 | 客户端进程内 | 独立进程 |
| 北向接入 | 进程内事件进出点 | socket 与握手 |
| 传输会话 | 没有 | 有 |
| 网关 | 不参与 | 一种传输实现 |

### 会话拆两层：逻辑会话与传输会话

一次交互从开始到结束的状态机——轮次、打断、任务、播报、权限——与连接无关，是逻辑会话；socket、握手、重连、心跳只在分离式里存在，是传输会话。嵌入式只有逻辑会话，传输会话整层不存在。

起点时两层是粘在一起的：会话流程既管轮次与打断，又直接读 WebSocket 帧。拆开之后，逻辑会话属于核心，传输会话属于网关；重连的语义（新会话、状态不恢复）仍然只属于传输会话，不能渗进逻辑会话。当前 `session/` 承载逻辑会话，`gateway/` 只保留传输与 `WebSocketNorthbound`，两者经 `NorthboundChannel` 交接文本帧。

这一刀是两种形态真正落地的地方——不是给网关加一个分支，而是把会话切成能脱离 socket 存在的那一半。

```mermaid
flowchart TB
  subgraph EMB["嵌入式"]
    HOST["宿主进程<br/>客户端外壳"]
    CORE1["核心<br/>逻辑会话 · 编排 · 装配"]
    HOST -->|"进程内事件进出"| CORE1
  end
  subgraph SPLIT["分离式"]
    CLI["客户端"]
    GW["gateway<br/>传输会话：socket · 握手 · 重连"]
    CORE2["核心<br/>逻辑会话 · 编排 · 装配"]
    CLI -->|"北向 wire"| GW
    GW -->|"事件进出点"| CORE2
  end
```

## 设计原则

只写有张力的取舍，每条给一个边界。

- 宁可核心不含传输，也不为省一层把 socket 留在核心。边界：核心模块的依赖里出现 `@http`、`@websocket`、`@socket` 即越界——哪怕当前只有一种传输、拆开看着多余。
- 宁可多一层装配，也不为某种形态或某个厂商开私有编排通道。边界：遇到「这个 provider 要特殊处理」时改能力声明或写适配器；在编排路径上加形态判断，等于新开一条管线。
- 宁可部件自报能力（可能报得不准，用适配器测试兜底），也不在装配器里维护能力表。边界：装配器里出现厂商名、型号名或「如果是 ASR 就……」，越界。
- 宁可嵌入式多绕一层进程内转发、沿用同一套事件形状，也不为嵌入式发明第二套事件模型。边界：同一段语义在两种形态下的字段与含义必须一致，不一致就是两套产品。
- 宁可先只让逻辑会话服务一种传输，也不让传输状态提前长进逻辑会话。边界：逻辑会话里出现连接、重连、心跳、超时重发这类概念，越界。

## 与现有架构的关系

### 不动的

- 北向 wire 与契约：事件形状、能力 ID、握手内容都不变，本轮不新增事件与能力（与 [0014](../decisions/0014-segmented-asr-tts-voice.md) 一致），[../contract/README.md](../contract/README.md) 仍是唯一承诺清单。
- `protocol/` 仍只描述 wire，不含传输、厂商名与业务逻辑。
- `livesched/` 仍只做调度：不碰音频、不跑模型、不持 socket；加一种输入不改变它的职责。
- 厂商差异仍止步于适配器；`ports/` 仍只放 trait 与跨边界类型。
- 按 Invariant 2，拆会话拆的是哪里持有连接，不是连几个上游——每个会话独占自己的上游连接（可多于一条），不跨会话共享，重连创建新的上游会话。

### 要动的

- 已落地：依赖图新增「北向接入」这一层抽象（`ports/northbound.mbt` 的 `NorthboundChannel`），接缝由核心声明，网关实现；核心的依赖里只有这条接缝，没有传输。根 `AGENTS.md` 的模块表与 [../architecture/layers.md](../architecture/layers.md) 已同步。
- 已落地：`gateway/` 重新定位为传输实现，「框架」这一角色归核心；`SessionFlow` 与各项泵已从传输剥出到 `session/`。
- 已落地：`LlmPort` 补上流式 token、工具调用参数与取消句柄（`LlmStreamPort`），分段对话段在 `segmented/`。
- 已落地：核心内新增 `assembly/` 装配层与 `asr/`、`tts/` 实现，`RealtimeProvider` 补上 `capability()` 与 `start(group)` 钩子。
- 已落地：livesched 增加语义事件入口 `ingest_semantic`，接收 `SemanticEvent` 用于编排判断；它「只做调度、不跑模型、不碰音频」的职责不变。这正是兑现 Invariant 7（各模态收敛为同一种语义事件、livesched 只消费这一种），不是扩大 livesched 职责。
- 已对齐：[0014](../decisions/0014-segmented-asr-tts-voice.md) 已把「按能力选管线」的判定从网关下移到核心的装配层，因为装配不再是传输职责；两处口径已一致。

## 开放问题

- 同一 workspace 里「库 + 可执行」共享代码是否顺畅：`cmd/` 只做接线够不够，模块之间导入有没有额外摩擦。
- 北向接入抽象的形状：已落为「读、写、关」三个方法的 `NorthboundChannel`，嵌入式与分离式复用同一套编解码（`session/inprocess.mbt`）。
- 契约在嵌入式下的含义：契约写的是 `WS /api/realtime` 与 `GET /api/health`；嵌入式没有端点，承诺退化成「同一套事件语义」，还是嵌入式另立一层。
- `LlmPort` 补齐的时机：已补 `stream`，分段管线已跑通。
- VAD 的归属与槽位：首版按 0014 用服务端 VAD；本地 VAD、以及没有音频的输入（文字、手语）在 VAD 槽位上怎么表达。

## 方向与优先级

先把判断点从传输里挪出来：让 `RealtimeProvider` 也自报能力，装配层只读声明做组合。这是分水岭——做完之后，加一种输入是加部件而不是加路径；没做完，后面每接一种输入都会顺手在网关里多一段分支。

有了装配层，再补 `LlmPort` 的流式 token、工具参数与取消句柄，并做 `asr/` 的第一份实现，让 ASR → 文本 → TTS 这条级联真的装起来、跑通一次中文往返。这一步不动会话结构，可以在现有网关里先验证。

再拆会话两层、抽出北向接入，让核心第一次能在没有 socket 的情况下跑起来；嵌入式是这一步的验收，不是另起一条产品线。最后才把转写并入语义入口：入口一动，livesched 的 intake 与打断排空规则都要跟着改，得等前面几块稳定。

全程的约束是分离式不能退化：每一步都不以「先停掉网络服务」为代价，网关始终可用。
