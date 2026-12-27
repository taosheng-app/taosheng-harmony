# 录音导入

从「今天 → 原话」或「设置 → 语音转写」选择「导入录音」。支持系统选择器多选，也能从[系统分享面板](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/share-sec-panel/)接收录音。外部应用只提供临时文件地址，用户点击「复制到涛声并核对」后才读取。一次至多 50 个文件。

## 文件和目录

- 按内容去重。核对每个文件的开始时间，再选本次的转写方式和录音类型。时间靠估算时默认分开。首尾间隔不超过 5 分钟的文件可以共用一份纪要，保留各自的原话和回听入口。
- 本机离线、用户配置的服务使用同一队列。单次选择不改变默认设置。「转写后生成纪要」默认关闭。进入时间线的原话会参与用户已配置的日常整理、推送和备份。
- [文件夹选择](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/select-user-file/)和[持续授权](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/file-persistpermission/)均可用时才显示自动导入。仅申请所选目录的读取权限，不递归，不跟随符号链接。移除目录时撤销授权。
- 首次预览不自动转写。可以只收新录音、补近 7 天或 30 天，或列出已有文件后逐条补转。文件写完至少两分钟后才尝试复制。应用运行期间约每 15 分钟检查，也会利用回到前台的机会。退出后由下次运行继续。
- 文件复制和分段都在应用内完成。WAV 直接解析，其他格式依赖系统音轨与解码器。分段采用 16 kHz 单声道 PCM，保留连续采样时钟。成功入队后清理未分段的临时副本。系统原文件始终由用户管理。
- 导入索引和队列同批提交。冷启动遇到未完成的提交先回滚，保留可重试的副本。转写、重试和删除均按录音来源识别。分段保留期从录制日与接收日中较晚的一天起算。
- 鸿蒙备份保留已完成的导入历史和纪要。授权、待确认文件、任务队列、原始音频和处理中间文件留在本机。恢复后要重新选择目录。

## 验证

在仓库根目录用 Node.js 24 或以上版本运行以下检查。

```sh
node --test tests/audio_import.test.mjs tests/folder_import.test.mjs tests/import_notes.test.mjs tests/shared_recordings.test.mjs
```

合成 PCM 样本可单独验证。程序只往测试目录写入临时片段。

```sh
sample_dir="$(mktemp -d)"
c++ -std=c++17 -Wall -Wextra -Werror -O2 -Ientry/src/main/cpp tests/import_pcm.cpp -o "$sample_dir/test_pcm"
"$sample_dir/test_pcm" "$sample_dir"
```

上机时用合成文件验证分享冷启动及热启动、系统选择器、目录授权重启后生效、M4A/MP3 实际解码、点原话回听及播放被打断。再撤销授权，确认不继续拉取。记录系统版本和使用的编码格式。
