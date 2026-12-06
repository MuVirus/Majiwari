# 设计总览

设计层按问题拆页：架构边界、工作流、上游 wire 与 livesched 各占一页，Majiwari 是什么见「一句话」一节。

延伸阅读：

- 术语：[../reference/glossary.md](../reference/glossary.md)
- 客户端承诺：[../contract/](../contract/)
- 状态与下一步：[../plan/roadmap.md](../plan/roadmap.md)
- 怎么跑起来：[../guides/getting-started.md](../guides/getting-started.md)

## 一句话

Majiwari 是一个实时交互 agent 编排框架：一个网关进程接收任意客户端发来的事件，把它们统一成同一种「语义事件」（一句话的转写、一帧图像、一段手语文本），交给可替换的外部模型或服务（下称上游）做识别与生成，在会话内编排任务、权限与播报，再把结果推回客户端。客户端按自己的能力决定把结果呈现成文字、语音还是别的形式。按 [术语表](../reference/glossary.md) 的判据，它是应用层网关而不是媒体网关——只管边界，不管内容。

架构图与进程边界见 [architecture.md](architecture.md)。

## 框架边界

- 客户端无关：对外只有一套协议和事件，网关不假设对面是浏览器；采集、播放、重采样都由客户端负责，见根 [AGENTS.md](../../AGENTS.md)。
- 上游无关：网关只依赖一层抽象接口（代码里叫 `ports/`，即「接口定义包」），由它把网关和具体实现隔开。实时模型是一条路；语音识别（ASR）→ 大模型的管线、手语识别器是另外的路。输出也不限定语音：文字和音频是不同的能力，客户端按能力选，见 [realtime.md](realtime.md) 与 [contract/](../contract/)。
- 形态无关：文本、实时语音、图像、音视频流、手语共用同一套会话和事件模型。文本本身就是语义事件，语音和视频会先被转成文字（转写），图像是帧级语义事件，手语本身就是文字或手语 gloss（手语词的书面标注）；livesched 不区分输入来自哪种形态，见根 [AGENTS.md](../../AGENTS.md) 与 [roadmap.md](../plan/roadmap.md)。

## 按问题读

| 想问什么 | 去哪 |
| --- | --- |
| 模块有哪些、能依赖谁 | 根 [AGENTS.md](../../AGENTS.md) 的架构边界表；理由见 [0002-ports-package.md](../decisions/0002-ports-package.md) |
| 进程由哪些部分组成、边界在哪 | [architecture.md](architecture.md) |
| 当前实际接入了什么 | [dashscope.md](dashscope.md)、[backend.md](backend.md)、[acp.md](acp.md) |
| 一次交互怎么走完 | [workflows.md](workflows.md) |
| 上游协议（wire）行为验证了什么 | [realtime.md](realtime.md) 与各上游协议页 |
| 配置键与启动校验 | [configuration.md](../reference/configuration.md) |
| 客户端能依赖什么 | [contract/](../contract/) |
| livesched 与主编排 agent 的定位与现状 | [livesched.md](livesched.md)、根 [AGENTS.md](../../AGENTS.md) 与 [roadmap.md](../plan/roadmap.md) |
