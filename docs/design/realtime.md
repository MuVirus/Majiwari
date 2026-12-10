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

## 按模型能力门控工具与提示词

provider 丢弃 `tools` 只能让上游收不到工具，不能让网关停止广告能力：提示词仍要求交办时，模型会把 `<tool_call>` 念出来或谎称受理，客户端也还会协商 `realtime.plan-graph`，大纲区域永远空着。所以门控发生在网关装配层，不依赖 provider 的丢弃行为。

判定链只有一条：`resolve_model_profile` 给出 `supports_tools`；`cmd/` 用它构建健康目录（可选目录只收录支持工具的模型，这些模型可由 `session.hello.realtimeModel` 选中；显式配置的 tool-less 默认不出现在可选目录，只在 `realtimeDefault.supportsTools = false` 标注并打印纯语音日志）、选择提示词、把目录交给网关；`gateway/` 从目录按**本次会话解析出的模型**决定三件事：

1. 不支持工具时不向 provider 传任何任务工具，后端是 `acp` 也一样；
2. 用纯语音提示词（不交办、不提工具），支持工具时提示词完全不变；
3. 握手能力去掉 `realtime.task`、`realtime.task-graph`、`realtime.plan-graph`、`realtime.permission`，客户端因此不会打开空转的计划与任务界面。

支持工具的模型行为不变；未知能力仍降级不崩。wire 承诺与迁移见 [../contract/README.md](../contract/README.md)，模型矩阵见 [../reference/realtime-models.md](../reference/realtime-models.md)。由 `gateway/integration_test.mbt`、`gateway/gateway_test.mbt`、`cmd/main/main_wbtest.mbt` 锁定。
