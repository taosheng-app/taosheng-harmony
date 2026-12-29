# 鸿蒙客户端架构与维护路线

## 两条开发线

本工程沿用 [JollyX 的首次实现](https://github.com/taosheng-app/taosheng-harmony/pull/6)。来源为 `6d4ed70c7452093313e16029c75ebc6c4bf69b97`，交接标签为 `community-initial`。作者和协议记录见[维护与交接](GOVERNANCE.md)。

`community` 可以继续修复和增加功能。迁移时按模块比较后续提交，保留来源、行为说明和已有验证记录。相同逻辑直接沿用，有冲突时先确认数据格式、授权和生命周期，再合入对应模块。避免把两条分支反复整仓合并。

[Android 0.9.5 源码](https://github.com/0xCoach/TaoSheng/tree/948228d060483a077cb1f98b9330a0522ea2a748) 用于核对用户能完成的任务。交互、能耗、权限和硬件适配由鸿蒙实现决定。已有的环境声识别、媒体声过滤、睡眠判断和本机转写继续使用社区版的参数和线程。

## 代码入口

下列路径相对于 `entry/src/main/ets/`。

| 维护目标 | 入口 | 职责 |
| --- | --- | --- |
| 五个页签 | `pages/MainShell.ets` | 管理导航、前后台和页面保活。切换页签时保持当前采集会话 |
| 常驻录音 | `capture/CaptureRuntime.ets`、`core/Recorder.ets` | 共享麦克风、长时任务、位置权限联动与停录保护 |
| 转写与分人 | `capture/AsrMessages.ets`、`capture/SpeakerMessages.ets`、`capture/SpeakerAnalysis.ets` | 统一 UI 和 Worker 的消息格式。分人线程退出时交还转写结果，保留文字 |
| 中断恢复 | `core/SegmentSpool.ets`、`core/SpoolRecovery.ets`、`core/SegmentStore.ets` | 管理临时录音、确认标记、WAV 与待转写任务。队列写入成功后再清理相应暂存 |
| 转写队列 | `core/AsrQueue.ets`、`core/SegmentStore.ets`、`RecordView.transcribeNext` | 导入和重试会改变队首。环境分析、转写和分人完成时按任务 ID 与音频路径更新对应录音，成功写入目标队列后再清理来源记录 |
| 环境与睡眠 | `core/EnvSound.ets`、`core/EnvSoundRules.ets`、`core/NightAuto.ets`、`workers/` | 保留鸿蒙现有分类、媒体过滤和监测路径。涉及规则变化时单独评估 |
| 今天与记忆 | `features/timeline/` | 共用分组、分类、筛选计数和列表数据源。环境声定位和记忆页排序各自由页面管理 |
| 录音设置 | `features/settings/`、`core/RecordingState.ets`、`core/AudioImport.ets` | 状态卡负责显示和发送操作，状态文件、选择的音频副本和队列交给各自的模块 |
| 整理与问问 | `core/Digest.ets`、`core/AskEngine.ets`、`core/AskTools.ets` | 按本机已有数据检索、整理和回到原话 |
| 备份与迁移 | `core/Backup.ets`、`core/OrigRestore.ets`、`core/RestorePending.ets` | 区分鸿蒙备份、Android 数据转换和重启后恢复 |

`RecordView` 仍协调普通录音、自动睡眠和整理调度。`MemoryView` 仍为记忆和待办分别创建实例。后续在修改对应功能时继续拆分，优先消除重复状态和跨页副作用。单纯为了目录统一而迁移经过设备验证的算法，收益较小。

## 事件、外放与待办

下面的行为对照来自 JollyX 的[后续修复](https://github.com/taosheng-app/taosheng-harmony/commit/79da187736d9200ea4a400c8f22594854f1635e1)。原始实现的署名和许可见上方交接记录。

- 整理（`ea7f426`、`3ca74d5`）由 `DigestReply` 校验批内编号和依据，再映射到全天原话。模型返回空结果或整理期间原话被改动时保留已有记录。
- 事件和外放（`f0ccbf7`、`e8653af`）由 `EventRows` 确认成员，`RawLinks` 统一计算首页与原话列表的待整理数。忘记一件事只移除它独占的原话及录音文件。仍有其他原话引用的音频文件整段保留。清空时间段另按时间选择。
- 声纹（`1ebce1e`）只允许有完整合并记录且证据充分的溢出档案参与最终重认，不用它们判断媒体尾句。人工标注在重评与写盘时均受保护。
- 日历（`c4ffd2c`）由 `PhoneCalendar` 串行处理日程和提醒。默认日历允许提醒时优先复用同一时刻的日程。切换前先登记替代提醒，不移除用户设置的提醒。
- 待办（`79da187`）重进时优先显示待确认，否则显示进行中。睡眠（`b8c159a`）的保护计时和页面共用 18 小时上限。重做面板（`3342da4`）沿用已有的 `features/redo` 本地转写及模型选择组件。

## 功能取舍和顺序

1. **先验证连续使用。** 用签名包走一遍聆听、转写、回听、环境声定位和夜间切换。重点观察页面切换、锁屏、停止后麦克风释放，以及中断后有无重复任务。
2. **再验证资料迁移。** 保留已有的文件导入、备份和恢复入口。Android 的分卷格式为 37，鸿蒙能读取相应的状态卷和按天记录。用合成备份核对原话、待办、专题、标注和重复导入。新版设备来源和归属字段需要单独核对，不能只凭格式号判断兼容。
3. **沿用已经具备的功能。** 问问、记忆、待办、专题、寻物、位置、日历、提醒、桌面卡片和自定义服务均已有代码入口。按具体使用问题补齐，记录平台权限与真实设备表现。
4. **单列平台差异。** 文件选择器导入不能替代自动扫描录音目录和通话记录。屏幕时间、按应用细分的外放控制、专用录音硬件要分别确认可用接口、授权方式和设备条件。缺少数据时保留空态，避免展示推算值。

以上为代码范围和维护顺序。实际构建与设备验证分开记录，操作见[构建指南](BUILD.md)。
