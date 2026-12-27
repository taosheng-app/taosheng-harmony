# -*- coding: utf-8 -*-
"""夜间误醒与凌晨真起床回归守护（2026-12-27 晨检）。

现象 1：23:00 自动进入整夜监测，23:35 亮屏约 2 分钟被 stopSleep(false, '早上醒来') 收尾，
同时写入 6 小时 suppress，直到 05:35 才重新进入，实际睡眠 23:35–05:35 漏记约 6 小时。
根因：鸿蒙版早上收尾只看 minute >= AUTO_WAKE_MIN（05:00 下界），缺原版 WakeRules.deepNight
的 18:00 上界；晚上 23:35 也满足“早上”。

现象 2（兔子补充）：如果半夜三四点真有急事起来加班、确实没再睡，按“深夜一律不结束”
会一直记到中午，把 3:30–12:00 也当睡眠。原版口径：深夜只记 pending 不收尾；05:00 后
连续醒着满 WakeRules.EARLY_HOLD=45 分钟才收尾，起床时间倒推回那一串动作第一下（3:30）。

修复口径：
- isMorningWakeMinute(minute) 限定 05:00–17:59 才允许立即按早间证据收尾；
- 深夜的亮屏/拿起/拔电/本人说话只记 earlyWakeAt（pending）和最近证据时间；
- 熄屏且 15 分钟（RESLEEP）没有新证据 / 重新打鼾，视为又睡着，清掉 pending；
- 05:00 后 pending 仍在：起床时间倒推 earlyWakeAt，连续醒着到 05:45 才收尾。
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

print("\n== A2. 凌晨真起床：pending + RESLEEP + EARLY_HOLD（静态约束） ==")
check("A8 定义 RESLEEP=15 分钟与 EARLY_HOLD=45 分钟",
      "const AUTO_RESLEEP_MS: number = 15 * 60 * 1000;" in RECORD and
      "const AUTO_EARLY_HOLD_MS: number = 45 * 60 * 1000;" in RECORD)
check("A9 定义 pending 首证与最近证据字段，进入/停止睡眠都会清零",
      "private earlyWakeAt: number = 0;" in RECORD and
      "private earlyWakeActiveAt: number = 0;" in RECORD and
      RECORD.count("this.earlyWakeAt = 0;") >= 4 and
      RECORD.count("this.earlyWakeActiveAt = 0;") >= 4)
check("A10 深夜亮屏/拿起/拔电/本人说话都记 pending 证据",
      tick.count("sleep_wake_pending") >= 2 and tick.count("earlyWakeAt =") >= 2 and
      RECORD.count("sleep_wake_pending") >= 3 and
      "this.earlyWakeAt = Math.max(0, now - Math.min(this.selfTalkMs, AUTO_SELF_TALK_AWAKE_MS));" in RECORD)
check("A11 05:00 后按 earlyWakeAt 倒推起床时间，满 45 分钟才收尾",
      "sleep_morning_lookback" in tick and
      "this.morningWakeAt = this.earlyWakeAt;" in tick and
      "const holdUntil: number = morningStart + AUTO_EARLY_HOLD_MS;" in tick and
      "if (now >= holdUntil) {" in tick)
check("A12 熄屏安静 15 分钟或重新打鼾会清 pending，并撤销由 pending 派生的起床时间",
      "now - Math.max(this.earlyWakeAt, this.earlyWakeActiveAt) >= AUTO_RESLEEP_MS" in tick and
      "this.morningWakeAt === this.earlyWakeAt" in tick and
      "this.morningWakeAt === this.earlyWakeAt" in RECORD and
      "sleep_wake_resleep" in RECORD and
      "at > this.earlyWakeAt" in RECORD)
check("A13 有 pending 时，早上普通亮屏不会把起床时间覆盖成 5 点",
      tick.count("this.earlyWakeAt > 0") >= 4 and
      "if (this.earlyWakeAt > 0) {\n              this.earlyWakeActiveAt = now;" in tick)
check("A14 每轮新会话初始化 pending 字段",
      "this.morningWakeAt = 0;\n    this.earlyWakeAt = 0;\n    this.earlyWakeActiveAt = 0;" in RECORD)


# ---- B. 合成场景行为模拟（与 tickAutoSleep 同一公式） ----
def is_morning(minute):
    return 5 * 60 <= minute < 18 * 60


check("B1 边界：05:00/17:59 属于早上，04:59/18:00/23:35/00:00 属于深夜",
      is_morning(300) and is_morning(1079) and not is_morning(299) and
      not is_morning(1080) and not is_morning(23 * 60 + 35) and not is_morning(0))


def simulate_night(screen_intervals, pickups=(), snores=(), start=23 * 60, end=24 * 60 + 18 * 60):
    """按分钟模拟 tickAutoSleep：返回 (收尾绝对分钟, 起床绝对分钟)。"""
    early_wake = None
    early_active = None
    morning_wake = None
    screen_from = None
    screen_ms = 0
    screen_end = None
    stop_at = None
    stop_wake = None
    pickups = set(pickups)
    snores = set(snores)

    def screen_at(t):
        return any(a <= t <= b for a, b in screen_intervals)

    for t in range(start, end + 1):
        minute = t % (24 * 60)
        morning = is_morning(minute)
        screen = screen_at(t)

        if screen:
            if morning:
                if early_wake is not None:
                    early_active = t
                elif morning_wake is None:
                    morning_wake = t
                if screen_end is not None and t - screen_end > 10:
                    screen_ms = 0
                    screen_end = None
                if screen_from is None:
                    screen_from = t
            else:
                if early_wake is None:
                    early_wake = t
                    early_active = t
                early_active = t
        else:
            if morning and screen_from is not None:
                screen_ms += t - screen_from
                screen_from = None
                screen_end = t
            if early_wake is not None and t - max(early_wake, early_active) >= 15:
                if morning_wake == early_wake:
                    morning_wake = None
                    screen_ms = 0
                    screen_from = None
                    screen_end = None
                early_wake = None
                early_active = None

        if t in pickups:
            if morning:
                if early_wake is not None:
                    early_active = t
                elif morning_wake is None:
                    morning_wake = t
            else:
                if early_wake is None:
                    early_wake = t
                early_active = t

        if t in snores and early_wake is not None and t > early_wake:
            if morning_wake == early_wake:
                morning_wake = None
                screen_ms = 0
                screen_from = None
                screen_end = None
            early_wake = None
            early_active = None

        if morning and early_wake is not None:
            if morning_wake is None:
                morning_wake = early_wake
            morning_start = t - (minute - 300)
            if t >= morning_start + 45:
                stop_at = t
                stop_wake = morning_wake
                break
            continue

        if screen and morning:
            total = screen_ms + ((t - screen_from) if screen_from is not None else 0)
            if total >= 2:
                stop_at = t
                stop_wake = morning_wake
                break

    return stop_at, stop_wake


# 场景 1：12-26 23:00 入睡；23:35–23:41 亮屏 6 分钟；次日 12:00 首次亮屏并持续。
stop_at, wake_at = simulate_night([(23 * 60 + 35, 23 * 60 + 41),
                                   (24 * 60 + 12 * 60, 24 * 60 + 12 * 60 + 3)])
check("B2 深夜 23:35 亮屏 6 分钟后安静 15 分钟：pending 被清掉，不会把起床倒推到 23:35",
      wake_at == 24 * 60 + 12 * 60,
      f"wake={wake_at}")
check("B3 次日 12:00 首次亮屏记作真实起床时刻，12:02 满 2 分钟正常收尾",
      stop_at == 24 * 60 + 12 * 60 + 2,
      f"stop={stop_at}")

# 场景 2：3:30 真起床赶工/加班，手机一直亮着用到 5:50，没再睡。
stop_at, wake_at = simulate_night([(24 * 60 + 3 * 60 + 30, 24 * 60 + 5 * 60 + 50)])
check("C1 3:30 真起床连续用机：5:45 满 45 分钟收尾，起床时间倒推为 3:30",
      stop_at == 24 * 60 + 5 * 60 + 45 and wake_at == 24 * 60 + 3 * 60 + 30,
      f"stop={stop_at}, wake={wake_at}")

# 场景 3：3:30 起床后手机只用到 3:40，之后每隔 5 分钟拿起一次，直到 6:00。
stop_at, wake_at = simulate_night(
    [(24 * 60 + 3 * 60 + 30, 24 * 60 + 3 * 60 + 40)],
    pickups=range(24 * 60 + 3 * 60 + 45, 24 * 60 + 6 * 60 + 1, 5),
)
check("C2 3:30 起床后间歇拿起手机：pending 不断，5:45 收尾且起床仍为 3:30",
      stop_at == 24 * 60 + 5 * 60 + 45 and wake_at == 24 * 60 + 3 * 60 + 30,
      f"stop={stop_at}, wake={wake_at}")

# 场景 4：4:55 只是瞥一眼手机 3 分钟又睡回去，直到 12:00 才真正起床。
stop_at, wake_at = simulate_night([(24 * 60 + 4 * 60 + 55, 24 * 60 + 4 * 60 + 58),
                                   (24 * 60 + 12 * 60, 24 * 60 + 12 * 60 + 3)])
check("C3 4:55 瞥一眼后睡回去：5:13 安静满 15 分钟清 pending，不误在 5:45 收尾",
      wake_at == 24 * 60 + 12 * 60 and stop_at == 24 * 60 + 12 * 60 + 2,
      f"stop={stop_at}, wake={wake_at}")

# 场景 5：3:30 起来一会儿，5:05 又打出鼾声睡着，后面 11:30 才真正起床。
stop_at, wake_at = simulate_night([(24 * 60 + 3 * 60 + 30, 24 * 60 + 4 * 60 + 59),
                                   (24 * 60 + 11 * 60 + 30, 24 * 60 + 11 * 60 + 33)],
                                  snores=[24 * 60 + 5 * 60 + 5])
check("C4 5:05 重新打鼾：撤销 pending 与倒推起床，11:30 按真正起床收尾",
      wake_at == 24 * 60 + 11 * 60 + 30 and stop_at == 24 * 60 + 11 * 60 + 32,
      f"stop={stop_at}, wake={wake_at}")

# 场景 6：23:35 看一眼后睡回去，5:00 附近没有 pending，不影响正常早间流程。
stop_at, wake_at = simulate_night([(23 * 60 + 35, 23 * 60 + 41),
                                   (24 * 60 + 7 * 60, 24 * 60 + 7 * 60 + 3)])
check("C5 前一晚 23:35 亮屏不会污染次日 7:00 起床时间",
      wake_at == 24 * 60 + 7 * 60 and stop_at == 24 * 60 + 7 * 60 + 2,
      f"stop={stop_at}, wake={wake_at}")

fails = [n for n, ok in results if not ok]
print(f"\nRESULT: {len(results) - len(fails)} passed / {len(fails)} failed")
raise SystemExit(1 if fails else 0)