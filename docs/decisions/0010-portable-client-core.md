# 0010 — 可移植客户端核心：一个协议实现，两个外壳

- 状态：生效｜影响：../../AGENTS.md、../../client/、../../protocol/、../../web/、../design/architecture.md
- 日期：2026-12-03
- 相关：[0005-rabbita-web-client.md](0005-rabbita-web-client.md)、[0001-native-first.md](0001-native-first.md)

## 背景

浏览器客户端把传输、编解码、状态机与 Rabbita 渲染混在 `web/main/` 里：`main.mbt` 既处理 WebSocket 与 WebAudio，又逐字段解析北向事件；`codec.mbt` 因为 `protocol/` 只声明 `native` 而手写了一份 base64。将来加桌面客户端时，这些逻辑会被复制一遍，两份实现迟早漂移。

`protocol/` 只依赖 core 与 core/json，没有任何原生专有 API，声明 `native` 只是历史选择，不是能力限制。

## 决定

1. `protocol/` 的 `supported_targets` 改为 `native+js+wasm`，API 不变。JS 与 wasm 编译已验证；若将来某个 API 被证明只在原生可用，再加平台条件而不是回退整包。
2. 新建 `MuVirus/client` 模块，只放纯逻辑：北向事件的类型化视图、出站信封、`ClientState` 与 reducer、`Transport` trait、目标无关的 base64。不碰 socket、文件、计时器、DOM，也没有 `extern "js"`。
3. 外壳只拥有两件事：传输与渲染。浏览器外壳把客户端状态镜像进 Rabbita 的 `Model`；桌面外壳以后接入同一个状态机，自己提供 socket 与窗口。
4. 浏览器客户端是第一个消费者，行为不变：`session.hello` 仍发协议版本、backend、按需的 agent 与 workspace，权限四个决定与 `session.close` 映射不变。
5. 本轮只做替换，不改布局、状态栏与标签页；那些留给后续阶段。

## 后果

- 协议编解码只有一份实现：`protocol/` 管 wire，`client/` 管客户端视图，两者都不在渲染层。
- `web/main/codec.mbt` 删除；base64 与音频信封进 `client/`，PCM 字节到 WebAudio 的转换仍留在浏览器外壳。
- 新增依赖边 `web/ -> client/ -> protocol/`，`client/` 不依赖 `gateway/`、`realtime/` 或任何运行时。
- 代价：`ClientState` 与 Rabbita `Model` 暂时各存一份渲染字段；后续阶段可以把 `Model` 收敛成纯视图状态。
- 未做：桌面外壳、布局与交互重排。本轮只建立共享核心与第一处接入。
