# livekit/agents — 读了哪些文件

来源：[livekit/agents](https://github.com/livekit/agents)（Apache-2.0，实时语音 agent 框架）。本地浅克隆在 `reference/livekit-agents/`，下表的路径相对该目录。

延伸阅读：

- 来源总表：[../sources.md](../sources.md)
- 三段管线的决策：[../../decisions/0014-segmented-asr-tts-voice.md](../../decisions/0014-segmented-asr-tts-voice.md)
- 工具面归应用层的决策：[../../decisions/0015-framework-application-layer.md](../../decisions/0015-framework-application-layer.md)

| 文件 | 这段负责什么 | 为什么看它 |
| --- | --- | --- |
| `livekit-agents/livekit/agents/voice/generation.py` | 一轮回复的流水线：LLM 推理、TTS 推理、音频转发各成一段独立异步任务，工具执行另走一路 | 正是本项目要的分段形态——边生成边播、首句延迟单独计时，而不是等全文再合成 |
| `livekit-agents/livekit/agents/voice/speech_handle.py` | 一次播报的句柄：中断、允许打断开关、播放完成等待 | 打断不是挂在会话上的一个布尔标志，而是附着在一次播报上的状态 |
| `livekit-agents/livekit/agents/voice/agent_session.py` | 会话容器：STT / LLM / TTS 的装配与事件出口 | 会话只负责接线，模型与工具的具体实现挂在外面 |
| `livekit-agents/livekit/agents/llm/delegation.py` | 委派：模型发起委派的事件、委派结果上报，以及「这轮该不该委派」的判定器 | 「要不要委派」和「委派之后做什么」是两件事，前者更早也更独立 |

## 两处细节值得抄

- 播报被打断时，这一轮里「必须让用户听到的结果」不能跟着丢掉。`_UnheardResults` 把这类结果留着，等后面一轮播报再交出去；被用户截断的回复算作「没听到」。
- 工具输出可以自带一句要播报的话，这句话与工具结果是两个东西；委派产生的最终回复算模型说的话，不重复播报。
