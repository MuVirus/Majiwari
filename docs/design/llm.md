# LLM backend

本页只回答一个问题：`backend/` 里的 LLM adapter 与 OpenAI 兼容端点之间的 wire 行为是什么。它的定位（一致性基线、刻意不做什么）在 [backend.md](backend.md)；配置键在 [../reference/configuration.md](../reference/configuration.md)。

验证环境：MoonBit `0.1.20261104`，DashScope compatible-mode，模型 `qwen-plus`。验证程序是 `cmd/llm-smoke`，它只打印流式 delta 和最终文本，不打印 key。

## 接口

```text
POST {base_url}/chat/completions
Authorization: Bearer <DASHSCOPE_API_KEY>
Content-Type: application/json
Accept: text/event-stream
```

请求体：

```json
{
  "model": "qwen-plus",
  "stream": true,
  "messages": [
    { "role": "system", "content": "..." },
    { "role": "user", "content": "..." }
  ]
}
```

响应是标准 SSE：

```text
data: {"choices":[{"delta":{"content":"你"}}]}
data: {"choices":[{"delta":{"content":"好"}}]}
data: [DONE]
```

适配器逐行读取，提取 `choices[0].delta.content`，每个非空 delta 发一个 `BackendEvent::TextDelta`，结束时发 `TextDone` 和 `Completed`。

## 事件

| 时机 | 事件 |
| --- | --- |
| 收到非空 delta | `TextDelta(text)` |
| `[DONE]` 或流结束 | `TextDone(text)`，内容是本轮完整文本 |
| 正常结束 | `Completed` |
| HTTP 401/403 | `Failed(ProviderAuthFailed, retryable=false)` |
| HTTP 429/5xx | `Failed(ProviderUnavailable, retryable=true)` |
| 其他非 200 | `Failed(InvalidEvent, retryable=false)` |
| 流内 `{"error":{...}}` | `Failed(ProviderUnavailable, ...)` |
| 网络/流读取失败 | `Failed(ProviderUnavailable, ...)` |

`submit` 会一直运行到任务结束，并在这期间把事件推进内部有界队列（容量 64）。调用方如果要在任务执行时观察进度，就并发地跑 `submit` 和 `next_event`。

## 测试

`backend/llm_test.mbt` 用假的 `@http.Server` 覆盖：

- 多 delta 累积成完整文本
- `TextDone` 带完整文本
- 401 映射成不可重试的鉴权错误
- 500 映射成可重试的上游错误
- 流内 error 载荷
- `close` 后 `next_event` 返回 `None`

真实端点的流式行为由 `cmd/llm-smoke` 验证，不进 CI。
