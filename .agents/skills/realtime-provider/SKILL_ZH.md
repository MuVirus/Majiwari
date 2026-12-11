---
name: realtime-provider
description: 新增或修改 Majiwari 的 realtime 音频/视频 provider 适配器，例如 DashScope、OpenAI 或 Gemini
---

# Realtime provider 适配器

> 严格中文翻译，与 SKILL.md 同步更新。

当在 `realtime/` 下新增 provider，或修改 provider 事件到归一化事件的映射时使用本 skill。

## 1. 先读边界

- `docs/architecture/` —— 为什么 provider 细节止步于适配器。
- `docs/contract/` —— 允许发出的归一化服务端事件。
- 目标 provider 的参考实现：参考项目的 `server/src/voice/providers/` 目录（见 `docs/reference/sources.md`）。

适配器的职责是翻译。它不拥有会话、HTTP、静态文件或客户端 socket。

音频是目前唯一实现的媒体类型。P4 里视频帧复用同一条边界；路线图没到之前不要加视频代码或编解码依赖。

## 2. 定义适配器接口

保持小而明确：

```text
connect(config) -> provider session
send_audio(session, bytes, format)
send_text(session, text)
interrupt(session)
close(session)
events(session) -> normalized event stream
```

某个 provider 需要额外能力时，加可选方法和能力 ID；不要为单个 provider 扩宽公共接口。

## 3. 写代码前先写映射表

对每个 provider 事件记录：

| Provider 事件 | 归一化事件 | 备注 |
| --- | --- | --- |
| … | `transcript.partial` / `transcript.final` | … |
| … | `audio.delta` | 采样率、编码 |
| … | `error` | 契约错误码、retryable |

然后照表实现。reviewer 应能对照它检查覆盖面。

## 4. 钉死 wire 事实

- 输入音频：PCM16、单声道、16 kHz，除非 provider 另有要求。
- 输出音频：记录实际采样率；不要假设与输入一致。
- 分块：适配器接受任意块大小，必要时缓冲。
- 推流节奏：有些 provider 跑服务端 VAD，只有音频实时到达才结束一轮；一次性把整句推过去可能让这轮永远不结束。记录要求的节奏并测试。
- 打断：弄清 provider 是否需要显式 cancel，以及 cancel 之后是否还有过期音频到达。
- 保活：记录 ping/pong 或心跳要求与超时。
- 鉴权：从配置/环境变量读取；绝不记录 key 或带 query token 的完整 URL。

实测连接成功后，把已验证的事实写进 `docs/measured/<provider>.md`。那一页是下一个适配器的参考。

## 5. 错误映射

把 provider 失败映射到契约错误码：

- 网络/超时/5xx → `provider_unavailable`，`retryable = true`
- 401/403/坏 key → `provider_auth_failed`，`retryable = false`
- 畸形请求 → `invalid_event` 或 `audio_format_unsupported`
- 未知 → `internal_error`，`retryable = true`，日志带关联 ID

原始 provider 报文只留在日志里。客户端看到的是契约错误码和不含秘密的人话消息。

## 6. 测试

- 单元测试回放 fixture 里的录制帧，不走网络。
- 断言归一化事件序列，包括打断和关闭。
- 至少断言 auth、timeout、畸形帧三种错误映射。
- 实测冒烟单独跑，用环境变量门控，默认不进 CI。
- fixture 必须脱敏：无 token、无真实用户音频。

## 7. 检查清单

- [ ] provider JSON 永不出 `realtime/`。
- [ ] 新 provider 若启用新行为，加能力条目。
- [ ] 归一化面没变就不动 `docs/contract/`。
- [ ] `docs/measured/<provider>.md` 记录了已验证的 wire 事实。
- [ ] 客户端断开时适配器关闭上游连接。
- [ ] `moon check --target native` 和 `moon test --target native` 通过。
