# HarmonyOS 平台踩坑记录

本文汇总鸿蒙社区版开发与真机验证中踩过、且对后续维护有用的平台经验。只写平台与实现相关结论，不含个人设备、账号或真实数据。

## 1. 后台常驻录音与位置长时任务

- 应用使用 `backgroundModes: ["audioRecording", "location"]` 维持常驻录音，并在位置开关与权限变化时动态同步长时任务模式。
- 鸿蒙上长时任务模式**不适合直接反复 `startBackgroundRunning` 切换**：先请求 `audioRecording,location` 更新模式；如果热更新失败，再停旧任务、重建任务并重新启动，避免两个任务并存或录音中断。
- 通知/权限回调丢失时，用看门狗周期兜底同步期望模式（位置开启且已授权才带 `location`，否则只保留 `audioRecording`）。
- 位置只在本地保存，不上传；日志不要输出经纬度。锁屏后的定位连续性依赖系统长时任务策略，机型差异较大，改动相关逻辑后应在多机型回归。
- 相关自测：`tests/test_location_longtask.py`。

## 2. 代理提醒 1700002：不是配额超限，而是能力未放行

- `reminderAgentManager.publishReminder()` 返回 `1700002: The number of reminders exceeds the limit.` 时，常见原因并不是通知数量超限。真机 hilog 里可以看到 `VerifyCloudCapability failed ... capability = reminder_capability`：调试签名 Profile 未包含代理提醒云侧能力，即使声明了 `ohos.permission.PUBLISH_AGENT_REMINDER` 也会被系统拒绝。
- 因此实现上保留代理提醒通道与冷却重试，同时提供系统级兜底：在**独立的本地日历账户**（如「涛声待办」）创建带 `reminderTime: [0]`、`enableReminder: true` 的日程。不要写入用户默认日历或云同步日历，避免污染用户原有日程。
- 日历权限只在用户主动开启/保存强提醒时申请；回前台只做静默同步，不弹权限框。待办完成、删除、改期、取消强提醒时要同步删除或更新兜底日程。
- 若未来换成在 AGC 开通了 `com.huawei.service.notification.agentreminder` 能力的正式签名 Profile，代理提醒可自动恢复；届时要把兜底日历日程清掉，避免双响。
- 系统免打扰/睡眠模式或设备振动模式会改变最终响铃/震动表现，这属于系统策略，不是应用提醒未排上。

## 3. 本地 ASR 与麒麟 NPU（可选加速）

- 默认路径是 CPU ONNX（sherpa-onnx SenseVoice / Paraformer 等）；CPU 小模型不随仓库分发，由 `scripts/fetch_models.py` 下载校验。
- 麒麟 NPU 路径使用 MindSpore Lite / HiAI 的离线 OM（`OH_NN*`，设备名通常为 `HIAI_F`），模型被拆为固定形状 chunk（如 404 帧、运行时上限 23.5s）。OM 依赖特定机型/固件并体积极大，不在仓库分发；缺少时本地转写必须自动回退 CPU，不能静默失败。
- 适配新机型时的关键坑：**OM 能构建、能加载不代表数值正确**。曾遇到位置编码的 `Range → Exp → Sin/Cos` 子图在 NPU 上从某一行开始崩坏（±65504 饱和/清零），最终转写表现为末尾丢句、重复或乱码。
- 可靠流程：先用 ONNX Runtime CPU FP32 跑出参考与中间张量；用 Identity 临时暴露中间节点，逐层对比 `cos/rel/maxdiff` 定位首个崩坏算子；对输入无关、可静态求值的分支（位置编码、固定 mask、词表常量等）做**常量折叠**再转 OM；改图前后必须先过 ORT bit-identical，真机 NPU 对比 FP32 参考达到 `cos ≥ 0.999` 且关键 row 无饱和，再看最终文本。
- 生产代码不保留诊断 dump/动态输出名兜底；加载/单块失败一律记录原因并回退 CPU。日志只保留 `src=npu/cpu`、加载耗时、chunk 数等必要信息，不打印转写原文。

## 4. 权限与后台行为

- 常用权限：麦克风、后台运行、通知、粗略/精确位置、日历读写、加速度计、网络状态。位置用于「位置足迹」；麦克风与后台运行为常驻录音必需。
- 权限被拒或系统回收后，功能应降级并给出明确提示，不要崩溃或反复弹窗；回前台时只静默同步已有授权，不主动弹权限框。
- App 被系统杀后，闹钟式强提醒、桌面卡片等能力依赖系统调度；验证时要区分「应用被杀」与「系统免打扰/省电策略」的影响。

## 5. 数据写入与恢复

- 关键 JSON、状态、会话元数据与索引统一走原子写（先写临时文件再 `rename` 或原子替换），不要直接以截断模式覆盖最终文件；异常中断时宁可保留旧文件，也不要写入半个文件。
- 录音片段 spool、睡眠 chunk 等先写 `.part` 临时文件，完整关闭后再改名；启动时扫描并恢复未完成段。
- 读取失败时不要用空数据回写覆盖原文件，避免二次丢数据。
- 相关自测：`tests/test_durable_write.py`。

## 6. 调试入口与日志隐私

- 内部真机自测的 `--ps ...` 参数（`selftest`、`origflow`、`crashprobe`、`spooltest` 等）、hilog 分块回放和 `.eml` 调试落盘统一由 `core/Runtime.ets` 的 `allowDebugHooks` 控制，默认 `false`。发布和提交前必须保持关闭；本地自动化验收临时打开后要还原。
- 日志默认不得写转写原文、位置经纬度、密钥或完整诊断正文；只记录长度、数量、状态、耗时等元信息。用户主动导出高级诊断时再生成文件。
- 相关守卫：`tests/test_privacy_guards.py`。

## 7. 包名、签名与桌面卡片

- 社区版默认包名 `app.resound.harmony`，与 Android 版 `app.resound` 不冲突；`main` 重构版使用 `app.resound.hmos`。
- `AppRestart`、`BuildInfo`、提醒/卡片等入口从运行时或 `BuildInfo.bundle()` 取当前包名，不要写死开发包名，改 `AppScope/app.json5` 后即可生效。
- `build-profile.json5` 的 `signingConfigs` 必须为空；不要把 `.p12/.p7b/.cer`、口令、证书路径提交进仓库。
- 桌面卡片 `CaptureFormAbility` 通过 `action: 'message'` 回调，不对外导出；卡片按钮动作由 App 页面消费后执行，不要在卡片 Ability 里直接启动长时任务。

## 8. 真机自动化提示（hdc / uitest）

- 安装：`hdc install -r <已签名 HAP>`；覆盖安装前可先 `hdc shell aa force-stop <bundle>`，直达页用 `--ps page <值>`（需先强停再启动才生效）。
- 布局与点击：`hdc shell "uitest dumpLayout -p /data/local/tmp/x.xml"` 导出后用 `hdc file recv` 拉回；按 `bounds` 中心点 `uitest uiInput click x y`，优先点可点击的父容器而不是文字节点。
- `uitest uiInput` 不支持组合键；`keyEvent` 仅支持 `Back/Home/Power` 等。截图用 `snapshot_display -f /data/local/tmp/x.jpeg`（后缀需 `.jpeg`），自动熄屏后画面可能是壁纸，先唤醒并上滑解锁后再截图。
- 自动化测试结束必须把 App 拉回首页并确认录音已开始（若测试中改过任何设置/开关，先记录原值并逐项恢复回读），避免把调试页留作根页面或遗漏录音。

## 9. 通话并发录音：静音打断与结束后恢复

2026-12-27 微信语音实测复盘：麦克风权限可以同时被多个应用请求/授予，但真实采集能否并行由系统音频焦点与并发策略决定。

### 根因与系统边界

- 微信发起语音通话时，以 `OHAudioCapturer`（`sourceType: VOICE_COMMUNICATION`、会话类型 `primary_mmap_voip`）申请麦克风；Audio Framework 判定普通录音流与通话流不能混音（焦点冲突日志：`No app in mic whitelist`、`Two Stream Cannot Mix`），给涛声当前录音流下发 `InterruptHint.STOP`（3，永久失去焦点），采集状态 `RUNNING → STOPPED`。
- 旧实现未监听 `audioInterrupt`，应用侧 `running` 仍为 true、界面仍显示录音，但 `readData` 不再回调，`samples`/`reads` 冻结，看门狗持续累计 `watchdog_mic_stall_ms`。
- 通话是最高优先级敏感场景，系统禁止普通应用在通话期间采集真实麦克风；系统内录（API 26）也会过滤通话等隐私流。因此**不能录到通话内容或通话期间的环境真实声音**，只能让应用在系统给出静音流时保持会话活着，并在通话结束后自动恢复有声录音。

### 官方能力与选择

- API 20+：`AudioCapturer.setWillMuteWhenInterrupted(true)`，被打断时进入静音录制而非停止。
- API 24+（推荐）：在 `createAudioCapturer` 之后、`start()` 之前调用 `setIndependentAudioSessionStrategy({ concurrencyMode: CONCURRENCY_DEFAULT }, AudioSessionBehaviorFlags.MUTE_WHEN_INTERRUPTED)`。被通话抢占时系统不再 STOP 流，而是持续给静音数据帧，并通过 `on('audioInterrupt')` 发送 `INTERRUPT_HINT_MUTE(6)`；通话结束后发送 `INTERRUPT_HINT_UNMUTE(7)` 并自动恢复有声数据。若在运行中修改策略，需要重新 `start()` 才生效。

### 实现口径

- `core/Recorder.ets` 的 `init()` 优先配置独立会话 `MUTE_WHEN_INTERRUPTED`，失败回退 `setWillMuteWhenInterrupted(true)`，并打印 `mic_mute_mode=session_mute|will_mute|none` 便于真机核对；同时监听 `audioInterrupt`。
- 收到 `MUTE`/`PAUSE` 置 `systemMuted=true` 并记录开始时刻与次数；`UNMUTE` 清除并累计缺口；`PAUSE` 模式的 `RESUME` 主动 `start()` 继续出帧；`STOP` 不当作可恢复静音，退出静音占位交给看门狗按真正停顿处理。
- `handle()` 在 `systemMuted` 时仍推进 `samples`/`seq` 与时间轴，但把 PCM 强制清零并累计 `muteSamples`，确保静音帧不会触发 VAD、转写或声纹；`samples` 持续增长也让录音时间轴不出现空洞。
- 常驻采集 `keeperRecorder` 和独立录音的 `Recorder` 都挂 `onMicGap`：通过 `auto.log` 记录 `mic_gap_begin` / `mic_gap_end`（含 reason、atMs/gapMs、是否共享、是否当前录音），hilog 对应 `mic_muted` / `mic_unmuted` / `mic_gap_*`。
- 心跳新增 `muted`、`muteMode`、`muteGaps`、`muteMs`、`muteSamples` 字段和 `hb_muted` 日志；看门狗在 `systemMuted` 时跳过麦克风停顿计数与重建，恢复瞬间重置 `lastPcmAt`，避免把预期静音误报为卡死。
- 真机实测（2026-12-27，HarmonyOS API 26）：微信语音通话占用时 `session_mute` 收到 `MUTE(6)`，持续静音约 480.8 秒，期间 `samples` 每分钟约 96 万增长、`muted=true`、PCM 全零（`pcm_dbfs=-180.0`）、`watchdog=0`；挂断后同一进程/会话收到 `UNMUTE(7)`，记录 gap 480777ms，下一拍心跳 `muted=false`、`samples` 继续增长（`muteSamples` 冻结在静音段末值）、`watchdog=0`，`pcm_dbfs` 恢复约 -48~-51 dBFS、`pcm_peak` 0.015~0.045，无需重启 App 或重开录音。
- 限制：不同 HarmonyOS 版本/机型的三方通话与系统策略可能有差异，修改相关逻辑后需真机回归：通话中 `samples` 持续增长、`muted=true`、`watchdog` 不增、`auto.log` 有 gap 记录；通话结束后 `muted=false` 且 PCM 电平恢复。不要把真实通话音频、日志原文或设备信息提交到仓库。
- 代价：静音期间按 16kHz/mono/S16LE 写入等长零帧以保持时间轴，约 115MB/小时；超长通话需关注存储占用，后续可考虑用 gap 元数据替代落盘零帧。
- 相关自测：`tests/test_call_mute_recovery.py`。