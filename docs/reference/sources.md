# 设计来源

Majiwari 是 clean-room 的 MoonBit 重实现：下面列出的项目只作设计参考，不是依赖，也不进入构建。这里只回答「参考过什么功能」；读了哪个文件、那段负责什么，记在 [notes/](notes/) 下。

延伸阅读：

- 设计理由：[总览](../architecture/README.md)
- 阅读笔记：[notes/](notes/)
- 决策记录：[decisions/](../decisions/)
- 术语：[术语表](glossary.md)

## [qwen-audio-agent](https://github.com/QwenAudio/qwen-audio-agent)

1. 网关架构
2. 实时事件与协议形态

## [Shinsekai](https://github.com/RachelForster/Shinsekai)

1. 能力分层：按模态拆分适配器、插件与 MCP 扩展面、UI 与引擎分离
2. 语音侧：ASR/TTS 适配器分层、实时会话接线与打断语义

细节：[笔记](notes/shinsekai.md)

## [livekit/agents](https://github.com/livekit/agents)

1. 语音侧：STT → LLM → TTS 三段流式管线
2. 打断与播放语义
3. 会话装配
4. 委派与判定

细节：[笔记](notes/livekit-agents.md)

## [pipecat](https://github.com/pipecat-ai/pipecat)

1. 帧模型：一切都是帧，帧带来源与时间戳
2. 管线：帧处理器串成链，帧分上下游两个方向
3. 打断：打断是帧，与转写、音频同流而下
4. 前端模型加后端模型：delegate 工具交活，后端输出带标记流回
5. 工作总线：worker 之间的发布订阅与生命周期消息

细节：[笔记](notes/pipecat.md)

## [moonfig](https://github.com/MuVirus/moonfig)

1. 项目配置

---

参考项目可以在当前工程目录的 `reference/` 下下载源码或部署实例；该目录已被 `.gitignore` 忽略，不进版本库（git）。移植设计时仍要在 commit 或 ADR 里记下来源路径，并保留 Apache-2.0 `NOTICE` 与归属声明。

新增来源时在这里补一节。
