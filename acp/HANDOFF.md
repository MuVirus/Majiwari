# ACP 当前交接事实

本文件是 2026-08-13 共享工作树的交接快照。权威依据是当前源码、本地编排 SSOT 和本文件列出的命令结果；历史台账数字保留为历史证据，不覆盖当前快照。

## 最新核验快照（2026-08-23，a5da74d；v2 Draft baseline 全栈完成）

- v1：0.1.3 已发布（用户）；error forwarding 行为变更已入（用户提交 + af89a6c 文档）。
- 工具链：moon 0.1.20260819；新语法 mandate（search~/errdefer，基准 9a30a15）已入 11-v2-progress 裁定 0；root 曾因管道吞退出码漏检 fmt（cb2abc8），e807c9b 已补并恢复纪律（后续 gate 检查显式验 exit code）。
- v2（experimental）全栈完成，提交链 662253f→a5da74d（13 个），root 逐个亲验提交：pinned v2 schema/meta + 16-entry manifest drift gate；protocol core（patch/open-union/严格解码）；全部模型 codec（initialize/auth/mcp/session/config/content/tool/diff/terminal/permission/session_update 16 臂/elicitation DSL）；v2-only 端点状态机；session fold（lifecycle/upsert/preserve/replay）；batch codec + runner 帧展开（v1/shared-engine 零改动）；agent/client 适配栈 + typed broker + stdio/process runner；真实进程 e2e 4 例（活回合/fold、死亡 settle、late cancel、batch 帧端到端）。进度细节见 docs/implementation-plan/11-v2-progress.md（本地 SSOT）。
- root 亲验 gates（a5da74d）：check 0 errors/0 warnings；全仓 `644/644`；experimental `234/234`；tests/interop/v2 `4/4`；info/fmt（exit 0）/diff 通过。
- 诚实缺口（见 08 快照）：transcript replay 仅 fold 级；fixtures in-test；cross-SDK interop 归下游；v1 最终人工 review/版本决定开放（用户）。
- 下方历史快照保留为证据。

## 历史快照（2026-08-18，662253f；已被取代）

- v1 闭环：用户自行提交 4 个 commit（bb641a7/487d026/116b552/3798fe0）并发布 0.1.3（async 升 0.20.5）；用户指示继续开发 v2——v2 开工授权成立（用户为 gate owner；其 AGENTS.md 编辑移除了旧 v1-gate 条目）。用户未提交的 CHANGELOG.md 编辑归用户，root 不动。
- v2 Phase 0+1 已完成并由 root 亲验提交（`662253f feat(experimental): pin v2 baseline and manifest`）：pinned v2 schema/meta 入库 `spec/schema/v2/`（blob de043e9f/ad2cfd9 与 SHA-256 9480f7…/ad94c0… root 亲算一致）；meta.unstable.json 仅验证记录（blob 47d7973、SHA-256 2c2743…）不入库（exclusion reference）；LOCK v2 行补全；`experimental/manifest.mbt` 16-entry 精确方法集（10 C→A request、1 C→A notification、2 A→C request、2 A→C notification、1 bidirectional $/cancel_request），drift test 从 pinned 字节推导并断言 v1-only/unstable 名缺席。root 亲验：check 0/0、experimental `5/5`、全仓 `409/409`、info/fmt/diff 通过。
- v2 计划（Phase 2–10）：experimental protocol core（tri-state/open-union 基座）→ 模型+codec 大盘 → 端点状态机（pin 2 拒 1）→ 纯 reducer/lifecycle fold → batch codec（不动 v1 行为）→ engine 复用+适配器 → fixtures/回放 → v2 e2e → docs。关键裁定：ProtocolNullable 等解码 helper 按计划 08 严格读法在 experimental 内独立重建；batch codec 放 experimental-local（组合现有 object codec，零 v1 面风险）；artifact 来源以 LOCK pin 为准。
- 下方历史快照保留为证据。

## 历史快照（2026-08-17，28de4be；已被取代）

- 增补（28de4be）：用户复核两项疑点均坐实并已对齐——(1) C12 并发 prompt：规范未规定同 session 并发 turn，SDK"每个 prompt 独立 request、串行化归 service"为既定解释（C09/C13 边界一致），matrix C12 否定验收单元已补注 service-owned 说明；(2) facade 张力：`d8e155c` 起整个 owner 状态机（`RuntimeOwner` + admit/execute/spawn/cancel/close/complete/plan_effects 及中间类型）被导出到 top.mbt，字面违反 AGENTS.md；已收敛 @connection 导出为 runner 入口 + port/channel + port 签名所需类型（状态机本体移除，无消费者受影响，398/398 保持），AGENTS.md 措辞精确化为 deliberate seam 清单（runner/ports/channels/initial-state 构造器/fold 可导出；transitions/loop state/broker codec 不导出）。
- 其余同前快照（669ab42）：四向清除、敏感审计、范围决定、gates（全仓 398/398、check 0/0）不变。
- v1 状态：SDK 全部完成；剩余仅最终人工 release review 与版本/发布决定（用户）。

## 历史快照（2026-08-17，669ab42；已被取代）

- 增补（669ab42）：按用户指示清除全部四向 interop 表述——跟踪文件（README/guide）零残留（git grep 验证）；本地计划文档仅存决定记录（"已于 2026-08-17 范围决定移除"）与 TS/Rust 参考 pin 标注；guide 11 过时数字（394→398、2→3 interop tests）、已解决策略条目与已修复的 facade 缺口条目一并更正。用户确认：4 个"缺口"（C05/G01/G06/G07）引用的是同步前旧状态，当前 matrix 全部 SDK 范围 Proven，无缺口残留。
- 其余同前快照（86cc9fa）：提交链、gates（全仓 398/398、check 0/0）、范围决定、敏感审计结论均不变。
- v1 状态：SDK 全部完成；剩余仅最终人工 release review 与版本/发布决定（用户）。

## 历史快照（2026-08-17，86cc9fa；已被取代）

- worker 模式：实现/探索由 root 派发的 subagent workers 执行；root 亲自重跑全部 gate 并审查 diff；subagent 不提交。敏感审计（2026-08-17 用户要求）："Zed" 等个人需求表述从未进入任何提交或跟踪文件（词边界 0 命中）；无密钥/个人路径泄漏；spec/LOCK.md 历史 /private/tmp staging 残留已清除（86cc9fa）。
- 用户范围决定（2026-08-17，已中性落入全部文档）：TS/Rust 四向 interop 不是 v1 gate——SDK 证据集 = pinned schema drift gate + MoonBit↔MoonBit 真实进程 stdio e2e，真实客户端集成验证属下游消费方；malformed frame 规范未规定，SDK 选定 trace + fail-close；active-session registry 归 application store；coverage whole-module 已可用（canonical 711 未覆盖行/39 文件，uncovered.log）；C05/G01/G06 按 SDK 范围 + service 边界验收；协议权威 = 官方 ACP v1 规范（agentclientprotocol.com）。
- 提交链（root 亲验后各自提交）：`d744b5a`…`81a7047`（见前快照）→ `c9eea23` benign wire-cancel 容忍（reducer `TraceCancelIgnored` unknown_request/already_settled/already_cancelled，live cancel 语义不变，local 事件与真实不变量仍 fail-fast，interop e2e late-cancel 续服）→ `86cc9fa` 范围决定落档（AGENTS.md gate 表述、CHANGELOG、spec/LOCK 清理；04/05/07/09/10/README 计划文档同步为本地 SSOT 更新）。
- root 亲验 gates（86cc9fa）：check 0 errors/0 warnings；全仓 `398/398`；connection `93/93`；tests/interop `3/3`；info/fmt/diff 通过。
- v1 状态：SDK 全部实现与验收完成（matrix 全行 SDK 范围 Proven、drift gate、真实进程 interop、coverage、docs/changelog 同步）。剩余仅两项，均需用户：最终人工 release review；版本/发布决定（moon.mod 0.1.0，未发布）。v2 仍以 v1 发布为前置。
- 下方历史快照保留为证据。

## 历史快照（2026-08-17，81a7047；已被取代）

- worker 模式：实现/探索由 root 派发的 subagent workers 执行；root 亲自重跑全部 gate 并审查 diff；subagent 不提交。
- 提交链（root 亲验后各自提交）：`d744b5a`/`96274fb` typed cancel/close → `badbd03` agent 桥接 → `1dd9859` outbound 通道 → `6be7dbb` typed broker → `77e5a41` client 桥接 → `543dcc4` 同步通知 → `24c6e59` 真实 stdio/process → `96610c2` C 区 → `c03a079` D 区 → `c3fe204` E 区 fold → `e7b96e2` A/B/F/G 缺口 → `7f6e4c4` pinned schema 入库 + drift gate → `1ed4b36` MoonBit↔MoonBit stdio interop e2e → `3a697e5` docs 同步 → `11ca6c0` facade 导出修复 → `81a7047` CHANGELOG。
- root 亲验 gates（81a7047）：check 0 errors/0 warnings；全仓 `395/395`；info/fmt/diff 通过；coverage 86.2%（per-package，whole-module 有工具链 quirk 记录于 uncovered.log 头部）。
- 完成状态：04 matrix 全部行 SDK 范围 Proven（C05/G01/G05/G06/G07 的 service-owned/interop 维度注明）；pinned schema/meta 已入库并 SHA-256 亲验；manifest drift、facade/Posoco 边界、stdout 纯度均有可运行测试；MoonBit↔MoonBit 真实子进程 stdio 全栈 interop（含流式 update fold 组合、permission round-trip、mid-prompt death 类型化 settle）；docs/guide/README/CHANGELOG 同步。
- v1 release gate 剩余阻塞（均需用户决定，root 已停在此处）：TS/Rust 四向 interop 与 CI reproducibility；whole-module coverage 工具链 quirk 是否接受 per-package 证据；G07 trace session/gate 维度是否扩展 RuntimeTraceEvent（公开 API 变更）；malformed-frame continue-vs-close 策略确认（当前实现为 close-on-malformed 并有 trace）；active-session registry ownership；C05/G01/G06 service-owned 执行维度的验收口径；最终人工 release review 与版本发布决定（moon.mod 0.1.0 未发布）。
- 下方历史快照保留为证据。

## 历史快照（2026-08-16，e7b96e2；已被取代）
- 提交序列（root 亲验后各自提交）：`d744b5a`/`96274fb` typed cancel/close → `badbd03` agent 桥接 → `1dd9859` outbound 通道 → `6be7dbb` typed broker → `77e5a41` client 桥接 → `543dcc4` 同步通知 → `24c6e59` 真实 stdio/process → `96610c2` C 区 → `c03a079` D 区 → `c3fe204` E 区（`SessionUpdateFold` 纯 consumer fold，E01–E11）→ `e7b96e2` A07/A08/B01/B02/B06/B09/F/G 全部缺口（18 个测试；terminalId 非空双向校验；G04 auth bypass 负例、G05 cancel→cancelled permission ordering、G07 trace 结构性 stdout 纯度）。
- root 亲验 gates（e7b96e2）：check 0 errors/0 warnings；全仓 `390/390`；info/fmt/diff 通过。
- matrix 状态：A01–A08、B01–B09、C01–C13、D01–D11、E01–E11、F01–F12、G01–G07 全部在 SDK 范围证明；service-owned 边界（G01 root 组装、G05 engine cancel 接线、G06 截断本体、F11/D06–D09 注册表）已内联注释。
- 下一步（阶段 8 SDK 范围）：pinned schema/meta 字节入库 + manifest drift test；MoonBit↔MoonBit 全栈 stdio interop；coverage；docs/matrix 状态同步。TS/Rust 四向 interop 与 CI reproducibility 留 deferred-needs-user。
- 下方历史快照保留为证据。

## 历史快照（2026-08-16，c03a079；已被取代）
- 提交序列（root 亲验后各自提交）：`d744b5a`/`96274fb` typed cancel/close → `badbd03` agent 桥接 → `1dd9859` outbound 通道 → `6be7dbb` typed broker → `77e5a41` client 桥接 → `543dcc4` 同步通知 → `24c6e59` 真实 stdio/process → `96610c2` C 区 Agent method 语义（12 个 matrix 测试 + sessionId/currentModeId 双向不变量）→ `c03a079` D 区 Client host method 语义（10 个 matrix 测试；`ElicitationCreateResult` 补齐 pinned schema 的 accept-only `content` 字段并类型化拒绝 decline/cancel 携带 content；elicitation/complete 方向确认为 AgentToClient Notification，unknown id side-effect-free trace）。
- root 亲验 gates（c03a079）：check 0 errors/0 warnings；client `50/50`；protocol `46/46`；agent `55/55`；全仓 `359/359`；info/fmt/diff 通过。
- matrix 状态：C 区、D 区 SDK 范围语义已证明（service-owned 边界均已注释）；待做：E 区（session/update variant 语义）、A07/A08、B01/B02/B06/B09 余项、F 区缺口（F01–F05 gate、F07 反例、F11、F12 runtime 部分）、G 区缺口（G01/G03/G04/G05/G06/G07）；随后 conformance/release evidence（阶段 8）。
- 下方历史快照保留为证据。

## 历史快照（2026-08-15，24c6e59；已被取代）
- 提交序列（root 亲验后各自提交）：`d744b5a`/`96274fb` typed cancel/close → `badbd03` agent 桥接 → `1dd9859` outbound 通道 → `6be7dbb` typed broker → `77e5a41` client 桥接 → `543dcc4` 同步通知提交 → `24c6e59` 真实 stdio/process：`runtime_stdio_ports`（stdout 仅 ACP frame、flush-per-write 结构性成立、trace 默认 stderr 经 libc write(2)、sanitize 防伪造行、legacy seam fail-fast abort）、`runtime_process_ports`（spawn no_wait、失败路径管道清理、类型化 fail-fast 映射）、`agent_serve_stdio`、`client_connect_process`；真实 /bin/cat 子进程 round-trip、engine-over-process 集成、kill/reap 证明。
- root 亲验 gates（24c6e59）：check 0 errors/0 warnings；runtime `7/7`；agent `43/43`；client `40/40`；connection `91/91`；connection/broker `13/13`；全仓 `333/333`；info/fmt/diff 通过。
- 待办顺序第 3 步完成。下一步（第 4 步）：v1 matrix 剩余行——C 区（Agent method 语义）、D 区（Client host method 语义）、E 区（update variant 语义）、A07/A08、B01/B02/B06/B09 余项、F/G 缺口；随后 conformance/release evidence（阶段 8）。
- 下方历史快照保留为证据。

## 历史快照（2026-08-15，543dcc4；已被取代）
- 提交序列（root 亲验后各自提交）：`d744b5a` → `96274fb` typed cancel/close → `badbd03` agent 桥接 → `1dd9859` engine outbound 通道 → `6be7dbb` typed broker 接线（agent handler 中期流式 session/update + permission round-trip e2e）→ `77e5a41` client 桥接（`client_runtime_owner_port`/`client_runtime_run(_with_outbound)`，8 个黑盒测试含双向组合证明）→ `543dcc4` 同步通知提交（`RuntimeOutboundChannel::submit_notification_sync` 基于 try_put，fire-and-forget 事件变体；`session/cancel` 与 `$/cancel_request` 经 `client_connection_over_channel` 真正上 wire；closed→Unavailable、backpressure→BrokerFailure）。原同步 notification broker open item 已解决。
- root 亲验 gates（543dcc4）：check 0 errors/0 warnings；connection `91/91`；connection/broker `13/13`；client `35/35`；agent `42/42`；全仓 `320/320`；info/fmt/diff 通过。
- 下一步：serve_stdio / process spawn/reap / stdin flush / stderr trace / 真实 stdout-only stdio runtime（步骤 3 收尾）；随后 v1 matrix 剩余行与 release gate。
- 已知小缺口（可后续补）：broker 层 backpressure→BrokerFailure 分支无法从黑盒确定性触达（单协作 loop 同步排空事件队列）；typed 错误本身已在 whitebox seam 证明。
- 下方历史快照保留为证据。

## 历史快照（2026-08-15，6be7dbb；已被取代）
- 提交序列（root 亲验后各自提交）：`d744b5a` → `96274fb` typed cancel/close → `badbd03` agent 桥接 → `1dd9859` engine outbound 提交通道 → `6be7dbb` typed broker 接线：`connection/broker/channel.mbt` 的 `agent_context_over_channel[C]`/`client_connection_over_channel[C]`（全量类型化错误映射：encode 失败→BrokerFailure、parked 取消→Cancelled、-32800→Cancelled、其余 error→BrokerFailure、decode 失败→ReplyMismatch）、`agent_runtime_run_with_outbound`；agent e2e 测试证明 handler 中期流式 session/update + request_permission round-trip（5 个有序 wire frame）、错误/cancel/close-settle/mismatch 路径；client 正向请求经 channel 提交（distinct engine ids、exactly-once）。
- root 亲验 gates（6be7dbb）：check 0 errors/0 warnings；agent `42/42`；connection `88/88`；connection/broker `11/11`；全仓 `307/307`；info/fmt/diff 通过。
- 已知 open item：ClientConnection 同步 notification broker 无非阻塞桥，当前类型化 fail-fast `ClientConnectionUnavailable`（留给 client runtime 工作单判断 v1 是否需要 client→agent notification；$/cancel_request 由 engine 内部处理）。
- 下一步：client 桥接（`client_runtime_owner_port`/`client_runtime_run(_with_outbound)` 镜像 agent 3a）→ serve_stdio/process/真实 stdio → v1 matrix/release gate。
- 下方历史快照保留为证据。

## 历史快照（2026-08-15，1dd9859；已被 6be7dbb 取代）
- 提交序列（root 亲验后各自提交）：`d744b5a` typed cancel/close 编译修复 → `96274fb` typed cancel/close 闭环 → `badbd03` agent 桥接（`agent_runtime_owner_port`/`agent_runtime_run`，8 个黑盒测试）→ `1dd9859` engine outbound 提交通道：`RuntimeOutboundChannel[C]`（不透明，`submit_request`/`submit_notification`）、`RuntimeEventOf` 新增 submit 事件、engine 分配数值 id、单 loop 步内 waiter-before-send、`outbound_registry` 不可变线程化 + 每 loop-turn Ref 快照、CompleteOutbound 先 app callback 后释放 waiter、FailOutbound/CancelOutboundTask 释放类型化失败、`connection_runtime_run_owner_with_outbound(ports, options, channel_factory)` 复用唯一 engine；9 个 deterministic 测试（round-trip、backpressure、close settle、ack、逆序 reply、shutdown、drain）。
- root 亲验 gates（1dd9859）：check 0 errors/0 warnings；connection `88/88`；全仓 `299/299`；info/fmt/diff 通过。
- 下一步：3b-2 typed broker 接线（`connection/broker` import connection 无环；`agent_context_over_channel`/`client_connection_over_channel` + agent 端到端流式 session/update + permission round-trip）；随后 client 桥接、serve_stdio/process/真实 stdio，再 v1 matrix/release gate。
- 下方历史快照保留为证据。

## 历史快照（2026-08-15，badbd03；已被 1dd9859 取代）
- 提交序列（root 亲验后各自提交）：`d744b5a` typed cancel/close 编译修复；`96274fb` typed cancel/close 闭环（owner close 全路径消费 `close_owner`、admission committed-state settle、11 个 deterministic 测试）；`badbd03` agent 桥接——`agent_runtime_owner_port`/`agent_runtime_run` 把 AgentEndpoint/AgentContext/AgentAdapterState 绑到唯一 owner engine（`RuntimeOwnerPort[AgentAdapterState, AgentAdapterInvocation, AgentAdapterCompletion, AgentAdapterCommand]`），`agent_adapter_failure_completion`/`agent_adapter_cancel_completion` 纯合成 helper，8 个黑盒桥接测试（initialize、逆序 exactly-once、typed cancel、close settle、handler failure、capability gate、unknown notification、broker fail-fast）。
- root 亲验 gates（badbd03）：check 0 errors/0 warnings；agent `37/37`；connection `79/79`；connection/typed `18/18`；全仓 `290/290`；info/fmt/diff 通过。
- 已知边界（3a 范围决定）：handler 执行中期的反向请求/通知（permission/elicitation/session-update 流式）尚无通道——`AgentContext` broker 目前只能 fail-fast；engine 字段 `execute_cancel` 仍未被 engine 消费（桥接已提供实现）。
- 下一步（顺序不变）：3b outbound 提交通道（waiter-before-send 走串行 writer queue + reducer correlation + `RuntimePorts.handlers.response` 回 waiter），随后 client 桥接（typed outbound context/ClientConnection）、serve_stdio/process/真实 stdio，再进入 v1 matrix/release gate。
- 下方历史快照保留为证据。

## 历史快照（2026-08-14，96274fb；已被 badbd03 取代）

- `d744b5a feat(connection): thread owner cancel close context` 把 dirty WIP 修复至可编译：`RuntimeDispatchCancelResult[D]`、`RuntimeDispatchPort.cancel_inbound/close_owner`、owner typed cancel（token+RequestId 双重校验，ignored 即 fail-fast）、close context 线程化；legacy wrapper 保留。root 亲验：connection `68/68`、全仓 `271/271`。

## 历史快照（2026-08-13，b6639d7 clean baseline；已被取代）

- 当前 `HEAD` 为 `b6639d7 test(adapter): cover unknown notifications`，也是当前最后一个 clean committed baseline。以下七个本轮关键提交及 outcome 已从当前 Git 历史、源码和测试核对（它们不是完整 ancestry 列表）：

  | commit | outcome |
  |---|---|
  | `d8e155c` | `connection_runtime_run_owner` 完成 owner-loop immediate request/notification admission；response/effects 在 owner loop 按顺序应用，保留 immediate 不创建 task 的语义。 |
  | `6f3b344` | Client permission completion 校验 selected option 属于原始 request options；未知 option 为 `InvalidParams`，handler `Cancelled` 返回正常 cancelled outcome，其他错误映射不变；补齐正反测试和 state 不泄漏断言。 |
  | `888612b` | Client fs read/write 独立拒绝 explicit false，terminal explicit false 拒绝全部 terminal 请求，并断言 state 不变。 |
  | `3e98b53` | Agent 对 load、image、audio、embeddedContext、MCP HTTP/SSE 的 explicit false capability 做拒绝测试，并断言 state 不变。 |
  | `8c88e83` | FS line/limit、terminal outputByteLimit、tool location line 的 UInt64 精确 round-trip、浮点/溢出/非法边界拒绝测试完成。 |
  | `5b805b9` | owner-loop 接入 immutable async `Invoke` task、typed completion、逆序 exactly-once request/notification 测试；typed cancel/close 未完成。 |
  | `b6639d7` | Agent/Client unknown notification 均产生 side-effect-free trace intent、无 response，并补齐 state 不变断言；clean baseline gates 通过。 |

- `b6639d7` clean baseline 的可复核 gates：`agent` `29/29`；`client` `27/27`；`connection` `68/68`；`protocol` `45/45`；`agent/protocol` `9/9`；`connection/typed` `18/18`；全仓 `271/271`。`+73` check、`moon info --target native`、fmt 和 diff gates 在该 commit 前后均已通过（含 unknown-notification worker/root gates）。这些命令 gate 不等于 v1 release gate；typed cancel/close、interop、matrix 和 release evidence 仍未完成。
- 当前 worktree 只有 `connection/runtime.mbt` dirty，433 行 diff（371 additions/62 deletions）；这是未提交、未验收的 typed cancel/close WIP，不计入上述 clean baseline。当前 `connection` `+73` check 失败，不能把 WIP 写成完成。

### Git 与本地文件不变量

- 清洁历史不变量：`git log --all -- HANDOFF.md docs/implementation-plan` 输出为空；`git ls-files -- HANDOFF.md docs/implementation-plan` 也为空。
- `HANDOFF.md` 与 `docs/implementation-plan/10-progress-ledger.md` 仅是本地 ignored 编排文件（分别由 `.gitignore` 精确忽略），永远不得 `git add`、stage 或 commit；不得改写 Git index/history。

### 后续顺序（不可跳步）

1. 先在不 reset/checkout/丢弃 `connection/runtime.mbt` dirty WIP 的前提下修复 compile/+73。
2. 再继续 deterministic real-I/O typed cancel/close tests，补齐 owner ordering、cleanup、late completion 和无泄漏证据。
3. 完成 Agent/Client/native composition 与真实 stdio/process 边界。
4. 完成并通过 v1 matrix/release gate；之后才进入 v2 experimental。

## 目标与范围

- 目标是 `colmugx/acp` 的稳定 ACP v1 协议 SDK：native-only、严格 JSON-RPC/ACP wire、纯 reducer/core、可观测 native runtime，独立于 Posoco。
- 根 `top.mbt` 是稳定发布 facade 的汇总入口；未来由 `posoco-ext-acp` 负责 Posoco service 适配，SDK 不内置模型、session store、真实 FS/terminal/UI 策略。
- `experimental/` 预留 v2 Draft baseline，但 v1 release gate 完成前不得开工；不得用 v2 或 unstable overlay 污染 v1。
- 当前仍是 v1 实现中，不是可发布的 v1 完整实现。

## 硬约束

- 实现/探索全部由 root 派发的 subagent workers 执行（原 Luna workers 已离任，其职责由 subagent 接管）；root 负责 review、重新运行 gates 和 commit。root 不采信任何 subagent 的完成声明，必须亲自重跑 gate 并审查 diff 后才可提交。subagent 不提交。
- Fail fast、结构化错误、可观测 trace；不得 silent fallback、吞异常或把未知失败伪装成成功。
- 不使用 builder/fluent registration、全局可变状态、singleton、service locator 或 DI locator；Reader 只在 composition root 组合 caller-owned immutable environment。
- native-only；这是纯协议 SDK，不内置 Posoco adapter、session store、真实 FS/terminal/UI 策略。
- 不创建 `v1/`、`v2/`、`internal/` 实现目录；职责用 package filename directories 表达，叶文件只允许 `_test.mbt`/`_wbtest.mbt` 测试后缀。
- 未经授权不得创建、修改或运行临时探针/consumer（no temp probe），不访问 `/private/tmp`。
- 禁止把 `/private/tmp` 用作 staging、交换目录或 gate 证据暂存；不得以 private/tmp staging 绕过仓库内可审计 fixture/workspace 约束。
- `.mbti` 只能由 `moon info` 生成；禁止 MBTI inspection：不读取、比较或手改其内容。
- `HANDOFF.md` 与 `docs/implementation-plan/` 永不进入 Git；不得 stage、commit 或修改 Git index/history。

## Git 与提交边界

- 分支为 `main`，当前 `HEAD` 为 `b6639d7 test(adapter): cover unknown notifications`；本轮关键提交为 `d8e155c`、`6f3b344`、`888612b`、`3e98b53`、`8c88e83`、`5b805b9`、`b6639d7`，各自 outcome 见上方最新核验快照。旧 `7a`/`e296bcc` 不在新 ancestry。
- `050d361` 只冻结 native toolchain/package baseline，不代表 v1 完成。
- `HANDOFF.md` 与 `docs/implementation-plan/` 已从所有可达 refs 移除：`git log --all -- HANDOFF.md docs/implementation-plan` 与 `git ls-files -- HANDOFF.md docs/implementation-plan` 均为空。本地 ignored 的 `HANDOFF.md` 与 11 个 implementation-plan 文件由 `.gitignore` 精确保留，不应进入发布提交；不得 stage。不得 reset、checkout、覆盖或格式化无关文件；尤其不得丢弃当前 `connection/runtime.mbt` WIP。
- commit title 只能使用规定的 Conventional Commit type：`feat`、`fix`、`docs`、`style`、`refactor`、`perf`、`test`、`build`、`ci`、`chore`；scope 可省略，英文小写祈使 description、无句号、少于 50 字符；无 body。

## 当前 18 包图

准确的 `moon.pkg` 包为：

`colmugx/acp`（root）、`colmugx/acp/agent`、`colmugx/acp/agent/message`、`colmugx/acp/agent/protocol`、`colmugx/acp/client`、`colmugx/acp/client/message`、`colmugx/acp/client/protocol`、`colmugx/acp/connection`、`colmugx/acp/connection/broker`、`colmugx/acp/connection/typed`、`colmugx/acp/error`、`colmugx/acp/experimental`、`colmugx/acp/jsonrpc`、`colmugx/acp/method`、`colmugx/acp/protocol`、`colmugx/acp/protocol/session`、`colmugx/acp/runtime`、`colmugx/acp/transport`。

`connection/agent/` 的生产子包已经被否决实现清理；残留的 `connection/agent/pkg.generated.mbti` 只是未跟踪孤儿生成文件，未读取、未手改。

## 当前权威 gates

以下是 `b6639d7` clean baseline 命令结果；当前 dirty runtime WIP 的失败另列于下方：

- `rtk moon check --target native --warn-list +73`：b6639d7 前后均通过；当前 dirty WIP 的 `rtk moon check connection --target native --warn-list +73` 失败。
- `rtk moon test --target native --no-render`：271/271（clean baseline）。
- `rtk moon test connection --target native --no-render`：68/68（clean baseline）。
- `rtk moon test protocol --target native --no-render`：45/45。
- `rtk moon test client --target native --no-render`：27/27。
- `rtk moon test agent --target native --no-render`：29/29。
- `rtk moon test agent/protocol --target native --no-render`：9/9。
- `rtk moon test connection/typed --target native --no-render`：18/18。
- `rtk moon info --target native`、`rtk moon fmt`/`fmt --check`、`rtk git diff --check`：b6639d7 前后均通过；当前 WIP 不重新运行 formatter。

这些 gate 证明当前可编译和测试切片，不等于 completeness matrix 或 v1 release gate 完成。

## 已完成的可复核切片

- JSON-RPC：严格 request/notification/response/error envelope、string/number/null ID、Int64 完整 JSON number grammar 和 P0 codec/error tests。
- 稳定 v1 data/codec：initialize、capability、auth/logout、MCP、session/content/tool/update 等已落地的模型切片；`method/manifest` 有 25-entry stable exact-set、方向/kind 和 v2/unstable 排除测试。
- root `top.mbt` 已作为 facade 汇总受控公开 symbols；内部 reducer/broker/runtime state 不作为用户 facade 导出。
- connection runtime P0/P1 测试覆盖 single reader/serial writer seam、backpressure/closed 分类、token+ID correlation、late/duplicate completion、multi-pending exactly-once、close cleanup；clean baseline `connection` 为 68 个测试；owner immediate 与 async `Invoke` 已有 runner/whitebox evidence，typed cancel/close WIP 未验收。
- `connection/typed` 有 18 个纯 immutable owner seam 测试，覆盖 admission、逆序 completion、mismatch、cancel、close、notification；它尚未成为 I/O runner。
- 多包迁移已完成到递归职责目录：agent/client/protocol/session/jsonrpc/connection/runtime/transport/method/error 等各有自己的 `moon.pkg`。
- 根 `README.mbt.md` 与 `docs/guide/` 的 00–11 编号用户指南已由 `8a08bd9` 提交；它们是使用说明，不等于 v1 release gate 完成。

上述均是切片证据，不能被解释为完整 handler、session persistence、host resource 或互操作交付。

## 未完成事实

- `connection_runtime_run_owner` 已在 clean baseline 的唯一 `runtime_connection_engine` 上完成 immediate 与 async `Invoke` owner path；当前 dirty `connection/runtime.mbt` 是 typed cancel/close WIP，owner ordering、cleanup 和 late completion 仍未闭环。public `connection_runtime_run` 仍是 legacy 薄包装。
- dispatch state、owner immediate、async `Invoke` 与 unknown-notification tests 已进入 `b6639d7` clean history；当前 runtime WIP 不应误写成完成，也不得 reset/checkout 丢弃。
- WIP 已尝试引入 `RuntimeDispatchCancelResult`、`RuntimeDispatchPort.cancel_inbound/close_owner`、owner cancel queue typed event/native cancel，以及 `runtime_close_connection_of`/`runtime_fail_and_close_of` context threading；close hook 尚未真正消费，测试 fixture 尚未补齐，故均不计完成。
- 当前 `connection/runtime.mbt` `+73` check 精确失败为 10 errors/3 warnings：`runtime_close_owner_noop` callback 在两个 close call 不满足 raising 签名；`runtime_fail_and_close_of` 返回 `D` 未显式消费；一个 `runtime_close_connection_of` 调用缺 2 参数；一个 `runtime_fail_and_close` 调用多 2 参数且 `updated_context` 未绑定；`closed_context` 未绑定；三个 `runtime_wbtest.mbt` `RuntimeDispatchPort` fixture 缺 `cancel_inbound`/`close_owner` 字段。warnings 为 obsolete `runtime_apply_owner_commands` 未使用、未使用 `closed_context`、不完整 close call 的 unresolved type。
- AgentEndpoint/AgentAdapter 尚未接入同一 connection owner loop；Client 的 typed outbound context/connection runtime waiter/correlation/cancel/close 也未闭环。
- `serve_stdio`、process spawn/reap、stdin flush、stderr trace、真实 stdout-only stdio runtime 尚未完成。
- 完整 session lifecycle/replay-vs-resume、capability-gated host methods、FS/terminal/elicitation resource semantics、TS/Rust 四向 pinned stdio interop 尚未完成。
- `method/manifest` stable exact-set 的 drift gate 仍被阻塞：仓库内缺少 pinned raw schema/meta bytes，不能用未登记下载、`/private/tmp` staging 或私有暂存绕过；active-session registry 的归属仍因 pure protocol 与 app-store ownership 边界不确定而 deferred。
- 04 matrix 仍有大量未完成行；10 台账聚合 v1 gate 仍为 `Not started`。v1 不可发布，v2 不得开工。

## 被否决实现

原 `connection/agent/` Ref+Mutex bridge 通过 `Ref[AgentAdapterState] + Mutex` 把 typed adapter 接到 generic runtime。该方案会产生双 state owner、reservation/cancel/late-completion race 和 shadow lifecycle/pending ownership，因此经并发审查否决并删除；不计完成证据，也不应恢复为 workaround。

generic runner 的两次尝试均不计完成；其中一次被否决且已完全恢复的尝试复制第二套 owner engine、扩到 556 行并产生 31 个编译错误，未提交且无残留。下一步必须在唯一 engine 上采用窄泛型 strategy，禁止复制 loop。

## 下一工作单（必须遵守顶部顺序）

当前 owner runner 的 immediate 与 async `Invoke` 路径已在 clean baseline 完成；下一工作单必须先修复当前 dirty WIP 的 compile/+73，再在同一唯一 `runtime_connection_engine` 上完成 typed cancel/close：

```text
pub async fn connection_runtime_run_owner[S, I, C, E](
  ports : RuntimePorts,
  options : RuntimeOptions,
  owner_port : RuntimeOwnerPort[S, I, C, E],
) -> Unit raise RuntimeError
```

实际签名继续使用 `connection_runtime_run_owner[S, I, C, E]` 与 `RuntimeOwnerPort[S, I, C, E]`；已完成的 algebra 和窄泛型 event 必须继续把 typed `C` 保留给 owner loop，worker 不得提前把 completion 转成 wire result。

要求保留并修复当前 `connection/runtime.mbt` WIP，不 reset/checkout/丢弃 dirty source；复用唯一 reader/writer/reducer engine，不复制 loop、Ref/Mutex、shadow pending map：

1. 先修复 `runtime_close_owner_noop` raising callback、`runtime_close_connection_of` 参数/返回值消费、`runtime_fail_and_close(_of)` 参数与 context 绑定，以及三个 wbtest `RuntimeDispatchPort` fixture 缺字段问题；重跑 connection `+73` check；
2. 保持 frame decode → `connection_reduce(IncomingRequest)`、owner synchronous admit 和现有 immediate/async `Invoke` 路径；
3. cancel intent 精确定位 token+RequestId，按 typed completion/cleanup 规则处理，不能误取消其它 task；close 先停止新 admission，再按 owner 顺序取消/清理 task、pending 和 event，late completion 只能被显式忽略并 trace；
4. 补 deterministic real-I/O typed cancel/close tests；admission、handler、cancel、close failure 不泄漏 owner task 或 connection pending；legacy path 行为保持明确，不得 dummy/no-op。

最小验收至少包括 immediate request、async invoke、两个 request 逆序 exactly-once completion、typed cancel/close cleanup、late completion、admission failure 无泄漏，并保留 clean baseline `connection` 68/68 回归；WIP 未通过前不得宣称完成。

## Implementation-plan 状态与本地证据

- `docs/implementation-plan/` 已从所有可达 refs 与 Git index 移除；本地 11 个文件仅由 `.gitignore` 保留为编排 SSOT，不应进入发布提交。
- `docs/implementation-plan/04-v1-completeness-matrix.md` 只有部分 A/B/F/G 行可标 `Proven`；codec/model 证据不替代 stateful endpoint、capability gate、session lifecycle、runtime 或 interop proof。
- `docs/implementation-plan/10-progress-ledger.md` 的 v1 聚合 gate 仍为 `Not started`；owner immediate/async `Invoke` 与 unknown-notification slices 已完成，当前 typed cancel/close WIP 编译失败，T6 runtime、T7 conformance、T8 v2 尚未完成，T9 release 仍 In progress。
- 台账中的旧 `151/151`、`201/201`、`230/230`、`232/232`、`240/240`、`269/269` 等是历史快照；`b6639d7` clean baseline 为 full `271/271`，package 数字为 connection `68/68`、protocol `45/45`、client `27/27`、agent `29/29`、agent/protocol `9/9`、connection/typed `18/18`。当前 dirty WIP 不作为 release gate。

## Handoff commands

交接时至少记录：

```sh
rtk moon check --target native --warn-list +73
rtk moon test --target native --no-render
rtk moon test connection --target native --no-render
rtk moon test connection/typed --target native --no-render
rtk moon info --target native
rtk moon fmt --check
rtk git diff --check
```

worker 不提交；root 必须独立重跑适用 targeted/full gates 后再提交一个原子变更。未通过的 gate、未授权的文件变更或未解决的 ownership/cycle 必须阻止提交，而不是在 HANDOFF 中宣称完成。
