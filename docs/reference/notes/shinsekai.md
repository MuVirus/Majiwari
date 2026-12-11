# Shinsekai — 读了哪些文件

来源：[Shinsekai](https://github.com/RachelForster/Shinsekai)。本地克隆在 `reference/Shinsekai/`。

下表的路径相对 `reference/Shinsekai/`。

延伸阅读：

- 来源总表：[../sources.md](../sources.md)
- 能力分层的决策：[../../decisions/0006-model-interface-layers.md](../../decisions/0006-model-interface-layers.md)

| 文件 | 这段负责什么 | 为什么看它 |
| --- | --- | --- |
| `application/chat/runtime/stream_wiring.py` | 把实时输入、ASR 与指令接进同一场聊天会话 | 适配器按模态分层，接线集中在一处运行时 |
| `application/runtime/workers/presentation_worker.py` | 呈现层 worker：呈现对话输出并控制语音播放 | 打断与「这一轮说到哪」的边界在这一层收口 |

## 参考范围

- 能力分层：按模态拆分适配器、插件与 MCP 扩展面、UI 与引擎分离。
- 语音侧：ASR/TTS 适配器分层、实时会话接线、打断语义。
