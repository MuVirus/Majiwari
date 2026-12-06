# design 目录指南

这个目录回答「为什么这样建」以及「已验证的 wire 行为」，总览入口是 [README.md](README.md)。

延伸阅读：

- 目录入口：[README.md](README.md)
- 权威父规则：[../AGENTS.md](../AGENTS.md)

## 目录用途

这里放设计叙述和上游协议的实测结果：架构与进程边界、实时与后端适配、DashScope 与 ACP 的 wire 行为、livesched 的定位。客户端承诺去 [../contract/](../contract/)，配置键去 [../reference/configuration.md](../reference/configuration.md)，当时的取舍去 [../decisions/](../decisions/)。

## 设计页模板

新增设计页按下面骨架写；一页只回答一个问题。开篇先一句话说清它替谁解决什么问题，再给一个具体场景，最后才讲定义，不要写「本页讲什么」。

```markdown
# 页面标题

一句话说清它替谁解决什么问题。

一个具体场景：谁遇到什么，系统怎么回应。

正文先给结论。术语第一次出现就解释并链接 [../reference/glossary.md](../reference/glossary.md)。

## 小节标题

一句结论句（判断、事实或取舍），不是「这一节讲……」。

正文用段落、图或表格。图先用一句话说清它表达什么，再放带 `text` 或对应语言标记的代码块；表头写清列含义。已验证的 wire 行为写实测结果。

执行细节（构建声明、迁移步骤、搬家清单）不写本页：步骤去 [../plan/](../plan/)，取舍理由去 [../decisions/](../decisions/)。
```

### 模板要点

- 每个标题下必须有一句说明，且必须是读者能直接引用的结论；「这一节讲/说清/给出……」删掉。
- 中文段落一行一段，全角标点后不加空格。
- 新术语先登记 glossary，第一次用到即解释并链接。
