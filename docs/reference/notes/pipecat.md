# pipecat — 读了哪些文件

来源：[pipecat-ai/pipecat](https://github.com/pipecat-ai/pipecat)（BSD-2-Clause，Daily 维护的实时语音与多模态 agent 框架）。本地浅克隆在 `reference/pipecat/`。

下面各小节的路径相对 `reference/pipecat/src/pipecat/`。

延伸阅读：

- 来源总表：[../sources.md](../sources.md)
- 三段管线的决策：[../../decisions/0014-segmented-asr-tts-voice.md](../../decisions/0014-segmented-asr-tts-voice.md)
- 编排目标与现状：[../../plan/orchestrator.md](../../plan/orchestrator.md)

## frames/frames.py

这段负责：

1. 管线里流动的一切都是帧
2. 帧带 id、name、user_id、timestamp
3. 帧类型：文本、原始音频、转写、消息、打断

为什么看它：本项目的归一化语义事件是同一形状——每个事件带来源与时间戳，模态之间不互相区分。

## pipeline/pipeline.py

这段负责：

1. 把帧处理器串成一条链
2. 自动加首尾两个处理器，管住与管线外的收发
3. 帧分上下游两个方向

为什么看它：帧的方向就是「上行音频 / 下行事件」的边界，本项目的会话泵与它同构。

## pipeline/llm_with_backend/

这段负责：

1. 前端模型负责对话，可以是文本模型，也可以是语音到语音
2. 后端是带工具的重模型，干前端交下来的活
3. 前端的 delegate 工具把消息交给后端并立刻返回
4. 后端的输出以标记消息流回来，按标志决定说还是不说

为什么看它：这正是本项目「实时模型在前、后台规划器与 agent 在后」的另一种写法，也是三段管线该长成什么样的参照。

## bus/

这段负责：

1. worker 与 runner 之间的发布订阅
2. 进程内实现与网络实现分开
3. 消息分三类：worker 生命周期、作业协调、帧传输

为什么看它：本项目多 agent 靠 backend 进程加北向事件广播；总线是另一种「共享事件面」的解法。

## 三处细节值得抄

1. 打断是帧，不是标志：打断帧与转写帧、音频帧同流而下，上游收到了才停。
2. 后端输出带标记：后端说的话以 `Backend:` 前缀进入对话，播报时才知道该不该出声。
3. 委派立即返回：delegate 工具把消息交出去就返回，后端慢慢干，对话不等人。
