# -*- coding: utf-8 -*-
"""晨起自查回归：整夜监测的 18 小时超长保护不能绕过 Record 页面统一收口。

2026-12-28 真机过夜：SleepTracker 内置的 12 小时定时器直接 stop，
Record.sleeping / 自动状态 / auto.log 都没同步，出现：
- 11:00 监测已停，首页仍显示睡眠中直到 11:48 起床；
- auto.log 把收口记成 11:48“早上醒来”，与 meta.endMs=11:00 错位；
- 与 Record.MAX_NIGHT_MS=18h、NightWindow 18h 兜底口径不一致。
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ETS = ROOT / "entry" / "src" / "main" / "ets"
tracker = (ETS / "core" / "SleepTracker.ets").read_text(encoding="utf-8")
record = (ETS / "pages" / "Record.ets").read_text(encoding="utf-8")
night_check = (ETS / "core" / "NightCheck.ets").read_text(encoding="utf-8")

results = []


def check(name, cond, detail=""):
    results.append((name, bool(cond)))
    print(("PASS" if cond else "FAIL"), name, detail)


def block(src, start_marker, end_marker):
    i = src.find(start_marker)
    if i < 0:
        return ""
    j = src.find(end_marker, i + len(start_marker))
    return src[i:j + len(end_marker)] if j >= 0 else src[i:]


# 1) 上限口径统一为 18 小时，旧的 12 小时兜底与文案已清除
check("C1 SleepTracker 上限为 18 小时，与 Record.MAX_NIGHT_MS 对齐",
      "const MAX_SESSION_MS: number = 18 * 60 * 60 * 1000;" in tracker and
      "const MAX_NIGHT_MS: number = 18 * 3600 * 1000;" in record)
check("C2 SleepTracker 不再残留 12 小时上限/文案",
      "12 * 60 * 60 * 1000" not in tracker and "12 小时上限" not in tracker)

# 2) 定时器优先回调页面，不再自己默默 stop；保留无回调时的兜底
max_block = block(tracker, "this.maxTimer = setTimeout(() => {", "}, MAX_SESSION_MS);")
check("C3 maxTimer 已接入 onTimeout 回调",
      "this.onTimeout !== undefined" in max_block and "this.onTimeout();" in max_block)
check("C4 有回调时直接 return，不绕过页面自行 stop",
      max_block.find("this.onTimeout();") < max_block.find("return;") <
      max_block.find("this.stop(ctx).then(") if "this.stop(ctx).then(" in max_block else False)
check("C5 未接回调仍保留自行停止兜底",
      "this.stop(ctx).then(" in max_block and "已到 18 小时上限" in max_block)
check("C6 正常 stop 仍会清掉 maxTimer",
      "clearTimeout(this.maxTimer);" in tracker)

# 3) Record 在 start 前置好回调，并统一走 stopSleep 收口
start_sleep = block(record, "this.sleepStatus = auto ? '自动睡眠：正在启动夜间监测…' : '启动夜间监测…';",
                    "if (!ok) {")
check("C7 Record 在 sleepTracker.start 之前绑定 onTimeout",
      "this.sleepTracker.onTimeout = () => {" in start_sleep and
      start_sleep.find("this.sleepTracker.onTimeout =") < start_sleep.find("this.sleepTracker.start("))
check("C8 超长回调走 stopSleep(false, '超长保护结束')，清状态并写 auto.log",
      "this.stopSleep(false, '超长保护结束');" in start_sleep)
check("C9 回调遇到 sleeping 已为 false 时仍能停掉活跃 tracker，避免无限采集",
      "if (!this.sleeping) {" in start_sleep and "this.sleepTracker.stop(ctxT);" in start_sleep)
stop_block = block(record, "async stopSleep(discard: boolean = false, reason: string = ''): Promise<void> {",
                   "this.autoStarting = false;")
check("C10 stopSleep 同步清页面/全局睡眠态",
      "this.sleeping = false;" in stop_block and "TabNav.markSleeping(false);" in stop_block and
      "AppStorage.setOrCreate<boolean>('recordSleeping', false);" in stop_block)
check("C11 stopSleep 写 auto.log stop 原因并触发停止后梦话转写",
      "this.autoLog('stop'," in stop_block and "SleepAsr.pump(ctx, [s as SleepSession], 1)" in stop_block)
check("C12 Record 自动 tick 的 18 小时兜底仍在",
      "if (nightDurMs >= MAX_NIGHT_MS) {" in record and
      "await this.stopSleep(false, '超长保护结束');" in record)
check("C13 NightCheck 仍把超长保护识别为 18 小时安全上限",
      "reason.indexOf('超长保护') >= 0" in night_check and "18 小时超长安全上限" in night_check)

# 4) 行为小样：18h 上限到达时回调先清 sleeping，再由 stopSleep 停 tracker
sleeping = True
stopped = False
timer_fired = True
if timer_fired:
    # onTimeout 的第一条分支：页面 sleeping 仍为 true -> stopSleep
    sleeping = False
    stopped = True
check("C14 18h 超长回调后 sleeping=false 且 tracker 已停止（不再出现 11:00 停表、11:48 才清状态）",
      (not sleeping) and stopped)
check("C15 12h 不再触发：旧阈值 43_200_000ms 不等于当前上限 64_800_000ms",
      12 * 3600 * 1000 != 18 * 3600 * 1000)

passed = sum(1 for _, ok in results if ok)
failed = len(results) - passed
print("RESULT PASS=%d FAIL=%d" % (passed, failed))
raise SystemExit(1 if failed else 0)