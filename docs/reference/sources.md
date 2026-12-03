# 设计来源

Majiwari 是 clean-room 的 MoonBit 重实现：下面列出的项目只作设计参考，不是依赖，也不进入构建。这里只回答「参考过什么、参考了哪部分」。

延伸阅读：

- 设计理由：[总览](../design/README.md)
- 决策记录：[decisions/](../decisions/)
- 术语：[术语表](glossary.md)

| 来源 | 参考了什么 |
| --- | --- |
| [`qwen-audio-agent`](https://github.com/QwenAudio/qwen-audio-agent) | 网关架构、实时事件与协议形态 |
| [`Shinsekai`](https://github.com/RachelForster/Shinsekai) | 能力分层：LLM/ASR/TTS/Vision 适配器、插件与 MCP 扩展面、UI 与引擎分离 |
| [`moonfig`](https://github.com/MuVirus/moonfig) | 项目配置 |

新增来源时在这里补一行，并在移植设计的 commit 或 ADR 里记下来源路径（见根 [AGENTS.md](../../AGENTS.md) 的「Reference project」）。
