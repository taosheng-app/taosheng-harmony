# 维护与交接

[0xCoach](https://github.com/0xCoach) 负责项目方向、代码接收、维护权限及正式发布。欢迎贡献者参与模块维护、问题处理和真机验证。成为维护者不要求固定投入，退出不影响已合入贡献的署名。

## 合入检查

- 核对实际作者、账号及对应授权。签署检查通过后，仍需人工确认第三方依赖、资源来源和许可。
- 首次交接确认 PR 目标为 `community`，对照原提交列明变更范围，记录构建和设备验证状态。
- 保存签署所对应的协议版本、用户 ID、签署评论、PR 与合入提交。首次合入后在合入提交打 `community-initial` 标签并记录完整哈希。保留原始作者和第三方声明。
- 社区版功能和修复持续合入 `community`，新版重构合入 `main`。跨分支迁移在 PR 中关联来源提交、作者和验证结果，避免整仓合并。涉及录音、转写、备份时，用固定样本核对中断恢复、重复处理和数据完整性。
- 签名、发布凭据和私人诊断材料不得放入公开仓库。正式发行由项目负责人管理。

## 首次交接记录

- [PR #6](https://github.com/taosheng-app/taosheng-harmony/pull/6) 由 JollyX（@a327173196）提交，原始提交为 `6d4ed70c7452093313e16029c75ebc6c4bf69b97`。
- `community-initial` 指向合入提交 `c8843a2813be6aec69d15a1c13d5af7fb0658355`。两个提交的文件树一致。
- [签署评论](https://github.com/taosheng-app/taosheng-harmony/pull/6#issuecomment-8095736350) 对应 [CLA v2.1 存档](https://github.com/taosheng-app/taosheng-harmony/blob/a6c6d5c7fc91c69b0e61bfd7995b89ea3095fd61/signatures/harmony-v2.1/cla.json)。
- 作者报告未签名 HAP 构建成功。接收时复跑五组 Python 检查通过，未独立编译或进行模拟器、真机验证。

## 原生工程接入验证

2026-12-27 从 `community-initial` 独立构建社区版源码，随后从原生分支的干净源码构建 `app.resound.hmos` 的 Debug 和 Release 模式 HAP。标准模型已逐项校验入包，五组 Python 检查通过。对照了时间线展示和筛选，用本地文件模拟验证了录音恢复失败后的重试。用合成任务复现并修复了导入录音时原有转写任务误移除新任务的问题。

本轮未生成签名、未运行模拟器或在设备上安装新版。社区作者的设备记录只适用于其验证的版本。构建方式和设备复核范围见[构建指南](BUILD.md)。

## 负责人本人提交

仅限 0xCoach 自己编写、自己提交的线性改动。完成构建和对应验证后，先将相同提交推到 `checks/owner-main`，等待 GitHub Actions 的 `Owner CLA check` 通过，再将该提交快进推送到 `main`。这个临时分支只触发只读的作者核验，不开 PR。检查只读取 GitHub 提交元数据和主分支的豁免规则，核对推送人、每个提交的作者与提交人以及协议版本。任何检查失败都应先解决问题。其他人的贡献、联合署名和合并提交继续走 PR 签署流程。
