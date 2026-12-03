# 从克隆到第一次对话

把网关和浏览器客户端在本地跑起来，完成一次语音对话。每个步骤都写了「这步在做什么」和成功标志；卡住时直接查「常见坑」。

延伸阅读：

- 配置：[../reference/configuration.md](../reference/configuration.md)
- 术语：[../reference/glossary.md](../reference/glossary.md)

## 适用场景

- 第一次把 Majiwari 跑起来
- 改动后确认网关与上游链路仍然可用

## 前置条件

- MoonBit `0.1.20261104` 或更新版本。没有或版本过旧时，按 MoonBit 官方文档（docs.moonbitlang.com）安装后回来继续。
- 一个 DashScope API key：在阿里云百炼控制台（bailian.console.aliyun.com）创建，实时音频与 LLM backend 共用。key 是 `sk-` 开头的字符串，只填进配置文件，不提交、不贴进日志。
- 可选：`opencode` 在 `PATH` 上——agent 能力的入口，安装步骤见 [opencode-acp.md](opencode-acp.md)。没有它 backend 列表里没有 `acp`，其余功能不受影响。

## 完成标准

- 网关启动日志以 `[gateway] listening on 127.0.0.1:8787` 结尾
- 浏览器里点「开始」能完成一次语音对话，开口打断立即生效
- （可选）`cmd/dashscope-smoke` 以退出码 0 结束

## 步骤

### 1. 校验构建环境

这步确认 MoonBit 工具链可用、代码在当前环境下可编译、测试全绿。后面的步骤都依赖它，任何一步失败先解决再继续。

```sh
moon version
moon check --target native
moon test --target native
```

成功标志：`moon version` 打印的版本不低于 `0.1.20261104`；`moon check` 无报错；`moon test` 结尾没有失败计数（全部通过）。

### 2. 首次配置

这步把示例配置复制成真正的配置文件并填入 key。`.majiwari/config.env` 被 gitignore，不要提交。

Git Bash / macOS / Linux：

```sh
cp .majiwari/config.example.env .majiwari/config.env
```

Windows PowerShell：

```powershell
Copy-Item .majiwari\config.example.env .majiwari\config.env
```

然后编辑 `config.env`：必须改的只有一行 `DASHSCOPE_API_KEY=sk-...`，其余键都有可用默认值——示例里已带实时模型、监听地址（`127.0.0.1:8787`）和默认 backend（`llm`）。每个键的含义见 [../reference/configuration.md](../reference/configuration.md)。

### 3. 启动网关

这步启动唯一的主进程：读配置、启动自检、托管网页。在仓库根目录运行：

```sh
moon run cmd/main --target native
```

成功标志——启动日志依次出现（字段值以你的配置为准）：

```text
[gateway] config root=D:\File\Project\Agent\Majiwari\.majiwari
[gateway] config file=D:\File\Project\Agent\Majiwari\.majiwari\config.env
[gateway] model=qwen-audio-3.1-realtime-plus
[gateway] voice=longanqian_v3.1
[gateway] backend default=llm available=llm,acp,none
[gateway] web=web
[gateway] workspace default=D:\File\Project\Agent\Majiwari
[gateway] max sessions=16 max tasks/session=4 max running=2 progress announce=60s auth=off
[gateway] listening on 127.0.0.1:8787
```

- `available=` 里没有 `acp` 说明没装 agent CLI（见前置条件），不影响本篇。
- 配置非法时进程直接退出并打印具体原因，对照 [../reference/configuration.md](../reference/configuration.md) 的「启动校验」表修好后重跑。
- 这个窗口保持开着，Ctrl+C 就是停止网关。

### 4. 第一次语音对话

这步用参考客户端完成一次「说话 → 回复」。浏览器打开 <http://127.0.0.1:8787/>——必须是这个地址，浏览器只在 `https` 或 `127.0.0.1` 上授予麦克风权限。

页面控件一览：

- 「开始」：连接网关并请求麦克风。首次点击浏览器会弹授权询问，选「允许」。
- 状态栏：连接后显示 `已连接 · 已接收 X.Xs 音频 · 会话 ID`；有后台任务时追加进度。
- 转写区：`你` 与 `助手` 两列，边说边出字。
- 「打断」：立即清空当前播放；更自然的打断方式是直接开口说话，网关检测到后自动打断。
- backend 下拉、「浏览…」目录对话框、权限面板：本篇用不到，分别是 [client-tasks.md](client-tasks.md) 与 [opencode-acp.md](opencode-acp.md) 的入口。

点「开始」，状态栏出现 `已连接` 后说一句话，例如「你好，介绍一下你自己」。成功标志：转写区同时出现你的话和助手的回答，并且能听到回答音频（首次可能要点一次浏览器的自动播放授权）；回答中途开口说话，当前回复立即停止并清空。

结束后点「停止」断开会话；网关窗口无需其他操作。

### 5. 无浏览器验证（可选）

不想开浏览器时，`cmd/` 下三个冒烟工具各验一条上游链路。它们只读进程环境变量、不读 `config.env`，所以先注入 key 再运行：

```powershell
Set-Item Env:DASHSCOPE_API_KEY <你的key>
moon run cmd/dashscope-smoke --target native
```

| 命令 | 验证什么（专属环境变量） | 成功标志 |
| --- | --- | --- |
| `cmd/dashscope-smoke` | 连接、`session.update`、文本轮次、打断、音频上/下行（`MAJIWARI_SMOKE_PCM`、`MAJIWARI_SMOKE_TURN_DETECTION`） | 退出码 0 |
| `cmd/dashscope-tools-probe` | 实时模型接受 `tools` 并完成一次函数调用往返（`MAJIWARI_PROBE_*`） | 退出码 0 |
| `cmd/llm-smoke` | LLM backend 的流式回答（`MAJIWARI_LLM_QUESTION`） | 退出码 0 |

工具只打印事件类型和转写文本；音频按字节数统计，key 永远不打印。

## 常见坑

| 症状 | 原因 | 解决 |
| --- | --- | --- |
| 浏览器拿不到麦克风、提示连接不安全 | 访问地址不是 `127.0.0.1:8787`（比如用了局域网 IP） | 改回 `http://127.0.0.1:8787/`；远程访问需要 `https` 或反向代理 |
| 启动即退出：`DASHSCOPE_API_KEY is not set; refusing to start` | key 没填，或填在了网关找不到的目录 | 看启动日志第一行 `config root=` 指向哪里，把 `config.env` 放进那个目录，或用 `MAJIWARI_CONFIG_DIR` 指定 |
| 启动即退出：其他键的报错 | 配置值非法 | 对照 [../reference/configuration.md](../reference/configuration.md) 的「启动校验」逐条排查 |
| 浏览器报 `provider_auth_failed` | key 无效或账号没开通实时音频模型 | 到百炼控制台确认 key 有效、实时模型已开通 |
| backend 列表缺 `acp` | `MAJIWARI_ACP_COMMAND` 没找到 | 安装 agent CLI（见 [opencode-acp.md](opencode-acp.md)）或设为完整路径 |
| 网关起不来、提示绑定失败 | `8787` 被其他进程占用 | `config.env` 里改 `MAJIWARI_BIND` 的端口后重启 |
| 连上了但听不到回答 | 浏览器自动播放策略拦了首次播放，或系统音量问题 | 页面上允许自动播放，检查输出设备 |

## 下一步

- 让 agent 真正干活（写文件、执行命令、权限批准）：[opencode-acp.md](opencode-acp.md)
- 写自己的语音客户端：[client-voice.md](client-voice.md)
- 任务与权限的客户端实现：[client-tasks.md](client-tasks.md)
- 调整行为（模型、音色、上限、鉴权）：[../reference/configuration.md](../reference/configuration.md)
