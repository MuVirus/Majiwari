# Roadmap

**写法**：`[x]` 已实现、`[ ]` 未实现；每项写清「为什么是它」和做完的判据，判据不满足就不算完成，不设日期。条目怎么归章见 [README.md](README.md)（当前为基建、交互形态、livesched 会话调度内核、运行防护四章）；打包分发、日志形态、桌面壳这类外围事项有真实使用需求再进这张表。术语见 [../reference/glossary.md](../reference/glossary.md)。

**目标**：实时交互 agent 网关：交互形态（文本与实时语音已通；图像、音视频流与手语识别在下面）在北向各有能力 ID，进入会话调度器 livesched 前归一成同一套语义事件；livesched 是这个内核的模块名，按主编排 agent 的目标角色设计——接收目标、拆成任务、驱动子 agent、跟踪状态与上下文、仲裁权限。一个网关同时承载多个会话，每会话绑定一个上游，来源与播放端由客户端决定。

## 基建

外部能力接入——执行侧 ACP 与模型侧能力接口。

### 执行侧

这一组是 agent 的执行侧：与模型侧的能力接口不同，这里管的是任务如何交给子 agent 执行，而不是模型能力本身。`BackendPort` 是任务执行适配器：把上游决策转成对子 agent 的调用，职责覆盖 submit / cancel / tool / permission / next_event；定义在 [ports/backend.mbt](../../ports/backend.mbt)，术语见 [../reference/glossary.md](../reference/glossary.md)。接入细节见 [../design/backend.md](../design/backend.md) 与 [../design/acp.md](../design/acp.md)。

#### 执行通路

这一组是接通的 ACP 执行通路：由 ACP 启动子 agent，并按会话选定后端或降级。

- [x] *ACP 执行器*: 通过 ACP 启动子 agent 执行真实任务，agent 工作目录按会话指定（cwd），内置 profile 与接入方式见 [../design/acp.md](../design/acp.md)。
- [x] *后端选择与降级*: 未设置默认后端时选 `acp`，没有可用 agent 时降级为 `none`（语音-only），见 [../design/backend.md](../design/backend.md)。

#### 多 agent 适配

这一组是把更多 agent 接进执行通路：靠 profile 扩展，不改通用逻辑。

- [ ] *不同 agent 的 ACP 适配*: 补齐各 agent 的 profile 并逐个验证接入。
  - [ ] 按 agent 补 `profiles/<agent>.mbt` 并注册进 `builtin_profiles()`
  - [ ] 逐个验证启动、按会话选择与事件映射
  - [ ] 需要代码级行为时才单开 `agent-<name>/` 模块，见 [0007](../decisions/0007-acp-client-fork.md)
  - 判据：新增 agent 只加一份 profile 即可接入，`backend/` 与 `cmd/` 通用逻辑不改

### 模型侧

这一组把上游模型收成按能力划分的接口：`Asr`、`Tts`、`Vision`、`Voice`、`Decision`。接口只在 `ports/`，模型客户端只在各能力的适配器模块（`realtime/`、`asr/`、`tts/`、`vision/`、`decision/`），`backend/` 只放执行侧的 harness，`cmd/` 只做装配；命名规则与取舍见 [0006](../decisions/0006-model-interface-layers.md)。原 `Llm` 接口规划随 LLM backend 移除，见 [0009](../decisions/0009-remove-llm-backend.md)；文本模型作为规划能力重新引入，只服务拆解、不进 backend，端口只描述 OpenAI 兼容的 chat completions，厂商和端点由部署配置决定，见 [0013](../decisions/0013-async-text-planner.md)。按云端优先接入。

#### 语音能力

这一组收口模型侧的语音能力：ASR/TTS 分段管线与实时 Voice 接口。

- [ ] *`Asr` 与 `Tts` 接口*: 云端 ASR/TTS 适配器，打通「ASR → 文本生成 → TTS」分段管线。
  - [ ] `ports/asr.mbt` / `ports/tts.mbt` 定义接口
  - [ ] 新建 `asr/` / `tts/` 适配器模块
  - 判据：一条音频经 ASR 转写、文本生成、TTS 合成回音频。

- [ ] *`Voice` 接口*: 把实时语音收成一个能力接口，现在叫 `RealtimeProvider`，需要迁移。
  - [ ] `ports/voice.mbt` 定义 `Voice`
  - [ ] `RealtimeProvider` 改名为 `Voice`
  - [ ] 目录 `realtime/` 保留，实现 `Voice`
  - [ ] `gateway/` 与相关测试跟着改
  - 判据：网关只依赖 `ports/voice.mbt`，行为不变。

- [ ] *第二个 Voice 适配器*: OpenAI Realtime 或 Gemini，实现 `Voice` 接口并验证「provider 可替换」。
  - 为什么：只有 DashScope 一个适配器时这只是承诺而不是事实。
  - 判据：换 provider 不改 `gateway/` 与客户端一行代码。

#### 决策与视觉

这一组是模型侧另外两类能力：类型化决策与图像视觉输入。

- [ ] *`Decision` 接口*: Jev 类类型化决策，供 livesched 做高频小判断。
  - [ ] `ports/decision.mbt` 定义 `Decision`
  - [ ] 新建 `decision/` 适配器（Jev 云端 API）
  - 判据：一次决策返回 choice / score / 概率，livesched 不把它当生成模型用。

- [ ] *`Vision` 接口*: 图像输入适配器，和下面「交互形态」的图像输入共用一条语义通道。
  - [ ] `ports/vision.mbt` 定义 `Vision`
  - [ ] 新建 `vision/` 适配器
  - 判据：客户端发送图像后模型能看见并回应。

## 交互形态

用户以何种模态进入同一会话，形态归一为语义事件：文本、实时语音、图像、音视频流与手语共用同一套会话与事件模型，livesched 不区分一句话来自哪种形态，见 [../design/README.md](../design/README.md) 的形态无关条目。每项的 ADR 前置条件与判据写在各自条目的子列表里，语义通道的定义见 [../reference/glossary.md](../reference/glossary.md)。

### 语音

这一组是已经跑通的核心链路：把麦克风音频送进上游，再把回复播出来。权威 wire 行为与设计理由分别见 [../design/dashscope.md](../design/dashscope.md) 与 [../design/workflows.md](../design/workflows.md)。第二个 Voice 适配器见[基建·模型侧](#模型侧)，不在这里重复。

- [x] *实时回路*: 16 kHz 上行 / 24 kHz 下行、服务端 VAD 与打断，DashScope Realtime，权威描述见 [../design/dashscope.md](../design/dashscope.md)。
- [x] *语音侧规划闭环*: 规划就绪后模型能收到通知，状态查询读出当前步与剩余步，进展播报不冒充结果；缺口与优先级见 [next-steps.md](next-steps.md#最优先)。
  - [x] *计划就绪注入*: 计划从「规划中」转「已规划」时给模型一次可见通知。
  - [x] *状态查询选当前目标*: 无 id 时优先当前活跃目标，返回当前步与剩余步。
  - [x] *progress 与 result 分离*: 进展与结果使用不同注入 kind，进展里的工具标题不再被当作事实。
  - [x] *双转写去重*: 同一 response 的两路转写只保留一条 final，`PlaybackClear` 后迟到 final 丢弃。
  - 判据：追问步骤能读出 1/2/3；状态查询给出当前步与剩余步；progress 不冒充结果；计划就绪后模型被通知；不向用户解释 60 秒内部机制。
  - 为什么：依赖图、门控、规划与大纲事件都已就绪，只差语音侧消费；今天模型读不到 outline、分不清进展与结果，这是当前最高优先级。
- [ ] *播报成本与上下文治理*: 计划只注入一次、步骤变化发增量，进度节流合并，progress 与 result 分 kind，语音口播紧凑而机器查询仍完整，并记录 usage/token。
  - [x] *计划只注入一次*: 计划就绪时注入一次，步骤变化不重发整份计划。
  - [x] *进度节流合并*: 增量按任务 id stage 进窗口，`progress_ticker` 是唯一播报时钟，窗口到期把多个任务/步骤合成一条进展播报，不再逐条新建 response；结果保持自己的一轮播报。
  - [x] *progress 与 result 分 kind*: 进度文案标注「不是完成」，只有结果带「最终结果」措辞；结果不受进度窗口影响。
  - [x] *语音口播紧凑（机器查询仍完整）*: spoken 消息改为目标状态 + 当前步 + 剩余步数 + 最多 3 个步骤标题；机器查询的 `goal.steps[]` 仍是完整大纲；工具结果瘦身未完成；planning/cancelled 保持短文案。
  - [x] *会话级代理指标*: 注入次数、合并播报轮数、工具输出次数与注入文本字符数按会话计数并在断线时写日志；上游没有 usage 字段，这些不是 token 计数。
  - [ ] *步骤变化发增量*: 计划仍只在就绪时注入一次；逐步骤增量注入未实现。
  - [ ] *token 用量*: 上游归一化事件没有 usage/input_tokens/output_tokens 字段，不伪造 token；判据「能读到 token 用量」未满足。
  - 判据：会话历史不随每次播报和工具输出线性增长；计划就绪不重复注入；进度不每次新建一轮；能读到 token 用量。前三项中的进度合并与计划去重已满足，历史仍留上游且工具输出常驻；token 用量不满足，因此整项仍未完成。
  - 为什么：今天历史全部留在 provider 服务端，无上限、无裁剪、无摘要，每次播报新建一轮，工具输出常驻，成本随播报与工具调用线性增长。
- [ ] *原生音频前处理（AEC/NS/AGC）*: 浏览器侧已有基础处理，出现原生客户端回声问题时才做。
  - 判据：外放场景下打断可靠。
- [x] *实时模型能力门控*: 按模型 profile 决定注册哪些工具与提示词，tool-less 模型只暴露纯语音，健康接口标注 `supportsTools`，目录排除或显式标记为纯语音模式。
  - 判据：3.1 flash 下不再出现 `<tool_call>` 或谎称交办；UI 不展示不可用的计划与任务能力；`GET /api/health` 能让客户端判断模型是否支持工具。
  - 为什么：网关按 backend 注册工具，provider 再静默丢弃 `tools`，提示词仍要求交办，客户端却继续协商 `realtime.plan-graph`；能力矩阵见 [../reference/realtime-models.md](../reference/realtime-models.md)。

### 文本

这一组是文本模态：走北向文本事件与能力，由网关直接转给上游。

- [x] *文本输入*: 北向事件 `input.text` 与能力 `realtime.text-in`，网关直接转给上游的文本通道，测试锁定，见 [../contract/](../contract/) 的事件表。

### 图像

这一组是图像模态：作为语义事件进入同一会话，北向事件已预留。

- [ ] *图像/视觉输入*: 北向事件 `input.image.append` 已在契约中预留。
  - 判据：客户端发送图像后模型能看见并回应。

### 音视频

这一组是音视频流模态：与语音共用会话，动工前先定 ADR。

- [ ] *实时音视频流*: 与语音共用会话与事件模型；动工前先写传输、编解码与音画同步 ADR，并在同一份 ADR 里定多个交互形态输入的打断与合并仲裁、媒体处理放在哪一侧，不提前建 `video/` 包。
  - 判据：ADR 定稿，一条视频事件从采集到渲染端到端走通。

### 手语

这一组是手语模态：作为语义通道接入，排在视频之后。

- [ ] *手语识别*: 作为语义通道接入——独立识别端口把视频帧变成带时间戳的文本或手语 gloss，与 ASR 转写同级进入 livesched，livesched 不区分来源。
  - 为什么：排在视频之后，依赖视频采集与帧级时间戳。
  - 判据：一段手语视频能转成语义事件并驱动一次对话轮次；关闭该能力时语音交互完全不受影响。

## livesched 会话调度内核

会话调度器 livesched（`MuVirus/livesched`），术语见 [../reference/glossary.md](../reference/glossary.md) 的 livesched 词条；它是「主编排 agent」这个目标角色的当前承载模块。它负责队列、执行、任务状态与上下文、权限仲裁、播报调度，永不作 agent runtime；模型推理与工具执行留在上游。拆分设计见 [../design/livesched.md](../design/livesched.md)，逐步的流程拆解见 [../design/workflows.md](../design/workflows.md)。

### 已通能力

这一组是 livesched 已跑通的能力：北向契约、后台任务与权限流。

- [x] *北向契约*: 北向 wire 契约 `v0.8.0` —— 握手、能力协商、任务与权限事件、错误码、重连，全部由测试锁定；按会话选择实时模型、音色与 ACP 模型，`task.updated` 携带目标、依赖与结果引用，见 [../contract/](../contract/)。
- [x] *后台任务*: `delegate_task` 委派、受理即口头确认、进度合并推送、结果另起一轮播报、语音查询与取消，见 [../design/workflows.md](../design/workflows.md)。
- [x] *权限流*: `permission.request` / `permission.resolved`、四种决定、超时按拒绝处理、审计，见 [../contract/](../contract/) 的「权限请求」。

### 编排器演进

这一组覆盖 livesched 的拆包独立与向主编排 agent 的演进。

- [x] *livesched 独立成模块*: 把任务生命周期、权限仲裁、播报调度拆成只依赖 `protocol/` 与 `ports/` 的独立单元，模块名 `MuVirus/livesched`，传输壳留 `gateway/`，设计见 [../design/livesched.md](../design/livesched.md)。
  - [x] 抽出任务生命周期
  - [x] 抽出权限仲裁
  - [x] 抽出播报与任务事件调度
  - 为什么：多任务依赖、多子 agent 路由、视频和多客户端形态都建立在它之上，越晚拆耦合越深。
  - 判据：任务与权限行为测试不经过真 socket 就能跑。

- [x] *主编排 agent*: 一个目标拆成有依赖的多个任务，按依赖门控、向下游注入上游结果，执行中客户端与语音都能查询状态；按需交给多个子 agent 的路由已落地，目标设计见 [orchestrator.md](orchestrator.md)。
  - [x] *规划者端口与整图提交*: 把拆解收成可替换端口，Plan 存在目标上，默认装配 `model`，`submit_plan` 多步骤一次受理；设计见 [0012](../decisions/0012-planner-port.md)。
  - [x] *规划可见与目标大纲*: 新增 `goal.updated` 与能力 `realtime.plan-graph`，客户端按大纲显示规划中、已规划、执行中的步骤与依赖；设计见 [0013](../decisions/0013-async-text-planner.md) 与 [orchestrator.md](orchestrator.md)。
    - 判据：规划中能看到目标与「正在规划」；规划成功后按依赖列出全部步骤；执行中步骤状态随事件更新；未声明能力的客户端回到 `v0.8.0` 行为且不断连。
    - 为什么：规划只存在网关里时，用户无法判断目标被拆成了什么，只能再问一遍。
  - [x] *文本模型异步规划*: 默认由后台文本模型经中立 `LlmPort` 产出 Plan，单步与多步由规划器决定，实时模型只调用 `delegate_goal`；设计见 [0013](../decisions/0013-async-text-planner.md) 与 [orchestrator.md](orchestrator.md)。
    - 判据：`delegate_goal` 立即受理并进入 `planning`；简单目标产出单步 Plan、复杂目标产出多步 Plan，实时模型不参与判断；规划成功走整图受理；超时、失败或未配置文本模型时退化为单步任务，用户不必重说。
    - 为什么：实时模型出 Plan 把 token 成本与首句延迟绑在对话回路上；让实时模型选单步/多步，则等于把拆解换个名字留在回路里。
  - [x] *按任务路由到多个子 agent*: `gateway/routing.mbt` 的 `RoutingBackend` 门面按 `task_id` 把后端调用送到目标 agent 的独立子进程；`submit_plan` 步骤与规划器 `PlanStep` 可带可选 `target`，网关受理时登记路由，门控、注入、取消与结果照旧。目标只能是已公布的 agent profile id，未知 id 或超过 `MAJIWARI_MAX_BACKENDS`（默认 4）降级到默认后端；`target` 不进北向 wire。设计见 [../design/backend.md](../design/backend.md) 与 [../design/livesched.md](../design/livesched.md)。
  - 为什么：依赖图、门控、注入、状态暴露、规划者端口、默认文本模型规划、目标大纲与按任务路由都已落地；`target` 从预留形状变成可用的内部路由字段。
  - 判据：一个目标能拆出两个有依赖的任务并正确收尾；状态与上下文有可查询入口；只跑单任务时行为与今天一致；两个不同目标落不同子进程且不串事件，关闭时全部回收；`next_event` 抢在后台 `submit` 前也能命中目标后端并结束；两个目标同发 `"p-1"` 时权限分别投到正确进程且都结算；未知/超限/建后端失败/关闭后登记都写带 task id、target、原因的服务端日志；任务终态与答复后即清路由，不等 `close()`。均已满足，见 [../design/backend.md](../design/backend.md) 与 [../design/acp.md](../design/acp.md) 的测试说明。
  - 已知限制：同一会话只有一个后台规划泵，规划串行；后到的目标在 `planning` 排队，等前一个目标规划结束或被取消后才开始。每个会话的额外后端数受 `MAJIWARI_MAX_BACKENDS` 限制。

- [x] *取消保留现场*: graceful = 请求停止后短收尾（由 agent 异步完成，网关不等），forced = 立即封存现场；取消后保留过程与最后结果，并能回答做到哪、留下什么。真正按需 kill 另议，不宣称已杀进程。
  - 判据：取消后状态查询能读出已完成步骤、剩余步骤与残留；graceful 与 forced 在记录上可区分；cancelled 记录在会话内有上限并可随断线清理；取消不产生播报。
  - 为什么：取消先标 `cancelled`，再用空 text/step 覆盖并拒绝后续更新，ACP 只发 `session/cancel` 不杀进程，也没有归档，用户问「做到哪、留下什么」时无现场可读。
  - 现状：取消保留取消瞬间的 text/step 快照并从 goal/plan 推导摘要写进 `text`（不改 wire）；两种模式都只发 `session/cancel`、封存现场、不等收尾窗口、不接受迟到补写，forced 在摘要标注残留未知且不关闭会话后端，后续任务可执行；内部分辨 `cancel_mode`，状态查询读摘要与已完成/剩余步骤，cancelled 归档按显式上限淘汰且随 `TaskStore` 在断线时清理；规划中、级联与 `all` 取消同样写摘要，取消不播报、只由状态查询读出。实现见 [../design/livesched.md](../design/livesched.md) 与 [../design/workflows.md](../design/workflows.md)。
  - 另议：ACP 没有「杀单个 task」的通知，真正按需 kill 子进程或单任务强杀不在本次实现内；`force` 只表示立即封存，不是销毁进程。

## 运行防护

这一组回答网关如何在多会话与不可信配置下稳定启动和运行：监听前自检配置，运行中限制并发会话与任务队列。

- [x] *启动自检与限额*: 配置启动自检、并发会话上限、任务队列上限、可选 token 鉴权，见 [../reference/configuration.md](../reference/configuration.md)。
