# reference 目录指南

这个目录放查阅表，读者带着具体问题进来查到答案就走，不在这里讲设计理由或操作步骤。

延伸阅读：

- 权威父规则：[../AGENTS.md](../AGENTS.md)
- 配置键：[configuration.md](configuration.md)
- 实时模型能力：[realtime-models.md](realtime-models.md)
- 术语表：[glossary.md](glossary.md)
- 参考实现笔记：[notes/](notes/)

## 目录用途

这里回答「某个键是什么意思」「某个术语怎么定义」：配置键与默认值、术语的唯一定义、设计来源。术语只在 [glossary.md](glossary.md) 定义一次，配置只在 [configuration.md](configuration.md) 列一次；设计理由链接到 [../architecture/](../architecture/)，承诺链接到 [../contract/](../contract/)。

来源分两层：[sources.md](sources.md) 只登记「参考过什么功能」；读了哪个文件、那段负责什么，写在 [notes/](notes/) 下，每篇一页。

这两页不用表格：来源用二级小标题分节，功能一条一行、编号列出；笔记同样按文件分节。Markdown 表格的单元格不能有真实换行，多要点挤进一格既难读也难维护。配置键、模型能力矩阵、术语表是真正的查阅表，那三页仍用表格。

## 查阅表模板

新增查阅表按下面骨架写；一页一张主表，列稳定、值可直接抄。

```markdown
# 查阅表标题

一句话说清这张表回答什么问题。

延伸阅读：

- 相关页：[glossary.md](glossary.md)

## 小节标题

一句话说明这一组查什么，再列出边界或优先级。

| 键或术语 | 默认值 | 含义或更多 |
| --- | --- | --- |
| `XXX` | 见下文 | 一句话含义 |

表下补一段只在这张表写一次的判据，别处链接过来。
```

### 模板要点

下面几条对应现有查阅表的共同写法。

- 术语行的「更多」列指向权威页；新术语先在本页登记，再在别处使用。
- 配置表写默认值与启动校验，不复制 [../contract/](../contract/) 的 wire 规则。
- 中文段落一行一段，全角标点后不加空格。
