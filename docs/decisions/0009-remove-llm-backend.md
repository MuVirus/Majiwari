# 0009 — 移除 LLM backend，实验期版本策略

- 状态：生效｜影响：../../AGENTS.md、../../backend/、../../cmd/main/、../../protocol/、../AGENTS.md、../contract/、../architecture/upstream.md、../reference/configuration.md、../plan/roadmap.md、../README.md、../../README.md
- 日期：2026-12-03
- 取代：[0006-model-interface-layers.md](0006-model-interface-layers.md) 中关于 `Llm` 接口、新建 `llm/` 模块与 `backend/llm.mbt` harness 的部分；0006 的其余内容不变

## 背景

项目仍在实验期。真正干活的执行侧由 ACP agent 承担：工具循环、权限请求、工作目录都是真实能力。`backend/llm.mbt` 最初只是证明 `BackendPort` 形状可用的最小基线——文本进、流式文本出、可取消，没有工具也没有权限流，靠假 HTTP server 做离线测试。它没有独立产品价值，却让后端目录、配置键、契约枚举、文档和测试都要为一条用不上的路径付维护成本。既然项目暂时不会自建 agent 框架，这个基线不再值得保留；将来真有自有 agent 框架时再以新的形态加回。

## 决定

1. 删除 `llm` backend：`backend/llm.mbt`、`backend/llm_test.mbt`、`cmd/llm-smoke/`、`docs/design/llm.md`，以及 `MAJIWARI_LLM_*` 配置键。`MAJIWARI_BACKEND` 只接受 `acp` 与 `none`。
2. 默认 backend 改为 `acp`；没有可用 ACP agent（命令探测失败）且客户端未显式指定时回退到 `none`。显式配置 `MAJIWARI_BACKEND=acp` 而命令不可用时仍拒绝启动，保留原有的可用性门控。
3. 北向协议版本定为 `0.6.7`。未提交的 `0.6.6`（agent select）一并折进本次发布，不再单独升版本；不升 major。`realtime.agent-select` 能力与 `session.hello.agent` 字段保留。
4. 0.x 阶段版本策略改为：patch = 内部修复，不产生 wire 变化；minor = 任何客户端可见变化，包括破坏性移除（迁移路径写在 `docs/contract/`）；major 只在宣布稳定 1.0 时升。

## 影响

- `llm` 从 `GET /api/backends` 的枚举中消失。旧客户端若硬编码 `session.hello.backend = "llm"`，会收到 `backend_unavailable`，必须按能力协商后从 `/api/backends` 重新取 id，或改用 `acp` / `none`。迁移说明见 [../contract/README.md](../contract/README.md)。
- 默认后端从 `llm` 变成 `acp`；没有 agent CLI 的部署默认退化为纯语音 `none`，而不是拒绝启动。旧客户端不传 `backend` 时，`session.ready.backend` 会回传解析后的值，客户端必须以回传值为准。
- 版本从 `0.6.6` 直接到 `0.6.7`：兼容判定只看主版本 `0`，旧客户端仍能握手；但按能力分支的客户端不会因版本变化而崩溃。

## 后果

- 执行侧只剩一条真实路径（ACP）和一个显式降级（`none`），配置、契约、文档与测试的表面同步缩小。
- 本决策只取代 0006 中依赖 `backend/llm.mbt` 存在的那部分规划；`Voice` 等其余能力接口的思考继续有效。
- 若未来引入自有 agent 框架，作为新 backend 重新设计并重新走协议变更流程，不恢复旧 `llm` id。
