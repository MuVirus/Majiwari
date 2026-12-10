# realtime：provider 适配设计

为什么 `gateway/` 不直接碰 provider，以及 DashScope 适配器的三个关键决定。

延伸阅读：

- wire 事实（模型能力、事件顺序、音频格式）：[dashscope.md](dashscope.md)
- 模型能力矩阵（voice / turn detection / tools / 验证状态）：[../reference/realtime-models.md](../reference/realtime-models.md)
- 系统总览：[README.md](README.md)

## 为什么 provider 和 gateway 要分开

provider 之间差的不只是 URL 和鉴权：事件模型、音频格式、打断语义、保活方式都不同。这些差异若渗进 `gateway/`，每加一个 provider 就要改客户端协议。所以 `realtime/` 定义一套归一化事件，adapter 只做 `provider JSON ⇄ normalized event` 的翻译，网关永远不知道 provider 是谁；provider 原始错误一律映射成 [../contract/](../contract/) 的错误码，原文只进日志。

以下是 DashScope 适配器的三个关键决定。

## 转写统一为累计值

上游两个方向的转写编码不同：用户侧是累计值（正确值是 `text + stash`），助手侧是增量 delta。适配器统一成累计值，北向 `transcript.partial` 客户端只做替换、不追加。

## 两条结果注入路径

工具结果走 `function_call_output`；后台任务结果走普通 `message` + `response.instructions` + `tool_choice = "none"`，防止播报变成又一轮工具调用。一个会话只有一个 response slot，注入前必须等 `response.done`。

## 打断要看适配器自己的状态

空闲时发 `response.cancel`，服务端报错并被误映射成 `provider_unavailable`，让客户端误以为要重连。所以只在 `response.created` 到 `response.done` 之间才取消。
