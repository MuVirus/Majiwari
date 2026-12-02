# 0003 — 文档体系：分层边界、登记制与检查脚本

- 状态：部分被取代｜影响：../README.md、../guides/、../reference/
- 日期：2026-11-14
- 参考：`moonfig` 仓库的文档体系（其 `docs/plan/doc-system.md`），本篇记录裁剪后适用于本仓库的部分。
- 被取代部分：按目录登记（AGENTS.md 索引）与 guide 五段式模板已被 [0004-doc-simplify.md](0004-doc-simplify.md) 取代。仍生效的部分：分层思想、双语根 README 对、决策记录、`Doc impact:` commit 行。

## 背景

文档只有十几页时就出现了三类问题：guide 复制契约的表（一个事实两处权威）；查阅表混在任务步骤里；索引随文件增长需要人肉同步。moonfig 的结论是「结构对、治理缺」：原则必须变成可执行检查，否则一定漂移。

## 决定

1. 分层边界固定为：根 README（这是什么、怎么开始）/ `guides/`（完成 X 的步骤，五段式，约 80 行）/ `reference/`（查阅表）/ `contract.md`（承诺）/ `architecture.md`（为什么这样建）/ `roadmap.md`（接下来做什么）/ `decisions/`（当时为什么这么定）/ `backends/`、`providers/`（实现行为）。
2. 按目录登记：`docs/AGENTS.md` 只登记根级文件与直接子目录；子目录内的文件登记在各自目录的 `AGENTS.md`；新增文件先登记再写。
3. 检查脚本 `scripts/check-docs.mbtx`（`moonx` 跑 Wasm）校验相对链接与锚点、目录登记、代码块语言、决策状态行、guide 五段式结构；接入 pre-commit 与 CI。
4. 改动公开行为的 commit 在正文写一行 `Doc impact: ...`，说明更新了哪些文档。

## 与 moonfig 的差异

- 双语只做根 README 一对：`README.mbt.md`（英文，权威版本）+ `README_ZH.md`（中文），检查脚本验证标题层级、代码块与语言切换链接的配对；`docs/` 仍中文优先，不做 `.zh.md` 副本。skill 目录仍遵循 `writing-skills` 的双语规则。
- decisions 保持一目录一 ADR，而不是 moonfig 的单文件 `decisions.md`；状态行语义一致，登记在 `decisions/AGENTS.md`。
- 不建 `conventions/` 目录：检查脚本的用法写在 `docs/AGENTS.md`，页面总数控制在 20 页以内。

## 后果

- 加文档必须同时改对应 `AGENTS.md`，否则检查失败；登记成本换来索引不漂移。
- 根 README 要两份同步维护；`README_ZH.md` 是 `README.mbt.md` 的镜像，语义漂移靠 review，结构漂移由检查脚本兜底。
- `moonbitlang/x` 成为开发依赖（脚本在 Wasm 上的文件 IO），版本 pinned 在脚本 frontmatter（工作区拆分后 `moon.mod` 不再依赖 `moonbitlang/x`）。
- guide 篇幅受约 80 行约束，长内容被推向 `reference/` 或 `architecture.md`。
