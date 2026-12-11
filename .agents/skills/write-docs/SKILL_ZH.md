---
name: write-docs
description: 写或更新 docs/ 或根 README，包括承诺的行为发生改动时
---

# 文档写作

落笔前问一句：直接看代码是不是更快？如果是，就给链接，不要复制。

## 工作流

1. 按 `docs/AGENTS.md` 的布局选页面，一页只答一个问题。
2. 按下方该类型的 reference 写作。
3. 用到术语表还没收录的术语？在同一次改动里加进 `docs/reference/glossary.md`——一句人话定义 + 权威页链接。

## 按文档类型

- 根 README（`README.md` + `README_ZH.md`）：[`references/readme.md`](references/readme.md)
- `docs/contract/` 的承诺：[`references/contract.md`](references/contract.md)
- `docs/architecture/` 的架构页：[`references/architecture.md`](references/architecture.md)
- `docs/measured/` 的实测页：[`references/measured.md`](references/measured.md)
- `docs/guides/` 的指南：[`references/guide.md`](references/guide.md)

references 保持英文；只针对一类页面的规则写进对应的 reference，不进本文件。

## 链接

通用文档规则见根 `AGENTS.md` 的「Documentation rules」。

## 指路链

页面开头若主要是一串「见 X；…在 Y；…见 Z」，保留一句总结，其余每条指路单独一行：

```markdown
网关不持有音频缓冲；采集与播放归客户端。

延伸阅读：

- 术语：[../reference/glossary.md](../reference/glossary.md)
- 契约：[../contract/](../contract/)
```

不要把「见 X；承诺在 Y；状态见 Z」挤成一句。正文里的单处引用保持行内。
