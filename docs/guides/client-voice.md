# 建立一个语音会话

用 WebSocket 完成握手、音频往返和打断，做出一个能对话的客户端。本篇给一条可以直接跑通的 Node 最小客户端，每个事件都有「发什么、收到什么、成功标志」。

延伸阅读：

- 任务与权限：[client-tasks.md](client-tasks.md)
- 契约（字段与错误码）：[../contract/README.md](../contract/README.md)

## 适用场景

- 给 Majiwari 写 Web、桌面或 CLI 客户端的接入层
- 只需要语音/文本对话，不需要后台任务

## 前置条件

- 网关已启动（成功标志见 [getting-started.md](getting-started.md) 第 3 步）
- Node.js 18 或更新版本：`node --version` 能打印版本号
- 一个空目录作为客户端工程；唯一依赖是 npm 包 `ws`

## 完成标准

- `session.ready` 打印出 `sessionId` 以及服务端解析后的 `backend` 与 `workspace`
- 发一条文本后收到 `transcript` 与 `audio.delta`，音频字节落进文件且能播放
- 发 `session.interrupt` 后收到 `playback.clear`，本地待播缓冲被丢弃

## 步骤

### 1. 建立工程

这步准备一个最小 Node 工程并启用 ES 模块（后面示例都用 `import`）。

```sh
mkdir majiwari-client && cd majiwari-client
npm init -y
npm pkg set type=module
npm install ws
```

成功标志：目录里出现 `package.json` 且含 `"type": "module"`，`npm install` 无报错。

### 2. 探测网关能力

这步先访问 HTTP 端点，确认服务在、协议兼容、能力够用。客户端按能力 ID 分支，不比较版本号。

```js
// check.mjs
const health = await (await fetch("http://127.0.0.1:8787/api/health")).json();
console.log(health.protocolVersion, health.capabilities);
```

`node check.mjs` 成功标志：打印 `0.6.5` 和能力数组，其中包含本篇需要的 `realtime.audio-in`、`realtime.audio-out`、`realtime.interrupt`、`realtime.playback-clear`。

### 3. 握手

连接 `WS /api/realtime`，连上后**第一帧**必须是 `session.hello`；握手前发其他事件会收到 `handshake_required` 错误。

```js
// client.mjs
import WebSocket from "ws";

const ws = new WebSocket("ws://127.0.0.1:8787/api/realtime");

ws.on("open", () => {
  ws.send(JSON.stringify({
    type: "session.hello",
    requestId: "c-1",
    protocolVersion: "0.6.5",
    capabilities: [
      "realtime.audio-in",
      "realtime.audio-out",
      "realtime.interrupt",
      "realtime.playback-clear",
    ],
  }));
  console.log("hello sent");
});

ws.on("message", (raw) => {
  const event = JSON.parse(String(raw));
  console.log("<-", event.type, JSON.stringify(event));
});
```

`node client.mjs` 成功标志：先打印 `hello sent`，随后一条 `session.ready`——`sessionId` 是本会话 ID；`backend` 与 `workspace` 是服务端**解析后**的值，没传时也可能不是空串，后续要用回传值，不要自己假设。

细节：部署设置了 `MAJIWARI_AUTH_TOKEN` 时，必须在升级前带 token——原生客户端用 `Authorization: Bearer <token>` 请求头，浏览器只能用 `?token=<token>` 查询参数；不匹配会在升级前收到 HTTP 401，会话不会建立。

### 4. 收发一轮对话

最快的验证通路是文本：发 `input.text`，不碰音频设备就能跑通整条链路。在 `hello sent` 之后追加：

```js
setTimeout(() => {
  ws.send(JSON.stringify({ type: "input.text", text: "你好，用一句话介绍你自己" }));
}, 200);
```

成功标志：依次收到——

- `transcript.partial` 与 `transcript.final`（`role = "user"`）：你的话。`partial` 的 `text` 是当前片段的**累计文本**，不是增量：整行替换，不要追加。
- 多条 `audio.delta`（助手回复的音频，`data` 是 base64 的 24 kHz PCM16）与 `transcript.partial` / `transcript.final`（`role = "assistant"`）：助手的回答。

想亲耳听到回复（可选）：把每个 `audio.delta` 解码后按顺序追加进同一个文件，就是完整的下行音频。

```js
import { appendFileSync } from "node:fs";
// 在 message 处理里：
if (event.type === "audio.delta") {
  appendFileSync("out.pcm", Buffer.from(event.data, "base64"));
}
```

结束后用 `ffplay -f s16le -ar 24000 -ac 1 out.pcm`（FFmpeg 自带）播放。

### 5. 上行真实音频

接麦克风时改发 `input.audio.append`：PCM16 little-endian、16 kHz、单声道，每块 20–100 ms，base64 后放进 `data`：

```js
ws.send(JSON.stringify({
  type: "input.audio.append",
  data: base64OfPcmChunk,
  format: "pcm16",
  sampleRate: 16000,
  channels: 1,
}));
```

- 格式不符（采样率、编码、声道任一）会收到 `audio_format_unsupported`，错误消息指明具体字段。
- 浏览器采集与重采样的完整参考实现在 [../../web/main/main.mbt](../../web/main/main.mbt) 的 `start_capture`：`new_audio_context(16000)` 加 AudioWorklet（处理器源码见 [../../web/worklet/main.mbt](../../web/worklet/main.mbt)）；网关不做隐式重采样，格式责任在客户端。
- 服务端负责 VAD 与轮次判定：只管持续流式发送，不需要任何 commit 类事件。

### 6. 打断

两种打断，客户端处理一致——收到 `playback.clear` 就**丢弃**本地待播放缓冲，不是暂停：

- 主动打断：发 `session.interrupt`，服务端处理后回 `playback.clear`（`reason = "client_interrupt"`）作为确认。
- 自然打断：模型说话时用户开口，服务端 VAD 检测到后取消回复并推 `playback.clear`（`reason = "user_interruption"`）。

```js
ws.send(JSON.stringify({ type: "session.interrupt" }));
```

成功标志：发出后立即收到 `reason=client_interrupt` 的 `playback.clear`；本地正在排播的音频块全部作废，从零开始排播。

### 7. 正常结束与重连

- 结束：发 `session.close` 后关闭连接。
- 重连永远是**新会话**：新的 `sessionId`，播放缓冲、任务、授权范围都不恢复。上游断开会先收到 `error`（`code = "provider_unavailable"`，`retryable = true`）再关闭；按 `retryable` 决定是否指数退避重连（参考 [../../web/main/main.mbt](../../web/main/main.mbt) 的 `schedule_reconnect`），`retryable = false` 就停止并展示原因。

## 常见坑

| 症状 | 原因 | 解决 |
| --- | --- | --- |
| 收到 `handshake_required` | 在 `session.hello` 之前发了业务事件 | 连接建立后第一帧必须是 hello |
| 收到 `unsupported_version` | 主版本不兼容（patch 级差异兼容） | 升级客户端或网关到同一主版本 |
| 收到 `audio_format_unsupported` | 上行不是 PCM16 / 16 kHz / 单声道 | 检查重采样与 `sampleRate`、`channels` 字段 |
| 转写越接越长 | 把 `transcript.partial` 当增量追加 | `partial` 是累计文本，整行替换 |
| 回复重叠、声音错乱 | 把 `playback.clear` 当暂停处理 | 丢弃全部待播缓冲，重新排播 |
| 断线后转写和任务「丢了」 | 重连是新会话，网关不做透明重放 | 按新会话重新开始；要持久化就在客户端侧做 |
| 死等不到 `permission.request` | 握手没声明 `realtime.permission` | 见 [client-tasks.md](client-tasks.md) 第 6 步 |

## 下一步

- 需要后台任务与权限：[client-tasks.md](client-tasks.md)
- 想跑真实的 agent 进程：[opencode-acp.md](opencode-acp.md)
