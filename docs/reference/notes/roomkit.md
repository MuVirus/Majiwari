# roomkit — 读了哪些文件

来源：[roomkit](https://github.com/roomkit-live/roomkit)（MIT，多通道会话编排框架）。本地浅克隆在 `reference/roomkit/`，下表的路径相对该目录。

延伸阅读：

- 来源总表：[../sources.md](../sources.md)
- 工具面归应用层的决策：[../../decisions/0015-framework-application-layer.md](../../decisions/0015-framework-application-layer.md)
- 编排目标与现状：[../../plan/orchestrator.md](../../plan/orchestrator.md)

| 文件 | 这段负责什么 | 为什么看它 |
| --- | --- | --- |
| `src/roomkit/orchestration/strategies/supervisor/core.py` | Supervisor 策略：主管 agent 与一组 worker 的接线，委派路由 | 主管与 worker 分开、worker 跑在隔离的子会话里，形状与本项目的编排目标一致 |
| `src/roomkit/orchestration/strategies/supervisor/_inject_per_worker.py` | 给每个 worker 注入一个 `delegate_to_<id>` 工具，是否委派由模型自己决定 | 同一问题的另一种解法：本项目按能力路由，roomkit 按 worker 名义各给一个工具 |
| `src/roomkit/orchestration/_realtime_pipeline.py` | 实时通道上的会话配置：当前 agent 就是会话的配置——提示词、音色、工具，handoff 时把这一组换掉 | 换 agent 换的是配置不是连接：音频流与其它房间都不动，正好对上本项目「工具面归应用层」的边界 |
| `src/roomkit/voice/interruption.py` | 打断策略：立即 / 确认 / 语义 / 关闭，以及 backchannel 判定 | 打断不是开或关两档，确认与语义两种策略各带一套判定 |

## 三处细节值得抄

- 打断分四档：检测到人声就打断（IMMEDIATE）、等持续说话确认（CONFIRMED）、按语义判断「嗯嗯」是不是插话（SEMANTIC）、或关掉（DISABLED）。
- backchannel 与打断分开：一句「嗯嗯」可能只是附和，不该打断播报，所以判定器单独存在。
- 换 agent 不重连：handoff 之后重配的是会话配置（系统提示词、音色、工具，含 handoff 工具本身），通道和其它房间原样不动。
