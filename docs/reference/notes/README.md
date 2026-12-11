# 参考实现笔记

[../sources.md](../sources.md) 只登记「参考过什么功能」。这里放读到了什么：看了哪个文件、那段负责什么、对应本项目哪一处。

延伸阅读：

- 来源总表：[../sources.md](../sources.md)
- 目录指南：[../AGENTS.md](../AGENTS.md)

## [shinsekai.md](shinsekai.md)

来源 Shinsekai。记了：

1. 能力分层的文件位置
2. ASR/TTS 适配器分层的文件位置
3. 实时会话接线的文件位置
4. 打断语义的文件位置

## [livekit-agents.md](livekit-agents.md)

来源 livekit/agents。记了：

1. STT → LLM → TTS 三段管线的文件位置
2. 打断与播放语义的文件位置
3. 会话装配的文件位置
4. 委派与判定的文件位置

## [roomkit.md](roomkit.md)

来源 roomkit。记了：

1. Supervisor 委派路由的文件位置
2. 按 worker 分开的工具面的文件位置
3. 实时会话重配的文件位置
4. 打断策略的文件位置

## 什么写在这里

1. **读了哪个文件**：路径相对参考项目在 `reference/` 下的克隆目录；克隆在本地时可直接打开核对。
2. **那段负责什么**：一句话说清这个文件在本项目里承担的角色，不复述它的全部实现。
3. **对应本项目哪一处**：指向本仓库的决策或代码，让读者知道这条参考用在哪。

## 什么不放这里

1. 参考了哪个功能 → [../sources.md](../sources.md)
2. 本项目自己的架构 → [../../architecture/](../../architecture/)
3. 还没落地的打算 → [../../plan/](../../plan/)
