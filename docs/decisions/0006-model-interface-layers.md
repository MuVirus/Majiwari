# 0006 — 模型接口分层：能力接口、适配器与 harness 分离

- 状态：生效｜影响：../../ports/、../../realtime/、../../backend/、../architecture/README.md、../reference/glossary.md
- 日期：2026-12-02
- 参考：Shinsekai（https://github.com/RachelForster/Shinsekai；适配器与编解码分离、按模态拆分 adapter/registry/manager，只取思路；其许可证为 PolyForm Strict，不复制任何代码）、Vercel AI SDK 的 `LanguageModel`、`mizchi/llm` 的 `Provider` trait 形状，以及 TypeSafe Jev 的判定模型

## 背景

`ports/` 现在只有 `RealtimeProvider`（实时语音）和 `BackendPort`（任务执行器）两个接口。文本 LLM 没有独立接口：`backend/llm.mbt` 把 HTTP/SSE 调用和工具循环捆在一起；ASR、TTS、Vision、决策模型则完全不存在。结果是「模型」这个概念被拆散在角色里——换一个模型往往要改 backend，而不是换一个适配器。

## 决定

1. `ports/` 按**能力**定义六个接口：`Llm`、`Asr`、`Tts`、`Vision`、`Voice`、`Decision`。
2. 命名规则：接口按能力命名；`Provider` 只表示厂商适配器（DashScope、OpenAI 等），不做接口后缀；`Realtime` 是延迟属性，不是模态，也不做接口名——`RealtimeProvider` 的语义归到 `Voice`；目录 `realtime/` 可以保留，但 trait 叫 `Voice`。
3. **统一外壳、不统一内核**：所有接口共享归一化事件、`capabilities()` 能力声明和统一错误 `ProviderFailure`（`code` / `message` / `retryable`）；方法签名按能力各自定义，不强行塞进一个 `Model<I,O>` 万能接口。
4. `ports/` 保持零第三方依赖，只放 trait 与跨边界类型；厂商 SDK、async HTTP、消息类型都留在适配器内部。
5. **适配器对齐 de facto 标准，wire 保持 provider-neutral**：文本 LLM 参考 OpenAI Chat Completions；实时语音参考 OpenAI Realtime 的事件形状（DashScope 已仿此）；ASR/TTS 参考 OpenAI 端点；工具用 MCP；agent 后端用 ACP。标准只活在适配器里，`protocol/` 与 `ports/` 不出现厂商字段。
6. **云端优先**：实现先做薄云适配器；本地推理（whisper.cpp、GGUF）暂不做。
7. `BackendPort` 保持不变：它是 harness / 任务执行器，不是模型接口；`registry` 与 `manager` 不进 `ports/`——registry 是 `gateway` 的目录加 `cmd/` 的工厂，manager 是网关编排。

## 接口形状

| 接口 | 输入 → 输出 | 形态 / 备注 |
| --- | --- | --- |
| `Llm` | 消息 + 工具 → 流式 token / 工具调用 | 请求-响应 |
| `Asr` | 音频流 → 带时间戳的转写流 | 请求-响应，可流式 |
| `Tts` | 文本 → 音频流 | 请求-响应 |
| `Vision` | 图像 → 语义结果 | 请求-响应 |
| `Voice` | 双工会话，`open` / `send_*` / `next_event` / `close` | 会话型；由现有 `RealtimeProvider` 改名而来 |
| `Decision` | 上下文 + 选项 → 类型化判定 + 置信度 | 同步、非生成；Jev 类 |

`Voice` 是唯一会话型接口，其余都是请求-响应或流式调用。这个区分决定了生命周期：会话型接口由网关持有连接并驱动事件泵，请求-响应接口只借用适配器完成一次调用。

## 分层与目录

一条规则：接口只在 `ports/`，模型客户端只在各能力的适配器模块，`backend/` 只放 harness，`gateway/` 只依赖 `ports/`，`cmd/` 只做装配。

```text
ports/       六个 trait：llm.mbt asr.mbt tts.mbt vision.mbt voice.mbt decision.mbt（只放接口）
realtime/    Voice 适配器（保留目录名）
llm/         Llm 适配器（新模块；从 backend/llm.mbt 迁出 HTTP/SSE 客户端）
asr/ tts/ vision/ decision/   各自适配器（按需新增）
backend/     harness：LLM chat loop 与 ACP（只消费 ports/，不放模型客户端）
gateway/     会话与编排（只依赖 protocol/ 与 ports/）
cmd/         装配与工厂
```

`backend/` 不再承载模型调用：`backend/llm.mbt` 里的 HTTP/SSE 客户端迁到 `llm/`，`backend/` 只留 chat loop。新增一种模态时，只加一个 `ports/` 接口文件和一个适配器模块，`gateway/` 不动。

### 备选：ai/ 目录树

参考项目把所有模型适配器收进 `ai/llm`、`ai/asr`、`ai/tts`、`ai/vision` 的目录树，边界更整齐。但这需要搬动 `realtime/` 和 `backend/llm`，是一次大重构；本 ADR 不选它，等模态数量真正增长时再重新评估。

## 与现有代码的关系

- `RealtimeProvider` → `Voice` 是 breaking change：`ports/`、`realtime/`、`gateway/` 及相关测试都要跟着改；在迁移时执行，不在本 ADR 落代码。
- `backend/llm.mbt` 现在同时承担「模型调用」和「harness（chat loop）」两件事；未来按本 ADR 拆成 `Llm` 接口加 harness——HTTP/SSE 客户端移到 `llm/`，`backend/` 只留 harness。本轮不拆。
- `BackendPort` 与 `ports/backend.mbt` 不动。

## 后果

- 好处：换模型等于换适配器；网关只依赖 `ports/`；ASR、TTS、Voice、Decision 可以按同一套路增量接入。
- 代价：`Voice` 改名是 breaking；`Llm` 与 harness 的拆分是真实重构；`Vision` 与 `Decision` 尚无实现。
- 顺序（云端优先）：先 `Llm`，再 `Asr` + `Tts`，然后整理 `Voice`，最后 `Decision`；`Vision` 排在最后。
- 未决：`Vision` 与 `Tts` 的具体输入输出类型，等有真实接口再定；`Decision` 的判定类型先按 Jev 的 choice / score / bool 建模。
