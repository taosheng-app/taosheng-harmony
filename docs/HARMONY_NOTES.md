# HarmonyOS 平台踩坑记录

本文汇总鸿蒙社区版开发与真机验证中踩过、且对后续维护有用的平台经验。只写平台与实现相关结论，不含个人设备、账号或真实数据。

## 1. 后台常驻录音与位置长时任务

- 应用使用 `backgroundModes: ["audioRecording", "location"]` 维持常驻录音，并在位置开关与权限变化时动态同步长时任务模式。
- 鸿蒙上长时任务模式**不适合直接反复 `startBackgroundRunning` 切换**：先请求 `audioRecording,location` 更新模式；如果热更新失败，再停旧任务、重建任务并重新启动，避免两个任务并存或录音中断。
- 通知/权限回调丢失时，用看门狗周期兜底同步期望模式（位置开启且已授权才带 `location`，否则只保留 `audioRecording`）。
- 位置记录保存在本机。开启地名查询后，逆地理编码可能请求用户配置的服务或系统服务。日志不要输出经纬度和地名。锁屏后的定位连续性依赖系统长时任务策略，机型差异较大，改动相关逻辑后应在多机型回归。
- 相关自测：`tests/test_location_longtask.py`。

## 2. 代理提醒 1700002：不是配额超限，而是能力未放行

- `reminderAgentManager.publishReminder()` 返回 `1700002: The number of reminders exceeds the limit.` 时，常见原因并不是通知数量超限。真机 hilog 里可以看到 `VerifyCloudCapability failed ... capability = reminder_capability`：调试签名 Profile 未包含代理提醒云侧能力，即使声明了 `ohos.permission.PUBLISH_AGENT_REMINDER` 也会被系统拒绝。
- 因此实现上保留代理提醒通道与冷却重试，同时提供系统级兜底：在**独立的本地日历账户**（如「涛声待办」）创建带 `reminderTime: [0]`、`enableReminder: true` 的日程。不要写入用户默认日历或云同步日历，避免污染用户原有日程。
- 日历权限只在用户主动开启/保存强提醒时申请；回前台只做静默同步，不弹权限框。待办完成、删除、改期、取消强提醒时要同步删除或更新兜底日程。
- 若未来换成在 AGC 开通了 `com.huawei.service.notification.agentreminder` 能力的正式签名 Profile，代理提醒可自动恢复；届时要把兜底日历日程清掉，避免双响。
- 系统免打扰/睡眠模式或设备振动模式会改变最终响铃/震动表现，这属于系统策略，不是应用提醒未排上。

## 3. 本地 ASR 与麒麟 NPU（可选加速）

- 默认路径是 CPU ONNX（sherpa-onnx SenseVoice / Paraformer 等）；CPU 小模型不随仓库分发，由 `scripts/fetch_models.py` 下载校验。
- 麒麟生产转写走 CANN Kit / HiAI 的离线 OM（`OH_NN*`，设备名通常为 `HIAI_F`），模型被拆为固定形状 chunk（如 404 帧、运行时上限 23.5s）。OM 依赖特定机型/固件并体积极大，不在仓库分发；缺少时本地转写必须自动回退 CPU，不能静默失败。
- 设置 → 语音转写 → 本地 → 自动识别。检测到 HIAI_F 后显示可选下载。应用按需从[魔搭](https://modelscope.cn/models/OpenRecode/SenseVoiceSmall-Kirin-NPU)取通用模型和可选短句加速，每个分片先下载到临时文件，经长度与内置 SHA-256 校验后再改名。重试复用已验证分片。下载后预留 2 GB 给更新和录音，模型不参与备份。设置 → 存储空间 → 离线模型可移除短句加速或两组模型。下一次转写按当前模型重新选择引擎。
- 新下载使用 `q8-v1`。通用约 5.4 MB，短句另加约 4.8 MB。两者共用随包的 SenseVoice INT8 权重。加载时逐片还原浮点 OM 并核验摘要，应用不写出完整 OM。设备驱动决定运算精度和内存占用。旧版完整 OM 可继续使用，旧版短句包与原通用包配套。若要换用小包，先在存储空间移除旧的 NPU 模型，再重新下载。
- 复现加速文件需要 Python、NumPy 和 ONNX。运行 `python3 scripts/kirin_q8.py <含两个原始OM目录的路径> <model.int8.onnx路径> <仓库外输出目录>`。脚本检查输入摘要、量化参数、图分片和还原结果。打包时保留基础 ONNX 的直接读取能力。
- 社区原版只在华为 YEW-AL80、Kirin 8020A、HarmonyOS 7.0.0.130 验证。HIAI_F 表示设备提供后端，加载成功与实际使用需分别确认。先用通用模型运行样音，再决定是否下载短句加速。
- 如需随包验证，基础包为 `resources/rawfile/npu_om/sv_chunk0.om` 至 `sv_chunk6.om`（T404，937,776,562 字节），支持全部句长，超长录音分段。可选的 `npu_om128/` 使用相同文件名（T128，937,158,322 字节），仅优化短句。词表与标准 SenseVoice 包共用。使用 `python3 scripts/check_hap.py --npu-sha256 SHA256SUMS` 核对原始提供者的校验清单，行格式为 `<64 位 SHA-256>  npu_om/sv_chunk0.om`。大小相同不能证明两个文件相同。工具不上传或下载任何文件。
- 日常使用选择本地 SenseVoice 和自动识别说话语言。显式语种、轻量中文、模型缺失或设备不兼容均保留 CPU 路径。界面测试使用随包的合成样音，显示本次实际返回的推理后端。
- 默认编译逐片要求 NPU 独占且不允许驱动混合回退。若通用模型不满足要求，工作线程直接改用随包 CPU 模型，不再加载短句档。若仅短句档失败，仍使用通用档。这样可以避免混合执行耗时过长和双档同时加载时的内存峰值。
- 仅在隔离的内部验收构建开启现有调试钩子，冷启动执行 `hdc shell aa start -b app.resound.hmos -a EntryAbility --ps localtest npu_verify`。`npu_verify` 用固定样音，要求各分片请求并读回仅选 NPU 和禁用回退的编译选项，拦截工作线程的 CPU 兜底。查看本次 `npu_verify`、`sv_npu_route` 和 `local_asr_done`，核对耗时、结果与同一样音 CPU 文本。缺设备、模型、加载失败、推理失败、空文本均不得判通过。调试钩子在公开构建中保持关闭。
- [CANN Kit 设备顺序和回退选项](https://developer.huawei.com/consumer/en/doc/harmonyos-references/cannkit/)在编译阶段生效。离线 OM 是否实际由 NPU 执行还应在相同机型和系统版本上结合运行时性能轨迹核对。音频预处理和解码仍会用到 CPU。
- 适配新机型时的关键坑：**OM 能构建、能加载不代表数值正确**。曾遇到位置编码的 `Range → Exp → Sin/Cos` 子图在 NPU 上从某一行开始崩坏（±65504 饱和/清零），最终转写表现为末尾丢句、重复或乱码。
- 可靠流程：先用 ONNX Runtime CPU FP32 跑出参考与中间张量；用 Identity 临时暴露中间节点，逐层对比 `cos/rel/maxdiff` 定位首个崩坏算子；对输入无关、可静态求值的分支（位置编码、固定 mask、词表常量等）做**常量折叠**再转 OM；改图前后必须先过 ORT bit-identical，真机 NPU 对比 FP32 参考达到 `cos ≥ 0.999` 且关键 row 无饱和，再看最终文本。
- 生产代码不保留诊断 dump/动态输出名兜底；模型兼容重试后仍失败或单块推理失败时记录原因并回退 CPU。日志只保留 `src=npu/cpu`、加载耗时、chunk 数等必要信息，不打印转写原文。

### 部分麒麟设备的 CTC 输出层兼容处理

Mate 80 Pro 和 Mate 80 Pro Max 风驰上，原版最后一片的广播加法可能出现 `Add ProduceTiling failed`。原图构建成功的设备继续使用原图。只有第七片的 `OH_NNCompilation_Build` 返回 `OH_NN_FAILED` 时才尝试兼容图。该返回码不特指加法失败。

社区转换版将偏置和矩阵连续存放。兼容图用 PadV2 在隐藏向量前补 1，以 `[1, x] × [b; W]` 计算 `xW + b`，保留原词表与输出名。T404 与 T128 分别固定原文件和结果的 SHA-256。临时副本随编译结束释放，不写回模型目录。日志 `sv_npu_ctc_fold loaded` 表示该分片加载成功。若校验或编译失败，仍沿用原有串行重试和 CPU 兜底，严格验收禁止 CPU 兜底。

模型维护时用包含 `npu_om` 和 `npu_om128` 的本地目录复核。生成器只处理已核验的社区版本，换模型时需要重新核对偏置、矩阵、常量 1、图布局和新旧摘要，禁止仅替换摘要。以下命令仅校验，显式传入 `--write` 才更新描述符。Linux 主机编译测试时另加 `-lcrypto`。

```sh
python3 scripts/kirin_ctc.py "$MODEL_ROOT"
c++ -std=c++17 -Ientry/src/main/cpp tests/kirin_ctc_host.cpp -o "$TMPDIR/kirin_ctc_host"
"$TMPDIR/kirin_ctc_host" "$MODEL_ROOT"
```

## 4. 权限与后台行为

- 常用权限：麦克风、后台运行、通知、粗略/精确位置、日历读写、加速度计、网络状态。位置用于「位置足迹」；麦克风与后台运行为常驻录音必需。
- 权限被拒或系统回收后，功能应降级并给出明确提示，不要崩溃或反复弹窗；回前台时只静默同步已有授权，不主动弹权限框。
- App 被系统杀后，闹钟式强提醒、桌面卡片等能力依赖系统调度；验证时要区分「应用被杀」与「系统免打扰/省电策略」的影响。

## 5. 数据写入与恢复

- 关键 JSON、状态、会话元数据与索引统一走原子写（先写临时文件再 `rename` 或原子替换），不要直接以截断模式覆盖最终文件；异常中断时宁可保留旧文件，也不要写入半个文件。
- 录音片段先写 `.recording`，累计 1 秒人声时同步到磁盘并写确认标记，收尾时改为 `.pcm`。启动恢复中遇到文件冲突或读写失败，保留已确认的录音供重试。睡眠音频继续使用原有分块机制。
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
- 测试结束后恢复原先的设置和录音状态，不要在测试前未录音的设备上留下运行中的采集。云真机结束前清除测试资料并释放设备。
