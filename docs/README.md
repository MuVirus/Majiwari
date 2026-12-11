# Majiwari 文档

按需要选入口。文档里的词看不懂，先查 [术语表](reference/glossary.md)。

## 阅读路径

- 「这是什么、怎么跑起来」→ 根 [README](../README.md) → [guides/getting-started.md](guides/getting-started.md) → [guides/opencode-acp.md](guides/opencode-acp.md)
- 「文档里的词是什么意思」→ [reference/glossary.md](reference/glossary.md)
- 「我要写自己的客户端」→ [guides/client-voice.md](guides/client-voice.md) → [guides/client-tasks.md](guides/client-tasks.md)
- 「客户端能依赖什么」→ [contract/](contract/)
- 「某个功能怎么搭的」→ [architecture/](architecture/)；「上游到底长什么样」→ [measured/](measured/)；「参考了哪些项目」→ [reference/sources.md](reference/sources.md)
- 「某个配置键什么意思」→ [reference/configuration.md](reference/configuration.md)

## 文档地图

| 文件 / 目录 | 回答什么 |
| --- | --- |
| [AGENTS.md](AGENTS.md) | 给 agent 的分层与权威规则 |
| [reference/glossary.md](reference/glossary.md) | 术语的定义（唯一权威） |
| [architecture/](architecture/) | 架构：进程怎么分层、一个会话怎么跑、任务怎么调度、上游怎么接（layers / session / scheduling / upstream） |
| [measured/](measured/) | 实测事实：上游 wire 跑出来到底长什么样（dashscope / acp） |
| [contract/](contract/) | 外部客户端可依赖的承诺 |
| [guides/](guides/) | 完成某个任务的步骤 |
| [reference/configuration.md](reference/configuration.md) | 配置键、默认值与启动校验 |
| [reference/realtime-models.md](reference/realtime-models.md) | 各实时模型的 voice、turn detection、tools 与验证状态 |
| [reference/sources.md](reference/sources.md) | 设计参考了哪些外部项目、参考了哪些功能 |
| [reference/notes/](reference/notes/) | 参考实现的阅读笔记：看了哪个文件、那段负责什么 |
| [decisions/](decisions/) | 当时为什么这么定 |
| [plan/](plan/) | 现在做到哪、下一步是什么 |

一个事实只有一个权威位置：术语在 `reference/glossary.md`、承诺在 `contract/`、配置在 `reference/configuration.md`、架构在 `architecture/`、实测在 `measured/`，其他页面用链接指过去。
