# 第三方组件与模型声明

本仓库中的鸿蒙原生代码与资源遵循仓库根目录的 `LICENSE.md`（FSL-1.1-MIT）。以下第三方组件、模型与数据按各自许可证分发，特此声明。

## 随源码分发的资源

| 资源 | 位置 | 许可证 / 说明 |
| --- | --- | --- |
| 同音词词表 `common-words.txt`、`readings.txt`、`tiny-single.txt` | `entry/src/main/resources/rawfile/homophones/` | 来自上游 TaoSheng，沿用 jieba（MIT）、pinyin-data（MIT）、TinyPinyin（Apache-2.0）、aho-corasick（Apache-2.0）的许可；许可证原文随目录附带 |
| 提示词模板 `ask.md`、`digest.md`、`review.md`、`merge.md` | `entry/src/main/resources/rawfile/` | 来自上游 TaoSheng 项目，遵循仓库根目录 `LICENSE.md` |
| 环境音标签表 `class_labels_indices.csv` | `entry/src/main/resources/rawfile/` | 来自 zipformer audio tagging 模型配套标签（`k2-fsa/sherpa-onnx` / `OpenRecode/TaoSheng-models`），随模型按上游模型许可使用 |
| [Opus 1.6.1](https://www.opus-codec.org/release/stable/2026/01/14/libopus-1_6_1.html) | `libtaoaac.so` 中的实时录音设备解码器 | Xiph.Org 等，BSD-3-Clause，[许可原文](entry/src/main/resources/rawfile/licenses/OPUS_LICENSE.txt)随包提供 |
| Silero VAD 许可证原文 | `licenses/SILERO_LICENSE.txt` | MIT License，Copyright (c) 2020-present Silero Team |

## 本地模型（由构建脚本准备，不直接入库）

| 模型 | 来源 | 许可证 / 版权 |
| --- | --- | --- |
| SenseVoice / FunASR（`sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17`） | `k2-fsa/sherpa-onnx` Releases；`OpenRecode/TaoSheng-models` 镜像 | 遵循 FunASR 上游模型许可说明（见 <https://github.com/modelscope/FunASR>） |
| Paraformer zh-small（`sherpa-onnx-paraformer-zh-small-2024-03-09`） | `csukuangfj/sherpa-onnx-paraformer-zh-small-2024-03-09`；`k2-fsa/sherpa-onnx` Releases | 遵循 FunASR / Paraformer 上游模型许可 |
| Pyannote segmentation 3.0（`sherpa-onnx-pyannote-segmentation-3-0`） | `k2-fsa/sherpa-onnx` Releases | MIT License，Copyright (c) 2022 CNRS |
| TaoSheng Audio Tiny | 涛声自训，`scripts/prepare_tiny.py` 从对应的 Android 源码准备 | 随包保留 `taosheng-tiny/NOTICE.txt` 和 `taosheng-tiny/EfficientAT-LICENSE.txt`（EfficientAT 使用 MIT 许可） |
| Zipformer audio tagging（`zipformer-small-2024-04-15`） | `OpenRecode/TaoSheng-models` 镜像；`k2-fsa/sherpa-onnx` Releases | 遵循上游音频标签模型卡许可（k2-fsa/sherpa-onnx） |
| 3D-Speaker CAM++（`campplus.onnx`） | 上游 `0xCoach/TaoSheng` 仓库 `app/src/main/assets/voiceprint/campplus.onnx` | Apache License 2.0（3D-Speaker / 涛声上游随包） |
| Silero VAD（`silero_vad.onnx`） | 上游 `0xCoach/TaoSheng` 仓库 `app/src/main/assets/silero_vad.onnx` | MIT License，Copyright (c) 2020-present Silero Team |

## 运行时依赖

| 组件 | 说明 |
| --- | --- |
| sherpa-onnx HarmonyOS HAR（`sherpa_onnx` 1.13.3） | 本地离线语音识别、VAD、说话人分段与环境音推理；Apache-2.0（k2-fsa/sherpa-onnx） |
| OpenHarmony / HarmonyOS SDK 与 `@ohos/hypium` | 遵循各自随 SDK 附带的许可证 |

## 可选 NPU 模型

SenseVoiceSmall by FunAudioLLM / FunASR, Alibaba Group. [原模型](https://huggingface.co/FunAudioLLM/SenseVoiceSmall) · [FunASR 模型开源协议 v1.1 及 SenseVoiceSmall 说明](https://github.com/QwenAudio/SenseVoice/blob/main/MODEL_LICENSE.md)。

[麒麟离线 OM](https://modelscope.cn/models/OpenRecode/SenseVoiceSmall-Kirin-NPU) 由 [a327173196](https://github.com/a327173196) 基于上述 sherpa-onnx 2024-07-17 版本转换和调优，使用静态 T404 与 T128 两种长度、七段切分及位置编码常量折叠。两组复用应用内词表。涛声加入末层兼容处理和权重复用，构建时将两档加速数据合并为 `kirin/sensevoice.q8`，与 `licenses/SenseVoiceSmall.txt` 一同放入应用资源。

`entry/src/main/resources/rawfile/npu_om/` 与 `npu_om128/` 下的 `.om` 文件是针对特定麒麟设备离线转换的模型，不属于本仓库源码与默认下载内容；如自行生成或分发，请同时遵守原 SenseVoice / FunASR 模型的许可条款。

## 鸿蒙实现来源

鸿蒙应用实现基于 JollyX（[@a327173196](https://github.com/a327173196)）的[首次交接](https://github.com/taosheng-app/taosheng-harmony/pull/6)，源提交 `6d4ed70c7452093313e16029c75ebc6c4bf69b97`。项目接收后保留其作者署名、许可和平台适配记录。功能参照 [TaoSheng Android](https://github.com/0xCoach/TaoSheng)。

`entry/src/main/cpp/sherpa_c_api.h` 对应 sherpa-onnx v1.13.3 的 C API 头文件，保留 Xiaomi Corporation 版权声明。Sherpa-ONNX 使用 [Apache-2.0](licenses/SHERPA_ONNX_LICENSE.txt)，其中的 ONNX Runtime 使用 [MIT](licenses/ONNXRUNTIME_LICENSE.txt)。
