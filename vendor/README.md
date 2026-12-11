# vendor

本目录存放**直接进入构建的第三方源码**，与 `reference/`（只读设计参考，不进版本库）性质不同。

仓库坚持 MoonBit-native：文档校验、图解析都在 MoonBit 工具链内完成，不引入 npm / Node 工具链。vendoring 是为了让这一点在 Windows 与 CI 上都成立。

| 目录 | 上游 | 版本 | 许可 | 用途 |
| --- | --- | --- | --- | --- |
| `moonbit-community/mermaid/` | https://github.com/moonbit-community/mermaid.mbt | 0.2.1 | MIT（见该目录 `LICENSE`） | `doccheck` 模块用它解析 ` ```mermaid ` 围栏，校验文档里的架构图 |

## 为什么 vendored 而不是走 registry

上游 `moonbit-community/mermaid@0.2.1` 的发布 zip 里混进了一个名为 `*.err` 的条目——内容是作者误打包的 Python traceback 日志，不是源码。Windows 不接受 `*` 作文件名，因此 `moon add` / `moon install` 在 Windows 上必然失败（os error 123）。

vendored 入库让 Windows 开发与 ubuntu CI 走同一条路径，行为一致，也不需要下载。

其余依赖（`moonbit-community/yaml`、`moonbit-community/elk`、`moonbitlang/x`、`moonbitlang/async`）的 zip 干净，仍从 registry 正常下载。

## 更新流程

1. 重新下载上游 zip，**跳过 `*.err` 这类非法文件名条目**。
2. 覆盖 `vendor/moonbit-community/mermaid/`，保留上游 `LICENSE`。
3. 删除上游的 `cmd/` CLI（仓库不需要这个可执行入口）。
4. 在仓库根跑 `moon work sync`——它会把 vendored 包的依赖版本对齐到其它成员。
5. 跑 `moon run doccheck` 确认 30 张图仍全部解析通过，再跑 `moon test --target native` 确认上游自带的 431 个测试仍全绿（它们随包入库，等于一份免费的完整性检查）。

上游的测试文件**保留**在 vendored 副本里：版本是冻结的，测试因此也是冻结的，跑通即证明这份副本可用。

## 规则

- vendored 代码不做本地修改。要改就改上游，再按上面的流程同步。
- 保留上游许可文件与归属声明。
- 新增 vendored 包时在这里补一行，并说明为什么不能走 registry。
