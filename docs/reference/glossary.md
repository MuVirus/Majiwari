# 术语表

第一次读 Majiwari 的文档或代码，先查这张表。每个术语只在这里定义一次。

延伸阅读：

- 契约：[../contract/](../contract/)
- 设计理由：[../architecture/](../architecture/)
- 配置：[configuration.md](configuration.md)

## 架构与角色

| 术语 | 意思 | 更多 |
| --- | --- | --- |
| 网关（gateway） | 单一北向协议入口：终止客户端会话、按能力协商，把归一化事件路由到可替换的上游（provider 与 backend）。判据是「管边界、不管内容」：不做媒体转码或混流；模型推理与 agent 执行都在上游，网关只做编排 | [../architecture/](../architecture/) |
| 编排框架（orchestration framework） | 产品类别：提供会话、任务、权限、播报的编排骨架与扩展点（ports），以单个网关进程交付，客户端通过协议接入 | [../architecture/](../architecture/) |
| livesched（会话调度器） | 会话内实时任务调度器：管任务生命周期、权限仲裁与播报调度，不碰音频、不跑模型；是「主编排 agent」这个目标角色的当前承载模块，组件不等于角色 | [../architecture/scheduling.md](../architecture/scheduling.md) |
| 主编排 agent（orchestrator agent） | 目标角色：把一次请求拆成任务、驱动子 agent、跟踪任务状态与进度、仲裁权限并调度播报；推理由实时模型发起，执行落在 backend；当前承载模块是 livesched，规划经端口接入，路由尚未实现 | [../architecture/scheduling.md](../architecture/scheduling.md) |
| 规划者（planner） | 把一个目标拆成 Plan 的可替换组件，经 `PlannerPort` 接入；目标态由后台文本模型承担，单步还是多步也由它决定 | [0012](../decisions/0012-planner-port.md) |
| 文本模型（text model） | 请求-响应式的聊天模型，经厂商中立的 `LlmPort` 接入，只描述 OpenAI 兼容的 chat completions；在后台把目标拆成 Plan，不参与实时对话回路，端点和厂商由部署配置决定 | [0013](../decisions/0013-async-text-planner.md) |
| 子 agent（sub-agent） | 被委派执行任务的上游 agent：会话选定的 ACP agent；任务在其上执行，上下文不跨会话共享 | [../architecture/upstream.md](../architecture/upstream.md) |
| `protocol/` | 事件类型与 JSON 编解码所在包，不含 IO，必须能编译到 native 和 wasm | [../architecture/](../architecture/) |
| `ports/`（接口定义包） | 只放接口（trait）的包：规定网关能向上游要求什么，具体实现放在各适配器里 | [../architecture/](../architecture/) |
| 应用层（application layer） | 决定产品面的那一层：工具叫什么、描述怎么写、受理怎么回话、助手是谁；住在 `app/`，只依赖 `ports/`。框架层永远不 import 它，换人设或换工具名不必改框架 | [0015](../decisions/0015-framework-application-layer.md) |
| `ApplicationProfile` | 应用层与框架层之间的接口（trait），住在 `ports/`：工具表、按名字找能力、回执措辞、系统提示词；`cmd/` 构造实现并注入网关 | [0015](../decisions/0015-framework-application-layer.md) |
| provider | 上游实时语音服务的适配器，住在 `realtime/`；当前是 DashScope Realtime | [../measured/dashscope.md](../measured/dashscope.md) |
| backend | 处理委派任务的后端适配器（ACP），住在 `backend/`；`none` 是不处理任务的纯语音降级 | [../architecture/upstream.md](../architecture/upstream.md) |
| `BackendPort` | 所有 backend 实现的统一接口（trait）：`submit` / `cancel` / `respond_tool` / `respond_permission` / `next_event` / `close` | [../architecture/upstream.md](../architecture/upstream.md) |
| 归一化事件 | provider 原始 JSON 翻译成的统一事件（`ProviderEvent`），与北向服务端事件同名同形 | [../architecture/upstream.md](../architecture/upstream.md) |
| 泵（pump） | `bridge` 里驱动一个会话的常驻协程：client / provider / writer / announcer / flusher / ticker / tool_runner | [../architecture/session.md](../architecture/session.md) |
| 上游 wire | provider 或 backend 的原始 JSON 协议；只出现在适配器里，不外泄 | [../contract/](../contract/) |
| 北向 | 从网关流向外部客户端的方向；「北向事件」「北向契约」指客户端能依赖的部分 | [../contract/](../contract/) |

## 协议与会话

| 术语 | 意思 | 更多 |
| --- | --- | --- |
| 契约（contract） | 客户端唯一可以依赖的承诺清单，每条由测试锁定 | [../contract/](../contract/) |
| 会话（session） | 一条 WS 连接从 `session.hello` 到关闭的完整生命周期；一个会话绑定一个上游连接 | [../contract/](../contract/) |
| 握手（handshake） | 连接后客户端先发 `session.hello`、服务端回 `session.ready` 的固定流程 | [../contract/](../contract/) |
| 能力 ID | `realtime.audio-in` 这样的稳定字符串；客户端按它分支，不比较版本号 | [../contract/](../contract/) |
| 上游（upstream） | 网关为会话连接的另一端：实时 provider（语音）或 backend 背后的 agent（任务） | [../architecture/](../architecture/) |
| `transcript.partial` | 当前片段的累计文本（不是增量），客户端整行替换 | [../contract/](../contract/) |
| `retryable` | 错误事件上的布尔字段，客户端决定要不要重连的唯一依据 | [../contract/](../contract/) |
| Locked by | 契约表的一列，写锁定该承诺的测试文件；没有测试的行为不算承诺 | [../contract/](../contract/) |

## Backend 与 ACP

| 术语 | 意思 | 更多 |
| --- | --- | --- |
| ACP | Agent Client Protocol：编辑器与编码 agent 之间的 JSON-RPC 协议；Majiwari 扮演 client | [../measured/acp.md](../measured/acp.md) |
| opencode | 一个 ACP agent CLI；`opencode acp` 是默认的 ACP agent 命令 | [../measured/acp.md](../measured/acp.md) |
| agent profile | 一份描述 ACP agent 如何启动的数据：command、args、可选默认 model、子进程 env 与映射为进度的 `session_info_update._meta` 键；由配置覆盖 | [../measured/acp.md](../measured/acp.md) |
| `none` | 纯语音 backend：不注册任何后台任务工具，只要对话 | [../contract/](../contract/) |
| `delegate_goal` | 标准应用注册给实时模型的默认交办工具；参数只有目标描述，拆成几步交给规划器决定。工具名由应用层决定，网关按能力路由 | [orchestrator.md](../plan/orchestrator.md) |
| `delegate_task` | 内部单步受理路径，接受一条 instruction 与可选依赖；默认不注册给实时模型，供测试与单步退化复用 | [orchestrator.md](../plan/orchestrator.md) |
| `get_agent_task_status` / `cancel_agent_task` | 标准应用注册给实时模型的另外两个工具：语音查询目标、大纲与任务，语音取消目标或任务 | [../contract/](../contract/) |
| 工作目录（workspace） | ACP agent 读写文件、执行命令的目录；每个会话一个，握手时选定 | [../architecture/upstream.md](../architecture/upstream.md) |
| 预热（warmup） | 会话建立后立刻在后台启动 agent 进程并完成 `initialize`，省掉第一个任务的冷启动 | [../architecture/upstream.md](../architecture/upstream.md) |

## 任务与权限

| 术语 | 意思 | 更多 |
| --- | --- | --- |
| 后台任务（task） | 目标经 Plan 投影出的异步工作；单步退化与测试走内部 `delegate_task`；状态 `queued` → `running` → 终态 | [../contract/](../contract/) |
| 目标（goal） | 一次交办要达成的结果，`goal_id` 是它的标识；会话内的 Plan 与任务都挂在它下面，只作分组，不承载路由或优先级 | [../plan/orchestrator.md](../plan/orchestrator.md) |
| 计划（Plan） | 一个目标下的步骤图：`PlanStep` 的有序集合，步骤间用 `depends_on` 表达先后；按 revision 管理，任务用 `plan_step_id` 回指节点 | [0012](../decisions/0012-planner-port.md) |
| 目标大纲（outline） | `goal.updated` 里的目标级全量视图：目标状态加该目标下所有步骤的 `stepId`、instruction 摘要、状态、`taskId` 与 `dependsOn`；客户端按它渲染层级，`planVersion = 0` 表示单步退化或隐式投影 | [0013](../decisions/0013-async-text-planner.md) |
| 规划中（planning） | 目标状态：已受理但 Plan 未就绪，此时还没有任务，实时回路不等待；声明 `realtime.plan-graph` 的客户端经 `goal.updated` 看到它 | [orchestrator.md](../plan/orchestrator.md) |
| `tool_runner` | 真正执行任务的独立协程；默认最多 2 个并发执行，不阻塞 provider 读取 | [../architecture/session.md](../architecture/session.md) |
| `send_background_result` | 任务完成后把结果注入一个新的实时语音轮次的内部函数 | [../architecture/session.md](../architecture/session.md) |
| 播报（announcement） | 任务结果或周期进展作为新的语音轮次注入对话；经播报队列串行发出，排队中的多条合并成一条 | [../architecture/session.md](../architecture/session.md) |
| `operation` | 权限请求上的稳定 token（`read` / `edit` / `execute` / …），客户端按它选图标和措辞 | [../contract/](../contract/) |
| decision | 客户端对权限请求的回答：`allow_once` / `allow_task` / `allow_session` / `deny` | [../contract/](../contract/) |
| `source` | `permission.resolved` 上的字段：结果来自 `client`、`timeout` 还是 `policy` | [../contract/](../contract/) |

## 音频

| 术语 | 意思 | 更多 |
| --- | --- | --- |
| PCM16 | 16 位线性 PCM 编码（little-endian）。上行 16 kHz、下行 24 kHz、单声道 | [../contract/](../contract/) |
| VAD / turn detection | 语音活动检测与轮次判定，DashScope 服务端完成；`smart_turn` / `smart_turn_v2` / `semantic_vad` 是不同模型的取值 | [../measured/dashscope.md](../measured/dashscope.md) |
| 打断（barge-in） | 用户在模型说话时开口；网关取消上游回复、丢弃旧音频、要求客户端清空播放 | [../architecture/](../architecture/) |
| 重采样（resampling） | 把麦克风采样率转成 16 kHz 上行；浏览器 WebAudio 负责，网关不做隐式重采样 | [../architecture/](../architecture/) |

## 交互形态

| 术语 | 意思 | 更多 |
| --- | --- | --- |
| 交互形态（modality） | 客户端与 agent 交互的输入形态：文本与实时语音已实现，图像、实时音视频流与手语识别在规划中 | [../plan/roadmap.md](../plan/roadmap.md) |
| 语义通道（semantic channel） | 把原始媒体变成带时间戳语义事件（转写、手语文本）的通道；与媒体面分离，livesched 只消费语义事件 | [../plan/roadmap.md](../plan/roadmap.md) |
| 手语识别（sign language recognition） | 视频帧 → 文本或手语 gloss 的识别器，经独立识别端口接入，输出与 ASR 转写同级 | [../plan/roadmap.md](../plan/roadmap.md) |

## 工具与流程

| 术语 | 意思 | 更多 |
| --- | --- | --- |
| DashScope | 阿里云模型服务：本项目用它提供实时音频（Qwen Realtime 系列） | [../measured/dashscope.md](../measured/dashscope.md) |
| native-first | 网关主目标编译到 native，浏览器做音频前端 | [../decisions/0001-native-first.md](../decisions/0001-native-first.md) |
| P0–P4 | 旧 roadmap 的阶段编号（spike → 网关 MVP → backend 与权限 → 产品化 → 扩展），已废弃：现行路线图按功能组织，不再使用；仅存留于早期 ADR 的历史表述 | [../decisions/0001-native-first.md](../decisions/0001-native-first.md) |
| clean-room | 只参考外部项目的设计，不包含其源码 | [sources.md](sources.md) |
| 冒烟工具（smoke） | `cmd/` 下三个只读进程环境变量的验证程序，各验一条上游链路 | [../guides/getting-started.md](../guides/getting-started.md) |
| `SessionLimiter` | 网关内的并发会话计数器；`session.hello` 通过校验后占用名额，连接关闭释放 | [../architecture/](../architecture/) |
