# 0008 — 根 README 的英文文件统一为 README.md

- 状态：生效｜影响：../../README.md、../../README_ZH.md、../../AGENTS.md、../../scripts/check-docs.mbtx
- 日期：2026-12-03
- 参考：../decisions/0003-doc-system.md、../decisions/0004-doc-simplify.md

## 背景

根 README 一直是 `README.mbt.md`（英文，权威）与 `README_ZH.md`（中文）一对，而 `README.md` 只是指向前者的符号链接；`acp/` 下同时存在 `README.mbt.md` 和一份内容完全相同的 `README.md`。`.mbt.md` 后缀沿用早期文档脚本的命名，但这是给人读的 Markdown，不是 MoonBit 源码；多一层间接让链接、`moon.mod` 的 `readme` 字段与文档检查都要记住一个不自然的文件名。

## 决定

删除根目录与 `acp/` 下的 `README.mbt.md`，只保留 `README.md` 作为英文 README：根 `README.md` 由符号链接改为真实文件，正文不变；`acp/README.md` 原样保留。英文 `README.md` 与 `README_ZH.md` 继续作为配对文件，标题层级、代码块语言与语言切换链接仍由 `scripts/check-docs.mbtx` 校验。所有 `moon.mod` 的 `readme` 字段、文档链接、CI 触发路径与检查脚本的受管文件清单同步改指 `README.md`。本文取代 0003 / 0004 中关于英文文件叫 `README.mbt.md` 的措辞，其余决定不变。

## 影响

- 配对检查、链接检查与决策状态行检查仍由 `moonx scripts/check-docs.mbtx` 执行；新增文件的状态行沿用既有格式。
- 历史 ADR（0003 / 0004）里提到旧文件名的句子只作历史记录，不回改。
