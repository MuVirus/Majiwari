# 0017 — 架构图用 Mermaid

- 状态：生效｜影响：../architecture/、../measured/、../plan/、../AGENTS.md、../../AGENTS.md、../../README.md、../../README_ZH.md、../../doccheck/、../../vendor/moonbit-community/mermaid/、../../.github/workflows/docs.yml
- 日期：2026-12-11
- 相关：[0004-doc-simplify.md](0004-doc-simplify.md)、[0016-doc-architecture-and-measured.md](0016-doc-architecture-and-measured.md)

## 背景

0016 把架构页拆出来时，页里的图是手画的 ASCII 框线。这批图有两个硬伤。

**第一，读者看不到。** ASCII 图要靠等宽字体对齐才成立，在 GitHub 上用比例字体渲染，框线立刻错位；一个图歪了，读者就不信整张图，也就不信这一页。这类图的实际效果是装饰。

**第二，改不动。** 框线图每加一个节点都要重排空格与箭头，一个 12 行、5 列的图改一行就要手工挪几十个字符。ASCII 图因此在第一次改动后就停止更新，随后与代码漂移——这正是 0016 留下的已知缺口。

还有一条工程上的麻烦：ASCII 图没法被机器检查。`check-docs.mbtx` 能校验链接、锚点、代码块语言与决策状态行，却看不出图里写错了什么。

## 决定

1. **架构图改用 Mermaid**：写在 ` ```mermaid ` 围栏里，用 `flowchart`、`sequenceDiagram`、`stateDiagram-v2` 三种图型。GitHub 原生渲染 Mermaid，仓库的 README 与文档页在 GitHub 上直接出图。
2. **图型按语义选**：结构与流向用 `flowchart`，参与者之间的时序用 `sequenceDiagram`，生命周期用 `stateDiagram-v2`。
3. **标签一律加引号、标签内不写转义引号**：`A["文本"]` 是唯一安全写法；`\"` 在 Mermaid 标签里会直接解析失败，中文标点、括号与斜杠同理。
4. **实测页分两种块**：流程、映射树、生命周期用 `mermaid`；原始 wire 形状——JSON 体、帧序列、带鉴权头的 URL、已排定序的事件列表——保持 `text` 逐字引用。下一个适配器要的是字节，图不能替代原文。
5. **校验器留在 MoonBit 内**：新增 `doccheck` 模块（`MuVirus/doccheck`，native），用 MoonBit 生态的 Mermaid 移植包 `moonbit-community/mermaid` 解析每个 `mermaid` 块，一条解析不过就失败。命令是 `moon run doccheck`，本地与 CI 同一条路径。
6. **校验器只解析、不渲染**：调用包的 `parse` 而不是 `render`。`render` 要做布局与字体测量，遇到中文标签抛 `Unsupported`；`parse` 只解析语法，能接受 CJK 标签。

## 后果

- `architecture/` 的 23 张图、`measured/` 的 6 张流程图与 `plan/orchestrator.md` 的 1 张状态图改成 Mermaid，共 30 张。全部经浏览器渲染验证可出图，不只是解析通过。
- `measured/` 里的原始 JSON、帧序列与事件列表保持 `text` 不动——实测页的价值是原文可核对，不该被重画。
- 新增 `doccheck` 模块与 CI 步骤，堵上 0016 留下的「图与代码漂移无人察觉」缺口的一半：图本身写错现在会失败。**图与代码语义是否一致仍需人工核对**，这一点没有被自动校验取代。
- **校验器用纯 MoonBit 实现，不引入 npm / Node 工具链**。本项目是 MoonBit-native，`check-docs.mbtx` 本就是 MoonBit 脚本，再挂一条 npm 依赖链与定位冲突。`moonbit-community/mermaid` 是 Mermaid 12.2.0 的纯 MoonBit 移植（MIT），与仓库同生态。
- **`moonbit-community/mermaid@0.2.1` 以 vendored 形式入库**，位于 `vendor/moonbit-community/mermaid/`，作为 `moon.work` 成员参与构建。原因：上游发布 zip 里混进了一个名为 `*.err` 的条目（作者误打包的 Python traceback 日志，非源码），Windows 不接受 `*` 作文件名，`moon add` 在 Windows 上必然失败。vendored 让 Windows 开发与 ubuntu CI 行为一致。许可为 MIT，上游 `LICENSE` 原样保留，来源与更新流程见 [vendor/README.md](../../vendor/README.md)。
- 换掉了 ASCII 图意味着这些图不再能在纯文本终端里直接读。渲染后的图信息量更大，这是这次改动想要的代价。

## 来源

- `moonbit-community/mermaid` —— https://github.com/moonbit-community/mermaid.mbt ，MIT。移植自上游 Mermaid 12.2.0（Knut Sveidqvist，MIT）；vendored 副本未做本地修改，只删除了 `cmd/` CLI 与测试文件。
