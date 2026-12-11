# livekit/agents — 读了哪些文件

来源：[livekit/agents](https://github.com/livekit/agents)（Apache-2.0，实时语音 agent 框架）。本地浅克隆在 `reference/livekit-agents/`。

下面各小节的路径相对 `reference/livekit-agents/livekit-agents/livekit/agents/`。

延伸阅读：

- 来源总表：[../sources.md](../sources.md)
- 三段管线的决策：[../../decisions/0014-segmented-asr-tts-voice.md](../../decisions/0014-segmented-asr-tts-voice.md)
- 工具面归应用层的决策：[../../decisions/0015-framework-application-layer.md](../../decisions/0015-framework-application-layer.md)

## voice/generation.py

这段负责：

1. LLM 推理
2. TTS 推理
3. 音频转发
4. 工具执行（另走一路）

为什么看它：正是本项目要的分段形态——边生成边播，首句延迟单独计时，而不是等全文再合成。

## voice/speech_handle.py

这段负责：

1. 一次播报的句柄
2. 中断
3. 允许打断开关
4. 播放完成等待

为什么看它：打断是附着在一次播报上的状态，不是会话上的一个布尔标志。

## voice/agent_session.py

这段负责：

1. 会话容器
2. STT / LLM / TTS 的装配
3. 事件出口

为什么看它：会话只负责接线，模型与工具的具体实现挂在外面。

## llm/delegation.py

这段负责：

1. 委派事件
2. 委派结果上报
3. 「这轮该不该委派」的判定器

为什么看它：要不要委派比委派之后做什么更早，也更独立。

## 两处细节值得抄

1. 播报被打断时，这一轮里「必须让用户听到的结果」不能跟着丢掉。`_UnheardResults` 把这类结果留着，等后面一轮播报再交出去；被用户截断的回复算作「没听到」。
2. 工具输出可以自带一句要播报的话，这句话与工具结果是两个东西；委派产生的最终回复算模型说的话，不重复播报。
