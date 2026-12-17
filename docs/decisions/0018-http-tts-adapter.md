# 0018 — 分段管线支持按会话选用非实时 TTS（HTTP SSE 适配器）

- 状态：生效｜影响：../../tts/、../../cmd/main/、../reference/configuration.md、../plan/roadmap.md
- 日期：2026-12-16
- 相关：[0014-segmented-asr-tts-voice.md](0014-segmented-asr-tts-voice.md)、[0011-session-model-selection.md](0011-session-model-selection.md)

## 背景

用户要求客户端可以选用非 Realtime 的 ASR/TTS 模型，且明确「不考虑响应速度」。0014 之后分段管线的 TTS 只有实时 WebSocket 适配器；`session.hello.ttsModel` 虽是自由字符串，但任何非实时 id 连上实时端点只会被上游拒绝。需要决定哪些非实时模型可接、怎么接。

## 实测

- 上游事实来自官方文档（帮助中心 Qwen-TTS HTTP API 页，2026-12-16 版），尚未对真实端点跑通：非实时合成端点为 `POST https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation`，请求头 `Authorization: Bearer <key>`、`X-DashScope-SSE: enable`，请求体 `{"model","input":{"text","voice","language_type"}}`；SSE `data:` 行携带 `output.audio.data`（Base64，文档示例按 24 kHz 16-bit mono PCM 播放，与项目下行一致），末块 `output.finish_reason` 为 `"stop"` 且 `data` 为空、改带整段音频 URL；错误对象带非空根 `code` 与 `message`。
- 行为锁定用回环 HTTP 服务器（`tts/http_wbtest.mbt`，10 个等价行为测试）：一次 commit 一次 POST、SSE 分块映射 `Audio`/`Completed`、打断丢弃在途响应、非 2xx 与流内错误对象映射 `Failed` 且端口可复用、close 唤醒阻塞读取。对真实 DashScope 端点的联测留待部署验证。

## 决定

1. 三类需求分别处理：实时协议模型自 v0.13.0 起已可按会话选择，无需新做；非实时 TTS 可行，本次落地；非实时 ASR 不做——HTTP 文件转写类 ASR 没有端点检测（实时 ASR 的服务端 VAD 随协议一起消失），补上它需要本地 VAD，而音频模块与本地 VAD 属 [0014](0014-segmented-asr-tts-voice.md) 明确排除的范围，待音频相关 ADR 立项。
2. 新增 `DashScopeHttpTts`（`tts/http.mbt`）实现既有 `TtsPort`：单读端任务持有全部上游 I/O（惰性起请求、读 SSE），生产者只缓冲文本、递增 epoch 或入队请求，任何生产者不跨上游 I/O 持锁；一次 `commit` 对应一次 POST，回复按行解码为 `Audio` 与一个 `Completed`；`interrupt` 递增 epoch，在途响应的余下分块与完成事件本地丢弃，下次 commit 干净起步。
3. 适配器分派按模型 id 显式配置：环境变量 `TTS_HTTP_MODELS`（逗号分隔）列出走 HTTP 适配器的 id，`TTS_HTTP_ENDPOINT` 覆盖端点（默认官方非实时合成端点）；清单外的 id 保持实时 WebSocket 适配器不变。分派只存在于 `cmd/main` 的装配代码，不写进端口或协议；清单 id 同时并入 `GET /api/health.ttsModels` 建议列表。北向 wire 无变化，不升版本。
4. 音频形状直接沿用下行声明：官方文档示例把 HTTP 流式分块按 PCM 24 kHz 16-bit 单声道播放，与 `tts_output_format()` 一致，适配器不协商格式、不重采样。

## 后果

- 换非实时 TTS 不改任何端口、wire 或会话代码；「速度不敏感」的会话可以选便宜或更稳的非实时合成模型。
- 上游连接模型不同：每次合成一条短生命 HTTP 连接，而不是一条长驻 WebSocket；失败分类沿用 `TtsEvent::Failed` 的稳定内部 token（`tts_connect_failed` / `tts_auth_failed` / `tts_upstream_error` / `tts_transport_error` / `tts_invalid_frame`）。
- 端点与请求体形状来自官方文档、未经真实端点联测；若实测有出入，只需改 `tts/http.mbt` 的编码与端点常量或用 `TTS_HTTP_ENDPOINT` 指向兼容端点，端口与会话不受影响。
- 非实时 ASR 仍不可用，客户端选用非实时 ASR id 会被实时端点拒绝；解法（本地 VAD）在音频模块立项之前不存在。
