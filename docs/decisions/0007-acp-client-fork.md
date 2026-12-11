# 0007 — ACP 客户端：fork colmugx/acp，按 agent 用 profile 扩展

- 状态：生效｜影响：../../backend/、../../acp/、../measured/acp.md
- 日期：2026-12-03
- 参考：colmugx/acp 0.3.0（Apache-2.0）、moonbitstack/moonacp 0.2.2（Apache-2.0）、ACP 协议版本 1，以及 Zed 的 agent 配置模型（一个客户端，agent 由 command / args / env 描述）

## 背景

`backend/acp.mbt` 现在手写 ACP 客户端：JSON-RPC over stdio，`initialize` / `session/new` / `set_config_option` / `prompt` / `cancel`，权限映射，以及 Windows 上的 PATH + PATHEXT 与 `cmd /c` shim 处理。它对 opencode 可用并有测试锁定，但之后每一次协议增量都得由我们自己实现。

两个 MoonBit 库在临时工程里对着 opencode 2.4.3 与 MoonBit 0.1.20261126 做过评测：`moonbitstack/moonacp@0.2.2` 与 `colmugx/acp@0.3.0`。

## 实测

只记录实际跑过的结果：

- **moonacp**：真实握手 `initialize → session/new → prompt` 成功，返回 `end_turn`；依赖 `moonbitlang/async@0.22.5`，可以编译，但放进 core 的 `@async.with_task_group` 里调用会抛 `PanicError`，必须走它自己的运行时入口；`spawn` 只接受真实可执行文件，裸 `opencode` 与 `opencode.cmd` 都失败，报 `OSError("@process.spawn_orphan(): The system cannot find the file specified.")`；`moon.mod` 声明 9 个直接依赖，`src/moon.pkg` 只 import 4 个。
- **colmugx**：用 `.exe` 绝对路径真实握手成功；`session/prompt` 用 opencode 默认模型约 93 s 后返回 `Internal error: OpenCode server is unavailable`，先 `session/set_config_option` 设为 `opencode/deepseek-v4.1-flash-free` 则 3.8 s 返回 `stopReason=end_turn`；钉住的 `async@0.21.0` 在本工具链编译失败（`OsString has no method to_string`、`PipeRead has no method _get_internal_buffer`），覆盖到 `0.22.11` 后通过；覆盖之后 `client_connect_process + initialize` 在 core task group 内运行不 panic；有一个真实 bug：`protocol/session/prompt.mbt` 拒绝 opencode 返回的 `usage` 字段（`ClientConnectionReplyMismatch`），改一行后同一次 prompt 约 3 s 完成；`spawn` 同样拒绝 `.cmd` 与裸命令（`RuntimeError.InvalidOptions`、`process_spawn_failed`）。
- 两个库都不提供 sessionId → 任务路由；命令解析与鉴权都留给调用方。

## 决定

1. fork `colmugx/acp` 为 `MuVirus/acp`（Apache-2.0 允许），目录 `acp/` 放在工作区顶层，与 `backend/` 平级；`backend/` 是唯一依赖方。不放 `vendor/`，因为这个 fork 由我们维护、打补丁和发版；也不塞进 `backend/`，那会把 `moonbitlang/async` 泄漏给整个 backend 模块。该 fork 目前尚不存在。
2. 不用 moonacp：它的运行时要求与网关的 core async 模型冲突。
3. fork 带四项改动：`moonbitlang/async` 下限抬到 0.22.11；解码响应时忽略未知 JSON 字段（不是只给 `usage` 开白名单）；导出协议版本常量；把 PATH + PATHEXT 与 `cmd /c` 处理移进 `spawn`，调用方只传普通命令名。
4. agent 之间的差异是数据，不是代码：一个 profile 就是一份描述启动方式与默认配置的数据，含 command、args、env、默认配置项和能力预期。只有当某个 agent 需要代码级行为（自定义鉴权、非标准权限语义、私有扩展）时才单开模块 `agent-<name>/`。参照 Zed 的「一个客户端 + agent 描述符」模型。
5. 异步策略：优先 core async；`moonbitlang/async` 只在 `acp/` 模块内、且不可避免时才允许使用，它的类型与调度不得越过模块边界，两者不得互相嵌套对方的 task group，版本下限为 0.22.11。

## 后果

- 网关保持 core async，永不依赖 `moonbitlang/async`；ACP 调用以普通 async 函数出现在 `BackendPort` 之后。
- 在 fork 发布前，`backend/acp.mbt` 保持原样；本 ADR 记录目标，不在本次改动里迁移。
- 新接一个 agent 的代价是一个 profile，不是一个客户端；只有真正分叉的 agent 才需要一个模块。
- 代价：我们拥有一个 fork，必须跟踪上游；严格解码这一类 bug 正是 fork 的宽松解码要消掉的。
- 后续：把宽松解码与 `usage` 的修复提给上游；是否把 fork 作为独立包发布，留待以后决定。

## 落地

fork 已落在 `acp/`，模块名 `MuVirus/acp@0.1.1`，`backend/` 是唯一依赖方；`backend/acp.mbt` 的公开构造与 `BackendPort` 实现未变，只保留事件与权限映射。上游版本与全部本地改动见 [`acp/PATCHES.md`](../../acp/PATCHES.md)，本节不重复。

五个 API 缺口都在 fork 内补上：

- 宽松解码：响应结果的未知字段被忽略，opencode 的 `usage` 不再触发解码错误。
- 协议版本：导出 `ACP_PROTOCOL_VERSION`，`initialize` 校验 agent 版本必须为 `1`。
- 命令解析：`PATH` + `PATHEXT` 与 `cmd /c` 移进 spawn 层，并可传子进程 `cwd`。
- 每请求超时：`submit_request` 接受 `timeout_ms`，超时抛 `RequestTimeout` 而不是挂死。
- 权限请求 id：新增 id-aware handler，把 `RequestId` 一并交给调用方。

测试：`moon test --target native` 817/817，`moon check` 0 错误；backend 侧保留 15 个测试，删除 11 个白盒测试（2 个只测 wire、9 个 Windows resolver），其行为由 fork 的连接与命令测试覆盖。

真实冒烟：opencode `2.4.3` 以 `opencode/deepseek-v4.1-flash-free` 跑 prompt，4.756 s 返回 `stopReason=EndTurn`；`close` 后子进程 10 s 内自行退出，反复连接/关闭无孤儿进程。

行为变化三条：agent 的 JSON-RPC 错误文本不再透出，只给类型化类别，子进程写过 stderr 时附上其末尾；`initialize` 校验协议版本；`close` 只关 stdin 等 EOF，不再有超时强杀。

遗留风险：忽略 stdin EOF 的 agent 会一直留到 task group 被取消；是否补一个硬杀兜底，作为后续跟进。
