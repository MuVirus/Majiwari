# 设计来源

Majiwari 是 clean-room 的 MoonBit 重实现：下面列出的项目只作设计参考，不是依赖，也不进入构建。这里只回答「参考过什么功能」；读了哪个文件、那段负责什么，记在 [notes/](notes/) 下。

延伸阅读：

- 设计理由：[总览](../architecture/README.md)
- 阅读笔记：[notes/](notes/)
- 决策记录：[decisions/](../decisions/)
- 术语：[术语表](glossary.md)

| 来源 | 参考了什么功能 | 细节 |
| --- | --- | --- |
| [`qwen-audio-agent`](https://github.com/QwenAudio/qwen-audio-agent) | 网关架构、实时事件与协议形态 | |
| [`Shinsekai`](https://github.com/RachelForster/Shinsekai) | 能力分层：按模态拆分适配器、插件与 MCP 扩展面、UI 与引擎分离；语音侧：ASR/TTS 适配器分层、实时会话接线与打断语义 | [笔记](notes/shinsekai.md) |
| [`livekit/agents`](https://github.com/livekit/agents) | 语音侧：STT → LLM → TTS 三段流式管线、打断与播放语义、会话装配、委派与判定 | [笔记](notes/livekit-agents.md) |
| [`roomkit`](https://github.com/roomkit-live/roomkit) | 编排侧：Supervisor 委派路由、按 worker 分开的工具面、实时会话重配；语音侧：打断策略与 backchannel 判定 | [笔记](notes/roomkit.md) |
| [`moonfig`](https://github.com/MuVirus/moonfig) | 项目配置 | |

参考项目可以在当前工程目录的 `reference/` 下下载源码或部署实例；该目录已被 `.gitignore` 忽略，不进版本库（git）。读了哪个文件、那段负责什么，记在 [notes/](notes/) 下。移植设计时仍要在 commit 或 ADR 里记下来源路径，并保留 Apache-2.0 `NOTICE` 与归属声明。

新增来源时在这里补一行。
