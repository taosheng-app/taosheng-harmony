# 涛声 · HarmonyOS

涛声的鸿蒙原生客户端，使用 ArkTS、ArkUI 和 C++。项目正在接收初始实现，尚无可安装的正式版本。

## 开发与交接

| 分支 | 用途 |
| --- | --- |
| [main](https://github.com/taosheng-app/taosheng-harmony/tree/main) | 新版原生客户端的开发主线 |
| [community](https://github.com/taosheng-app/taosheng-harmony/tree/community) | 接收初始工程，持续维护社区版、修复问题和开发新功能 |

感谢 [@a327173196](https://github.com/a327173196) 在 [TaoSheng #127](https://github.com/0xCoach/TaoSheng/pull/127) 中提交鸿蒙初始实现，覆盖录音、本机转写、睡眠监测和备份导入等功能。

首次迁入请阅读[交接步骤](CONTRIBUTING.md#initial-import)。社区版改动向 `community` 提交 PR，重构版改动向 `main` 提交 PR。首次工程合入后会用标签 `community-initial` 标记交接版本，两个分支可独立开发。合入前请阅读并签署 [CLA v2.1](CLA.md)，其中包含无偿转让代码著作财产权的条款。

项目采用 [FSL-1.1-MIT](LICENSE.md)。第三方组件和模型依各自许可使用。请通过[安全报告说明](SECURITY.md)反馈敏感问题。

[English](README_EN.md)

[维护与交接](docs/GOVERNANCE.md)
