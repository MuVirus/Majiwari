# 0014 — 默认语音管线改为 ASR → 文本模型 → TTS 分段编排

- 状态：生效｜影响：../plan/roadmap.md、../plan/orchestrator.md、../plan/next-steps.md、../../ports/、../../gateway/、../../cmd/
- 日期：2026-12-10
- 相关：[0013-async-text-planner.md](0013-async-text-planner.md)、[0012-planner-port.md](0012-planner-port.md)、[0006-model-interface-layers.md](0006-model-interface-layers.md)、[0011-session-model-selection.md](0011-session-model-selection.md)、[../plan/modalities.md](../plan/modalities.md)

## 背景

实时语音模型的 token 成本、tool-less 模型跑不了编排、听说一体把 LLM 绑死，三条一起让实时模型不能再当默认语音路径。
场景：用户说「帮我把接口改完再跑回归」，今天这句话连同拆解、工具调用和播报都在实时模型里付费；目标态下音频只进 ASR 与 TTS 按时长计费，对话与工具调用走已有的文本模型，`LlmPort` 与 `LLM_*` 配置沿用规划器那套，实时 Voice 退为可选实现。

先讲清结论：ASR+TTS 分段管线仍是实时语音框架，不是离线语音处理；它替换的是「实时模型」这一模型侧实现，不替换会话、事件与 livesched，也不降低实时性目标。下文的「分段」指三段流式级联，不是攒齐再处理的批处理。

## 决定

这里说的「分段」是三段流式级联，不是离线批处理：ASR 流式出 partial / final 转写，文本模型流式出 token 与工具调用，TTS 流式出音频按分句播放；三段边到边传，任一段都不是「等前一段全部结束再开始」，且都能被同一轮打断取消。

1. 默认语音管线改为 ASR → 文本模型（`LlmPort`）→ TTS；实时 Voice 保留为可选实现，不再是默认语音路径。第一版语音模型选 DashScope 的 ASR/TTS，理由与证据强弱见「选型与证据强弱」。
2. 实时交互必须可切换，不写死单一管线：核心的装配层按会话能力域选管线、组合部件——有 ASR/TTS 能力走分段，有实时 Voice 能力走 Voice，未来的实时视频流与手语各走自己的语义通道；它们都归一成同一套语义事件进 livesched。网关不再承担选路，它只是分离式部署下的一种传输实现。切换由能力协商与部署配置决定，本次不新增北向事件或能力 ID。
3. 生命周期、语义事件与 livesched 不变：ASR 转写与今天的语音转写同级进入，TTS 输出经输出呈现层映射为现有 `audio.delta`，工具调用、权限、目标大纲、播报与任务状态都走既有路径；北向 wire 本次不改。若落地时发现必须改 wire，按 0.x 协议规则单独立项升 minor，不写进本 ADR。
4. 文本模型在分段管线里的职责是对话与工具调用（替代实时模型），规划仍由 `TextPlanner` 用同一个 `LlmPort` 完成；两路共用 `LLM_API_KEY` / `LLM_BASE_URL` / `LLM_MODEL` 装配出的 chat completions 客户端。当前 `LlmPort` 只有纯文本 `complete`（见 [0013](0013-async-text-planner.md) 第 11 条），落地时要在保持厂商中立的前提下，在同一端口上补出流式 token、工具调用参数与取消句柄，不另设对话端口，规划路径不变。这是待实现的落地决定，不是今天已有的能力。
5. 打断是第一版硬要求：ASR 在途识别、TTS 在播句子、文本模型在途请求都必须可取消，语义与现有 `session.interrupt` / `playback.clear` 对齐，细则见「打断语义」。

## 实时性判据

分段管线按实时语音框架验收，以下四条是第一版判据，缺一条就不算实时：

- 端到端延迟 = ASR 尾点 + 文本首 token + TTS 首帧；三段耗时都要可观测、能分别读出，不接受只报一个总数。
- 流式转写有 partial：ASR 边听边出中间转写，不等用户说完才给文字。
- 助手回复边生成边播：文本首 token 到达即驱动 TTS 播放，不等全文合成。
- 打断立即生效：停 ASR 在途、取消文本在途请求、停 TTS 在播并清播放队列；细则见「打断语义」。

目标态不是「等 ASR 最终转写 → 等文本全文 → 再整段合成」的批处理流程；把这条写进实现或验收清单即偏离本 ADR。

## 模型能力域

结论：每个模型与适配器自己声明能力域，核心的装配层只读能力选管线（网关只是传输实现，不参与选路），不把厂商名写进 `protocol/` 或 `ports/` 的类型、常量与默认值。

| 字段 | 含义 | 第一版取值（落地时按此声明） |
| --- | --- | --- |
| `modality` | 模态：voice / text / image / video / sign | ASR 与 TTS 均为 voice |
| `streaming` | 是否流式进出，并区分是否支持 partial / 增量输出（ASR 中间转写、文本增量 token、TTS 增量音频） | ASR、文本模型与 TTS 三段均要求流式增量输出 |
| `vad_owner` | VAD 归属：server / local / none | ASR 为 server |
| `vad_preset` | VAD 预设标识 | `server_vad`，threshold 0.0，silence 400ms |
| `timestamps` | 时间戳粒度：none / sentence / word | ASR 为 none |
| `interim_results` | 是否有中间转写（partial） | ASR 为 true；文本与 TTS 不适用 |
| `sample_rates` | 输入/输出采样率与声道 | ASR 入 16k / 8k 单声道，TTS 出 24k |
| `tools` | 是否支持工具调用 | ASR 与 TTS 为 false；文本模型为 true |
| `interruptible` | 在途请求是否可取消（能中止 ASR 在途识别、文本在途请求、TTS 在播并清播放队列） | 三段均要求 true |

第一版 VAD 用 ASR 自带的服务端 VAD（能力域 `vad_owner = server`）；本地 VAD 只是候选，落地时由能力域决定走本地还是云端，不在这一版实现。具体型号名只出现在适配器与配置里，不进中立端口。

## 选型与证据强弱

结论：ASR 与 TTS 的第一版都选 DashScope 的实时流式模型；价格、端点、事件序列与下线日期已全部回到官方页核对，本 ADR 不再引用第三方口径。

接入约束：WSS 而非 HTTP SSE，鉴权复用 `DASHSCOPE_API_KEY`；项目上行 16k、下行 24k 与两家模型直连，网关不重采样。两家模型同端点 `wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=<模型 ID>`（新加坡 `dashscope-intl.aliyuncs.com`），请求头 `Authorization: Bearer <key>`，ASR 另需 `OpenAI-Beta: realtime=v1`，TTS 可选 `X-DashScope-WorkSpace`。官方推荐迁移到业务空间专属域名 `{WorkspaceId}.cn-beijing.maas.aliyuncs.com`（旧域名仍可用），迁移只换连接地址、不改协议形状。

### ✓ 官方证据（已核对）

- ASR 推荐 `qwen3-asr-flash-realtime`：WSS；pcm 16k / 8k 单声道；流程 `session.update` → `input_audio_buffer.append`（Base64）→ 服务端 VAD 自动断句（无需 commit）→ `session.finish`。服务端 VAD 的低延迟预设是 `turn_detection:{type:"server_vad",threshold:0.0,silence_duration_ms:400}`。中间转写走 `conversation.item.input_audio_transcription.text`，最终转写走 `.completed`。官方文档明确不返回句级或词级时间戳，普通话与方言支持在官方模型页明确列出。来源：[客户端事件](https://help.aliyun.com/zh/model-studio/qwen-asr-realtime-client-events)、[交互流程](https://help.aliyun.com/zh/model-studio/qwen-asr-realtime-interaction-process)、[服务端事件](https://help.aliyun.com/zh/model-studio/qwen-asr-realtime-server-events)、[ASR 模型列表](https://help.aliyun.com/zh/model-studio/asr-model/)。
- ASR 阈值依据：官方客户端事件页写明 `session.turn_detection.threshold` 推荐 0.0、默认 0.2、取值 [-1, 1]；能力域里的 `server_vad` 预设取官方推荐值 0.0，silence 400ms。手动模式单个 `input_audio_buffer.append` 的 Base64 音频最大 15 MiB，官方建议送小块降延迟。来源：[客户端事件](https://help.aliyun.com/zh/model-studio/qwen-asr-realtime-client-events)。
- ASR 官方价：华北2（北京）音频时长 0.00033 元/秒，新加坡 0.00066 元/秒，RPM 1200。此前第三方口径的 0.00033 元/秒与官方一致。来源：[模型页](https://docs.bailian.console.aliyun.com/zh/model-studio/qwen3-asr-flash-realtime)。
- TTS 推荐 `qwen3-tts-flash-realtime`：WSS；输出 PCM 24000 Hz，与项目下行一致；流程 `session.created` → `session.update` → `input_text_buffer.append` → 自动或手动 commit → `response.audio.delta`（Base64）→ `session.finish`。来源：[TTS 交互流程](https://help.aliyun.com/zh/model-studio/interactive-process-of-qwen-tts-realtime-synthesis)、[模型计费](https://help.aliyun.com/zh/model-studio/model-pricing)。
- TTS 提交模式两种，官方定义：`server_commit` 由服务端判断分段与合成时机，客户端只 `input_text_buffer.append`；`commit` 由客户端显式 `input_text_buffer.commit` 触发合成，可先用 `input_text_buffer.clear` 清缓冲。分句归属因此有两种可选实现，选型见「已知缺口」的 TTS 分句一项。来源：[TTS 交互流程](https://help.aliyun.com/zh/model-studio/interactive-process-of-qwen-tts-realtime-synthesis)。
- TTS 官方价：华北2（北京）语音合成 ¥1 每万字符（0.143353 美元/万字符），新加坡 0.13 美元/万字符，RPM 180；17 种音色，默认示例音色 `Cherry`。来源：[模型页](https://www.alibabacloud.com/help/zh/doc-detail/3044802.html)。
- TTS 下线：官方公告 `qwen3-tts-flash-realtime` 将于 2027-03-01 下线，此前的第三方「下线传闻」属实。继任的实时型号官方尚未公布，退路是型号只出现在适配器与配置里，换型号不动中立端口。来源：[模型页](https://www.qianwenai.com/models/qwen3-tts-flash-realtime)。
- 备用型号：`paraformer-realtime-v2`（run-task 协议、方言覆盖全）、`qwen-audio-3.1-asr-flash-streaming`；备用 TTS `qwen-audio-3.0-tts-flash` 在官方页列出。来源：[ASR 模型列表](https://help.aliyun.com/zh/model-studio/asr-model/)、[模型计费](https://help.aliyun.com/zh/model-studio/model-pricing)。

### △ 第三方证据（未官方核对）

- 无：单价、端点、事件序列、VAD 阈值与下线日期都已回到官方页核对；第三方来源只留在选型初期，不进本 ADR 的结论。

### 不用的理由

- 一体实时模型（`qwen3.8-omni-flash-realtime` 等）：贵且把 LLM 绑死，不做默认；实时 Voice 只保留为可选实现。
- 纯实时 Voice 作默认：tool-less 模型跑不了编排，且 token 成本随轮次增长更快。

## 打断语义

结论：打断不是只停 TTS 的 OutputStream，而是同时取消三段的在途工作，并沿用现有两条触发路径与回执，后台任务不受影响。只停播放会让 ASR 迟到的最终转写与文本在途结果继续冒出来，因此不算完成。

上游约束：两家的 WebSocket 协议都没有文档化的「取消在途响应」事件——ASR 侧只有会话级 `session.finish`，TTS 侧只有 `input_text_buffer.clear`（只清待合成文本，已在合成的响应仍会继续吐 `response.audio.delta`）。所以「真正停在途合成」只有断开重连这一条硬手段；仅在本地丢弃音频并清播放队列能停住听感，但上游会继续合成并继续计费。打断走哪条是这一版的实现选型。

可参照的既成打断语义在 `reference/Shinsekai`：`application/chat/runtime/stream_wiring.py` 的 `pause_for_turn` 与 `reply_finished`（ASR 在模型回合期间暂停、回合结束恢复），`application/runtime/workers/presentation_worker.py` 的 `skip_speech`（跳过当前朗读）。那一版停在本地，不重连上游。

- 触发：服务端 VAD 判定用户开口走 `user_interruption`，客户端主动发 `session.interrupt` 走 `client_interrupt`；两者都从现有的两条路径进来，不新增北向事件。
- ASR 在途识别取消：停止当前流式识别并丢弃迟到转写，与「`playback.clear` 后迟到 final 丢弃」同一规则；下一句重新开流。
- TTS 在播音频取消：停掉当前句的 `response.audio.delta`、清空待播缓冲，回 `playback.clear`（`reason = client_interrupt` 或 `user_interruption`），与现有播放清空的客户端约定一致。
- 文本模型在途请求取消：落地时端口要提供取消句柄或取消信号，让在途 `complete` 立即停止；超时只是兜底，不能代替打断。被打断的请求不产生工具调用与回复，迟到结果直接丢弃。
- 与后台任务解耦：打断只作用于语音三段，排队与运行中的任务继续，取消任务仍用 `cancel_agent_task`，与现有契约一致。
- 第一版做不到这三条就不算完成；等价行为测试逐条锁定。

## 后果

- 成本结构从实时模型 token 计费变为按 ASR/TTS 音频时长加文本 token；单价已按官方原价核对（ASR 0.00033 元/秒、TTS ¥1 每万字符，华北2北京），但与实时模型单价不同口径，不宣称具体降幅。
- 首句延迟变成三段叠加：ASR 尾点 + 文本首 token + TTS 首帧；三段耗时需可观测（见「实时性判据」），第一版接受这个代价，用服务端 VAD 的低延迟预设压 ASR 尾点。
- 新增中立端口与适配器：落地时按 [roadmap.md「基建 / 模型侧 / 语音能力」](../plan/roadmap.md#语音能力) 加 `ports/asr.mbt`、`ports/tts.mbt` 与 `asr/`、`tts/` 适配器，网关只依赖端口——输入与输出两侧同一个原则；TTS 是输出部件的一种实现（或被输出呈现层包装），网关不直接连合成上游，见 [modalities.md](../plan/modalities.md)。
- 文本模型上下文治理仍未完成：历史留在上游、无裁剪无摘要、播报成本随轮次增长，见 [next-steps.md「播报成本与上下文治理」](../plan/next-steps.md#其次)。
- 已知缺口列清楚：
  - 时间戳缺失：`qwen3-asr-flash-realtime` 官方明确不返回句级或词级时间戳，需要字幕或对齐的能力只能换模型或另做对齐。
  - TTS 分句：已定为本地按标点切句。文本增量先缓冲在 `outputs/tts_output_part.mbt`，命中句末标点（。！？；…!?; 与换行，ASCII 句点仅在后随空白时算句末）才 `send_text + commit` 一次合成整句；回复结束由分段提供者调用 `flush` 提交无标点尾巴，超过上限的无标点长段整体提交以压住起播延迟。提交模式仍用 `commit`，不用 `server_commit`。
  - VAD 归属能力化：第一版只声明 server，本地 VAD 未实现。
  - 切换配置：已定为默认管线加会话级选择：`VOICE_PIPELINE` 只决定默认管线，客户端声明 `realtime.pipeline-select` 后可用 `session.hello.voicePipeline` 选择 `GET /api/health.voicePipelines` 列出的可用管线，规则见 [../contract/README.md](../contract/README.md)。
  - 价格复核：已完成。ASR 0.00033 元/秒、TTS ¥1 每万字符（均为华北2北京官方原价）已回官方页核对。
  - TTS 下线：`qwen3-tts-flash-realtime` 已确认 2027-03-01 下线，继任的实时型号官方尚未公布；型号必须可配且只留在适配器与配置里。
  - 打断与上游协议：ASR 与 TTS 都没有「取消在途」事件，打断走断开重连还是本地丢弃，待实现选型（见「打断语义」的上游约束）。
  - 端口形状：`LlmPort` 当前无流式 token、工具调用参数与取消句柄，落地时在同一端口上扩展（不另设对话端口，见决定第 4 条）；规划路径的 `complete` 不变。

## 落地现状

- 三段流式级联已落地：`asr/`、`tts/`、`llm/` 的流式 `stream`、`assembly/` 能力装配与 `segmented/` 分段提供者均已建成，分段回复经呈现层扇出到 TTS 与文字/字幕输出部件；配置键 `VOICE_PIPELINE` 与分段相关键见 [../reference/configuration.md](../reference/configuration.md)。
- 口径已对齐：默认 `VOICE_PIPELINE=auto` 在分段部件齐全（ASR、文本模型、TTS）时选分段，分段不全但实时模型可用时回退实时；显式 `segmented` / `realtime` 仍校验对应路径，客户端可在声明 `realtime.pipeline-select` 后按会话覆盖默认管线（所选不可用时报错、不回退）。
- 打断选型：当前采用本地丢弃迟到输出并中断 ASR/TTS 会话，不做断开重连；TTS 分句已定为本地按标点切句（见「已知缺口」），其余已知缺口中的上下文治理仍未决。

## 落地顺序

顺序固定为端口 → 适配器 → 分段编排器 → 打断 → 等价行为测试；每一步的判据与清单见 [roadmap.md「基建 / 模型侧 / 语音能力」](../plan/roadmap.md#语音能力)，目标形态见 [orchestrator.md「目标语音形态：实时语音框架（ASR+TTS 实现路径）」](../plan/orchestrator.md#目标语音形态实时语音框架asrtts-实现路径)。
