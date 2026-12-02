<div align="center">

[English](README.mbt.md) | **中文**

# Majiwari

MoonBit 原生的实时交互 agent 编排框架

**多种实时交互形态，一套编排内核**

</div>

## 目录

- [项目目标](#项目目标)
- [功能特性](#功能特性)
- [快速开始](#快速开始)
  - [环境准备](#环境准备)
  - [运行](#运行)
- [使用](#使用)
  - [浏览器客户端](#浏览器客户端)
  - [后端与权限](#后端与权限)
  - [冒烟工具](#冒烟工具)
- [开发路线图](#开发路线图)
- [文档](#文档)
- [设计来源](#设计来源)
- [许可证](#许可证)

---

## 项目目标

Majiwari 是用 MoonBit 写的 agent 编排框架，以单个网关进程交付。进程对外只有一条与 provider 无关的协议：客户端的媒体与文本归一为事件，按能力协商后交给可替换的实时 provider 与 agent backend；媒体从哪来、放到哪里，由客户端决定。

目标是语音、音视频与手语三种交互形态共用一套编排内核：三者在北向各有能力与事件，进入内核之前收敛成同一套语义事件。内核按主编排 agent 设计——接收目标、拆成任务、交给子 agent（LLM 或 ACP）执行，并在对话继续的同时跟踪状态与进度。其中只有语音已经可用，完整形态见[开发路线图](#开发路线图)。

---

## 功能特性

- **实时语音回路**：上行 PCM16 16 kHz 单声道、下行 24 kHz 单声道，一条
  WebSocket；VAD 与轮次检测在网关侧；打断立即清空播放
- **后台代理任务**：说一句话，实时模型经 `delegate_task` 委派给 LLM 或 ACP
  backend；网关先口头确认、按节奏播报进展、完成后另起一轮播报结果；模型还能
  语音查询或取消任务
- **权限转发**：需要批准的后台操作变成客户端事件，`allow_once` /
  `allow_task` / `allow_session` / `deny` 四种决定加超时；批准行为进审计日志
- **可插拔后端**：`llm`、`acp` 或纯语音 `none`——每个会话从 `GET /api/backends`
  选择，而不是只由配置决定
- **工作目录选择**：浏览文件系统，按会话为 ACP agent 指定工作目录
- **运行防护**：并发会话上限与会话内任务队列；启动自检，配置非法直接拒绝启动
  而不是带病运行；可选 bearer token 鉴权

---

## 快速开始

### 环境准备

- MoonBit `0.1.20261104` 或更新版本；`moon version` 能正常输出版本
- 一个 DashScope API key——实时音频和 LLM backend 共用
- 可选：ACP agent CLI（如 `opencode`）在 `PATH` 上；没有它 `acp` backend 不
  出现，其余不受影响

### 运行

从克隆开始：

```sh
git clone https://github.com/MuVirus/Majiwari.git
cd Majiwari
moon check --target native
moon test --target native

# Windows PowerShell 用 Copy-Item
cp .majiwari/config.example.env .majiwari/config.env   # 填入 DASHSCOPE_API_KEY
moon run cmd/main --target native
```

然后打开 <http://127.0.0.1:8787/>，点「开始」并授权麦克风。浏览器只在 `https`
或 `127.0.0.1` 上授予麦克风权限。

每个配置键的含义、默认值与拒绝启动的条件：
[docs/reference/configuration.md](docs/reference/configuration.md)。

---

## 使用

### 浏览器客户端

页面提供开始/停止、backend 下拉、ACP 工作目录浏览对话框、打断按钮和权限面板。
麦克风按 16 kHz 采集上行，下行 24 kHz 音频按顺序播放。`web/` 下的参考客户端不
是契约的一部分，它演示了 [docs/guides/](docs/guides/) 里的每一条客户端行为。

### 后端与权限

- `llm` 把任务委派给 OpenAI 兼容的对话模型；`acp` 在你选的目录里运行真实 agent
  进程；`none` 只要语音对话。
- backend 与工作目录都是握手时的会话级选择；换任何一个都意味着重连。
- agent 的批准请求出现在权限面板，四种决定；超时未回答按拒绝处理。

细节见 [docs/guides/client-tasks.md](docs/guides/client-tasks.md) 与
[docs/design/acp.md](docs/design/acp.md)。

### 冒烟工具

三个命令各自验证一条上游链路。它们只读进程环境变量（不读 `config.env`），先
注入 key 再运行：

```powershell
Set-Item Env:DASHSCOPE_API_KEY <你的key>
moon run cmd/dashscope-smoke --target native
```

| 命令 | 验证什么 |
| --- | --- |
| `cmd/dashscope-smoke` | TLS + 鉴权连接、`session.update`、文本轮次、打断、音频上/下行 |
| `cmd/dashscope-tools-probe` | 实时模型接受 `tools` 并完成一次函数调用往返 |
| `cmd/llm-smoke` | LLM backend 从 OpenAI 兼容端点流式回答 |

工具只打印事件类型和转写文本；音频按字节数统计，key 永远不打印。

---

## 开发路线图

| 状态 | 方向 | 条目 |
| --- | --- | --- |
| 🚧 | **核心引擎** | 实时语音对话、任务委派、权限流；主编排 agent 把目标拆成有依赖的任务，分派给 LLM 或 ACP 子 agent |
| ⬜ | **多模态输入** | 支持图片、文字、音频等模态进入会话 |
| ⬜ | **实时视频流** | 画面与声音共用一条会话，模型同时看和听 |
| ⬜ | **手语识别** | 在摄像头前打手语，转成带时间戳的文本，像说话一样进入对话 |
| ⬜ | **原生音频前处理（AEC/NS/AGC）** | 外放时也不啸叫、不误打断 |

✅ 已完成（功能完成，持续跟进）　🚧 开发中　⬜ 暂未开始

完整路线图：[docs/plan/roadmap.md](docs/plan/roadmap.md)。

---

## 文档

| 文档 | 说明 |
| --- | --- |
| [文档索引](docs/README.md) | 阅读路径与文档地图 |
| [术语表](docs/reference/glossary.md) | 每个术语的人话定义 |
| [网关契约](docs/contract/) | 客户端唯一可以依赖的承诺 |
| [跑起来](docs/guides/getting-started.md) | 从克隆仓库到完成一次对话 |
| [语音客户端](docs/guides/client-voice.md) | 握手、音频往返、打断 |
| [任务与权限](docs/guides/client-tasks.md) | `task.updated` 生命周期与权限流程 |
| [ACP 接入](docs/guides/opencode-acp.md) | 从安装 opencode 到跑通一次 agent 任务 |
| [配置查阅表](docs/reference/configuration.md) | 每个 `MAJIWARI_*` 键与默认值 |
| [设计](docs/design/) | 为什么这样建 |
| [ACP wire](docs/design/acp.md) | agent 进程、工作目录、权限请求 |
| [DashScope wire](docs/design/dashscope.md) | 已验证的上游行为 |
| [计划](docs/plan/) | 功能路线图与下一步 |

`moonx scripts/check-docs.mbtx` 校验链接、代码块语言、决策状态行与根 README
配对，pre-commit 和 CI 都会运行。

> `docs/` 中文优先。根 README 是中英对照对：`README.mbt.md`（英文，权威版本）
> 与 `README_ZH.md`（中文）；两边在同一次改动里同步修改。

---

## 设计来源

架构和协议设计参考
[`qwen-audio-agent`](https://github.com/QwenAudio/qwen-audio-agent)
（Apache-2.0）。Majiwari 是 clean-room 的 MoonBit 重实现，不包含其源码；派生
部分保留 `NOTICE` 与署名。

---

## 许可证

Apache-2.0，见 [LICENSE](LICENSE)。

Copyright © 2026 MuVirus.
