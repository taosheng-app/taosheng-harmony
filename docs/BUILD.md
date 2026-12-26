# 构建指南

本文说明如何在 Linux / macOS / Windows 上从干净克隆构建涛声鸿蒙社区版（`community` 分支）。

## 已验证环境

以下环境于 2026-12-26 在本仓库当前提交上实际构建通过：

| 项 | 值 |
| --- | --- |
| DevEco Studio | 26.0.0.865 |
| HarmonyOS SDK | 26.0.0（API 26，SDK 26.0.0.105） |
| 模块配置 | `compatibleSdkVersion: 6.1.1(24)`，`targetSdkVersion: 26.0.0` |
| JDK | DevEco Studio 自带 JBR（`jbr/bin/java`） |
| ohpm / hvigor | DevEco Studio 自带版本 |
| 结果 | `ohpm install --all`、`hvigorw clean --no-daemon`、`hvigorw assembleHap --no-daemon` 均成功，产出未签名 `entry-default-unsigned.hap`（约 57.5 MB） |

> 这不是只针对某一个系统的构建脚本。其他 DevEco / SDK 小版本请以 `build-profile.json5` 中的版本约束为准；如果编译报 API 或 ArkTS 版本不匹配，请先升级 DevEco Studio 与 SDK。

## 1. 获取源码

```bash
git clone --branch community --single-branch https://github.com/taosheng-app/taosheng-harmony.git
cd taosheng-harmony
```

仓库**根目录**就是 HarmonyOS 工程根目录，不要把它放进某个子目录再打开。

## 2. 准备本地模型（可选，但建议）

模型文件体积大、各有许可，不进入 Git。完整功能需要下载约 360 MB 的 ONNX 模型：

```bash
python scripts/fetch_models.py
python scripts/fetch_models.py --check
```

脚本会按固定 SHA-256 校验并支持备用源，细节与模型列表见根目录 [README.md](../README.md#本地模型)。缺少模型时 App 仍可编译安装，但本地转写、声纹、环境音、静音检测等依赖模型的路径会不可用或回退失败，因此提 PR 做真机验证前应补齐模型。

## 3. 安装依赖

```bash
ohpm install --all
```

`ohpm` 位于 DevEco Studio 的 `tools/ohpm/bin/`，如果终端没有直接找到命令，请把它加入 `PATH`，或使用绝对路径。依赖会生成被 `.gitignore` 忽略的 `oh_modules/`，不要提交。

## 4. 配置签名（仅本机）

`build-profile.json5` 故意写死 `"signingConfigs": []`，仓库不含任何证书、Profile 或口令。

- **图形界面**：用 DevEco Studio 打开仓库根目录 → **File → Project Structure → Signing Configs** → 勾选自动签名（为 `app.resound.harmony` 生成属于本机的调试签名）→ 连接真机运行。
- **命令行**：先在 DevEco Studio 里完成自动签名，使本机生成签名配置后再执行 `hvigorw`；未签名 HAP 只能验证编译与打包，不能直接安装到真机，需要自行签名后才能 `hdc install`。

修改包名时只改 `AppScope/app.json5` 的 `bundleName`；提醒、重启、卡片等模块从运行时读取包名，无需改源码。

## 5. 命令行构建

在 DevEco Studio 终端里（或自己配置好环境变量后）：

```bash
ohpm install --all
hvigorw clean --no-daemon
hvigorw assembleHap --no-daemon
```

产出位置：

```text
entry/build/default/outputs/default/entry-default-unsigned.hap
```

日志最后应出现 `BUILD SUCCESSFUL`，并且只有预期的 `No signingConfig found for product default` 警告（未签名时）；其它 `ERROR:` 均视为失败。

### Windows 手动配置环境变量

DevEco Studio 自带终端会自动带上工具链；在普通 PowerShell 中构建时，需要显式指定 SDK 与 Java，否则可能出现 `spawn java ENOENT`（在 `PackageHap` 阶段才报错）：

```powershell
$deveco = 'D:\Program Files\Huawei\DevEco Studio'   # 替换为本机安装目录
$env:DEVECO_SDK_HOME = "$deveco\sdk"
$env:JAVA_HOME = "$deveco\jbr"
$env:Path = "$deveco\jbr\bin;$deveco\tools\ohpm\bin;$deveco\tools\hvigor\bin;$deveco\sdk\default\openharmony\toolchains;$env:Path"

Set-Location <仓库目录>
ohpm install --all
hvigorw clean --no-daemon
hvigorw assembleHap --no-daemon
```

说明：`hvigorw` / `ohpm` 是 `.bat` 包装脚本，PowerShell 中直接按名字调用即可；路径含空格时不要把它放进未加引号的字符串里。`JAVA_HOME` 必须指向 DevEco 自带的 JBR（或兼容的 JDK），并把其 `bin` 放进 `PATH`。

## 6. 安装到真机

```powershell
$hdc = "$deveco\sdk\default\openharmony\toolchains\hdc.exe"
& $hdc list targets
& $hdc install -r <已签名 HAP 路径>
```

首次启动按引导授予麦克风、通知、后台运行、位置、日历等权限；未授予时对应功能不可用，但不会崩溃。安装后请在首页确认录音已开始、页面非调试直达页。

## 常见构建问题

| 现象 | 原因与处理 |
| --- | --- |
| `PackageHap` 阶段报 `spawn java ENOENT` | `java` 不在 `PATH`。把 DevEco 的 `jbr/bin` 加入 `PATH` 并设置 `JAVA_HOME`，见上一节。 |
| `No signingConfig found for product default` | 未配置签名时的正常警告；要装真机请在 DevEco 中生成自己的调试签名。 |
| 运行到 App 后本地转写报模型缺失 | 尚未执行 `python scripts/fetch_models.py`，或模型目录不完整；先 `--check` 再补齐。 |
| 首次运行本地 ASR 较慢 | CPU ONNX 回退路径首次加载模型较慢属于预期；NPU 加速模型不随仓库分发，见 [HARMONY_NOTES.md](HARMONY_NOTES.md)。 |
| `ohpm install` 找不到命令 | 使用 DevEco 自带终端，或将 `DevEco Studio/tools/ohpm/bin` 加入 `PATH`。 |
| 仓库出现了 `oh_modules/`、`.hvigor/`、`build/`、`.cxx/`、`*.hap` | 这些都是本机生成物，已被 `.gitignore` 忽略；不要 `git add -f`。 |

## 提交前核对

- [ ] `git status` 只包含预期源码/文档改动，没有签名文件、模型、录音、日志、真实数据或本机路径
- [ ] `python tests/test_privacy_guards.py` 通过
- [ ] `hvigorw clean --no-daemon && hvigorw assembleHap --no-daemon` 通过
- [ ] PR 描述按 [PULL_REQUEST_TEMPLATE](../.github/PULL_REQUEST_TEMPLATE.md) 写清构建环境、测试与真机验证、未验证项
- [ ] 首次贡献者已阅读 CLA v2.1 并在 PR 下单独回复签署语句