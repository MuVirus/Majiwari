# livesched：会话内实时任务调度内核

livesched（`MuVirus/livesched`）是会话内实时任务调度器的模块名，把一次会话里的任务生命周期、权限仲裁与播报调度收进一个不碰传输和音频的独立单元。

延伸阅读：

- 架构边界：[根 AGENTS.md](../../AGENTS.md)
- 端到端流程：[workflows.md](workflows.md)
- 当前优先级：[next-steps.md](../plan/next-steps.md) 与 [roadmap.md](../plan/roadmap.md)
- 术语定义：[glossary.md](../reference/glossary.md)

## 定位与分工

这一节说清 livesched 在进程里处于哪一层、承担什么，以及实时性从哪里来。

现在任务记录表、任务状态机、权限状态、播报队列和几条泵都挤在 `gateway/server.mbt` 共用的 `SessionFlow` 里（见 [workflows.md](workflows.md) 的「会话内的协程」），网关既做传输又做调度。拆开后，gateway 只保留 WS 握手、事件解码与写出，livesched 夹在 gateway（WS 与事件路由）和 backend（ACP 执行）之间，消费归一化事件并把结果交还网关；模型推理与工具执行仍在上游，livesched 是调度器，不是 agent runtime，见根 [AGENTS.md](../../AGENTS.md) 的「Current phase」。

livesched 不碰音频：上行音频由 `client_pump` 直连 provider，下行音频经网关的有界队列写出。实时性来自语音回路的几条既定行为（见 [workflows.md](workflows.md) 的任务派发与 [next-steps.md](../plan/next-steps.md) 的最优先条目）：受理即回执，语音不等执行；队列满直接报错，不阻塞实时连接；权限一次只问一个，串行仲裁；播报经队列合并，多条进展只说一次。这些都是调度职责，不是传输职责，所以能整体搬走。

## 边界

这一节给出依赖方向和搬家清单，确定什么进 livesched、什么留在 gateway。

依赖方向固定为 `gateway → livesched → ports → protocol`：livesched 只依赖 `protocol/` 的归一化事件类型和 `ports/` 的 `BackendPort` 等接口，不 import gateway，不碰 websocket 或 http；gateway 是唯一持有 socket 的一层。这也让网关与 realtime 仍是兄弟模块，互不依赖，符合根 [AGENTS.md](../../AGENTS.md) 的架构边界表。

移入 livesched 的是 `TaskRecord`、任务状态机（`queued` → `running` → 终态，取消优先）、`ask_permission` 与权限审计、播报队列与合并、`run_task` 的调度逻辑，以及 `status_json` / `cancel_json` 这两个供语音工具使用的结果构造。留在 gateway 的是 socket 与 WS 握手、`client_pump` 的 decode、`writer_pump` 的写出，以及 bridge 的 task group；bridge 只负责把泵接起来，不持有任务状态。

## 对外接口

这一节给出接口草图，复用现有类型，不新增任何 wire 类型。

```moonbit
// 草图：会话一个实例，状态为任务记录表、任务队列、播报队列与权限状态。
pub struct Scheduler {
  // 任务记录表、任务队列、播报队列、权限状态
}

// 受理一个任务；队列满时直接报错，不阻塞语音回路。
pub async fn Scheduler::submit(self : Scheduler, task_id : String, instruction : String) -> Unit
// tool_runner 取下一个任务；无任务时等待。
pub async fn Scheduler::next_job(self : Scheduler) -> TaskJob?
// backend 事件翻译成状态变化、北向事件或播报文本。
pub async fn Scheduler::on_backend_event(self : Scheduler, event : @ports.BackendEvent) -> Unit
// 客户端事件里与调度有关的部分（权限回答、查询与取消）。
pub async fn Scheduler::handle_client_event(self : Scheduler, event : @protocol.ClientEvent) -> Unit
// 下一个待写出的北向事件；音频事件不经过这里。
pub async fn Scheduler::next_event(self : Scheduler) -> @protocol.ServerEvent?
// 等待权限决定；超时按拒绝处理。
pub async fn Scheduler::await_permission(self : Scheduler, request_id : String) -> @ports.PermissionDecision
// 下一个待注入语音对话的播报文本。
pub async fn Scheduler::next_announcement(self : Scheduler) -> String?
// 语音查询与取消工具的结果构造。
pub fn Scheduler::status_json(self : Scheduler, task_id : String?) -> String
pub fn Scheduler::cancel_json(self : Scheduler, task_id : String?, all : Bool) -> String
```

`TaskJob`、`TaskRecord`、`@ports.BackendEvent`、`@ports.PermissionDecision`、`@protocol.ClientEvent` 与 `@protocol.ServerEvent` 都是现有类型的搬家或复用，wire 形状不变；`Scheduler` 取代原先散在 `SessionFlow` 里的调度部分。全程使用 core async，不引入 `moonbitlang/async`。

以下几处标「需确认」：`handle_client_event` 只收调度相关事件还是收全部客户端事件；`Scheduler` 实例由 gateway 持有还是经接口注入；livesched 是否在内部建 task group——嵌套调度有风险，倾向不建，由 gateway 的 bridge 继续托管泵。接口定稿前以本节草图为准，不写进契约。

## 迁移步骤

这一节按依赖顺序分四步搬，前一步完成后才动后一步。

1. 纯逻辑下沉：先把任务状态机与 `status_json` / `cancel_json` 这类无 async 的逻辑搬进 livesched，行为与今天一致。
2. 队列与权限下沉：搬任务队列、权限状态与 `ask_permission`，用 fake `BackendPort` 写单测，直接断言权限超时与取消终态。判据是任务与权限测试不经过真 socket 就能跑；这一步达成 [next-steps.md](../plan/next-steps.md) 写明的可测性目标。
3. 调度下沉：搬 `tool_runner`、`progress_flusher`、`progress_ticker` 与播报合并，gateway 只剩传输壳；同时修掉下面「已知限制与取舍」里的终态丢失问题。
4. 收尾声明：切 `moon.work` 与 `moon.mod` 的依赖关系，跑 `moon work sync` / `moon check --target native` / `moon test --target native`，并跑 `moonx scripts/check-docs.mbtx` 校验文档。

## 已知限制与取舍

这一节记录本次顺带修的限制，以及明确不搬的东西。

打断排空会丢掉队列里尚未发送的终态 `task.updated`，客户端界面可能停在 `running`（见 [workflows.md](workflows.md) 的「已知限制」）。迁移时顺带修：`Scheduler` 保留任务的终态快照，`drain` 只丢音频与转写类事件，保留终态 `TaskUpdated`，不改契约。

规划与路由不搬：一个目标拆成多个有依赖的任务、按需分派给多个子 agent，是「主编排 agent」这个目标角色的独立待办，见 [roadmap.md](../plan/roadmap.md) 的「编排器演进」。本次只搬已存在逻辑的宿主，`submit` 仍是单任务。其余限制（任务不跨重连恢复、一会话一个 agent 子进程）保持现状，见 [workflows.md](workflows.md) 与 [contract/](../contract/)。

## 模块声明

这一节列出拆分时要落的构建声明，以及版本规则。

根 `moon.work` 的 `members` 增加 `./livesched`；新建 `livesched/moon.mod`，`gateway/moon.mod` 增加对新模块的依赖：

```toml
# livesched/moon.mod
name = "MuVirus/livesched"
version = "0.1.1"
preferred_target = "native"
supported_targets = "native"
description = "In-session realtime task scheduling"

import {
  "MuVirus/ports@0.1.1",
  "MuVirus/protocol@0.1.1",
}

# gateway/moon.mod 的 import 增加一行
"MuVirus/livesched@0.1.1",
```

本次没有 wire 变化，按 [根 AGENTS.md](../../AGENTS.md) 的 0.x 协议规则只做 patch 级版本处理，契约表与能力 ID 不动；根架构表增加 livesched 一行，owns 写「会话内实时任务调度」，may depend on 写 `MuVirus/protocol` 与 `MuVirus/ports`。
