# 按版本组合功能

构建前修改 [Modules.ets](../entry/src/main/ets/core/modules/Modules.ets) 末尾的排除列表，然后重新构建。仓库默认值为 `new ModuleSet([])`，保留全部模块。每个发行版本只维护一份列表。

| 目标 | 排除列表 | 保留的功能 |
| --- | --- | --- |
| 移除官方服务及其依赖 | `[Part.Official]` | 本机转写、自定义模型、独立反馈 |
| 关闭服务购买及兑换 | `[Part.Purchases]` | 账号、绑定、余额查询、已开通服务 |
| 仅关闭小程序购买 | `[Part.MiniPurchase]` | 账号绑定、其他可用渠道 |
| 关闭微信连接与智能体连接 | `[Part.WeChat, Part.Agent]` | 其他账号服务 |
| 仅保留本地备份 | `[Part.BackupCloud]` | 本地导入、导出和恢复 |

版本配置决定功能是否存在，用户授权由 `Access` 判断。分发渠道与商店适配器接口位于 [StoreBilling.ets](../entry/src/main/ets/core/modules/StoreBilling.ets)。本机功能解锁和账号服务购买各自调用适配器。

关闭模块时保留用户数据。跟随默认来源的转写在已选来源不可用时回到本机，显式指定不可用来源会失败。之前选用的官方整理被停用时暂停处理，避免自动发送给另一家服务。

这些开关控制入口和执行路径。代码、资源和清单权限仍可能包含在安装包里。关闭官方服务后，反馈、更新、自定义模型等独立模块仍可联网。

## 增加模块

1. 在 `Part` 声明稳定标识，在 `ModuleSet` 声明父依赖、路由和请求范围。
2. 同步处理设置、搜索和直接页面入口。共用页面通过 `SettingsEntry.requires` 单独过滤子项。
3. 在实际执行前检查可用性，覆盖后台任务、重试与已保存的旧配置。
4. 用 `node --test tests/modules.test.mjs tests/access.test.mjs` 验证默认组合和关闭组合，再按 [构建说明](BUILD.md) 检查目标版本。
