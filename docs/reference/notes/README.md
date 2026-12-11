# 参考实现笔记

[../sources.md](../sources.md) 只登记「参考过什么功能」。这里放读到了什么：看了哪个文件、那段负责什么、对应本项目哪一处。

延伸阅读：

- 来源总表：[../sources.md](../sources.md)
- 目录指南：[../AGENTS.md](../AGENTS.md)

## 目录地图

| 笔记 | 来源 | 记了什么 |
| --- | --- | --- |
| [shinsekai.md](shinsekai.md) | Shinsekai | 能力分层、ASR/TTS 适配器分层、实时会话接线与打断语义的文件位置 |
| [livekit-agents.md](livekit-agents.md) | livekit/agents | STT → LLM → TTS 三段管线、打断与播放语义、委派与判定的文件位置 |
| [roomkit.md](roomkit.md) | roomkit | Supervisor 委派路由、按 worker 分开的工具面、实时会话重配、打断策略的文件位置 |

## 什么写在这里

- **读了哪个文件**：路径相对参考项目在 `reference/` 下的克隆目录；克隆在本地时可直接打开核对。
- **那段负责什么**：一句话说清这个文件在本项目里承担的角色，不复述它的全部实现。
- **对应本项目哪一处**：指向本仓库的决策或代码，让读者知道这条参考用在哪。

## 什么不放这里

| 内容 | 去哪 |
| --- | --- |
| 参考了哪个功能 | [../sources.md](../sources.md) |
| 本项目自己的架构 | [../../architecture/](../../architecture/) |
| 还没落地的打算 | [../../plan/](../../plan/) |
