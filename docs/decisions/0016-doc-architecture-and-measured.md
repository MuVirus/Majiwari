# 0016 — 文档分两处：架构与实测事实

- 状态：生效｜影响：../architecture/、../measured/、../README.md、../AGENTS.md、../../AGENTS.md、../../README.md、../../README_ZH.md
- 日期：2026-12-11
- 相关：[0004-doc-simplify.md](0004-doc-simplify.md)、[0015-framework-application-layer.md](0015-framework-application-layer.md)

## 背景

`docs/design/` 一个目录同时装了三件不同的事：架构（进程怎么分层、一个会话怎么跑）、会话与调度的行为叙述、上游实测 wire 事实。目录越滚越大，内容形态也不一致：架构是散文，实测是查表。

更要紧的是**读者**。项目主人读不懂，agent 在常规路径上也读不到——根 `AGENTS.md` 的 Skills 表只指向 skill；三个 skill 里只有 `realtime-provider`（写适配器时）与 `write-docs`（写文档时）会打开 `docs/design/`，改协议、改客户端、改事件的路径完全不经过它。两个读者都没有，这批页面就没有守门人，内容会烂；而**烂掉的设计文档比没有设计文档更糟**：下一个 agent 会把它当成当前行为照抄。

结论先讲：文档要按**读者与用途**分，不按主题混在一起；而且必须给 agent 一个明确入口，否则分得再对也没人看。

## 决定

1. **拆成两个目录**：`docs/architecture/` 只放架构，`docs/measured/` 只放实测过的上游 wire 事实。`docs/design/` 取消。
2. **架构页只放架构**：不放具体接口、字段清单、端点形状与函数签名——那些属于 `contract/`（北向）、`measured/`（上游 wire）、`reference/`（配置与术语）或代码本身。架构页回答「谁调谁、边界在哪、状态怎么走」。
3. **实测页只放跑过的真实结果**：写清验证环境（上游版本、协议版本、工具链版本）与核对方式；按「连接 → 会话配置 → 事件流 → 归一化映射 → 坑」的顺序写。下一个适配器照着它抄。
4. **入口写进规则**：根 `AGENTS.md` 的文档规则里写明「改任何模块前先读 `docs/architecture/`」，并把两个目录的位置写清楚。合并只解决一半，入口解决另一半。
5. **其余分工不动**：承诺在 `contract/`，为什么在 `decisions/`，配置与术语在 `reference/`，还没建成的在 `plan/`。

## 后果

- `docs/design/` 的 7 页拆成 `docs/architecture/` 的 5 页（地图 + layers + session + scheduling + upstream）与 `docs/measured/` 的 3 页（地图 + dashscope + acp）。页面按读者的心智顺序排，不按作者当初的写作顺序排。
- 25 个文件里的旧路径批量改到新位置；`write-docs` skill 的写作参考从一份 `design.md` 拆成 `architecture.md` 与 `measured.md` 两份，各自只管一种页面。
- 根 README 的文档表新增「架构」与「实测事实」两行；中英双语是同一改动，一起改。
- ADR 0004 当时把「设计叙述」与「已验证 wire 参考」放进同一个目录，那条决定被本次拆分取代；0004 的历史记录保留，链接指向现址。
- 已知缺口：`architecture/` 里的图与代码仍可能漂移。`moonx scripts/check-docs.mbtx` 只校验链接、锚点、代码块语言与决策状态行，不校验图与代码是否一致；改架构时仍要人工核对。图本身的语法错误后来由 [0017](0017-mermaid-architecture-diagrams.md) 的 mermaid 校验接住，图与代码的语义一致仍然靠人工。
- 已知缺口：`measured/` 目前只覆盖 DashScope Realtime 与 ACP 两个上游；ASR、TTS 与文本模型的实测页等对应适配器落地时补。
