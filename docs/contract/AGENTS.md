# contract 目录指南

这个目录放客户端唯一可以依赖的承诺清单，入口是 [README.md](README.md)；每条承诺由测试锁定，没有测试的行为不算契约。

延伸阅读：

- 目录入口：[README.md](README.md)
- 权威父规则：[../AGENTS.md](../AGENTS.md)

## 目录用途

这里回答「客户端能依赖什么」：版本与能力协商、端点与握手、事件形状、错误码，以及明确不在契约内的内容。内部包名、上游原始 JSON、日志格式都不写在这里；配置键去 [../reference/configuration.md](../reference/configuration.md)，设计理由去 [../architecture/](../architecture/)。

## 承诺页模板

新增承诺写进 [README.md](README.md) 的对应小节，按现有写法用标题、说明、表格和 `Locked by` 表达，不为单条承诺另开文件。

```markdown
## 小节标题

一句话说清这条承诺管什么。

如涉及 wire 形状，贴一小段带 `json` 语言标记的示例，再说明字段含义。

| Capability 或字段 | 含义 | Locked by |
| --- | --- | --- |
| `realtime.xxx` | 稳定 token 的含义 | `gateway/integration_test.mbt` |

- 规则写成一行一条，稳定 token 与自由文本分开。
- 未知值怎么处理要写明：忽略、降级还是报错。
```

### 模板要点

下面几条都是从 [README.md](README.md) 现有承诺的写法里提炼的。

- `Locked by` 写实际测试文件；新增承诺要在同一次改动里补测试。
- 协议升版时在本目录写迁移路径；客户端按能力 ID 分支，不比较版本号。
- 公开协议变化同步更新 MoonBit 类型、client 类型和本目录，三者不能漂移。
