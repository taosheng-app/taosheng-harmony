# -*- coding: utf-8 -*-
"""夜间误醒回归守护（2026-12-27 23:35 自动睡眠被误判“早上醒来”）。

现象：23:00 自动进入整夜监测，23:35 亮屏约 2 分钟被 stopSleep(false, '早上醒来') 收尾，
同时写入 6 小时 suppress，直到 05:35 才重新进入，实际睡眠 23:35–05:35 漏记约 6 小时。
根因：鸿蒙版早上收尾只看 minute >= AUTO_WAKE_MIN（05:00 下界），缺原版 WakeRules.deepNight
的 18:00 上界；晚上 23:35 也满足“早上”。

修复口径：统一用 isMorningWakeMinute(minute)（05:00 <= minute < 18:00）；
18:00–次日 05:00 不累计 morningScreenMs、不记 morningWakeAt、不触发任何“早上醒来 / 本人已起床”。
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RECORD = (ROOT / "entry" / "src" / "main" / "ets" / "pages" / "Record.ets").read_text(encoding="utf-8")

results = []


def check(name, cond, detail=""):
    results.append((name, bool(cond)))
    print(("PASS" if cond else "FAIL"), name, detail)


def slice_between(src, start, end):
    i = src.find(start)
    if i < 0:
        return ""
    j = src.find(end, i + len(start))
    return src[i:] if j < 0 else src[i:j]


print("== A. 清晨窗口边界（静态约束） ==")
check("A1 Record 定义早上窗口上界 18:00",
      "const AUTO_WAKE_END_MIN: number = 18 * 60;" in RECORD)
check("A2 统一判定函数同时检查 05:00 下界与 18:00 上界",
      "function isMorningWakeMinute(minute: number): boolean {" in RECORD and
      "return minute >= AUTO_WAKE_MIN && minute < AUTO_WAKE_END_MIN;" in RECORD)

tick = slice_between(RECORD, "private async tickAutoSleep", "private async maybeAutoSwitchRecordingToSleep")
check("A3 tick 内不再有裸 minute >= AUTO_WAKE_MIN 的清晨分支",
      "minute >= AUTO_WAKE_MIN" not in tick)
check("A4 tick 内 8 处早上判定都走 isMorningWakeMinute",
      tick.count("isMorningWakeMinute(minute)") >= 8,
      f"count={tick.count('isMorningWakeMinute(minute)')}")
check("A5 亮屏累计只更新早上窗口（23:35 亮屏不再累计 morningScreenMs）",
      "if (this.sleeping && isMorningWakeMinute(minute)) {" in tick)
check("A6 自动睡眠“本人已起床”也受早上窗口保护（深夜不静默收尾）",
      "if (isMorningWakeMinute(minute) && this.selfAwakeAt > 0 &&" in tick and
      "if (this.selfAwakeAt > 0 &&\n          now - this.selfAwakeAt >= AUTO_AWAKE_FINISH_MS" not in tick)
check("A7 手动夜与暂定期亮屏收尾同样受早上窗口保护",
      "if (screenOn && isMorningWakeMinute(minute) &&" in tick and
      "if (isMorningWakeMinute(minute) && this.autoTentativeAt > 0 &&" in tick)


# ---- B. 合成场景行为模拟（与 tickAutoSleep 同一公式） ----
def is_morning(minute):
    return 5 * 60 <= minute < 18 * 60


check("B1 边界：05:00/17:59 属于早上，04:59/18:00/23:35/00:00 属于深夜",
      is_morning(300) and is_morning(1079) and not is_morning(299) and
      not is_morning(1080) and not is_morning(23 * 60 + 35) and not is_morning(0))


def simulate_night():
    """12-26 23:00 入睡；23:35–23:41 亮屏 6 分钟；次日 12:00 首次亮屏并持续。"""
    screen_from = None
    screen_ms = 0
    screen_end = None
    stop_at = None
    suppress_until = None
    wake_at = None
    start_min = 23 * 60
    end_min = 24 * 60 + 12 * 60 + 10
    for t in range(start_min, end_min + 1):
        minute = t % (24 * 60)
        morning = is_morning(minute)
        screen = (23 * 60 + 35 <= t <= 23 * 60 + 41) or (24 * 60 + 12 * 60 <= t <= 24 * 60 + 12 * 60 + 3)
        if screen:
            if morning:
                if screen_end is not None and t - screen_end > 10:
                    screen_ms = 0
                    screen_end = None
                if screen_from is None:
                    screen_from = t
                if wake_at is None:
                    wake_at = t
        else:
            if screen_from is not None:
                screen_ms += t - screen_from
                screen_from = None
                screen_end = t
        if screen and morning:
            total = screen_ms + ((t - screen_from) * 60 if screen_from is not None else 0)
            if total >= 120:
                stop_at = t
                suppress_until = t + 6 * 60
                break
    return stop_at, wake_at, suppress_until


stop_at, wake_at, suppress_until = simulate_night()
check("B2 深夜 23:35 亮屏 6 分钟不会收尾、不写 6h suppress",
      stop_at is not None and stop_at >= 24 * 60 + 12 * 60,
      f"stop_at={stop_at}")
check("B3 次日 12:00 首次亮屏记作真实起床时刻，12:02 满 2 分钟正常收尾",
      wake_at == 24 * 60 + 12 * 60 and stop_at == 24 * 60 + 12 * 60 + 2,
      f"wake={wake_at}, stop={stop_at}")
check("B4 收尾后的 6 小时 suppress 从正常收尾时刻起算",
      suppress_until == (24 * 60 + 12 * 60 + 2) + 6 * 60,
      f"suppress_until={suppress_until}")

fails = [n for n, ok in results if not ok]
print(f"\nRESULT: {len(results) - len(fails)} passed / {len(fails)} failed")
raise SystemExit(1 if fails else 0)