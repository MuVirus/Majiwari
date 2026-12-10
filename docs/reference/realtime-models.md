# 实时模型能力矩阵

同一套网关代码在不同实时模型上能做的事不同：能力由模型 profile 决定，不能用「实时模型」一概而论；未知模型走保守默认（无工具、`smart_turn_v2`）。

延伸阅读：

- 判定代码与锁定测试：[dashscope.mbt](../../realtime/dashscope.mbt)、[dashscope_test.mbt](../../realtime/dashscope_test.mbt)
- wire 事实与实测背景：[../design/dashscope.md](../design/dashscope.md)
- 未来工作：[../plan/roadmap.md](../plan/roadmap.md#语音)

## 三种状态

矩阵同时回答三个不同的问题，不能混用。

- 模型支持：provider 是否接受并正确执行这项能力，例如 `qwen-audio-3.1-realtime-flash` 的 `tools`。
- 代码已接：网关、协议与 livesched 的路径是否存在，例如 3.1 flash 的计划注入代码同样存在。
- 实际可达：一次真实调用能否走到该路径；3.1 flash 没有 `tools`，模型不会调用 `delegate_goal`，也就没有 goal，计划、任务、播报与权限整条链实际不可达。

## 能力矩阵

模型按 profile 取值；同一格里的「未单独验证」不等于不可用，只表示没有在该模型上单独实跑过。

| 模型 | 默认 voice | turn detection | tools | 音频上下行 | 助手转写 | 打断 | VAD（用户语音） | 计划与任务 | 备注 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `qwen-audio-3.1-realtime-plus` | `longanqian_v3.1` | `smart_turn_v2` | 支持（文本与语音均实测） | 已验 | 已验 | 已验 | 已验（真实语音轮次） | 可用（默认模型实跑） | 项目默认模型，完整语音计划闭环在此验证 |
| `qwen-audio-3.1-realtime-flash` | `longanqian_v3.1` | `smart_turn_v2` | 不支持；provider 主动丢弃 | 下行已验；上行被接受 | 已验 | 已验 | 未验证（合成音未触发） | 不可达（无 tools，不产生 goal） | 带 tools 时每次生成 `failed`，原因是 `An internal error occurred while generating the response.`；合成音未触发 VAD，用户转写未验证；工具、计划、状态、取消、权限均不可用 |
| `qwen-audio-3.0-realtime-plus` | `longanqian` | `smart_turn` | 支持（实测） | 未单独验证（同族 flash 已验） | 未单独验证 | 未单独验证 | 未单独验证（同族 flash 轮次可提交） | 可用（未实跑完整闭环） | 与 3.0 flash 同族，未逐个验证 |
| `qwen-audio-3.0-realtime-flash` | `longanqian` | `smart_turn` | 支持（实测） | 已验 | 未单独验证 | 未单独验证 | 已验（轮次可提交） | 可用（未实跑完整闭环） | 两种 turn detection 下音频轮次都能提交，按系列取值是偏好而非硬性要求 |
| `qwen3.5-omni-flash-realtime` | `Ethan` | `semantic_vad` | 支持（探针实测） | 音频轮次已验 | 未单独验证 | 未单独验证 | 已验（轮次可提交） | 可用（未实跑完整闭环） | 用 `smart_turn_v2` 时轮次不提交；工具调用路径在此模型实测 |
| `qwen3.5-omni-plus-realtime` | `Ethan` | `semantic_vad` | 支持（未单独实跑） | 未单独验证 | 未单独验证 | 未单独验证 | 未单独验证 | 可用（未实跑完整闭环） | 与 flash 同族，未逐个验证 |
| `qwen3.8-omni-flash-realtime` | `Tina` | `semantic_vad` | 支持（未单独实跑） | 未单独验证 | 未单独验证 | 未单独验证 | 未单独验证 | 可用（未实跑完整闭环） | 会额外发 `response.function_call_arguments.delta`，完整参数在 `.done` |
| 未知模型 | 无默认，沿用配置 | `smart_turn_v2` | 不支持（保守） | 未验证 | 未验证 | 未验证 | 未验证 | 不可达（无 tools） | 不在 `dashscope_model_profiles()` 目录里；必须显式加 profile 才开放工具 |

## 验证状态

矩阵里的「已验」只覆盖本仓库实际跑过的部分，按证据强弱分成三组。

### 实跑覆盖

- 握手、会话配置、助手转写、打断与文本轮次：`qwen-audio-3.1-realtime-plus` 与 `qwen-audio-3.1-realtime-flash` 实跑；3.1 flash 还确认了 PCM 上行会被接受。
- 音频轮次：`qwen-audio-3.0-realtime-flash` 在 `smart_turn` 与 `smart_turn_v2` 下都能提交；`qwen3.5-omni-flash-realtime` 在 `semantic_vad` 下正常。
- 工具调用：`qwen-audio-3.1-realtime-plus` 的文本与语音路径、`qwen3.5-omni-flash-realtime` 的文本路径经 `cmd/dashscope-tools-probe` 验证。
- 完整语音计划闭环：只在默认的 `qwen-audio-3.1-realtime-plus` 上跑过。

### 合成音测不出

`cmd/dashscope-smoke` 默认发送 440 Hz 合成音；即使按 100 ms 一块节流，它也不等于真人语音。

- 3.1 flash 上合成音没有触发 VAD，用户转写因此未验证；不能据此判断该模型不支持用户语音。
- VAD 触发与用户 ASR 的质量需要在真人语音下单独确认，矩阵中的同类格子均按「未单独验证」处理。

### 只靠单测或代码

- profile 的 voice、turn detection、tools 取值，以及 tool-less 模型丢弃 `tools`，由 `realtime/dashscope_test.mbt` 锁定。
- `qwen3.5-omni-plus-realtime`、`qwen3.8-omni-flash-realtime` 的完整语音链路没有逐个实跑。
- 除默认模型外，其他模型的计划、任务与权限闭环都没有端到端实跑；它们的「可用」来自代码路径与 tools 支持，不是实跑结论。

## 风险：默认选中 tool-less 模型

只要 `MAJIWARI_REALTIME_MODEL` 或 `session.hello.realtimeModel` 选中 3.1 flash 一类 tool-less 模型，网关不会报错，但行为会静默退化。

- 网关仍按 backend 注册 `delegate_goal`、`get_agent_task_status`、`cancel_agent_task` 等工具，默认提示词仍要求模型交办；provider 在 `session.update` 里丢掉 `tools` 后，模型可能把 `<tool_call>` 当普通文本念出来，或谎称已经受理。
- 客户端仍能协商 `realtime.plan-graph`，但模型永远不产生 goal，`goal.updated` 不会到达，大纲区域保持为空，能力被广告却无法兑现。
- `GET /api/health` 仍会列出该模型及其 voice，因为目录来自 `dashscope_model_profiles()`；当前响应没有 `supportsTools` 字段，客户端无法据它隐藏不可用能力。

## 排查

- `cmd/dashscope-smoke`：验证连接、鉴权、`session.update`、音频上下行、助手转写与打断；可选用 PCM 文件替换合成音，但合成音仍不适合验证 VAD。
- `cmd/dashscope-tools-probe`：验证 `session.update` 是否接受 `tools`、模型是否发出 `response.function_call_arguments.done`、注入 `function_call_output` 后能否恢复播报；`MAJIWARI_PROBE_NO_TOOLS=1` 可跑不带工具的基线。
- 看 `session.update` 是否丢 tools：provider 在丢弃时打印 `[realtime] model ... does not support tools; dropping the tool list`；probe 的 `tools=on` 只表示请求里带了工具，最终证据是这条警告与没有 `response.function_call_arguments.done`。
- 密钥与端点只从进程环境或配置读取，不写进命令输出；键的含义见 [configuration.md](configuration.md)。

## 判定位置与未来工作

`realtime/dashscope.mbt` 的 `resolve_model_profile` 是唯一判定处，`session_update` 只按 profile 决定是否附带 `tools`。

tool-less 模型应退化为纯语音模式，而不是继续广告计划与任务能力；该工作见 [../plan/roadmap.md](../plan/roadmap.md#语音) 的「实时模型能力门控」。
