# 接入后台任务与权限

让客户端展示后台任务的排队、进度与结果，并把权限请求转给用户。语音会话的建立见 [client-voice.md](client-voice.md)；状态、字段与错误码的权威定义见 [../contract/README.md](../contract/README.md) 的「服务端事件」与「权限请求」。

## 适用场景

- 客户端要显示后台任务的排队、进度与结果
- 客户端要实现权限批准界面（ACP agent 读写文件、执行命令前会请求批准）
- 客户端要提供后端与工作目录选择

## 前置条件

- 完成 [client-voice.md](client-voice.md) 的握手
- 握手 `capabilities` 里声明 `realtime.task`；需要权限界面再加 `realtime.permission`；需要选后端与目录就加 `realtime.backend`、`realtime.workspace`
- 一个可用的 backend：`llm`（默认部署就有）或 `acp`（见 [opencode-acp.md](opencode-acp.md)）

## 完成标准

- 用户说出（或发出文本）任务后，界面出现 `queued` → 若干 `running` → 一个终态的进度
- 任务完成后收到**新一轮**语音结果，而不是把受理确认当结果
- 权限请求弹出四个决定按钮，回答后收到 `permission.resolved`
- 对模型说「别做了」能取消任务

## 步骤

### 1. 选后端

后端决定这个会话有没有工具、工具由谁执行。先查询本部署的可用列表：

```js
// 配置了 MAJIWARI_AUTH_TOKEN 时带 Bearer 头，与 WS 用同一个 token
const backends = await (await fetch("http://127.0.0.1:8787/api/backends", { headers })).json();
// { default: "llm", backends: [{ id, label, requiresWorkspace }, ...] }
```

- `id` 是稳定标识，只传 `id`，不能传命令或参数；`label` 只用于展示。
- `requiresWorkspace = true` 的 backend（当前是 `acp`）需要第 2 步选目录。
- 把选中的 `id` 放进 `session.hello` 的 `backend` 字段；不传就用 `default`。一个会话固定一个后端，换就重连。
- 请求列表外的 `id` 会收到 `backend_unavailable`（不可重试）并关闭。

### 2. 选工作目录（仅 requiresWorkspace 的 backend）

浏览范围是整个文件系统，由部署方决定是否开放（回环监听或 token）。两步：先拿起点，再逐级列目录。

```js
const roots = await (await fetch("http://127.0.0.1:8787/api/fs/roots", { headers })).json();
// { default, enabled, roots: [{ name, path }] }   Windows 下 roots 是盘符

const listing = await (await fetch(
  `http://127.0.0.1:8787/api/fs/list?path=${encodeURIComponent("D:\\work")}`,
  { headers },
)).json();
// { path, parent, entries: [{ name, path }], truncated }
```

- 用 `/api/fs/list` 逐级进入；`parent` 为 `null` 表示到了文件系统根。
- `truncated = true` 时提示用户选择更具体的目录。
- 把选中的**绝对路径**放进 `session.hello` 的 `workspace`。目录不会被创建；服务端校验「绝对路径、存在、是目录」，不通过会收到 `workspace_denied`（不可重试）并关闭。
- 选择发生在握手时，会话内不能换目录。参考客户端的完整交互见 [../../web/main/main.mbt](../../web/main/main.mbt) 的 `Msg::BrowseWorkspace` / `Msg::DirLoaded` 部分。

### 3. 触发任务

客户端**不能**直接触发任务——没有对应的北向事件。用户说出任务（或发 `input.text`），实时模型自己调用网关内置的 `delegate_task`。你可以只说一句：

```text
帮我在当前目录写一个 todo.txt，列出今天要做的事
```

然后就只需要监听事件。

### 4. 展示任务进度

同一个 `taskId` 的事件顺序是确定的：先一条 `queued`，再若干 `running`（每秒至多一条），最后一条终态（`completed` / `failed` / `cancelled`）。

```js
const tasks = new Map();
function onTaskUpdated(event) {
  tasks.set(event.taskId, event);
  switch (event.status) {
    case "queued":    // 受理确认；text 与 step 为空 → 显示「排队中」
    case "running":   // text 是当前正文，step 是一行人类可读进度 → 进度条/步骤行
    case "completed": // text 是完整结果
    case "failed":    // text 是错误信息
    case "cancelled": // 用户取消；不当作失败播报
  }
}
```

- `running` 的 `text` / `step` 只用于进度展示，**不能当最终答案**。
- `cancelled` 是终态：只出现一次，之后该 `taskId` 不再有更新。

### 5. 展示结果播报

受理那一轮只有一句口头确认（「好的，我来处理」这类）；最终答案出现在终态之后的 `audio.delta` / `transcript.final` 里，是**新的一个语音轮次**。不要假设受理确认和结果是同一个回复——转写 UI 按 [client-voice.md](client-voice.md) 的规则以 `transcript.final` 切行，就能自然呈现两轮发言。

### 6. 权限请求

backend 需要用户批准的操作（写文件、执行命令）以 `permission.request` 到达：

```json
{
  "type": "permission.request",
  "sessionId": "s-1",
  "requestId": "p-3",
  "taskId": "t-1",
  "operation": "execute",
  "description": "echo hello",
  "timeoutMs": 60000
}
```

UI 要求：

- 展示 `operation`（稳定 token，按它选图标与措辞）与 `description`；`description` 是 agent 写的文本，**只能展示，不能用于判断**。
- 在 `timeoutMs` 内回答；超时网关按 `deny` 处理并推 `permission.resolved`。

```js
ws.send(JSON.stringify({
  type: "permission.respond",
  requestId: event.requestId,
  decision: "allow_once",
}));
```

`decision` 四选一：`allow_once` 只批这一次；`allow_task` 本任务内不再问；`allow_session` 本会话内不再问；`deny` 拒绝这一次。随后收到同一 `requestId` 的 `permission.resolved`，`source` 说明结果来自 `client` / `timeout` / `policy`。

两个容易意外的地方：

- 选了 `allow_task` / `allow_session` 后，后续同类请求不再弹窗，只会看到 `source = "policy"` 的 resolved——这是设计行为，不是网关漏发。
- 握手没声明 `realtime.permission` 的客户端按一律拒绝处理，网关不会发请求，任务里的敏感操作全部失败。

授权范围只影响当前连接；重连后的新会话重新询问。

### 7. 查询与取消

都是语音操作，不新增北向事件：

- 「刚才那个任务怎么样了」→ 模型调用 `get_agent_task_status` 查到真实状态后口头回答。
- 「把任务取消了」→ 模型调用 `cancel_agent_task`；任务进入 `cancelled` 终态，不会有迟到的结果播报。
- `session.interrupt` 取消不了任务——它只作用于语音。打断和停任务是两件事，UI 上最好分开（参考客户端：打断按钮作用于语音，取消靠说话）。

## 常见坑

| 症状 | 原因 | 解决 |
| --- | --- | --- |
| 权限弹窗一闪而过 | `timeoutMs` 内没回答，网关按 `deny` 处理 | 弹窗计时用事件里的 `timeoutMs`，到点主动收起并提示用户 |
| 长时间收不到结果 | 任务还在跑，或卡在未回答的权限请求上 | 看 `running` 的 `step`；每 60 秒（部署配置）会有一句口播进展；有未回答权限请求时进展播报暂停 |
| 把 `running.text` 当答案展示了 | 增量正文不是最终答案 | 等终态之后的新语音轮次 |
| 新任务立即失败 | 每会话排队上限（默认 4）满了 | 展示错误，等前面的任务结束；上限见 [../reference/configuration.md](../reference/configuration.md) |
| 重连后任务「消失」 | 任务状态只属于当前会话，不跨重连恢复 | 需要历史就在客户端侧持久化 `task.updated` |
| `backend_unavailable` / `workspace_denied` | 请求了列表外的 backend，或目录非法 | 两者都不可重试；重新选择后新建会话 |

## 下一步

- 从安装 agent 到跑通完整流程：[opencode-acp.md](opencode-acp.md)
- `task.updated` 状态表与权限字段的权威定义：[../contract/README.md](../contract/README.md)
