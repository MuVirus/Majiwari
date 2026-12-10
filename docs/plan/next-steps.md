# 下一步优先级

**这是临时文档**：只回答「现在先做什么」。做完或优先级变化后归档、删除，不长期维护；常驻路线图见 [roadmap.md](roadmap.md)，判断依据见 [AGENTS.md](AGENTS.md)。

## 最优先

这里只有一项，也是唯一写明会阻塞其他事的任务；拆完它，后面才不用继续加深耦合。

- [x] *拆分 livesched 独立模块*: 把任务生命周期、权限仲裁、播报调度从传输壳里拆出来，做成只依赖 `protocol/` 与 `ports/` 的独立单元，模块名 livesched（`MuVirus/livesched`），设计见 [../design/livesched.md](../design/livesched.md)。
  - 为什么：多任务依赖、多子 agent 路由、视频和多客户端形态都建在它上面，越晚拆耦合越深；拆分前任务生命周期、权限仲裁、播报泵挤在 `gateway/server.mbt` 共用的 `SessionFlow` 里，见 [../design/workflows.md](../design/workflows.md) 的「会话内的协程」。
  - 判据：任务与权限行为测试不经过真 socket 就能跑。
  - 对应 [roadmap.md「livesched 会话调度内核 / 编排器演进」](roadmap.md#编排器演进)。

## 其次

按依赖顺序往下做，前一条没完成前不启动后一条。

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
  - 为什么：ACP fork 刚对齐官方规范，profile 机制现成，现在补最便宜；见 [../design/acp.md](../design/acp.md) 与 [0007](../decisions/0007-acp-client-fork.md)。
  - 判据：新增 agent 只加一份 profile 即可接入，`backend/` 与 `cmd/` 通用逻辑不改。
  - 对应 [roadmap.md「基建 / 执行侧 / 多 agent 适配」](roadmap.md#多-agent-适配)。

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
  - 为什么：engine first，且不阻塞上面几项；形态归一的语义通道见 [../design/README.md](../design/README.md)。

- [x] *启动自检与限额*: 已完成，不再是待办。
  - 为什么：运行防护已全 `[x]`，见 [roadmap.md「运行防护」](roadmap.md#运行防护)。
