# -*- coding: utf-8 -*-
"""声纹溢出桶（locked U 桶）命名与整日重建清脏 profile 回归。

2026-12-28 真机：一天 6 个可命名档案名额在清晨被噪声碎片占满，真实人声落入 U7/U8；
U8 对「我」0.580 / 领先 0.218 / 紧致度 0.574，三项都过强门槛，却因没有同名可命名档案被清空，
当天 751 行转写认名 0 行。修复：溢出桶可按同一套强门槛命名与结算兜底，但多个溢出桶同名只留最高分；
整日重建时未覆盖到的旧行连 spkProfile 一起清空，防止旧 id 复用误继承名字。
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SP = ROOT / "entry" / "src" / "main" / "ets" / "core" / "SpeakerProfile.ets"
RJ = ROOT / "entry" / "src" / "main" / "ets" / "core" / "Rejudge.ets"

passed = failed = 0


def ck(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print("PASS  " + name)
    else:
        failed += 1
        print("FAIL  " + name + ("  " + detail if detail else ""))


def const(text, name):
    m = re.search(rf"static readonly {name}: number = ([0-9.]+);", text)
    assert m, name
    return float(m.group(1))


def resolve(rows, scores, strong=0.55, margin=0.20, pure=0.50, min_n=3):
    day = [r for r in rows if r.get("day", "D") == "D"]
    for r in day:
        r.update(name="", score=0.0, second="", secondScore=0.0)

    def try_name(r, allow_locked=False):
        if r["n"] < min_n or (r.get("locked") and not allow_locked):
            return
        top_name, top, second, second_score = scores[r["id"]]
        tight = r.get("simSum", r["n"]) / max(1, r["n"])
        hit = top_name and top >= strong and top - second_score >= margin and tight >= pure
        if hit and (r["name"] == "" or top > r["score"] + 0.03 or r["name"] != top_name):
            r["name"], r["score"] = top_name, top
            r["peak"] = max(r.get("peak", 0.0), top)

    for r in day:
        if not r.get("locked"):
            try_name(r)
    by_name = {}
    for r in day:
        if not r.get("locked") and r["name"]:
            by_name.setdefault(r["name"], []).append(r)
    for lst in by_name.values():
        lst.sort(key=lambda x: x.get("peak", x["score"]), reverse=True)
        for r in lst[1:]:
            r["name"], r["score"] = "", 0.0

    aliases = {}
    overflow = []
    for r in day:
        if not r.get("locked"):
            continue
        try_name(r, True)
        keep = by_name.get(r["name"], [None])[0] if r["name"] else None
        if keep is not None and keep["name"] == r["name"]:
            aliases[r["id"]] = keep["id"]
        elif r["name"]:
            overflow.append(r)
        else:
            r.update(name="", score=0.0, second="", secondScore=0.0)

    groups = {}
    for r in overflow:
        groups.setdefault(r["name"], []).append(r)
    for lst in groups.values():
        lst.sort(key=lambda x: x["score"], reverse=True)
        for r in lst[1:]:
            r["name"], r["score"] = "", 0.0

    out = {r["id"]: {"name": r["name"], "score": r["score"]} for r in day if r["id"] not in aliases}
    for old, keep_id in aliases.items():
        keep = next(r for r in day if r["id"] == keep_id)
        out[old] = {"name": keep["name"], "score": keep["score"], "mergeInto": keep_id}
    return out


def mk(rid, locked, n=10):
    return {"id": rid, "day": "D", "n": n, "simSum": n * 0.8, "locked": locked,
            "name": "", "score": 0.0, "second": "", "secondScore": 0.0, "peak": 0.0}


def main():
    sp = SP.read_text(encoding="utf-8")
    rj = RJ.read_text(encoding="utf-8")
    strong = const(sp, "NAME_STRONG")
    margin = const(sp, "NAME_MARGIN")
    pure = const(sp, "PURE_SIM")
    min_n = const(sp, "NAME_MIN_N")
    ck("强门槛未被放水", (strong, margin, pure, min_n) == (0.55, 0.20, 0.50, 3),
       f"{strong}/{margin}/{pure}/{min_n}")
    ck("溢出桶流式强门槛复评", "SpeakerProfile.tryName(row, true, false)" in sp)
    ck("溢出桶结算兜底日志", "spk_profile_overflow_name" in sp)
    ck("重建未覆盖行清 spkProfile", "rows[i].spkProfile = '';" in rj)
    ck("重建写回应用 mergeInto", "pn.mergeInto !== ''" in rj)

    # 12-28 原档案代表分：U8 过三项；U7 领先不足不能认老婆；已命名档案优先。
    out = resolve([mk("P1", False), mk("U8", True)], {
        "P1": ("我", 0.53, "老婆", 0.20),
        "U8": ("我", 0.58, "老婆", 0.362),
    }, strong, margin, pure, min_n)
    ck("溢出桶达标且无同名档案时兜底命名", out["U8"]["name"] == "我", str(out))

    out = resolve([mk("U7", True)], {"U7": ("老婆", 0.557, "高妈", 0.477)})
    ck("领先不足的溢出桶保持未知", out["U7"]["name"] == "", str(out))

    out = resolve([mk("P1", False), mk("U2", True)], {
        "P1": ("我", 0.60, "老婆", 0.30),
        "U2": ("我", 0.58, "老婆", 0.32),
    })
    ck("已有同名可命名档案时并入", out["U2"].get("mergeInto") == "P1" and out["P1"]["name"] == "我", str(out))

    out = resolve([mk("U1", True), mk("U2", True)], {
        "U1": ("我", 0.60, "老婆", 0.30),
        "U2": ("我", 0.58, "老婆", 0.32),
    })
    ck("多个溢出桶同名只留最高分", out["U1"]["name"] == "我" and out["U2"]["name"] == "", str(out))

    out = resolve([mk("U1", True)], {"U1": ("我", 0.54, "老婆", 0.20)})
    ck("绝对分不足不命名", out["U1"]["name"] == "", str(out))

    out = resolve([mk("U1", True, n=2)], {"U1": ("我", 0.60, "老婆", 0.20)})
    ck("样本窗不足不命名", out["U1"]["name"] == "", str(out))

    print(f"\n{passed}/{passed + failed} PASS")
    raise SystemExit(0 if failed == 0 else 1)


if __name__ == "__main__":
    main()