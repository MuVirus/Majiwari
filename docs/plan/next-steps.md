# 下一步优先级

**这是临时文档**：只回答「现在先做什么」。做完或优先级变化后归档、删除，不长期维护；常驻路线图见 [roadmap.md](roadmap.md)，判断依据见 [AGENTS.md](AGENTS.md)。

## 最优先

实时语音模型的 token 成本与 tool-less 限制已成语音入口的主约束；先定实时语音框架（ASR+TTS 实现路径）的方向——这仍是实时语音框架，不是离线批处理——把语音入口迁到便宜的文本模型链路，实时 Voice 路径降为可选。

- [ ] *实时语音框架（ASR+TTS 实现路径）*: 把语音入口从单一实时模型换成 ASR → 文本模型（走 `LlmPort`）→ TTS 的三段流式级联，实时模型不再是默认语音路径；这是实时语音框架的实现路径，不是离线语音处理。
  - [ ] 定三段的可替换端口与装配方式，文本模型复用已装配的 chat completions 客户端，流式 token / 工具调用参数 / 取消句柄在同一 `LlmPort` 上扩展。
  - [ ] 对齐语义事件与现有语音行为，验证一条中文语音端到端往返，三段都能流式进、流式出。
  - 为什么：实时语音模型 token 成本高（用户实测决定改方向），且 tool-less 模型根本跑不了编排；ASR+TTS 把语音入口变成便宜的文本模型链路，同时保持实时性。
  - 判据：一条中文语音经 ASR → 文本模型（`LlmPort`）→ TTS 回到音频；有 partial 转写、回复边生成边播、打断立即停三段在途并清播放队列、三段延迟可观测；工具调用（`delegate_goal` / 查询 / 取消）、权限、plan 大纲、播报、取消语义与现有行为等价；实时模型不再是默认语音路径。禁止以「等 ASR 最终转写 → 等文本全文 → 再整段合成」的批处理为验收目标。
  - 这是方向，不是已实现；落地步骤见 [roadmap.md「基建 / 模型侧 / 语音能力」](roadmap.md#语音能力)，目标语音形态见 [orchestrator.md「目标语音形态：实时语音框架（ASR+TTS 实现路径）」](orchestrator.md#目标语音形态实时语音框架asrtts-实现路径)。

- [x] *实时助手跟随用户语言*: 用户中文提问时中文回答，英文提问时英文回答；两种提示词（有工具/纯语音）都覆盖。
  - 为什么：用户实测用中文说话，实时模型直接用英文回复；根因是应用层的两条默认提示词均为英文且无语言跟随规则，用户配置也未用 `MAJIWARI_INSTRUCTIONS` 覆盖。
  - 判据：中文语音轮次输出中文、英文轮次仍英文；有工具与纯语音两条提示词都含语言规则，纯语音版仍不含 tool/delegation 字样。

- [x] *语音侧规划闭环*: 计划就绪后模型收到通知，追问步骤能读出 1/2/3，状态查询给出当前步与剩余步，进展播报不冒充结果。
  - 为什么：真实语音验证里追问步骤答不出、状态只答「执行中」、模型把工具标题当事实，还解释「约 60 秒播报」；根因是 `goal.updated` 不进模型上下文、查询选错目标、progress 与 result 共用一条注入通道，见 [orchestrator.md](orchestrator.md#语音侧闭环缺口)。
  - 判据：追问步骤能读出 1/2/3；状态查询给当前步与剩余步；progress 不冒充结果；计划就绪后模型被通知；不向用户解释 60 秒内部机制。
  - 对应 [roadmap.md「交互形态 / 语音」](roadmap.md#语音)。

- [x] *客户端构建与状态清理*: 重新构建 `web/dist` 并让新会话清空 `goals`，否则 outline 既看不到也会跨会话残留。
  - 为什么：`web/dist` 还是旧构建，未声明 `realtime.plan-graph`，客户端收不到 `goal.updated`；新会话没有清空 `goals`，旧大纲会留在界面上。这是观察语音闭环的前提。
  - 判据：新构建声明 `realtime.plan-graph` 并能渲染 outline；新建会话后 outline 为空。

## 其次

按依赖顺序往下做，前一条没完成前不启动后一条。

- [x] *侧边栏 outline*: 把 web 端目标大纲从对话区上方的内嵌块改成左侧固定宽侧边栏，桌面端与对话区/composer 并排，窄屏回退为纵向或隐藏。
  - 为什么：用户实际反馈期望侧栏；当前 outline 撑满对话区宽度并占用垂直空间，挤压对话与输入区。
  - 判据：桌面端左侧固定宽面板、独立滚动、对话区/composer 不被挤压、窄屏有回退、数据仍来自 `goal.updated`。

- [ ] *播报成本与上下文治理*: 计划只注入一次、步骤变化发增量，progress 节流合并，progress 与 result 分 kind，语音口播紧凑而机器查询仍完整，并记录 usage/token。
  - [x] *计划只注入一次*: 计划就绪时注入一次，步骤变化不重发整份计划。
  - [x] *进度节流合并*: 进度增量按任务 id stage 进窗口，`progress_ticker` 窗口到期合成一条播报；结果仍各一轮，短任务不多说一句过期进展。
  - [x] *progress 与 result 分 kind*: 进度文案标注「不是完成」，结果才带「最终结果」。
  - [x] *语音口播紧凑（机器查询仍完整）*: spoken 消息改为目标状态 + 当前步 + 剩余步数 + 最多 3 个步骤标题；机器查询的 `goal.steps[]` 仍是完整大纲；工具结果瘦身未完成。
  - [x] *会话级代理指标*: contextInjections / spokenAnnouncements / toolOutputs / injectedChars，断线时写日志；上游无 usage 字段，明确不是 token 计数。
  - [ ] *步骤变化发增量*: 逐步骤增量注入仍未实现。
  - [ ] *token 用量*: 上游归一化事件没有 usage/input_tokens/output_tokens 字段，不伪造；判据未满足。
  - 为什么：历史仍全部留在 provider 服务端，无上限、无裁剪、无摘要，工具输出常驻；进度播报已不再逐条新建 response，但成本仍随工具调用与真实轮次增长。
  - 判据：历史不随每次播报与工具输出线性增长；计划就绪不重复注入；能读到 token 用量。进度合并与计划去重已满足，token 用量不满足，整项仍未完成。
  - 对应 [roadmap.md「交互形态 / 语音」](roadmap.md#语音)。

- [ ] *主编排 agent*: 一个目标拆成有依赖的多个任务，按依赖门控并向下游注入上游结果；剩余只有按需路由到多个 ACP 子 agent。
  - 为什么：依赖图、门控、注入、状态查询、默认文本模型规划与目标大纲可见都已完成；剩余缺口是按任务路由，一会话一个子进程的约束未放开。
  - 判据：一个目标能拆出两个有依赖的任务并正确收尾；状态与上下文有可查询入口；只跑单任务时行为与今天一致。
  - 已知限制：同一会话只有一个后台规划泵，规划串行；后到的目标在 `planning` 排队。
  - 对应 [roadmap.md「livesched 会话调度内核 / 编排器演进」](roadmap.md#编排器演进)。

- [x] *规划者端口 + 整图提交*: 把拆解收成 `ports/` 的可替换端口，Plan 存在目标上，默认装配 `model`，`submit_plan` 多步骤一次受理，`delegate_task` 只投影隐式视图。
  - 为什么：拆解方式此前写死在受理路径里，换「子 agent 先出 plan」或「工具感知规划」都要改 livesched；设计见 [0012](../decisions/0012-planner-port.md) 与 [orchestrator.md](orchestrator.md)。
  - 判据：`delegate_task` 路径行为与今天一致；换 `replan` 实现不改 `livesched/`；一张多步骤 plan 能原子受理。
  - 对应 [roadmap.md「livesched 会话调度内核 / 编排器演进」](roadmap.md#编排器演进)。

- [x] *文本模型异步规划与目标大纲*: 默认由后台文本模型经中立 `LlmPort` 出 Plan，单步与多步由规划器决定，实时模型只调用 `delegate_goal`，失败退化为单步；客户端用 `goal.updated` 看目标与大纲。
  - 为什么：实时模型出 Plan 把 token 成本与首句延迟绑在对话回路上；规划只存在网关里，用户看不到目标被拆成了什么。设计见 [0013](../decisions/0013-async-text-planner.md) 与 [orchestrator.md](orchestrator.md)。
  - 判据：`delegate_goal` 立即受理并进入 `planning`；规划中能看到目标与「正在规划」，规划成功后按依赖列出全部步骤；超时、失败或未配置文本模型时退化为单步任务，用户不必重说。
  - 对应 [roadmap.md「livesched 会话调度内核 / 编排器演进」](roadmap.md#编排器演进)。

- [ ] *`Voice` 接口 + 第二个 Voice 适配器*: 先让网关只依赖 `ports/voice.mbt`，再接 OpenAI/Gemini 验证 provider 可替换。
  - 为什么：provider 可替换目前只是承诺，只有 DashScope 一个适配器时无法证伪。
  - 判据：换 provider 不改 `gateway/` 与客户端一行代码；网关只依赖 `ports/voice.mbt`，行为不变。
  - 对应 [roadmap.md「基建 / 模型侧 / 语音能力」](roadmap.md#语音能力)。

- [ ] *多 agent ACP profile*: 给更多 agent 补 profile 并逐个验证接入。
  - 为什么：ACP fork 刚对齐官方规范，profile 机制现成，现在补最便宜；见 [../measured/acp.md](../measured/acp.md) 与 [0007](../decisions/0007-acp-client-fork.md)。
  - 判据：新增 agent 只加一份 profile 即可接入，`backend/` 与 `cmd/` 通用逻辑不改。
  - 对应 [roadmap.md「基建 / 执行侧 / 多 agent 适配」](roadmap.md#多-agent-适配)。

## 已完成

这一节只保留下一步文档需要的完成记录，详细理由与判据见 roadmap。

- [x] *拆分 livesched 独立模块*: 把任务生命周期、权限仲裁、播报调度从传输壳里拆出来，做成只依赖 `protocol/` 与 `ports/` 的独立单元，模块名 livesched（`MuVirus/livesched`），设计见 [../architecture/scheduling.md](../architecture/scheduling.md)。
  - 为什么：多任务依赖、多子 agent 路由、视频和多客户端形态都建在它上面，越晚拆耦合越深；拆分前任务生命周期、权限仲裁、播报泵挤在 `gateway/server.mbt` 共用的 `SessionFlow` 里，见 [../architecture/session.md](../architecture/session.md) 的「会话内的协程」。
  - 判据：任务与权限行为测试不经过真 socket 就能跑。
  - 对应 [roadmap.md「livesched 会话调度内核 / 编排器演进」](roadmap.md#编排器演进)。

## 暂不做

不是否定这些能力，而是前置条件或真实需求还没到；运行防护已全 `[x]`，无需再做。

- [ ] *实时音视频流*: 等传输、编解码与音画同步 ADR 定稿再动工。
  - 为什么：ADR 先行，目前没有传输/编解码 ADR；不提前建 `video/` 包。
  - 对应 [roadmap.md「交互形态 / 音视频」](roadmap.md#音视频)。

- [ ] *手语识别*: 排在视频之后。
  - 为什么：依赖视频采集与帧级时间戳。
  - 对应 [roadmap.md「交互形态 / 手语」](roadmap.md#手语)。

- [ ] *原生音频前处理（AEC/NS/AGC）*: 浏览器侧已有基础处理，出现原生客户端回声时才做。
  - 为什么：out of scope，除非真出回声。

- [ ] *打包分发 / 桌面壳*: 有真实使用需求再进路线图。
  - 为什么：out of scope。

- [ ] *`Vision` 接口 / 图像输入*: 北向事件已预留，暂不接。
  - 为什么：engine first，且不阻塞上面几项；形态归一的语义通道见 [../architecture/README.md](../architecture/README.md)。

- [x] *启动自检与限额*: 已完成，不再是待办。
  - 为什么：运行防护已全 `[x]`，见 [roadmap.md「运行防护」](roadmap.md#运行防护)。
