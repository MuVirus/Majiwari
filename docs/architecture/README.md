# 架构地图

`docs/architecture/` 只放架构：进程由哪些部分组成、一次会话怎么流、任务怎么调度、上游怎么接。

**这里不写具体的接口与字段**：北向承诺在 [../contract/](../contract/)，上游实测 wire 在 [../measured/](../measured/)，配置键与术语在 [../reference/](../reference/)，为什么这么定在 [../decisions/](../decisions/)。

延伸阅读：

- 术语：[../reference/glossary.md](../reference/glossary.md)
- 客户端承诺：[../contract/](../contract/)
- 下一步：[../plan/roadmap.md](../plan/roadmap.md)

## 目录地图

| 页面 | 这页管什么 |
| --- | --- |
| [layers.md](layers.md) | 分层：框架在下、应用在上，模块边界与依赖方向 |
| [session.md](session.md) | 一个会话怎么跑：握手、协程、语音回路、任务派发、打断 |
| [scheduling.md](scheduling.md) | 任务怎么调度：队列、依赖门控、状态机、取消、播报合并 |
| [upstream.md](upstream.md) | 上游怎么接：provider 适配分层、任务后端端口、按任务路由 |

## 四条边界

Majiwari 是实时交互 agent 编排框架：网关把客户端事件统一成语义事件，交给可替换的上游处理，再把结果推回客户端。按 [术语表](../reference/glossary.md) 的判据，它是应用层网关而不是媒体网关——只管边界，不管内容。

- 客户端无关：对外只有一套协议和事件，网关不假设对面是浏览器；采集、播放、重采样都由客户端负责。
- 上游无关：网关只依赖 `ports/` 这一层接口，实时模型、ASR→LLM 管线、手语识别器都是可替换实现。
- 形态无关：文本、实时语音、图像、音视频流、手语共用同一套会话和事件模型；调度器不区分一句话来自哪种形态。
- 产品面无关：工具叫什么、受理怎么回话、助手是谁由应用层决定，框架层只提供机制；框架永远不 import 应用层。

## 按问题找

| 问题 | 页面 |
| --- | --- |
| 模块怎么分、依赖往哪边指 | [layers.md](layers.md) |
| 一次语音交互怎么走完 | [session.md](session.md) |
| 任务怎么排队、放行、取消、播报 | [scheduling.md](scheduling.md) |
| 上游事件怎么进来、任务怎么派给子 agent | [upstream.md](upstream.md) |
| 上游 wire 的实测事实 | [../measured/](../measured/) |
| 客户端能依赖什么 | [../contract/](../contract/) |
| 配置键与术语 | [../reference/](../reference/) |
| 下一步要做什么 | [../plan/roadmap.md](../plan/roadmap.md) |
