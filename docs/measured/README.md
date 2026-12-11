# 实测事实

`docs/measured/` 只放**实测过的上游事实**：连上去真的收到什么、请求真的长什么样、哪个坑踩过。

这一批页面是写下一个适配器时的参照：照着它抄一遍，少踩一次坑。

延伸阅读：

- 上游怎么接：[../architecture/upstream.md](../architecture/upstream.md)
- 模型能力矩阵：[../reference/realtime-models.md](../reference/realtime-models.md)
- 配置键：[../reference/configuration.md](../reference/configuration.md)
- 设计来源：[../reference/sources.md](../reference/sources.md)

## 目录地图

| 页面 | 这页管什么 |
| --- | --- |
| [dashscope.md](dashscope.md) | DashScope Realtime 的实测 wire：连接、会话配置、音频格式、事件流、归一化映射、function calling、打断 |
| [acp.md](acp.md) | ACP 上游的实测事实：帧序列与超时、通知与事件映射、权限翻译、取消行为、命令解析、与官方规范的逐项对照 |

## 什么是「实测事实」

- **跑过**：页面里的每条结论都来自一次真实的连接或一次真实的调用，不是从文档抄的、也不是从代码推的。
- **可核对**：写清验证环境（版本、协议版本、工具链版本）与核对方式。
- **会过期**：上游会改协议、会长新事件类型、会把型号下线。页面里写明限制与已知的失效点。

## 什么不放这里

| 内容 | 去哪 |
| --- | --- |
| 架构：谁调谁、边界在哪 | [../architecture/](../architecture/) |
| 客户端能依赖什么 | [../contract/](../contract/) |
| 配置键与默认值 | [../reference/configuration.md](../reference/configuration.md) |
| 为什么这么选型 | [../decisions/](../decisions/) |
| 还没验证的猜测 | [../plan/](../plan/) |

## 写新适配器时

实测完按这个顺序落笔：

1. 连接与鉴权：怎么连、怎么认证、错误长什么样。
2. 会话配置：最小可用配置是什么，成功与失败各返回什么。
3. 事件流：一次完整交互的真实顺序，含只用于观测、不产生业务事件的那些。
4. 归一化映射：上游事件到语义事件的对应关系，未知事件怎么处理。
5. 坑：踩过的、别人也会踩的，写清症状与绕法。

然后把页面链进本页的目录地图，并在 [../architecture/upstream.md](../architecture/upstream.md) 里写清这批差异止步在哪一层。
