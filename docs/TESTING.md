# 测试说明

本仓库的公开测试位于 `tests/`，全部使用**合成数据或源码静态契约**，不需要真机、模型文件、密钥或网络。它们用于在提交 PR 前快速发现常见回归，不替代真机验证；构建与真机验证记录仍应在 PR 中如实填写。

## 运行方式

在仓库根目录执行（要求 Python 3.9+，仅用标准库）：

```bash
python tests/test_privacy_guards.py
python tests/test_durable_write.py
python tests/test_location_longtask.py
python tests/test_label_playback.py
python tests/test_digest_schedule.py
python tests/test_redo_sheet.py
python tests/test_night_wake_window.py
python tests/test_push_catalog_yield.py
python tests/test_call_mute_recovery.py
python tests/test_digest_batch_numbering.py
python tests/test_media_tail_extend.py
python tests/test_night_cap.py
python tests/test_raw_waiting_eligibility.py
python tests/test_speaker_overflow_naming.py
python tests/test_todo_calendar_dedup.py
python tests/test_todo_default_landing.py
```

PowerShell 批量运行：

```powershell
Get-ChildItem tests/test_*.py | ForEach-Object { python $_.FullName; if ($LASTEXITCODE -ne 0) { throw "FAILED: $($_.Name)" } }
```

每个脚本独立退出：全部通过返回 0，任一断言失败返回非 0 并打印 `FAIL` 行。

用 Node.js 24 执行 `node --test tests/community_safety.mjs`，可在模拟日历与存储环境下验证原话删除、重做和强提醒保护。测试使用合成数据。

## 覆盖范围

| 脚本 | 验证内容 |
| --- | --- |
| `test_privacy_guards.py` | 发布前隐私与包配置：`allowDebugHooks` 默认关闭、调试参数/日志回放/邮件落盘受保护；转写日志不打印原文、位置日志不打印坐标；包名与无签名配置；不存在个人痕迹、模型/音频/签名/大文件 |
| `test_durable_write.py` | 持久化约束：`AtomicFile` 原子替换、`SessionStore` 原子追加与关闭写 `meta.json`、`SegmentSpool` 先写 `.part` 再改名、`SegmentStore`/`SleepStore`/`LocationStore`/`Things`/`MemoryStore`/`Marks` 不全文件 TRUNC 覆盖 |
| `test_location_longtask.py` | 位置跟随录音长时任务：`audioRecording,location` 模式热更新、失败停旧重建、关闭位置降级、无权限不申请、看门狗兜底；并附带状态机模拟 |
| `test_label_playback.py` | 原话标注试听：按 `segKeyOf(id)` 查索引切片、`segPaths` O(1) 查找、旧/新时间戳文件名兼容 |
| `test_digest_schedule.py` | 自动整理调度：30 分钟边界、耗时漂移、可重试退避 5/10/20/30/30、阻塞错误按间隔重试、成功清零失败；以及整理流水线源码契约 |
| `test_redo_sheet.py` | 重做/合并面板对齐原版 `RedoSheet`：本地/豆包/自定义转写可选且默认取当前来源、纵向单选卡片完整展示全部整理模型、分段/标题/估算提醒卡/通栏按钮/92% elevated 面板与色板对齐原版、`etaText`/`costText` 口径模拟 |
| `test_night_wake_window.py` | 夜间误醒与凌晨真起床：05:00–17:59 清晨窗口、深夜亮屏只记 pending、重新入睡撤销、05:45 满 45 分钟倒推起床；含合成时间线模拟 |
| `test_push_catalog_yield.py` | 推送分类汇总构建异步让出主线程，避免定时推送卡住录音回调；含源码契约 |
| `test_call_mute_recovery.py` | 微信等通话抢占麦克风：静音打断策略与回退、`audioInterrupt` 状态机、静音零填充与 samples 持续增长、心跳字段、缺口日志、看门狗不误报/恢复基准重置；含状态机模拟 |
| `test_digest_batch_numbering.py` | 整理分批编号、依据校验、事件覆盖和首页计数刷新 |
| `test_media_tail_extend.py` | 媒体尾句识别和事件精确成员 |
| `test_night_cap.py` | 夜间记录 18 小时上限和页面结束流程 |
| `test_raw_waiting_eligibility.py` | 原话列表过滤不参与整理的内容 |
| `test_speaker_overflow_naming.py` | 声纹档案上限与重建后的旧身份清理 |
| `test_todo_calendar_dedup.py` | 同一待办的日程与强提醒去重 |
| `test_todo_default_landing.py` | 待办入口默认选中待确认或进行中 |

## 这些测试不能证明什么

- 它们不启动 HarmonyOS 运行时，不执行 ArkTS 真机行为、UI 渲染、后台保活、权限弹窗、通知与日历/提醒能力。
- 不测试真实模型精度与 NPU 推理。NPU 模型不在仓库内，需按 [HARMONY_NOTES.md](HARMONY_NOTES.md) 在目标机型上自行转换与验证。
- 不覆盖所有页面与交互；欢迎在 Issue / PR 补充新场景的合成测试与真机验证结果。

## 新增测试的约定

1. 只使用仓库相对路径（如 `Path(__file__).resolve().parents[1]`），不要写本机绝对路径。
2. 只使用合成文本、合成时间戳与合成 ID；不要提交真实转写、姓名、设备序列号、账号或密钥。
3. 源码契约断言应匹配稳定实现点；实现重命名后请同步更新测试，而不是删除覆盖。
4. 涉及文件写入、恢复、后台任务、权限与调度的改动，应同时补一条最小模拟或契约断言。

## 真机验证记录建议

PR 中请分开写明：

- **构建**：DevEco / SDK / ohpm 版本，执行的命令，是否产出 HAP（未签名需注明未签名）。
- **自动化测试**：实际运行的脚本与通过结果。
- **模拟器/真机**：机型、系统版本、验证步骤与结果；没有条件执行的项明确写“未验证”及原因。
- **回归检查**：是否确认录音/后台采集恢复正常、未误改用户设置与数据。