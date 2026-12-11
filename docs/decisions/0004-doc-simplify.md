# 0004 — 文档简化：删登记制，重构布局，新增术语表

- 状态：生效｜影响：../../AGENTS.md、../../README.md、../../README_ZH.md、../reference/glossary.md、../architecture/、../contract/、../plan/、../AGENTS.md、../../scripts/check-docs.mbtx
- 日期：2026-11-14
- 取代：[0003-doc-system.md](0003-doc-system.md) 的登记制与 guide 五段式部分

## 背景

[0003](0003-doc-system.md) 引入的登记制在 15 页内容上成本超过收益：打开 `docs/` 先看到的是 6 个 `AGENTS.md` 索引而不是文章；入口页一半篇幅在讲治理；设计内容散落在 `architecture.md` 与 `backends/`、`providers/` 里，新读者拼不出全貌；全库没有任何术语表，「北向」「wire」「归一化事件」从未被定义。

## 决定

1. 删除 `docs/` 下全部 `AGENTS.md` 登记文件（6 个）。索引职能归 [../README.md](../README.md) 的文档地图，断链由检查脚本的链接检查兜底。
2. 设计内容合并进 [design/](../architecture/) 目录：README 总览 + realtime.md（provider 适配）+ backend.md + 已验证 wire 参考（dashscope.md、acp.md）；`backends/`、`providers/` 目录取消。原 llm.md 已随 LLM backend 移除，见 [0009](0009-remove-llm-backend.md)。
3. 新增 [glossary.md](../reference/glossary.md) 作为术语的唯一权威定义位置；新术语先登记到术语表再使用。
4. `scripts/check-docs.mbtx` 瘦身：保留链接与锚点、代码块语言、决策状态行、根 README 双语配对四项检查；删除目录登记检查与 guide 五段式检查。
5. guide 五段式降级为可选模板（`.agents/skills/write-docs/references/guide.md`），不再强制，也不再限制约 80 行。
6. 删除项目 skill `writing-skills`（元技能，写 skill 时才用）与 `audio-spike`（音频实验流程）；其余三个流程 skill（gateway-protocol、realtime-provider、write-docs）保留。
7. `docs/` 根级只留两个入口——`README.md`（人向地图）与 `AGENTS.md`（agent 规则，仅一份）；contract、glossary、roadmap 收进子目录（`contract/`、`reference/glossary.md`、`plan/`）。

## 后果

- 新增文档文件不需要登记，写完跑检查即可；目录里只有内容文件。
- 废除的是**登记索引类** `AGENTS.md`，不是规则或模板类：第 7 条「仅一份」限定 `docs/` 根级，子目录承载实质规则或模板的 `AGENTS.md` 允许存在，如 [../plan/AGENTS.md](../plan/AGENTS.md) 与各子目录的目录指南。
- 术语有了统一入口，新人可以先读术语表再读设计与契约。
- `design/` 同时承载设计叙述与已验证 wire 参考，入口是 `design/README.md`；术语解释统一走 [glossary.md](../reference/glossary.md)。
- 后续：`design/` 后来按读者与用途拆成 [architecture/](../architecture/) 与 [measured/](../measured/)，见 [0016](0016-doc-architecture-and-measured.md)；本条里「设计叙述与 wire 参考同处一个目录」的形态不再保留。
- 0003 中仍然成立的原则（一个事实一个权威位置、双语根 README 对、决策记录、`Doc impact:` 行）不受影响。
