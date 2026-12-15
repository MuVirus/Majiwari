<div align="center">

[English](README.md) | **中文**

# Majiwari

MoonBit 原生的实时交互 agent 编排框架

**多种实时交互形态，一套 livesched 调度内核**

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

目标是文本、语音、图像、音视频与手语等交互形态共用一套实时调度内核 livesched：各形态在北向有各自的能力与事件，进入内核之前收敛成同一套语义事件。内核按主编排 agent 这个目标角色设计——接收目标、拆成任务、交给 ACP 子 agent 执行，并在对话继续的同时跟踪状态与进度。其中文本与语音已经可用，完整形态见[开发路线图](#开发路线图)。

---

## 功能特性

- **实时语音回路**：上行 PCM16 16 kHz 单声道、下行 24 kHz 单声道，一条
  WebSocket；服务端 VAD 与轮次检测；打断立即清空播放
- **可选语音管线**：默认在部件齐全时走 ASR → 文本模型 → TTS 的三段流式分段管线，
  否则回退直通实时模型；`VOICE_PIPELINE` 选择管线（`auto` 优先分段，
  `realtime` / `segmented` 强制对应路径）
- **后台代理任务**：说一句话，实时模型经 `delegate_task` 委派给 ACP
  backend；网关先口头确认、按节奏播报进展、完成后另起一轮播报结果；模型还能
  语音查询或取消任务
- **权限转发**：需要批准的后台操作变成客户端事件，`allow_once` /
  `allow_task` / `allow_session` / `deny` 四种决定加超时；批准行为进审计日志
- **可插拔后端**：`acp` 或纯语音 `none`——每个会话从 `GET /api/backends`
  选择，而不是只由配置决定；默认是 `acp`，没有可用 agent 时降级为 `none`
- **工作目录选择**：浏览文件系统，按会话为 ACP agent 指定工作目录
- **运行防护**：并发会话上限与会话内任务队列；启动自检，配置非法直接拒绝启动
  而不是带病运行；可选 bearer token 鉴权

---

## 快速开始

### 环境准备

- MoonBit `0.1.20261104` 或更新版本；`moon version` 能正常输出版本
- 一个 DashScope API key——用于实时音频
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

- `acp` 在你选的目录里运行真实 agent 进程；`none` 只要语音对话。默认是
  `acp`，没有可用 agent 时降级为 `none`。
- backend 与工作目录都是握手时的会话级选择；换任何一个都意味着重连。
- agent 的批准请求出现在权限面板，四种决定；超时未回答按拒绝处理。

细节见 [docs/guides/client-tasks.md](docs/guides/client-tasks.md) 与
[docs/measured/acp.md](docs/measured/acp.md)。

### 冒烟工具

两个命令各自验证一条上游链路，另有一个冒烟程序验证分段语音管线。它们只读进程环境变量（不读 `config.env`），先
注入 key 再运行：

```powershell
Set-Item Env:DASHSCOPE_API_KEY <你的key>
moon run cmd/dashscope-smoke --target native
```

| 命令 | 验证什么 |
| --- | --- |
| `cmd/dashscope-smoke` | TLS + 鉴权连接、`session.update`、文本轮次、打断、音频上/下行 |
| `cmd/dashscope-tools-probe` | 实时模型接受 `tools` 并完成一次函数调用往返 |
| `cmd/segmented-smoke` | LLM 流式对话、TTS、ASR 与完整的 ASR → LLM → TTS 分段往返 |

工具只打印事件类型和转写文本；音频按字节数统计，key 永远不打印。

---

## 开发路线图

| 状态 | 方向 | 条目 |
| --- | --- | --- |
| 🚧 | **核心引擎** | `livesched` 里的实时语音对话、任务委派、权限流；主编排 agent 是把目标拆成有依赖的任务、分派给 ACP 子 agent 的目标角色 |
| ⬜ | **图像输入** | 客户端把图片送进会话，模型能看见并回应 |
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
| [跑起来](docs/guides/getting-started.md) | 从克隆仓库到完成一次对话 |
| [网关契约](docs/contract/) | 客户端唯一可以依赖的承诺 |
| [架构](docs/architecture/) | 怎么搭的：分层、一个会话、调度、上游接入 |
| [实测事实](docs/measured/) | 真实连上去收到的东西 |
| [术语表](docs/reference/glossary.md) | 每个术语的人话定义 |
| [配置查阅表](docs/reference/configuration.md) | 每个 `MAJIWARI_*` 键与默认值 |
| [计划](docs/plan/) | 功能路线图与下一步 |

`moonx scripts/check-docs.mbtx` 校验链接、代码块语言、决策状态行与根 README
配对，pre-commit 和 CI 都会运行。
`moon run doccheck` 解析文档里每一张 Mermaid 图，图写坏了就报错。

> `docs/` 中文优先。根 README 是中英对照对：`README.md`（英文，权威版本）
> 与 `README_ZH.md`（中文）；两边在同一次改动里同步修改。

---

## 设计来源

见 [docs/reference/sources.md](docs/reference/sources.md)。

---

## 许可证

Apache-2.0，见 [LICENSE](LICENSE)。

Copyright © 2026 MuVirus.
