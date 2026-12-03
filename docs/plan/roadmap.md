# Roadmap

按功能组织，`[x]` 已实现、`[ ]` 未实现；每项写清「为什么是它」和做完的判据，判据不满足就不算完成，不设日期。核心引擎先于交互形态扩张，打包分发、日志形态、桌面壳这类外围事项有真实使用需求再进这张表。术语见 [../reference/glossary.md](../reference/glossary.md)。

目标是实时交互 agent 网关：交互形态（文本与实时语音已通；图像、音视频流与手语识别在下面）在北向各有能力 ID，进入编排器前归一成同一套语义事件；内核按主编排 agent 设计——接收目标、拆成任务、驱动子 agent、跟踪状态与上下文、仲裁权限。一个网关同时承载多个会话，每会话绑定一个上游，来源与播放端由客户端决定。

## 实时语音

这一组是已经跑通的核心链路：把麦克风音频送进上游，再把回复播出来。权威 wire 行为与设计理由分别见 [../design/dashscope.md](../design/dashscope.md) 与 [../design/workflows.md](../design/workflows.md)。

- [x] *实时回路*: 16 kHz 上行 / 24 kHz 下行、服务端 VAD 与打断，DashScope Realtime。权威描述见 [../design/dashscope.md](../design/dashscope.md)。
- [ ] *第二个 Voice 适配器*: OpenAI Realtime 或 Gemini，实现 `Voice` 接口并验证「provider 可替换」。为什么是它：只有 DashScope 一个适配器时这只是承诺而不是事实。判据：换 provider 不改 `gateway/` 与客户端一行代码。
- [ ] *原生音频前处理（AEC/NS/AGC）*: 浏览器侧已有基础处理，出现原生客户端回声问题时才做。判据：外放场景下打断可靠。

## 会话编排

这一组回答网关在一条会话里如何同时处理语音、任务与权限：前三项已落地，后两项要把编排核心从传输壳里独立出来，并让它真正具备规划能力。逐步的流程拆解见 [../design/workflows.md](../design/workflows.md)。

- [x] *北向契约*: `v0.6.5` —— 握手、能力协商、任务与权限事件、错误码、重连，全部由测试锁定。见 [../contract/](../contract/)。
- [x] *后台任务*: `delegate_task` 委派、受理即口头确认、进度合并推送、结果另起一轮播报、语音查询与取消。见 [../design/workflows.md](../design/workflows.md)。
- [x] *权限流*: `permission.request` / `permission.resolved`、四种决定、超时按拒绝处理、审计。见 [../contract/](../contract/) 的「权限请求」。
- [ ] *编排器独立成包*: 任务生命周期、权限仲裁、播报调度目前与传输壳同住 `gateway/server.mbt`；拆成只依赖 `protocol/` 与 `ports/` 的独立单元，传输壳留 `gateway/`。为什么是它：多任务依赖、多子 agent 路由、视频和多客户端形态都建立在它之上，越晚拆耦合越深。判据：任务与权限行为测试不经过真 socket 就能跑。
  - [ ] 抽出任务生命周期
  - [ ] 抽出权限仲裁
  - [ ] 抽出播报调度
  - [ ] 传输壳留在 `gateway/`
- [ ] *主编排 agent*: 一个目标拆成有依赖的多个任务，按需交给 LLM 或 ACP 子 agent，执行中客户端与语音都能查询状态与上下文。为什么是它：现在只有「一次一个任务、串行执行、模型自行决定委派」，离主编排 agent 还差规划与路由。判据：一个目标能拆出两个有依赖的任务并正确收尾；状态与上下文有可查询入口；只跑单任务时行为与今天一致。

## backend

这一组是 agent 的执行侧：一条会话选定一个子 agent 跑任务，agent 的工作目录按会话指定。接入细节见 [../design/backend.md](../design/backend.md) 与 [../design/acp.md](../design/acp.md)。

- [x] *LLM 与 ACP*: OpenAI 兼容 SSE 的 LLM 与 opencode 的 ACP，每会话可选；agent 工作目录按会话浏览文件系统指定。见 [../design/backend.md](../design/backend.md) 与 [../design/acp.md](../design/acp.md)。LLM 侧的模型调用将按 [0006](../decisions/0006-model-interface-layers.md) 拆出 `Llm` 接口。

## 模型接口

这一组把上游模型收成六个能力接口：`Llm`、`Asr`、`Tts`、`Vision`、`Voice`、`Decision`。接口只在 `ports/`，模型客户端只在各能力的适配器模块（`realtime/`、`llm/`、`asr/`、`tts/`、`vision/`、`decision/`），`backend/` 只放 harness，`cmd/` 只做装配；命名规则与取舍见 [0006](../decisions/0006-model-interface-layers.md)。按云端优先接入。

- [ ] *`Llm` 接口*: 把模型调用从 harness 拆出。为什么是它：纯文本 harness 要能换一系列 LLM。判据：换 LLM 只换适配器，不动 `gateway/` 与 harness。
  - [ ] `ports/llm.mbt` 定义 `Llm`
  - [ ] 新建 `llm/` 模块，把 `backend/llm.mbt` 的 HTTP/SSE 客户端迁过去
  - [ ] `backend/llm.mbt` 只留 harness，消费 `Llm`
  - [ ] `cmd/` 装配
- [ ] *`Asr` 与 `Tts` 接口*: 云端 ASR/TTS 适配器，打通「ASR → LLM → TTS」分段管线。判据：一条音频经 ASR 转写、LLM 生成、TTS 合成回音频。
  - [ ] `ports/asr.mbt` / `ports/tts.mbt` 定义接口
  - [ ] 新建 `asr/` / `tts/` 适配器模块
- [ ] *`Voice` 接口*: 把实时语音收成一个能力接口。现在叫 `RealtimeProvider`，需要迁移。判据：网关只依赖 `ports/voice.mbt`，行为不变。
  - [ ] `ports/voice.mbt` 定义 `Voice`
  - [ ] `RealtimeProvider` 改名为 `Voice`
  - [ ] 目录 `realtime/` 保留，实现 `Voice`
  - [ ] `gateway/` 与相关测试跟着改
- [ ] *`Decision` 接口*: Jev 类类型化决策，供编排器做高频小判断。判据：一次决策返回 choice / score / 概率，编排器不把它当生成模型用。
  - [ ] `ports/decision.mbt` 定义 `Decision`
  - [ ] 新建 `decision/` 适配器（Jev 云端 API）
- [ ] *`Vision` 接口*: 图像输入适配器，和下面「交互形态」的图像输入共用一条语义通道。判据：客户端发送图像后模型能看见并回应。
  - [ ] `ports/vision.mbt` 定义 `Vision`
  - [ ] 新建 `vision/` 适配器

## 交互形态

这一组回答语音之外还有哪些输入形态：文本已经跑通（实时语音见上面[「实时语音」](#实时语音)），图像、音视频与手语共用同一套会话与事件模型，编排器不区分一句话来自哪种形态。每项的 ADR 前置条件与判据写在各自条目里，语义通道的定义见 [../reference/glossary.md](../reference/glossary.md)。

- [x] *文本输入*: 北向事件 `input.text` 与能力 `realtime.text-in`，网关直接转给上游的文本通道，测试锁定。见 [../contract/](../contract/) 的事件表。
- [ ] *图像/视觉输入*: 北向事件 `input.image.append` 已在契约中预留。判据：客户端发送图像后模型能看见并回应。
- [ ] *实时音视频流*: 与语音共用会话与事件模型；动工前先写传输、编解码与音画同步 ADR，并在同一份 ADR 里定多个交互形态输入的打断与合并仲裁、媒体处理放在哪一侧。不提前建 `video/` 包。判据：ADR 定稿，一条视频事件从采集到渲染端到端走通。
- [ ] *手语识别*: 作为语义通道接入——独立识别端口把视频帧变成带时间戳的文本或手语 gloss，与 ASR 转写同级进入编排器，编排器不区分来源。为什么排在视频之后：依赖视频采集与帧级时间戳。判据：一段手语视频能转成语义事件并驱动一次对话轮次；关闭该能力时语音交互完全不受影响。

## 运行防护

这一组回答网关如何在多会话与不可信配置下稳定启动和运行：监听前自检配置，运行中限制并发会话与任务队列。

- [x] *启动自检与限额*: 配置启动自检、并发会话上限、任务队列上限、可选 token 鉴权。见 [../reference/configuration.md](../reference/configuration.md)。
