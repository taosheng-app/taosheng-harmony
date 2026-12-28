# -*- coding: utf-8 -*-
"""首页原话列表「N 句等着整理」误把外放媒体算作待整理的回归自测。

2026-12-28 真机：16:40–17:00 卡片永久显示「83 句等着整理」。这 83 句是 16:40–16:55 的
连续节目对白，被 Attribution 判为 broadcast（外放媒体）并不送进整理；但原话卡片只按
「是否落在事件 from..to 范围」判断待整理，导致它们永远显示待整理。

修复口径：
- 待整理集合与 MemoryStore.runDigest 的输入口径一致：先剔专题、环境音不整理段，
  再只保留 Attribution 判为 people 的行；
- 原话卡片只对这批「真正会进模型」的行计 waiting；
- 外放/媒体/专题/环境音不整理的行仍保留原话可回看，但不标「等着整理」。
"""
import io
import os
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parents[1]
ROOT = Path(os.environ.get("TAOSHENG_ROOT", str(DEFAULT_ROOT)))
ETS = ROOT / "entry" / "src" / "main" / "ets"
REC = ETS / "pages" / "Record.ets"
RHY = ETS / "core" / "Rhythm.ets"

passed = failed = 0


def ck(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print("PASS  " + name)
    else:
        failed += 1
        print("FAIL  " + name + "  " + str(detail))


def read(p):
    return io.open(p, encoding="utf-8").read()


rec = read(REC)
rhy = read(RHY)

print("A 源码接线")
ck("S1 Rhythm 导出 DayRhythmWithFiled，缓存记录保存同一次 Attribution 的 filedIds",
   "export interface DayRhythmWithFiled {" in rhy and
   "filedIds: string[];" in rhy and
   "const filedIds: string[] = [];" in rhy and
   "filed.add(attr.lines[i].rowId);\n        filedIds.push(attr.lines[i].rowId);" in rhy)
ck("S2 ofDay 保持旧接口，ofDayWithFiled 缓存命中与重算都返回 filedIds",
   "return Rhythm.ofDayWithFiled(day, rows, events, items).rhythm;" in rhy and
   "return { rhythm: Rhythm.copyDayRhythm(hit.value), filedIds: hit.filedIds.slice() };" in rhy and
   "Rhythm.dayCache.set(day, { sig: sig, value: out, filedIds: filedIds });" in rhy and
   "return { rhythm: Rhythm.copyDayRhythm(out), filedIds: filedIds.slice() };" in rhy)
ck("S3 Record 的 refreshToday 走 ofDayWithFiled 并把人声集合交给 digestibleRowIds",
   "const rr: DayRhythmWithFiled = Rhythm.ofDayWithFiled(day, rows, dg.events, dg.items);" in rec and
   "this.todayDigestibleIds = this.digestibleRowIds(ctx, rows, rr.filedIds);" in rec)
ck("S4 digestibleRowIds 与整理链路同口径：Topic.outside → EnvSound.filterForDigest → people 交集",
   "candidates = Topic.outside(ctx, rows);" in rec and
   "candidates = EnvSound.filterForDigest(ctx, candidates);" in rec and
   "const people: Set<string> = new Set<string>(filedIds);" in rec and
   "if (people.has(candidates[i].id)) {" in rec and
   "out.add(candidates[i].id);" in rec)
ck("S5 makeRawSpan 只在行属于可整理人声且没有事件时才计 waiting",
   "private todayDigestibleIds: Set<string> = new Set<string>();" in rec and
   "if (ev === null) {\n        if (this.todayDigestibleIds.has(rows[i].id)) {\n          waiting++;\n        }\n      } else {" in rec)
ck("S6 原话文字/说话人改完后重算 todayDigestibleIds，避免分类变化后状态不更新",
   "const rr: DayRhythmWithFiled = Rhythm.ofDayWithFiled(this.homeDay(), rows, this.todayEvents, this.todayItems);" in rec and
   "this.todayDigestibleIds = this.digestibleRowIds(ctx, rows, rr.filedIds);" in rec and
   "private async onRawLineMenuChanged(rowId: string): Promise<void>" in rec)

print("B 行为模拟")
# 模拟：span 里 83 句外放 + 14 句已归事件 + 5 句新说话待整理 + 2 句环境音不整理
rows = []
for i in range(83):
    rows.append({"id": f"tv{i}", "kind": "broadcast"})
for i in range(14):
    rows.append({"id": f"ev{i}", "kind": "people"})
for i in range(5):
    rows.append({"id": f"new{i}", "kind": "people"})
for i in range(2):
    rows.append({"id": f"env{i}", "kind": "people"})

# 模拟 digestibleRowIds：Topic/Env 剔除后仅 people 进入，这里 env 行模拟被 EnvSound 筛掉
title_start = {f"ev{i}": 1 for i in range(14)}
env_drop = {f"env{i}" for i in range(2)}
digestible = {r["id"] for r in rows if r["kind"] == "people" and r["id"] not in env_drop}


def make_raw_span(rs):
    waiting = 0
    first_event = ""
    event_count = 0
    for r in rs:
        ev = title_start.get(r["id"])
        if ev is None:
            if r["id"] in digestible:
                waiting += 1
        else:
            if not first_event:
                first_event = "聊衣服跨年餐与道路"
            event_count += 1
    return waiting, first_event, event_count


waiting, first_event, event_count = make_raw_span(rows)
ck("B1 旧 83 句外放不再计入 waiting；只计 5 句真正待整理人声，事件仍正常显示",
   waiting == 5 and first_event == "聊衣服跨年餐与道路" and event_count == 14,
   (waiting, first_event, event_count))
ck("B2 纯外放段（无任何事件）不显示待整理，也不误显示已整理",
   make_raw_span(rows[:83]) == (0, "", 0), make_raw_span(rows[:83]))
ck("B3 旧实现口径会误报 83 句（回归对照），新口径消除",
   sum(1 for r in rows if r["id"] not in title_start) == 90 and waiting == 5)
# 最小真实形态：事件 335..455 吞入 386..451 的外放行；452..455 是已归事件的人声；
# 456..460 是事件外、尚未整理的可整理人声
covered = set(range(335, 456))
digestible_rows = set(range(386, 452)) | set(range(452, 461))
waiting_rows = [no for no in range(1, 501) if no not in covered and no in digestible_rows]
ck("B4 事件区间吞入的外放行不额外计等待；区间外仍按可整理人声计等待",
   len(waiting_rows) == 5 and waiting_rows == [456, 457, 458, 459, 460], waiting_rows)

print("")
print(f"raw waiting eligibility 自测完成：{passed} passed, {failed} failed")
raise SystemExit(1 if failed else 0)