# ADR 0005：浏览器客户端用 Rabbita 编译到 JS

- 状态：生效｜影响：../../AGENTS.md、../../web/moon.mod、../../moon.work
- 日期：2026-12-02
- 相关：[0001-native-first.md](0001-native-first.md)

## 背景

参考客户端的手写 `web/app.js` 与 `web/pcm-worklet.js` 把浏览器逻辑放在
JavaScript 源文件里，与「仓库以 MoonBit 为唯一实现语言」的方向冲突。需要把这
份客户端改写成 MoonBit 源码，同时保持 wire 事件、能力 ID 和
`docs/contract/` 的承诺不变。

`--target wasm` 是 MoonBit 的可移植路径，但浏览器客户端的必需 API 是
WebAudio、WebSocket、AudioWorklet 与 `navigator.mediaDevices`；这些能力在 wasm
里要么缺失，要么必须再写一层 JS 胶水。为了 wasm 的可移植性而引入手写 JS
胶水，会直接违背这次迁移的目标。

## 决定

1. `web/` 是独立模块 `MuVirus/web@0.1.1`：`preferred_target = "native"`，
   `supported_targets = "js"`；包内浏览器代码全部在 `#cfg(target="js")` 下。
2. 客户端用 `moonbit-community/rabbita@0.17.2` 编写，由 Warren 0.4.6 构建；
   Rabbita 0.15.4 在当前工具链上依赖已弃用的 `hackwaly/moonback@0.8.1`，
   构建失败，因此固定到 0.17.2。
3. 目标是 JS，不是 wasm。JS 只是生成物：`warren build` 把 MoonBit 编译成
   `web/dist/index.js`，并用 evol 压缩；AudioWorklet 入口从 MoonBit 源码编译成
   `web/dist/pcm-worklet.js`。`web/dist/` 被 gitignore，仓库里没有手写
   `.js`/`.ts` 源文件。
4. WebAudio 类通过 `extern "js"` 单行绑定接入，业务判断、PCM 编解码、状态机、
   wire 事件解析和重连退避都在 MoonBit 里。
5. 其余原生模块声明 `supported_targets = "native"`，因此 `moon check
   --target js` 只检查 `web/`，native 的 DoD 不变。

## 后果

- 构建的 JS 产物是生成物，不应手改；静态服务只从 `web/dist/` 读文件。
- 不再维护 `web/app.js` 与 `web/pcm-worklet.js`；浏览器侧改动手改 MoonBit
  源文件后重新构建。
- 客户端比 wasm 更贴近浏览器 API，代价是这份源码不能作为可移植 wasm 复用；
  `protocol/` 仍保持 wasm 可编译。
- 本决定不改变 wire 协议、事件名、能力 ID 或 `docs/contract/` 的任何承诺。
