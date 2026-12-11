# 设计来源

Majiwari 是 clean-room 的 MoonBit 重实现：下面列出的项目只作设计参考，不是依赖，也不进入构建。这里只回答「参考过什么、参考了哪部分」。

延伸阅读：

- 设计理由：[总览](../architecture/README.md)
- 决策记录：[decisions/](../decisions/)
- 术语：[术语表](glossary.md)

| 来源 | 参考了什么 |
| --- | --- |
| [`qwen-audio-agent`](https://github.com/QwenAudio/qwen-audio-agent) | 网关架构、实时事件与协议形态 |
| [`Shinsekai`](https://github.com/RachelForster/Shinsekai) | 能力分层：按模态拆分适配器、插件与 MCP 扩展面、UI 与引擎分离；语音侧：ASR/TTS 适配器分层、实时会话接线与打断语义（`reference/Shinsekai/application/chat/runtime/stream_wiring.py`、`reference/Shinsekai/application/runtime/workers/presentation_worker.py`） |
| [`livekit/agents`](https://github.com/livekit/agents) | 语音侧：STT → LLM → TTS 三段流式管线的分工与并行（LLM 推理、TTS 推理、音频转发各成一段，首句延迟单独计时）（`reference/livekit-agents/livekit-agents/livekit/agents/voice/generation.py`）；打断与播放语义：播放句柄的中断、允许打断开关、播放完成等待（`reference/livekit-agents/livekit-agents/livekit/agents/voice/speech_handle.py`）；会话容器：STT / LLM / TTS 的装配处（`reference/livekit-agents/livekit-agents/livekit/agents/voice/agent_session.py`）；委派：模型发起委派与「该不该委派」的判定（`reference/livekit-agents/livekit-agents/livekit/agents/llm/delegation.py`） |
| [`roomkit`](https://github.com/roomkit-live/roomkit) | 编排侧：Supervisor 策略的委派路由（`reference/roomkit/src/roomkit/orchestration/strategies/supervisor/core.py`）；工具面按 worker 分开：每个 worker 注入一个 `delegate_to_<id>` 工具，由模型决定何时委派（`reference/roomkit/src/roomkit/orchestration/strategies/supervisor/_inject_per_worker.py`）；语音侧：打断策略（立即 / 确认 / 语义 / 关闭）与 backchannel 判定（`reference/roomkit/src/roomkit/voice/interruption.py`） |
| [`moonfig`](https://github.com/MuVirus/moonfig) | 项目配置 |

参考项目可以在当前工程目录的 `reference/` 下下载源码或部署实例；该目录已被 `.gitignore` 忽略，不进版本库（git）。上表里带 `reference/` 路径的条目已经下载到本地，可直接打开核对。移植设计时仍要在 commit 或 ADR 里记下来源路径，并保留 Apache-2.0 `NOTICE` 与归属声明。

新增来源时在这里补一行。
