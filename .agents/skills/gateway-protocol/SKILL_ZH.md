---
name: gateway-protocol
description: 新增或修改 Majiwari 面向客户端的 WS 事件、能力、握手或错误码
---

# 网关协议变更

> 严格中文翻译，与 SKILL.md 同步更新。

当任务涉及 `docs/contract/`、`protocol/`、客户端握手或任何客户端可见事件时使用本 skill。

## 1. 判断变更类别

- **增量**：新事件、新可选字段、新能力。升 minor。
- **破坏性**：重命名或删除字段、改变语义、改变必需握手。升 major，并在 `docs/contract/` 写清迁移方式。
- **内部**：客户端不可见。不动契约。

拿不准就按破坏性处理。绝不悄悄发布破坏性变更。

## 2. 在同一次改动里更新

1. `protocol/` 的类型与 JSON 编解码。
2. 能力常量与 `docs/contract/` 的能力表。
3. 客户端类型或参考客户端代码（如有）。
4. 契约正文：只写当前行为，不写路线图语言。
5. 测试。

不要把文档更新拖到后面的 commit。漂移正是这套流程要防住的失败模式。

## 3. 测试要求

至少要有：

- 每个新事件的往返编解码测试。
- 该事件的 golden JSON，让字段改名在 review 里可见。
- 未知事件类型被忽略，而非致命。
- 未知能力降级，而非崩溃。
- 不支持的主版本号触发握手拒绝。

把测试路径填进契约的 `Locked by` 列。测试暂时写不出来，就写 `pending: <phase>`，并且不要在任何地方宣称该行为稳定。

## 4. 检查清单

- [ ] 每个服务端事件都有 `type`；所有非 error 事件都有 `sessionId`。
- [ ] `requestId` 只回显，从不解读。
- [ ] 音频事件写明 `format`、`sampleRate`、`channels`。
- [ ] 新错误码进契约表并标注 `retryable`。
- [ ] 新能力出现在 `GET /api/health`。
- [ ] `moon check --target native` 和 `moon test --target native` 通过。
- [ ] `moon info && moon fmt` 没有意外 `.mbti` diff。

## 5. 禁止

- 泄漏 provider 字段名或原始 provider JSON。
- 加一个「以后再用」却没有消费者的字段。
- 在客户端比较产品版本；只比较能力。
- 把未知输入当致命错误。
