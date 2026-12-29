# -*- coding: utf-8 -*-
"""外放媒体段尾句补延 + 事件 rowIds 精确成员回归自测。

2026-12-28 真机：16:40–16:55 短剧段被 duty 窗口判媒体，但 16:55:11–17:06:30
尾部 16 句因后半段变稀疏漏判为 people，进入 16:28 事件并污染记忆。修复用媒体段内
占主导的未命名声纹簇 P2 作锚点，把媒体段顺延到最后一句句末；同时事件成员改为
rowIds 精确集合，跨过已剔除媒体段时不再按 from/to 连续行号回捞。
"""
import io
import os
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parents[1]
ROOT = Path(os.environ.get("TAOSHENG_ROOT", str(DEFAULT_ROOT)))
ETS = ROOT / "entry" / "src" / "main" / "ets"
AT = ETS / "core" / "Attribution.ets"
DG = ETS / "core" / "Digest.ets"
ES = ETS / "common" / "EventSheet.ets"
REC = ETS / "pages" / "Record.ets"
RHY = ETS / "core" / "Rhythm.ets"
HB = ETS / "core" / "HomeBatch.ets"
MS = ETS / "core" / "MemoryStore.ets"
MG = ETS / "core" / "Merge.ets"
CO = ETS / "core" / "Coalesce.ets"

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


at = read(AT)
dg = read(DG)
es = read(ES)
rec = read(REC)
rhy = read(RHY)
hb = read(HB)
ms = read(MS)
mg = read(MG)
co = read(CO)

print("A 尾句补延接线")
ck("S1 阈值与常量", "TAIL_PROFILE_MIN: number = 12" in at
   and "TAIL_PROFILE_RATIO: number = 0.75" in at
   and "TAIL_EXTEND_MS: number = 15 * 60 * 1000" in at)
ck("S2 ofDay 先 union 再 extendMediaTail",
   "Attribution.extendMediaTail(rows, baseRanges)" in at
   and "const baseRanges: MediaRange[] = Attribution.unionRanges(MediaGuard.ranges(rows), Attribution.dutyBlocks(rows));" in at)
ck("S3 只延到锚点句末并保留原区间说明",
   "out.push({ from: rg.from, to: to, rows: rg.rows, why: `${rg.why}|尾延${anchors}` });" in at)

print("B 补延算法复刻（与 Attribution.extendMediaTail 同序）")


def named(r):
    return r.get("spkName", "") not in ("", "外放")


def in_ranges(t, rgs):
    return any(a <= t <= b for a, b in rgs)


def extend_media_tail(rows, ranges):
    total, inside, profs = {}, {}, []
    for r in rows:
        if named(r):
            continue
        p = r.get("spkProfile", "") or ""
        if p == "":
            continue
        if p not in total:
            total[p] = 0
            profs.append(p)
        total[p] += 1
        if in_ranges(r["startMs"], ranges):
            inside[p] = inside.get(p, 0) + 1
    heavy = set()
    for p in profs:
        if total[p] >= 12 and inside.get(p, 0) / total[p] >= 0.75:
            heavy.add(p)
    out = []
    for (a, b) in ranges:
        to = b
        anchors = 0
        for r in rows:
            if named(r) or (r.get("spkProfile", "") or "") not in heavy:
                continue
            if r["startMs"] <= b or r["startMs"] > b + 15 * 60 * 1000:
                continue
            re = r["startMs"] + (r["durMs"] if r["durMs"] > 0 else 1000)
            if re > to:
                to = re
                anchors += 1
        out.append((a, to, anchors))
    return out


M = 60 * 1000
base = [(0, 15 * M), (100 * M, 120 * M)]
rows = []
for i in range(20):
    rows.append({"id": f"m{i}", "startMs": i * 10 * 1000, "durMs": 5000, "spkName": "", "spkProfile": "P2"})
for i in range(20):
    rows.append({"id": f"u{i}", "startMs": 16 * M + i * 1000, "durMs": 2000, "spkName": "", "spkProfile": "U7"})
rows += [
    {"id": "tail1", "startMs": 15 * M + 10 * 1000, "durMs": 4000, "spkName": "", "spkProfile": "P2"},
    {"id": "mid", "startMs": 16 * M + 5 * 1000, "durMs": 2000, "spkName": "", "spkProfile": "U7"},
    {"id": "tail2", "startMs": 15 * M + 60 * 1000, "durMs": 14000, "spkName": "", "spkProfile": "P2"},
    {"id": "real", "startMs": 15 * M + 76 * 1000, "durMs": 5000, "spkName": "", "spkProfile": "U7"},
    {"id": "far", "startMs": 140 * M, "durMs": 4000, "spkName": "", "spkProfile": "P2"},
]
ext = extend_media_tail(rows, base)
ck("B1 媒体段顺延到最后一句 P2 句末", ext[0][1] == 15 * M + 60 * 1000 + 14000, ext[0])
ck("B2 中间混入的其他簇行被尾段覆盖、紧接的真实句不被吞",
   ext[0][0] <= 16 * M + 5 * 1000 < ext[0][1] and ext[0][1] < 15 * M + 76 * 1000)
ck("B3 15 分钟外的 P2 锚点不触达、其他媒体段不外扩", ext[1] == (100 * M, 120 * M, 0), ext[1])

print("C 事件成员精确化")
ck("C1 DigestEvent 新增可选 rowIds，老数据仍可回落 from/to", "rowIds?: string[];" in dg)
ck("C2 Digest.makeEvents 回填实际进入整理的 rowIds", "rowIds: rowIds" in dg or "rowIds = rowIds" in dg)
ck("C3 EventSheet.collectRows 优先按 rowIds 成员", "rowIds" in es and "collectRows" in es)
ck("C4 Record.rowEventOf/eventHasRow 按 rowIds 成员", "eventHasRow" in rec and "rowIds" in rec)
ck("C5 Rhythm.ofDayWithFiled 按 rowIds 成员判事件归属", "rowIds" in rhy and "ofDayWithFiled" in rhy)
ck("C6 HomeBatch/MemoryStore/Merge/Coalesce 保留或合并 rowIds",
   "rowIds" in hb and "rowIds" in ms and "rowIds" in mg and "rowIds" in co)

print(f"\n{passed} passed, {failed} failed")
raise SystemExit(1 if failed else 0)