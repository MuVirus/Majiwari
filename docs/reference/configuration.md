# 配置查阅表

网关从哪里读配置、每个键的含义与默认值、启动时校验什么。

延伸阅读：

- 运行步骤：[../guides/getting-started.md](../guides/getting-started.md)
- 契约：[../contract/](../contract/)

## 配置来源

网关启动时按顺序找一个目录，读取其中的 `config.env`：

1. `MAJIWARI_CONFIG_DIR` 指定的目录
2. 当前工作目录下的 `.majiwari`
3. 用户主目录下的 `.majiwari`（例如 `~/.majiwari`）

先找到的目录是本次启动的配置根，启动日志打印它的路径和实际读到的文件。同名键以先找到的文件为准，缺失的键继续从下一个文件回退。进程环境变量始终最高，覆盖所有文件。

网关不向上寻找项目根：从哪个目录启动，就读哪个目录的 `.majiwari`。把配置放在别处用 `MAJIWARI_CONFIG_DIR`。

`config.env` 被 gitignore。API key 只出现在配置文件和进程环境里，不进日志、错误消息和 `GET /api/health` 的响应。

## 键参考

除 `DASHSCOPE_API_KEY` 外所有键都有默认值，不配置也能对话。`LLM_*` 是可选键，缺失只关闭后台规划，不阻止启动；`VOICE_PIPELINE=segmented` 时必须配置 `LLM_BASE_URL` 与 `LLM_MODEL`，否则分段部件缺少对话角色，打开会话返回 `provider_unavailable`。读取文本模型配置时逐个键回退：`LLM_BASE_URL`、`LLM_MODEL`、`LLM_API_KEY` 缺失或为空时分别回退到 `OPENROUTER_BASE_URL`、`OPENROUTER_MODEL`、`OPENROUTER_API_KEY`，优先级 `LLM_*` 高于 `OPENROUTER_*`。

### DashScope 与实时模型

| 键 | 默认值 | 含义 |
| --- | --- | --- |
| `DASHSCOPE_API_KEY` | 无，必填 | 实时音频上游的鉴权 key |
| `MAJIWARI_REALTIME_MODEL` | `qwen-audio-3.1-realtime-plus` | 上游实时模型，进程默认；可按会话用 `session.hello.realtimeModel` 覆盖 |
| `MAJIWARI_REALTIME_ENDPOINT` | `wss://dashscope.aliyuncs.com/api-ws/v1/realtime` | 上游 WebSocket 地址 |
| `MAJIWARI_REALTIME_VOICE` | `longanqian_v3.1` | 音色，进程默认；可按会话用 `session.hello.realtimeVoice` 覆盖，且必须属于所选模型 |
| `MAJIWARI_INSTRUCTIONS` | 见下文 | 发给实时模型的系统提示词，覆盖工具可用会话的那一份 |

`MAJIWARI_INSTRUCTIONS` 的默认值要求模型：跟随用户语言回答；把实际动作委派给 `delegate_goal` 而不是假装完成；受理时只说明目标已受理，并按工具回执说明是正在规划还是直接执行；用 `get_agent_task_status` 回答进度追问、用 `cancel_agent_task` 响应停止请求。覆盖它时会失去这些行为（包括跟随用户语言），自定义提示词需要自己重申；系统不会自动把语言规则注入自定义文本。

提示词归应用层所有（见 [0015](../decisions/0015-framework-application-layer.md)）：网关只判断本次会话的模型能不能用工具，不能用工具的会话始终用内置的纯语音提示词——那份提示词里不许出现工具或委派字样，`MAJIWARI_INSTRUCTIONS` 覆盖不到它。

### 语音管线

`VOICE_PIPELINE` 决定部署的**默认**语音上游实现。默认（未设置或 `auto`）优先评估分段部件：ASR、文本模型与 TTS 组成分段管线时选分段；分段部件不全时回退到实时模型（实时模型可用时走实时模型）。因此未配置 `LLM_*`/`OPENROUTER_*` 时 `auto` 仍可沿实时模型启动。显式 `realtime` 或 `segmented` 只指定默认管线，仍经装配器校验该路径成立；不成立时按默认管线打开会话返回 `provider_unavailable`，消息列出缺失的部件或能力。分段管线复用 `DASHSCOPE_API_KEY` 打开 ASR 与 TTS，对话、工具调用与后台规划共用同一套 `LLM_*`（缺失键回退 `OPENROUTER_*`）配置。客户端声明能力 `realtime.pipeline-select` 后可用 `session.hello.voicePipeline` 按会话覆盖默认管线，可选集合来自 `GET /api/health.voicePipelines`（只列实际装配成立的管线）；客户端选择优先于环境变量默认值，但所选管线不可用时报错、不回退。分段管线下 `session.hello.realtimeModel` 与 `session.hello.realtimeVoice` 不生效；客户端声明能力 `realtime.segmented-select` 后可用 `session.hello.asrModel`、`session.hello.ttsModel`、`session.hello.ttsVoice` 按会话覆盖分段管线的 ASR 模型、TTS 模型与音色，未覆盖时分别使用 `ASR_MODEL`、`TTS_MODEL`、`TTS_VOICE`。分段分支在打开上游连接前还会用输出装配校验语音、文字与字幕输出部件都能呈现回复。完整 wire 规则见 [../contract/README.md](../contract/README.md)。

| 键 | 默认值 | 含义 |
| --- | --- | --- |
| `VOICE_PIPELINE` | `auto` | 默认语音管线：未设置或 `auto` 能分段则选分段、否则回退实时；`realtime` 默认实时模型；`segmented` 默认 ASR → 文本模型 → TTS 分段管线。显式值经装配器校验，其他值拒绝启动；客户端可用 `session.hello.voicePipeline` 覆盖默认值 |
| `ASR_MODEL` | `qwen3-asr-flash-realtime` | 分段管线的流式 ASR 模型，进程默认；可按会话用 `session.hello.asrModel` 覆盖 |
| `ASR_ENDPOINT` | `wss://dashscope.aliyuncs.com/api-ws/v1/realtime` | 分段管线的 ASR WebSocket 地址 |
| `TTS_MODEL` | `qwen3-tts-flash-realtime` | 分段管线的流式 TTS 模型，进程默认；可按会话用 `session.hello.ttsModel` 覆盖 |
| `TTS_ENDPOINT` | `wss://dashscope.aliyuncs.com/api-ws/v1/realtime` | 分段管线的 TTS WebSocket 地址 |
| `TTS_VOICE` | `Cherry` | 分段管线的 TTS 音色，进程默认；可按会话用 `session.hello.ttsVoice` 覆盖 |
| `TTS_HTTP_MODELS` | 空 | 逗号分隔的**非实时** TTS 模型 id 清单：`session.hello.ttsModel`（或 `TTS_MODEL`）命中清单时改走 HTTP 适配器，清单外 id 保持实时 WebSocket 适配器；清单 id 并入 `GET /api/health.ttsModels` 建议列表。见 [0018](../decisions/0018-http-tts-adapter.md) |
| `TTS_HTTP_ENDPOINT` | `https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation` | 非实时 TTS 的 HTTP 合成端点 |

### 文本模型（后台规划）

目标受理后由后台文本模型产出依赖图。适配器只面向 OpenAI 兼容的 chat completions，三个键都不绑定厂商，也没有内置默认地址：

| 键 | 默认值 | 含义 |
| --- | --- | --- |
| `LLM_BASE_URL` | 空（回退 `OPENROUTER_BASE_URL`） | 端点根地址，例如 `https://openrouter.ai/api/v1`；适配器在其后追加 `/chat/completions`。示例不是默认值 |
| `LLM_MODEL` | 空（回退 `OPENROUTER_MODEL`） | 规划使用的模型 id |
| `LLM_API_KEY` | 空（回退 `OPENROUTER_API_KEY`） | 鉴权 key；空表示端点不需要鉴权，不发送 `Authorization` 头 |

`LLM_BASE_URL` 与 `LLM_MODEL` 同时非空才启用文本规划；缺一即视为未配置，所有目标直接退化为单步任务，网关仍能交办。每个键单独回退：只要设置了 `LLM_*` 就用它，缺失或为空时才读对应的 `OPENROUTER_*`。规划调用超时为 10 秒，超时、非 2xx、坏 JSON 或非法图同样退化为单步，用户不必重说。

### 网关

| 键 | 默认值 | 含义 |
| --- | --- | --- |
| `MAJIWARI_BIND` | `127.0.0.1:8787` | 监听地址。只监听回环地址时不需要鉴权也能保证本地访问 |
| `MAJIWARI_WEB_ROOT` | `web/dist` | 静态文件目录，相对启动目录解释 |
| `MAJIWARI_MAX_SESSIONS` | `16` | 并发会话上限。每个会话占用自己的上游连接（可多于一条） |
| `MAJIWARI_MAX_TASKS` | `4` | 每个会话排队中的 `delegate_task` 上限，超限时新任务立即返回错误 |
| `MAJIWARI_TASK_MAX_RUNNING` | `2` | 单会话同时执行的任务数，上限 8 |
| `MAJIWARI_TASK_PROGRESS_SECONDS` | `60` | 长任务的语音进展播报间隔（秒）；`0` 关闭播报，任务结果始终播报 |
| `MAJIWARI_AUTH_TOKEN` | 空，关闭 | 可选共享密钥，见下文「鉴权」 |
| `MAJIWARI_BACKEND` | `acp` | 默认 backend，取值 `acp`、`none`；只决定默认值，不限制客户端选择。未设置且没有可用 ACP agent 时回退为 `none` |

### ACP backend

| 键 | 默认值 | 含义 |
| --- | --- | --- |
| `MAJIWARI_ACP_AGENT` | `opencode` | 默认的 ACP agent profile 名；内置 `opencode` 和 `codebuddy`，未知值拒绝启动。客户端可在 `session.hello.agent` 按会话覆盖 |
| `MAJIWARI_ACP_COMMAND` | profile 的 command（`opencode`） | agent CLI。不可用时 `acp` 不进 backend 列表；`MAJIWARI_BACKEND=acp` 时网关拒绝启动 |
| `MAJIWARI_ACP_MODE` | profile 的 args（`opencode`: acp；`codebuddy`: --acp） | 传给 agent CLI 的子命令 |
| `MAJIWARI_ACP_CWD` | 网关启动目录 | agent 的默认工作目录，支持 `~` 前缀；必须是绝对路径且已存在，与 Majiwari 自身的启动目录无关 |
| `MAJIWARI_ACP_MODEL` | `GET /api/health` 的 `acpModelDefault`（内置 catalog 为 `opencode/deepseek-v4.1-flash-free`） | agent 使用的模型。优先级：`session.hello.acpModel` → `MAJIWARI_ACP_MODEL` → catalog 的 `acpModelDefault`；都不存在时才用 agent CLI 自己的默认值 |
| `MAJIWARI_TASK_SILENCE_MS` | `180000` | 运行中的任务允许多久没有任何后台事件；超时后任务标记为 `failed`、请求 agent 停止并播报原因。`0` 关闭该上限 |
| `MAJIWARI_MAX_BACKENDS` | `4` | 单会话按需创建的额外 ACP 后端上限；`submit_plan` 步骤的 `target` 只能选 `GET /api/backends` 公布的 agent id，未公布的 id 或超限目标降级到会话默认 agent，不会新建进程 |

`MAJIWARI_ACP_AGENT` 选中的 profile 提供 command、args、默认 model 与进度 `_meta` 键；`MAJIWARI_ACP_COMMAND`、`MAJIWARI_ACP_MODE`、`MAJIWARI_ACP_MODEL` 覆盖其中对应项。环境变量只定义默认 profile 与覆盖值：`GET /api/backends` 公布可选的 profile id 和 `agentDefault`，Web 客户端选择 `acp` backend 时可用下拉框按会话切换 agent，选中的 id 经 `session.hello.agent` 传回网关；未发送该字段的客户端沿用默认 profile。环境变量的覆盖值对所有 profile 生效。

`MAJIWARI_ACP_CWD` 只是默认值；客户端可以在 `session.hello.workspace` 里为每个会话选择其他目录。未选择模型的会话使用 catalog 公布的 `acpModelDefault`，不会再悄悄落到 agent CLI 自己的默认模型——那个默认值可能是限流的免费模型，任务会停在看不见尽头的 provider 重试里。若 agent 的默认模型更适合某个部署，用 `MAJIWARI_ACP_MODEL` 显式覆盖。

ACP 会话的生命周期、权限请求和目录校验见 [../measured/acp.md](../measured/acp.md)。

## 进程级与按会话

下表区分「进程启动时决定」和「握手时按会话决定」。只有客户端声明 `realtime.model-select` 时，模型、音色和 ACP 模型三个字段才生效；只有声明 `realtime.pipeline-select` 时，`voicePipeline` 才生效；只有声明 `realtime.segmented-select` 时，`asrModel`、`ttsModel`、`ttsVoice` 才生效。未声明或字段为空时继续使用进程默认。完整 wire 规则见 [../contract/README.md](../contract/README.md)。

| 项 | 进程级来源 | 按会话覆盖 |
| --- | --- | --- |
| 实时模型 | `MAJIWARI_REALTIME_MODEL` | `session.hello.realtimeModel` |
| 实时音色 | `MAJIWARI_REALTIME_VOICE` | `session.hello.realtimeVoice` |
| 语音管线（默认） | `VOICE_PIPELINE` | `session.hello.voicePipeline`（可选集合来自 `GET /api/health.voicePipelines`） |
| 分段 ASR 型号 | `ASR_MODEL` | `session.hello.asrModel`（建议值来自 `GET /api/health.asrModels`） |
| 分段 TTS 型号 | `TTS_MODEL` | `session.hello.ttsModel`（建议值来自 `GET /api/health.ttsModels`） |
| 分段 TTS 音色 | `TTS_VOICE` | `session.hello.ttsVoice`（建议值来自 `GET /api/health.ttsVoices`） |
| 分段 ASR 地址 | `ASR_ENDPOINT` | 无 |
| 分段 TTS 地址 | `TTS_ENDPOINT` | 无 |
| 非实时 TTS 分派清单 | `TTS_HTTP_MODELS` | 无（分派依据 `session.hello.ttsModel` 的取值） |
| 非实时 TTS 地址 | `TTS_HTTP_ENDPOINT` | 无 |
| ACP 模型 | `MAJIWARI_ACP_MODEL`，缺省时为 catalog 的 `acpModelDefault` | `session.hello.acpModel` |
| ACP agent | `MAJIWARI_ACP_AGENT` | `session.hello.agent` |
| ACP 工作目录 | `MAJIWARI_ACP_CWD` | `session.hello.workspace` |
| 每会话后端上限 | `MAJIWARI_MAX_BACKENDS` | 无（任务 `target` 不是北向字段） |
| API key | `DASHSCOPE_API_KEY` | 无 |
| 上游地址 | `MAJIWARI_REALTIME_ENDPOINT` | 无 |
| 文本规划 | `LLM_BASE_URL` / `LLM_MODEL` / `LLM_API_KEY`（逐键回退 `OPENROUTER_*`） | 无 |
| ACP 命令与参数 | `MAJIWARI_ACP_COMMAND` / `MAJIWARI_ACP_MODE` | 无 |
| 提示词与任务上限 | `MAJIWARI_INSTRUCTIONS` / `MAJIWARI_MAX_TASKS` / `MAJIWARI_TASK_MAX_RUNNING` | 无 |

不进入 wire 的项不会出现在 `GET /api/health`：那里只公布模型与音色的 id、可用管线 id、ACP 模型建议值与分段管线的模型/音色建议值及默认值，不含 key、地址、命令或参数。

## 启动校验

网关在配置非法时拒绝启动，而不是带病运行。启动日志与原因的对照：

| 启动日志 | 原因 |
| --- | --- |
| `DASHSCOPE_API_KEY is not set` | 进程环境和所有配置文件里都没有 key |
| `invalid MAJIWARI_BIND` | 不是 `host:port` |
| `MAJIWARI_MAX_SESSIONS must be a positive integer` | 同类的上限键不是正整数 |
| `MAJIWARI_MAX_BACKENDS must be a positive integer` | 每会话后端上限不是正整数 |
| `MAJIWARI_TASK_MAX_RUNNING must be at most 8` | 超过 8 |
| `MAJIWARI_WEB_ROOT does not exist` | 静态目录不存在 |
| `MAJIWARI_BACKEND must be acp or none` | 默认 backend 非法 |
| `VOICE_PIPELINE must be auto, realtime or segmented` | 语音管线取值非法 |
| `MAJIWARI_ACP_CWD must be an absolute path` 或 `does not exist` | ACP 默认目录非法 |
| `MAJIWARI_ACP_COMMAND was not found; install the agent CLI or set MAJIWARI_ACP_COMMAND to its full path` | 显式配置 `MAJIWARI_BACKEND=acp`，但 agent 命令不可用（未配置时回退 `none`，不拒绝启动） |

## 鉴权

`MAJIWARI_AUTH_TOKEN` 非空时开启准入鉴权，规则：

- `WS /api/realtime`、`GET /api/backends`、`GET /api/fs/*` 要求 `Authorization: Bearer <token>` 或 `?token=<token>`；`GET /api/health` 和静态文件不需要。
- `?token=` 不做百分号解码，token 只用 URL 安全字符（字母、数字、`-`、`_`、`.`、`~`）。
- 不匹配时网关在升级前返回 HTTP `401`，不创建会话。token 不进日志。
- token 只用于准入，不是多租户身份；agent 以网关进程的身份运行。需要强隔离时用独立进程或容器。

## 冒烟工具不读这里

`cmd/` 下的两个工具只读进程环境变量，不读 `config.env`。它们的专属键（`MAJIWARI_SMOKE_*`、`MAJIWARI_PROBE_*`）见 [../guides/getting-started.md](../guides/getting-started.md) 的无浏览器验证一节。
