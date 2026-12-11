# DashScope Realtime：实测 wire 行为

这一页管 DashScope Realtime 上游的实测事实：模型能力与两个坑、连接与会话配置、音频格式、事件流、归一化映射、function calling 与打断语义。

延伸阅读：

- 适配层约定：[upstream.md](../architecture/upstream.md)
- 模型能力矩阵：[../reference/realtime-models.md](../reference/realtime-models.md)
- 目录地图：[README.md](./README.md)

验证环境：MoonBit `0.1.20261104`，Windows，端点 `wss://dashscope.aliyuncs.com/api-ws/v1/realtime`。验证程序是 `cmd/dashscope-smoke`（音频往返）和 `cmd/dashscope-tools-probe`（function calling），它们只打印事件类型、工具参数和转写文本，不打印 key 和音频内容。

## 功能：模型能力判定

- 完整能力矩阵（voice、turn detection、tools、验证状态与可达性）在 [../reference/realtime-models.md](../reference/realtime-models.md)，这里不重复。
- 判定只发生在 `realtime/dashscope.mbt` 的 `resolve_model_profile`，由 `realtime/dashscope_test.mbt` 锁定。

| 取值 | 按什么选 |
| --- | --- |
| `turn_detection` | Audio 3.1 用 `smart_turn_v2`，Audio 3.0 用 `smart_turn`，omni 用 `semantic_vad` |
| `tools` | 只在模型支持时发送，未知模型默认不发 |
| 默认模型 | `qwen-audio-3.1-realtime-plus`（`realtime/dashscope_default_model`） |

参考项目 `qwen-audio-agent` 的模型目录只有 `qwen-audio-3.1-realtime-plus`、`qwen-audio-3.0-realtime-plus`、`qwen-audio-3.0-realtime-flash` 三个 Audio 模型，**从未包含 `qwen-audio-3.1-realtime-flash`**；它的文档明确写这三个都支持 Function Calling，这与实测结果一致。`turn_detection` 按系列区分也来自参考项目：实测 3.0-flash 在两种取值下音频轮次都能正常提交，所以这是偏好而不是硬性要求，但按系列选更稳妥。

## 功能：模型选择的两个实测坑

### 坑一：`qwen-audio-3.1-realtime-flash` 带 `tools` 静默失败

```mermaid
flowchart LR
  SU["session.update"] --> OK["session.updated<br/>（看起来接受了）"]
  OK --> GEN["之后每次生成"]
  GEN --> FAIL["response.done status = failed<br/>reason =「An internal error occurred while generating the response.」<br/>音频与转写都是空的"]
  OK --> OK2["同系列 3.1-plus / 3.0-plus / 3.0-flash → 正常"]
  FAIL --> NOTE["⇒ 单个模型的问题，不是系列限制，选型时避开它即可"]
```

### 坑二：omni 模型用 `smart_turn_v2` 时轮次不提交

```mermaid
flowchart TB
  A["omni + smart_turn_v2"] --> A1["转写 delta → 有"]
  A1 --> A2["speech_stopped / committed → 无 ⇒ 没有回复"]
  B["omni + semantic_vad"] --> B1["完整轮次正常"]
```

诊断技巧：如果 `instructions` 里要求调用某个工具，但 `session.update` 没带 `tools`，模型会把 `<tool_call>` 当普通文本念出来。看到这个字符串就说明工具没注册成功。

网关在装配层就按 profile 门控：tool-less 模型既不注册工具，也不使用交办式提示词，握手里不再广告计划与任务能力；provider 丢弃 `tools` 只是最后一道防线。门控落地见 [upstream.md](../architecture/upstream.md) 的「按模型能力门控工具与提示词」。

## 功能：连接

- 模型通过 query 参数选择，不在 `session.update` 里。
- 鉴权用标准 `Authorization` 头，不是子协议。

```text
wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=<model>
Authorization: Bearer <DASHSCOPE_API_KEY>
```

连接成功后服务端先发 `session.created`，不需要客户端先说话。

## 功能：会话配置

- `session.update` 的最小可用形状如下；成功返回 `session.updated`，字段不合法返回 `error` 且 `code = "invalid_value"`。

```json
{
  "type": "session.update",
  "session": {
    "modalities": ["text", "audio"],
    "instructions": "...",
    "voice": "longanqian_v3.1",
    "input_audio_format": "pcm",
    "output_audio_format": "pcm",
    "turn_detection": { "type": "smart_turn_v2" }
  }
}
```

| 字段 | 规则 |
| --- | --- |
| `voice` | 必须在该模型支持的列表内；`qwen-audio-3.1-realtime-plus` 不接受 `Cherry`，默认 `longanqian_v3.1` |
| `turn_detection` | 由模型族决定：Audio 3.1 用 `smart_turn_v2`，Audio 3.0 用 `smart_turn`，omni 用 `semantic_vad` |
| `tools` | 只在模型支持时发送，未知模型默认不发 |

`voice` 出错时错误信息会列出全部合法值，这是排查 voice 问题的最快路径。轮次由服务端判定，客户端不需要发 `input_audio_buffer.commit`。

`realtime/` 的 `ModelProfile` 负责 `tools` 的判断，网关侧的门控见 [upstream.md](../architecture/upstream.md) 的「按模型能力门控工具与提示词」。

## 功能：音频格式

| 方向 | 编码 | 采样率 | 声道 | 承载字段 |
| --- | --- | --- | --- | --- |
| 上行 | PCM16 little-endian | 16 kHz | 1 | `input_audio_buffer.append` 的 `audio`（base64） |
| 下行 | PCM16 little-endian | 24 kHz | 1 | `response.audio.delta` 的 `delta`（base64） |

上行必须按实时节奏发送。一次性灌入整段音频时，服务端 VAD 只发 `speech_started`，不会判定轮次结束；`cmd/dashscope-smoke` 按 100 ms 一块发送。

## 功能：事件流

- 一次完整语音轮次的实测顺序如下。
- 文本轮次（`conversation.item.create` + `response.create`）走同样的 `response.*` 序列，只是没有 `input_audio_buffer.*` 和用户转写。

```text
input_audio_buffer.speech_started
conversation.item.input_audio_transcription.delta   (多次)
input_audio_buffer.speech_stopped
input_audio_buffer.committed
conversation.item.created
response.created
response.output_item.added
conversation.item.created
response.content_part.added
conversation.item.input_audio_transcription.completed
response.audio.delta                                (多次)
response.audio.done
response.content_part.done
response.output_item.done
response.done
```

助手转写来自 `response.audio_transcript.delta` / `response.audio_transcript.done`，与音频 delta 并行到达。

## 功能：归一化映射

- `realtime/dashscope.mbt` 的 `normalize_incoming` 只输出 `ProviderEvent`。
- 用户和助手转写在 wire 上的编码不同（用户侧累计、助手侧增量），适配器统一成累计值后再发北向。

| provider 事件 | 归一化结果 |
| --- | --- |
| `response.audio.delta`, `response.output_audio.delta` | `AudioDelta`（默认 24 kHz） |
| `response.audio_transcript.delta`, `response.output_audio_transcript.delta`, `response.text.delta` | `TranscriptPartial(role="assistant")` |
| `response.audio_transcript.done`, `response.output_audio_transcript.done`, `response.text.done` | `TranscriptFinal(role="assistant")` |
| `conversation.item.input_audio_transcription.delta`, `.text` | `TranscriptPartial(role="user")` |
| `conversation.item.input_audio_transcription.completed` | `TranscriptFinal(role="user")` |
| `input_audio_buffer.speech_started` | `Interrupted` |
| `response.created` | `ResponseStarted`（仅用于跟踪是否有活动回复） |
| `response.function_call_arguments.done` | `FunctionCall(call_id, name, arguments)` |
| `response.done` | `TurnComplete` |
| `error` | `Error`（鉴权类不可重试） |
| 其他 | `None`，调用方忽略 |

`input_audio_buffer.speech_stopped`、`input_audio_buffer.committed`、`conversation.item.created`、`response.audio.done` 等只用于观测，不产生北向事件。为什么统一成累计值见 [upstream.md](../architecture/upstream.md) 的「转写统一为累计值」。

## 功能：function calling

- 工具定义用 OpenAI 风格。
- 调用流程（`qwen3.5-omni-flash-realtime` 实测）。

```json
{
  "type": "function",
  "function": {
    "name": "get_current_time",
    "description": "...",
    "parameters": { "type": "object", "properties": {}, "additionalProperties": false }
  }
}
```

```text
response.created
response.output_item.added
response.function_call_arguments.done   name=get_current_time call_id=call_... arguments={}
response.output_item.done
response.done
```

`response.done` 在工具调用后**立即**到达，此时 `status` 是 `completed`，没有音频。工具结果必须用 `conversation.item.create` 注入：

```json
{
  "type": "conversation.item.create",
  "item": {
    "type": "function_call_output",
    "call_id": "call_...",
    "output": "{\"status\":\"ok\",...}"
  }
}
```

然后发 `response.create`，模型才会把结果说出来。`output` 是**字符串**，不是对象。

后台任务的最终结果走另一条注入路径（普通 `message` + `response.instructions` + `tool_choice = "none"`），为什么分成两条路径、为什么必须等 response slot，见 [upstream.md](../architecture/upstream.md) 的「两条结果注入路径」。

`qwen3.8-omni-flash-realtime` 和 `qwen-audio-3.1-realtime-plus` 还会额外发 `response.function_call_arguments.delta`，但 `arguments` 在 `.done` 里才是完整的。语音输入路径同样成立：`qwen-audio-3.1-realtime-plus` 在 `speech_stopped` → `committed` → `response.created` 之后直接发 `response.function_call_arguments.done`，注入结果后正常播报。

## 功能：打断

- `input_audio_buffer.speech_started` 表示用户开始说话，此时应停止播放本地缓冲、丢弃网关待发送的旧 `audio.delta`，需要显式取消时发 `response.cancel`。
- 服务端在 `smart_turn_v2` 下会自行处理新轮次，`response.cancel` 主要用于客户端主动打断（例如按钮）。

```mermaid
flowchart LR
  D["第 3 个 response.audio.delta"] --> CANCEL["发送 response.cancel"]
  CANCEL --> STOP["服务端：立即停止发送音频"]
  STOP --> TAIL["随后补发：response.audio.done → response.content_part.done<br/>→ response.output_item.done → response.done"]
  TAIL --> WARN["⇒ cancel 之后仍会收到收尾事件<br/>网关必须按 response.done 结束本轮"]
```

没有进行中的回复时发送 `response.cancel`，服务端返回 `error`，消息是 `Conversation has no active response.`。适配器因此要跟踪回复状态、只在有活动回复时取消，见 [upstream.md](../architecture/upstream.md) 的「打断只看适配器自己的状态」。

`input_audio_buffer.clear` 在服务端 VAD 下也不需要随打断发送：输入音频已经由 `speech_stopped` 自动提交，clear 只会影响用户正在说的内容。

## 已知限制

- 一个会话只有一个 response slot。并发 `response.create` 会被拒绝，错误文本包含 `another response is in progress`。
- 上行节奏影响 VAD 判定，网关必须做实时节流，不能攒批发送。
- 模型名与 voice 列表随服务端更新，`invalid_value` 错误会返回当前合法值。
