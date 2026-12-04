# 0011 — 按会话选择实时模型、音色与 ACP 模型

- 状态：生效｜影响：../../protocol/、../../gateway/、../../cmd/main/、../../client/、../../web/、../contract/、../reference/configuration.md
- 日期：2026-12-04
- 相关：[0006-model-interface-layers.md](0006-model-interface-layers.md)、[0007-acp-client-fork.md](0007-acp-client-fork.md)、[0010-portable-client-core.md](0010-portable-client-core.md)

## 背景

上游实时模型一开始固定在进程配置里（`MAJIWARI_REALTIME_MODEL` / `MAJIWARI_REALTIME_VOICE`）。Web 前台设置里的「提供商 / 模型 / 音色」三行一直是占位符。不同模型支持不同音色和轮次检测，用户需要在同一次部署里切换模型，但不能因此重启网关。

ACP 侧已经有 `model_override`：`acp_config_for` 和 `AcpBackend::config` 都能接收它，并通过 `session/set_config_option(config_id="model")` 生效。缺的只是把它连到握手字段上。

## 决定

1. `session.hello` 增加三个可选字段：`realtimeModel`、`realtimeVoice`、`acpModel`。缺失或空串都表示进程默认；编解码时归一化为未提供。
2. 新增能力 `realtime.model-select`，加入 `all_capabilities()`。只有客户端声明该能力时网关才读取这三个字段；未声明的旧客户端行为完全不变。协议版本从 `0.6.7` 升到 `0.7.0`，只升 minor。
3. 实时模型和音色是会话级的：网关用已验证的 DashScope profile 表校验 id 与音色，未知值走既有 `invalid_event` 错误路径，不创建会话。`cmd/` 把覆盖值合成一份会话级 `ProviderConfig` 再打开上游连接。
4. ACP 模型是透传的覆盖值：本项目没有可枚举、可校验的 ACP 模型目录，`acpModels` 只作输入建议，不校验任意字符串。
5. 提供商、API key、上游地址、ACP 命令/参数/工作目录、任务上限和提示词保持进程级。当前只有 DashScope 适配器，不引入假的提供商选择器；key 永远不上 wire。
6. `backend/` 与 `acp/` 的公开形状不变：`BackendPort` 和 `AcpBackend::new` 都没有新增参数。新增的是网关侧工厂的会话参数。

## 后果

- `ProviderFactory` 多收模型与音色两个参数，`BackendFactory` 多收 ACP 模型一个参数；工厂的实现方由 `cmd/` 负责，网关仍不认识任何 provider。
- `GET /api/health` 新增 `realtimeModels`（`{id, voices}[]`）和 `acpModels`（`string[]`）。枚举只含 id，不含 key、地址、命令或参数。
- Web 前台的提供商行是只读文本，模型和音色是下拉框；切换模型时音色自动重置为该模型列出的值。后台新增 ACP 模型输入框，建议值来自 `acpModels`。
- 旧客户端无需改动：不发送新字段、不声明新能力即可沿用原来的握手与默认值。
- 未做：视频、第二个实时适配器、ACP 模型目录的实时拉取。
