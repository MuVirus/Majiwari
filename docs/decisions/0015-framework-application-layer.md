# 0015 — 框架与应用分层：工具面、回执与人设归应用层

- 状态：生效｜影响：../plan/roadmap.md、../plan/next-steps.md、../../AGENTS.md、../../ports/、../../app/、../../gateway/、../../cmd/
- 日期：2026-12-11
- 相关：[0014-segmented-asr-tts-voice.md](0014-segmented-asr-tts-voice.md)、[0006-model-interface-layers.md](0006-model-interface-layers.md)

## 背景

Majiwari 的会话、事件路由、任务调度与权限仲裁已经是框架，但产品面仍然写在框架里：工具名与工具描述写死在 `gateway/server.mbt`，受理回执的措辞写死在同一个文件，系统提示词写死在 `cmd/main/main.mbt`，播报措辞写死在 `livesched/`。换一个人设、换一套工具名、换一种播报语气，都要改框架代码；框架层与应用层没有分界线。

结论先讲：框架负责机制，应用负责面。机制指「一个目标怎么被规划、排队、执行、取消、播报」；面指「模型看到什么名字、什么描述、什么句子、什么语气」。机制应该与产品无关，产品面不应该藏进机制里。

## 决定

1. **方向：框架在下，应用在上。** 应用层依赖框架层，框架层不得依赖应用层。新增 `MuVirus/app` 模块（`MuVirus/app`），只依赖 `MuVirus/ports`；`gateway/`、`livesched/` 都不 import 它，依赖方向保持向下（见 [AGENTS.md](../../AGENTS.md) 的模块表）。
2. **接缝放在 `ports/`。** 新增 `ApplicationProfile` trait（`ports/profile.mbt`）：`tools()`、`tool_of()`、`name_of()`、`receipt()`、`instructions()`。理由：`ports/` 已经是「把外部世界接到框架上」的中立接口层，接缝放在这里，框架的任意一层都能拿到它而不必依赖应用实现；`cmd/` 负责构造实现并注入。
3. **工具面归应用层。** 应用层给出每个能力叫什么、描述是什么、要不要广告给模型（`ToolSpec`）。框架不再按工具名字符串分支，而是按 `TaskTool` 能力枚举路由：模型叫哪个名字都映射到同一个能力。
4. **参数 schema 仍归框架层。** 框架自己解析这些参数，schema 描述的是解析语义而不是产品话术；描述某个字段含义的话留在框架侧。工具 JSON 由框架把「应用层给的 name 与 description」和「框架的 schema」合成一个。
5. **注册条件由框架判定。** 没有 backend 就不注册任何能力；`submit_plan` 还要有能接整图的 planner 才注册。应用层只决定「是否广告」，能不能服务是框架的事实。
6. **回执文案归应用层。** 框架构造机器可读部分（`status`、`goal_id` / `task_id`、`tasks`），应用层给出模型读回用户的那句话（`ToolReceipt` → `receipt()`）。
7. **人设归应用层。** 网关知道本次会话的模型能不能用工具，应用层决定用什么提示词：网关调用 `instructions(supports_tools)` 拿到本次会话的提示词，再交给 provider 工厂。`MAJIWARI_INSTRUCTIONS` 变成应用层的提示词覆盖项，且只覆盖工具可用会话——无工具会话的提示词里不许出现工具或委派字样。
8. **北向 wire 不变。** 工具名与回执文案都在网关与模型之间，不进北向协议；能力协商、事件形状与 `docs/contract/` 的承诺全部不变，本次不升版本。

## 后果

- 新增 `MuVirus/app` 模块与 `ports/profile.mbt`；`cmd/` 装配 `StandardProfile` 并注入，`gateway` 不再 import `app`。
- `ProviderFactory` 的最后一个参数从「本次会话能否用工具」（`Bool`）改成「本次会话的提示词」（`String`）：判断留在网关，措辞留在应用层。
- `gateway.run_gateway` 与 `gateway.serve` 新增必填参数 `profile : &@ports.ApplicationProfile`；会话流程把它带进 `SessionFlow`，工具分发与回执都从它取。
- 网关的工具构造拆成两块：`tool_parameters(TaskTool)` 是框架的参数 schema，`tool_json(ToolSpec)` 把两半合成一个工具；`session_tools(profile, backend, planner)` 决定本次会话注册哪些工具。
- 错误信息里的工具名改用 `name_of()` 取，不再写死字符串；模型叫错名字时返回「unknown tool」。
- 已知缺口（后续已补上）：`livesched/` 的播报措辞已按同样的方式上移——`Announcement.kind` 改为类型化的 `@ports.AnnouncementKind`，结果/进展/计划就绪/任务与目标状态/取消等措辞钩子加进 `ApplicationProfile` 并由 `app/StandardProfile` 实现；类型化公告即 [modalities.md](../plan/modalities.md) 的 `OutputContent` 公告类内容，措辞留在应用层，呈现形态由输出装配器决定。残余的机器侧字段构造与注入消息头未动，见 [../architecture/scheduling.md](../architecture/scheduling.md)。
- 已知缺口：应用层目前只有一个实现（标准应用）。接入第二个应用（换人设、换工具面）之前，本 ADR 的接缝没有被第二个实现验证过。

## 落地顺序

本次落地：端口 → 应用层实现 → 网关按能力路由 → 注入装配 → 等价行为测试（工具注册集合、重命名后仍能路由、回执变体、人设选择）。

下一步：livesched 播报措辞上移已完成（见上），顺序与判据同 [0014](0014-segmented-asr-tts-voice.md) 的落地顺序写法。
