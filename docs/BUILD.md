# 命令行构建与验证

在仓库根目录执行。这里是鸿蒙原生工程，包名为 `app.resound.hmos`。社区版保留 `app.resound.harmony`，两个应用使用不同的沙箱。首次迁移请先备份，保留旧应用和原始备份。

## 工具链

本轮在 macOS 通过命令行构建。工具链使用 HarmonyOS SDK 26.0.1.130（API 26）、ohpm 26.0.1.220、Hvigor 6.26.22 和 DevEco 配套的 JBR。项目的目标 SDK 为 26.0.0，兼容版本为 6.1.1（API 24），自编译原生库面向 arm64-v8a。

将 `ohpm`、`hvigorw`、`java` 加入 PATH，配置好 `DEVECO_SDK_HOME` 和 `JAVA_HOME`。不需要打开 IDE 窗口。标准模型下载使用 Python 3 的标准库，生成 Audio Tiny 参数还需要 NumPy。

录音卡实时解码使用 [Opus 1.6.1](https://www.opus-codec.org/release/stable/2026/01/14/libopus-1_6_1.html)。SDK 自带 CMake 3.28 可用。首次原生构建由 `entry/src/main/cpp/opus.cmake` 获取固定版本源码、核对 SHA-256 并静态链接。离线构建提前将环境变量 `TAOSHENG_OPUS_ARCHIVE` 设为本机 `opus-1.6.1.tar.gz` 的绝对路径，校验值相同。

短句分人复用 sherpa_onnx 自带的 ONNX Runtime。CMake 首次配置时获取固定版本 1.16.3 的公开 C 头文件并校验 SHA-256，无需另装推理库。离线构建可将环境变量 `TAOSHENG_ORT_HEADER` 设为本机 [onnxruntime_c_api.h](https://github.com/microsoft/onnxruntime/blob/v1.16.3/include/onnxruntime/core/session/onnxruntime_c_api.h) 的绝对路径。缓存和下载文件不入库。

## 准备 TaoSheng Audio Tiny

在首次运行 Hvigor 前，用 Python 3.12 和 NumPy 1.26.4 从[匹配的 Android 源码](https://github.com/0xCoach/TaoSheng/tree/b45a5ac7dffa64b0a338f1a2de3f7654a9892322)准备本机文件。将下方路径换为该版本源码根目录。可用 `--headers` 指定 ONNX Runtime 1.16.3 的离线 C++ 头文件目录。

```sh
python3 -B scripts/prepare_tiny.py --android /path/to/TaoSheng
```

脚本校验推理源码、模型、参数及声明，生成的文件不入库。运行时每个工作线程独立使用 Tiny，失败后回退 Zipformer Small。省略此步骤的干净构建只含 Zipformer Small。含 Tiny 的版本构建完成后执行 `python3 -B scripts/check_hap.py --require-tiny`，防止遗漏原生引擎或模型。

## 构建含本机模型的调试包

```sh
ohpm install --all
python3 -B scripts/fetch_models.py
python3 -B scripts/fetch_models.py --check
hvigorw assembleHap --no-daemon
python3 -B scripts/check_hap.py
```

输出文件为 `entry/build/default/outputs/default/entry-default-unsigned.hap`。检查其他包时给 `check_hap.py` 传入 HAP 路径。脚本读取包内的应用标识、主模块、卡片、arm64 运行库，对照下载清单逐个校验模型的长度和 SHA-256。

- 默认准备 6 个模型、配套词表与标签、麒麟双档加速文件、许可和一段[涛声 Android 的 3 秒合成测试音](https://github.com/0xCoach/TaoSheng/blob/08ea8f92d9d82aa62e001fe92e6987870d6a42b9/app/src/main/assets/asr-test.wav)。模型覆盖 SenseVoice、Paraformer、说话人分段、环境声音、Silero VAD 和 CAM++。旧工程可单独执行 `python3 -B scripts/fetch_models.py --only asr-sample` 补齐自检样音。`--cache-dir` 指定压缩包缓存目录，已解压的文件放在模块的 `resources/rawfile` 下。下载异常时按需使用 `--only sensevoice` 等选项。
- 只编译时可以省略模型下载，但这样的包不能用于本机识别验收。旧工程可以执行 `python3 -B scripts/fetch_models.py --only kirin` 补齐加速文件和许可。脚本读取固定版本的 14 个分片，先逐片校验，再按通用、短句的顺序合并并校验整体摘要。缓存位于 `--cache-dir` 下的 `q8-v1`。请将旧版 `.om` 文件留在资源目录外。模型来源与许可见[第三方声明](../THIRD_PARTY_NOTICES.md)。
- 模型、签名、个人配置和 HAP 保持在本机。Git 中的 `signingConfigs` 为空。构建成功后还需要单独签名，才能在真机上验证。

## 选择签名和设备

要生成 Release 模式的未签名 HAP，先按上面的步骤准备依赖与模型，再执行以下命令。默认输出路径与 Debug 一致，要保留两份时请在切换模式前另存上一份。

```sh
hvigorw assembleHap --mode module -p module=entry@default -p product=default -p buildMode=release --no-daemon
python3 -B scripts/check_hap.py --require-tiny
```

- 自有手机用[调试证书和调试 Profile](https://developer.huawei.com/consumer/cn/doc/app/agc-help-cert-faq-0000002329508280/)，确认包名和设备 UDID 匹配。请勿交换私钥或在公开讨论中贴出设备 ID。
- [华为云调试](https://developer.huawei.com/consumer/cn/doc/app/agc-help-clouddebug-debugapp-0000002289629821/)接受已签名的 Debug 或 Release 包。没有本地手机时可由发布负责人按[华为无真机签名指引](https://developer.huawei.com/consumer/cn/doc/harmonyOS-faqs/appgallery-kit-faq-0032/)处理。开发者中心的应用注册、签名和上架是独立步骤。
- 先看设备的 API Level。相同型号有不同系统版本，请选择 API 24 及以上的 arm64 手机。备份、AAC 转码、存储扫描和录音统计用到 API 24 的 `taskpool.Configs`。低版本适配须一并考虑超时和中断行为。

## 只验证改动影响的功能

在没有本地大文件的源码目录运行 `python3 -B tests/test_privacy_guards.py`。这项检查会扫描目录中的文件，最好在下载模型前运行。其余脚本按改动选用。

| 修改范围 | 现有检查 |
| --- | --- |
| 录音落盘与中断恢复 | `tests/test_durable_write.py` |
| 后台任务和位置开关 | `tests/test_location_longtask.py` |
| 定时整理 | `tests/test_digest_schedule.py` |
| 标注和回听 | `tests/test_label_playback.py` |
| 录音导入、目录和系统分享 | [导入检查与设备验证](IMPORTS.md) |
| 短句分人、音频复用、环境声音与夜间调度 | `node --test tests/audio_performance.test.mjs tests/npu_route.test.mjs` |
| 时间线与原话 | `node --test tests/content_layout.test.mjs tests/raw_links.test.mjs` |
| 转写自检 | `node --test tests/asr_check.test.mjs`（Node.js 24 或更新版本） |

这些脚本主要检查源码约束和状态模拟。涉及麦克风、锁屏、系统卡片或硬件时，单列设备型号、系统版本、实际动作和结果。使用签名包和虚构样本，避免把私人录音、账号、备份和真实密钥带入共享设备。

本轮建议先在一台设备上完成首次授权、聆听、切页、锁屏、返回、停止和回听。切换夜间监测后确认能回到普通聆听。设备未提供可用麦克风时，单独记录能验证的界面和文件导入，再由持有实机的维护者补测采集。其他平台事项见[鸿蒙经验](HARMONY_NOTES.md)。
