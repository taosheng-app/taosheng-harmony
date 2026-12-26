# 涛声 · HarmonyOS

涛声的鸿蒙原生客户端，使用 ArkTS、ArkUI 和 C++。从「今天」查看记录，回听原话，用「问问」查找线索，在「记忆」和「待办」里整理后续事项。保留鸿蒙版的环境声音、夜间睡眠和桌面卡片等功能。

当前为 `0.1.0` 开发版本，包名 `app.resound.hmos`。社区版 `app.resound.harmony` 使用独立的数据目录。尚未发布正式安装包。

## 开始开发

- [命令行构建和模型校验](docs/BUILD.md)
- [模块入口和维护顺序](docs/ARCHITECTURE.md) · [用户流程对照](docs/PARITY.md)
- [语言与提示词维护](docs/LANGUAGES.md)
- [鸿蒙平台经验](docs/HARMONY_NOTES.md) · [第三方声明](THIRD_PARTY_NOTICES.md)

## 开发与交接

| 分支 | 用途 |
| --- | --- |
| [main](https://github.com/taosheng-app/taosheng-harmony/tree/main) | 新版原生客户端的开发主线 |
| [community](https://github.com/taosheng-app/taosheng-harmony/tree/community) | 持续维护社区版、修复问题和开发新功能 |

感谢 [@a327173196](https://github.com/a327173196) 在 [TaoSheng #127](https://github.com/0xCoach/TaoSheng/pull/127) 中提交鸿蒙初始实现，覆盖录音、本机转写、睡眠监测和备份导入等功能。

社区版改动向 `community` 提交 PR，重构版改动向 `main` 提交 PR。[首次交接 #6](https://github.com/taosheng-app/taosheng-harmony/pull/6) 已归档至 [community-initial](https://github.com/taosheng-app/taosheng-harmony/tree/community-initial)，两个分支独立开发。合入前请阅读并签署 [CLA v2.1](CLA.md)，其中包含无偿转让代码著作财产权的条款。

项目采用 [FSL-1.1-MIT](LICENSE.md)。第三方组件和模型依各自许可使用。请通过[安全报告说明](SECURITY.md)反馈敏感问题。

[English](README_EN.md)

[维护与交接](docs/GOVERNANCE.md)
