# 从安装 opencode 到跑通一次 agent 任务

装好 ACP agent CLI，让「说一句话 → agent 真的写文件 → 权限批准 → 结果播报」整条链路跑起来。

延伸阅读：

- wire 行为：[../measured/acp.md](../measured/acp.md)
- 配置：[../reference/configuration.md](../reference/configuration.md)
- 客户端：[client-tasks.md](client-tasks.md)

## 适用场景

- 第一次接入 agent backend（`acp`）
- 端到端验证权限批准、工作目录选择与任务取消

## 前置条件

- 完成 [getting-started.md](getting-started.md)：网关能启动、浏览器能完成语音对话
- Node.js 与 npm（安装 opencode 用）
- opencode 要有自己的可用模型：Majiwari 不管 agent 的模型账号，按 opencode 官方文档（opencode.ai/docs）完成它自身的配置

## 完成标准

- `opencode --version` 正常输出
- 网关启动日志的 `available=` 里出现 `acp`
- 浏览器选 `acp` 后端并选定工作目录后，说一句话能让 agent 在该目录里创建文件，全程有权限弹窗与结果播报

## 步骤

### 1. 安装 opencode

这步把 ACP agent CLI 装进 `PATH`。npm 方式（Windows / macOS / Linux 通用）：

```sh
npm install -g @opencode/cli
opencode --version
```

成功标志：打印出版本号（建议不低于 `2.2.5`，这是本项目验证过的版本）。

Windows 说明：npm 会生成 `%APPDATA%\npm\opencode.cmd` 垫片，网关能识别并经 `cmd /c` 启动，不需要手工处理（细节见 [../measured/acp.md](../measured/acp.md) 的「命令解析」）。不想装进 `PATH` 时，也可以把 `MAJIWARI_ACP_COMMAND` 直接指到可执行文件，例如 `%APPDATA%\npm\node_modules\@opencode\cli\bin\opencode.exe`。其他安装方式（curl / brew）见 opencode 官方文档。

### 2. 配置 opencode 自己的模型

opencode 是独立产品，用自己的模型账号。按其官方文档登录并确认至少一个模型可用；Majiwari 只负责把它当 agent 调度，不管理它的模型与配额。

### 3. 配置 Majiwari 的 ACP 键

这步告诉网关 agent 的默认工作目录和用哪个模型。编辑 `.majiwari/config.env`：

```ini
# agent 默认工作目录：绝对路径、必须已存在；与 Majiwari 自身的启动目录无关
MAJIWARI_ACP_CWD=D:\work\playground
# 显式指定 agent 使用的模型（换成第 2 步确认可用的模型）
MAJIWARI_ACP_MODEL=<model-id>
```

先手动建好 `MAJIWARI_ACP_CWD` 指向的目录——网关不会创建它。显式设置模型很重要：agent 自身的默认模型可能是限流的免费模型，任务会停在看不到尽头的 provider 重试里。

改完重启网关。成功标志——启动日志里出现：

```text
[gateway] backend default=acp available=acp,none
[gateway] workspace default=D:\work\playground
```

`available=` 出现 `acp` 即接入成功；只有 `none` 说明命令没找到，默认后端已回退为纯语音，见常见坑第 1 条。

### 4. 在客户端选后端与工作目录

刷新浏览器页面（`http://127.0.0.1:8787/`）：

1. backend 下拉选 `ACP`。
2. 点「浏览…」：对话框列出盘符（Windows）作为起点，逐级点进目录，「上一级」返回，选中后点「选择」。
3. 成功标志：页面日志区出现 `workspace selected: D:\work\playground`，路径输入框显示所选目录。
4. 点「开始」。状态栏出现 `已连接`；后端与目录在本会话内固定，换任何一个都要重连。

### 5. 委派一个任务

对话里说（语音或文本输入均可）：

```text
帮我在当前目录创建 hello.txt，内容写：你好，Majiwari
```

预期时间线：

1. **受理确认**（约 1–2 秒）：助手先口头回一句「好的，我来处理」这类话，界面出现「处理中 X.Xs」的代理面板。
2. **权限请求**：agent 要写文件时权限面板弹出，显示 `operation`（如 `edit`）与具体描述。四种决定：`allow_once` 只批这次；`allow_task` 本任务内不再问；`allow_session` 本会话内不再问；`deny` 拒绝。默认 60 秒不回答按 `deny` 处理（以事件里的 `timeoutMs` 为准）。
3. **执行**：代理面板的步骤行实时显示 agent 正在做什么；每 60 秒（部署配置）有一句口播进展。
4. **结果播报**：任务完成后**另起一轮**语音念出实际结果。转写区新增的那行助手发言才是最终答案；受理那句只是确认。

验证文件真的写了：到你选的工作目录确认 `hello.txt` 存在且内容正确。

### 6. 取消与查询

- 对模型说「把刚才的任务取消了」：任务进入 `cancelled`，代理面板显示已取消，不会有迟到的播报。点「打断」按钮取消不了任务——它只作用于语音。
- 对模型说「刚才的任务怎么样了」：模型查询后口头回答真实状态，而不是猜。

### 7. 换一个目录干活

工作目录是会话级的：点「停止」，重新选目录，再点「开始」。另外每个任务相互独立、不跨任务记忆——上一个任务读过的文件、做过的决定不会自动带进下一个任务，指令里把上下文说全。

## 常见坑

| 症状 | 原因 | 解决 |
| --- | --- | --- |
| backend 列表没有 `acp` | 网关没找到 agent 命令 | 先 `opencode --version` 确认装好；仍不行就把 `MAJIWARI_ACP_COMMAND` 设为完整路径（Windows 支持直接指 `.exe` 或 npm 的 `.cmd` 垫片） |
| 任务长期 `running` 无进展、无结果 | agent 模型被限流，停在 provider 重试里；超过静默上限后任务会转为 `failed` 并播报原因 | 会话默认已使用 `acpModelDefault`；要换模型用 `MAJIWARI_ACP_MODEL` 或网页里的模型选择（见 [../reference/configuration.md](../reference/configuration.md)） |
| 权限弹窗消失、任务失败 | 60 秒超时未回答，按 `deny` 处理 | 弹窗出现时尽快决定；重复操作选 `allow_task` 减少弹窗 |
| agent 写错了目录 | 工作目录是会话级的，`MAJIWARI_ACP_CWD` 只是默认值 | 委派前确认「浏览…」选中的路径；换目录要重连 |
| 每个任务都「失忆」 | agent 不跨任务记忆（每个任务一个 ACP session） | 指令写全上下文；连续多步并成一个任务说 |
| 设 `MAJIWARI_ACP_MODE` 含空格后启动失败 | `.cmd` 垫片经 cmd 二次解析，参数不可靠 | 保持默认值 `acp` 不动 |

## 下一步

- 自己的客户端接入任务与权限：[client-tasks.md](client-tasks.md)
- ACP 的消息序列、事件映射、权限翻译与已知限制：[../measured/acp.md](../measured/acp.md)
