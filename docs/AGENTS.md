# docs 指南（给 agent）

本目录根级有 `README.md`（人向入口与文档地图）、`AGENTS.md`（本文件，agent 规则）和 `positioning.md`（项目定位：给谁用、为什么是它）；其余内容都在子目录里。

延伸阅读：

- 写作与审查方法：`write-docs` skill
- 文档层级的决策记录：[decisions/0004-doc-simplify.md](decisions/0004-doc-simplify.md)

## 分层与权威

| 目录 | 回答什么 | 权威规则 |
| --- | --- | --- |
| `contract/` | 客户端可依赖的承诺 | 唯一权威；每条承诺有 `Locked by` 测试 |
| `architecture/` | 架构：进程怎么分层、一个会话怎么跑、任务怎么调度、上游怎么接。每页只回答一个问题，先给架构图再给短句 | README 目录地图 + layers + session + scheduling + upstream |
| `measured/` | 实测事实：上游 wire 跑出来到底长什么样，可逐条核对 | README 目录地图 + dashscope + acp |
| `guides/` | 完成某个任务的步骤 | 不复制契约表，链接过去 |
| `reference/` | 查阅表：`configuration.md`（配置键）、`glossary.md`（术语）、`realtime-models.md`（实时模型能力矩阵）、`sources.md`（设计来源） | 术语只在这里定义 |
| `decisions/` | 当时为什么这么定 | 状态行 `状态：…｜影响：…` 由检查脚本校验 |
| `plan/` | 要建成什么：目标设计、缺口与步骤 | 不用现在时写当前行为；结构约定见 [plan/AGENTS.md](plan/AGENTS.md) |

## 规则

- 一个事实只有一个权威位置：承诺在 `contract/`、配置在 `reference/configuration.md`、术语在 `reference/glossary.md`、架构在 `architecture/`、实测在 `measured/`；其他页面用链接指过去。
- `architecture/` 只写架构，不写具体接口、字段清单与端点形状——那些属于 `contract/`（北向）、`measured/`（上游 wire）或代码本身。`measured/` 只写跑过的真实结果，不写推测。没实现的设计不进 `architecture/`，做成的东西不留在 `plan/`。
- 架构页统一采用「功能 + 架构图」结构，不写长篇散文：每个功能块先给一张 Mermaid 架构图，再给结论句与表格；一页只回答一个问题。实测页按「连接 → 会话配置 → 事件流 → 归一化映射 → 坑」的顺序写。架构图用 Mermaid（`flowchart` / `sequenceDiagram` / `stateDiagram-v2`），不画手写 ASCII 框线；实测页里原始 wire 形状（JSON、帧序列、已排定序的事件列表）保持 `text` 逐字引用。
- 中文段落一行一段，不在句中手动换行；全角标点（、。；：）后不加空格；表格、列表项、代码块保持各自格式。
- 新术语先登记进 `reference/glossary.md`；新文件放进对应子目录。禁止新建的是**登记索引类** `AGENTS.md`（0004 号决策已废除这一类）；承载实质 agent 规则或模板的 `AGENTS.md` 允许存在，例如本文件与 [plan/AGENTS.md](plan/AGENTS.md)。
- 改动公开行为时，commit 正文写一行 `Doc impact: ...`；协议升版按根 [AGENTS.md](../AGENTS.md) 的「Protocol change rules」执行（0.x：patch 无 wire 变化，minor 为任意客户端可见变化含破坏性移除，major 留给 1.0）。
- `moonx scripts/check-docs.mbtx` 校验相对链接与锚点、代码块语言、决策状态行、根 README 双语配对；`moon run doccheck` 校验每一张 Mermaid 图的语法。
