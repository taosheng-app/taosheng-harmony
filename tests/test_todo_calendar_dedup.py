# -*- coding: utf-8 -*-
"""待办同时“加手机日历 + 强提醒”重复两条的回归自测。

2026-12-28 真机：长按加号语音添加一条 15:30 待办，涛声底层只有 1 条 manual，
但系统日历出现两条同名事件：默认日历 479 + 独立「涛声待办」兜底日历 480。
根因：合并分支并发调用 PhoneCalendar.add 与 syncStrong，两边各建一条；
后续给已加日历的强提醒待办开强提醒也会各建一条。

修复口径（一个待办在系统日历最多一条日程）：
- 已加默认日历的待办，强提醒直接挂在同一条日程的 reminderTime=[0]（strong_calendar.json 的 inline 台账）；
- 没有默认日历日程的待办，才走独立「涛声待办」日历兜底（events 台账）；
- add / remove / syncStrong 共用一把写锁，合并分支先 add 完成再 syncStrong。
"""
import io
import json
import os
import sys
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parents[1]
ROOT = Path(os.environ.get("TAOSHENG_ROOT", str(DEFAULT_ROOT)))
ETS = ROOT / "entry" / "src" / "main" / "ets"
CAL = ETS / "core" / "PhoneCalendar.ets"
MEM = ETS / "pages" / "MemoryPage.ets"
ITEM = ETS / "common" / "ItemSheet.ets"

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
    return p.read_text(encoding="utf-8")


cal = read(CAL)
mem = read(MEM)
item = read(ITEM)

# ---------------- 1. 源码接线：单一写锁 + 默认日历内联强提醒 ----------------
ck("S1 StrongBook 增加 inline 台账（默认日历日程 id）",
   "inline: Record<string, number>;" in cal and "inline: b.inline !== undefined" in cal)
ck("S2 add/remove/syncStrong 三处都走 acquireWrite 串行写锁",
   cal.count("await PhoneCalendar.acquireWrite();") >= 3 and
   "private static async acquireWrite(): Promise<void>" in cal and
   "while (PhoneCalendar.strongBusy)" in cal)
ck("S3 add 支持 remind 参数，直接把 reminderTime=[0] 写进默认日历同一条日程",
   "remind: boolean = false" in cal and "if (remind) {" in cal and
   "ev.reminderTime = [0];" in cal)
ck("S4 add 遇到已有独立强提醒日程：删旧兜底、清 events 台账、写 inline 台账",
   "strong_calendar_replaced" in cal and "omitStrong(book.events, itemId)" in cal and
   "nextInline[itemId] = id;" in cal)
ck("S5 add 幂等：已有默认日历关联直接返回旧 id，不会重复建第二条",
   "calendar_add_exists" in cal and "const existed: number = PhoneCalendar.eventOf(ctx, itemId);" in cal)
ck("S6 syncStrongInner 按 calendar_links 分流：已加默认日历的进 inlineWant、其余进 customWant",
   "const inlineWant: Record<string, number> = {};" in cal and
   "const customWant: Record<string, StrongPlan> = {};" in cal and
   "if (lid !== undefined && lid > 0)" in cal and "inlineWant[key] = lid;" in cal)
ck("S7 syncStrong 对已加日历待办只更新同一条日程的 reminderTime，不新建独立日程",
   "PhoneCalendar.setDefaultReminder(ctx, key, eid, true)" in cal and
   "PhoneCalendar.setDefaultReminder(ctx, key, oldId, false)" in cal and
   "await cal.updateEvent(ev);" in cal)
ck("S8 linked 统计同时包含独立兜底和新挂到默认日历的强提醒",
   "st.linked = Object.keys(nextEvents).length + Object.keys(nextInline).length;" in cal)
ck("S9 remove 撤销时同步清 inline 台账",
   "PhoneCalendar.clearInline(ctx, itemId);" in cal and
   "calendar_inline_unlinked" in cal)
ck("S10 所有新建入口都按强提醒/冷却状态传入 remind",
   "PhoneCalendar.wantsSystemReminder(it, Reminders.cooling(ctx))" in mem and
   "PhoneCalendar.wantsSystemReminder(all[i], Reminders.cooling(ctx))" in mem and
   "PhoneCalendar.wantsSystemReminder(this.item, Reminders.cooling(ctx))" in item)
ck("S11 confirmDrafts 不再并发 calTask/strongTask：先 add 完成，再 syncReminders",
   "calTask" not in mem and "strongTask" not in mem and
   "PhoneCalendar.add(ctx, ids[0], calContent, calDue, calWho, remind).then((eid: number) => {" in mem and
   "this.syncReminders(true).then((res: StrongCalendarSync | undefined) => {" in mem)
ck("S12 confirmDrafts remind 只在冷却+强提醒+具体时刻+来得及排时为真",
   "const remind: boolean = cooling && cards[0].strong && ManualTodo.hasClock(calDue) &&" in mem and
   "parseDueMs(calDue) - Date.now() >= 60 * 1000;" in mem)
ck("S13 原成功/权限拒绝 toast 文案保留",
   "已同时加到手机日历，强提醒由系统日历到点提醒" in mem and
   "没加进手机日历，强提醒也需要允许日历权限" in mem)


# ---------------- 2. 状态机镜像：任何操作序列都只有一条日程 ----------------
class World:
    def __init__(self):
        self.next = 100
        self.default = {}
        self.strong = {}
        self.links = {}
        self.book_events = {}
        self.book_inline = {}

    def _new(self):
        self.next += 1
        return self.next

    def add(self, item, remind=False):
        if item in self.links:
            return self.links[item]
        eid = self._new()
        self.default[eid] = {"item": item, "reminder": [0] if remind else []}
        self.links[item] = eid
        if item in self.book_events:
            sid = self.book_events.pop(item)["id"]
            self.strong.pop(sid, None)
            self.book_inline.pop(item, None)
        if remind:
            self.book_inline[item] = eid
        return eid

    def remove(self, item):
        eid = self.links.pop(item, None)
        if eid is not None:
            self.default.pop(eid, None)
        self.book_inline.pop(item, None)
        return True

    def _set_default_reminder(self, eid, on):
        ev = self.default.get(eid)
        if ev is None:
            return False
        ev["reminder"] = [0] if on else []
        return True

    def sync_strong(self, desired_items, active):
        desired = set(desired_items) if active else set()
        inline_want = {i: self.links[i] for i in desired if i in self.links}
        custom_want = {i for i in desired if i not in self.links}
        old_inline = dict(self.book_inline)
        # 1) 清理不再需要的默认日历强提醒
        for item, old_eid in old_inline.items():
            if inline_want.get(item) == old_eid:
                continue
            self._set_default_reminder(old_eid, False)
        # 2) 挂上需要的默认日历强提醒
        next_inline = {}
        for item, eid in inline_want.items():
            if old_inline.get(item) == eid:
                next_inline[item] = eid
                continue
            if self._set_default_reminder(eid, True):
                next_inline[item] = eid
        # 3) 独立兜底日历
        next_events = {}
        # 保留不变
        for item, old in list(self.book_events.items()):
            if item in custom_want:
                next_events[item] = old
            else:
                self.strong.pop(old["id"], None)
        # 新增
        for item in custom_want:
            if item in next_events:
                continue
            sid = self._new()
            self.strong[sid] = {"item": item, "reminder": [0]}
            next_events[item] = {"id": sid}
        self.book_events = next_events
        self.book_inline = next_inline
        wanted = len(desired)
        linked = len(next_events) + len(next_inline)
        return wanted, linked

    def count_for(self, item):
        n = sum(1 for e in self.default.values() if e["item"] == item)
        n += sum(1 for e in self.strong.values() if e["item"] == item)
        return n

    def reminders_for(self, item):
        out = []
        for e in self.default.values():
            if e["item"] == item:
                out.append(bool(e["reminder"]))
        for e in self.strong.values():
            if e["item"] == item:
                out.append(bool(e["reminder"]))
        return out


# A. 兔子现场路径：同时加手机日历 + 强提醒
w = World()
w.add("t1", remind=True)
wanted, linked = w.sync_strong(["t1"], True)
ck("A1 同时加手机日历+强提醒：系统日历只有 1 条默认日程，且带提醒",
   w.count_for("t1") == 1 and w.reminders_for("t1") == [True] and not w.book_events and
   w.book_inline == {"t1": w.links["t1"]})
ck("A2 同步结果 wanted=1 linked=1，UI 汇总成功提示可正常出现", (wanted, linked) == (1, 1))

# B. 只开强提醒，未加手机日历
w = World()
wanted, linked = w.sync_strong(["t2"], True)
ck("B1 只开强提醒：走独立兜底日历 1 条，不带默认日历日程",
   w.count_for("t2") == 1 and list(w.strong.values())[0]["reminder"] == [0] and not w.default and
   (wanted, linked) == (1, 1))
# B2. 事后把这条待办加进手机日历：删旧兜底，默认日程带提醒
w.add("t2", remind=True)
wanted, linked = w.sync_strong(["t2"], True)
ck("B2 强提醒待办事后加手机日历：旧兜底删除，只剩 1 条默认日程且带提醒",
   w.count_for("t2") == 1 and len(w.default) == 1 and not w.strong and
   w.reminders_for("t2") == [True] and (wanted, linked) == (1, 1))
# B3. 关强提醒：同一条默认日程保留、清掉提醒
wanted, linked = w.sync_strong([], True)
ck("B3 关强提醒：默认日程保留，reminderTime 清掉，仍只有 1 条",
   w.count_for("t2") == 1 and w.reminders_for("t2") == [False] and
   not w.book_inline and not w.book_events and (wanted, linked) == (0, 0))
# B4. 再开强提醒：重新挂回同一条默认日程
wanted, linked = w.sync_strong(["t2"], True)
ck("B4 再开强提醒：不新建第二条，同一条默认日程重新带上提醒",
   w.count_for("t2") == 1 and w.reminders_for("t2") == [True] and
   not w.strong and (wanted, linked) == (1, 1))

# C. 未开强提醒的普通加日历：不带提醒；之后开强提醒挂回同一条
w = World()
w.add("t3", remind=False)
wanted, linked = w.sync_strong([], True)
ck("C1 普通加日历不加提醒：1 条默认日程、reminderTime 为空",
   w.count_for("t3") == 1 and w.reminders_for("t3") == [False])
wanted, linked = w.sync_strong(["t3"], True)
ck("C2 普通加日历后开强提醒：1 条默认日程带提醒，不新建兜底日程",
   w.count_for("t3") == 1 and w.reminders_for("t3") == [True] and not w.strong and
   (wanted, linked) == (1, 1))

# D. 强提醒 + 默认日历，撤销日历：删默认日程，下次同步回到独立兜底 1 条
w.remove("t3")
ck("D1 撤掉默认日历后：默认日程与 inline 标记都没了", w.count_for("t3") == 0 and not w.book_inline)
wanted, linked = w.sync_strong(["t3"], True)
ck("D2 撤掉默认日历后强提醒仍在：改由独立兜底日历建 1 条",
   w.count_for("t3") == 1 and len(w.strong) == 1 and (wanted, linked) == (1, 1))

# E. 代理提醒恢复（cooling=false）：清掉兜底日程，不重复
wanted, linked = w.sync_strong([], False)
ck("E1 代理提醒恢复：独立兜底清空，系统日历 0 条", w.count_for("t3") == 0 and (wanted, linked) == (0, 0))

# F. 重复 add 幂等
w = World()
a = w.add("t4", remind=True)
b = w.add("t4", remind=True)
ck("F1 同一条待办重复 add 返回同一 id，不新建第二条", a == b and w.count_for("t4") == 1)

# ---------------- 3. 兔子真机数据核对（只读副本，不含外发） ----------------
fixture_dir = Path(r"D:\taosheng\spike\logs\_todo_dup_20261228")
if fixture_dir.exists():
    ts = json.loads((fixture_dir / "todos_state.json").read_text(encoding="utf-8"))
    links = json.loads((fixture_dir / "calendar_links.json").read_text(encoding="utf-8"))
    sb = json.loads((fixture_dir / "strong_calendar.json").read_text(encoding="utf-8"))
    manual = ts.get("manual", [])
    hit = [m for m in manual if "土豆" in m.get("content", "")]
    ck("F2 真机底层涛声待办只有 1 条（不是重复落库）", len(hit) == 1, len(hit))
    if len(hit) == 1:
        mid = hit[0]["id"]
        ck("F3 真机快照确实同时有默认日历链接 479 + 强提醒兜底已清空（480 过期自动删）",
           links.get("events", {}).get(mid) == 479 and not sb.get("events"),
           (links, sb))
        # 到期时间已过，syncStrong desired 为空：修复版不会再建兜底日程，只会保留默认日历这一条
        w = World()
        w.links = {mid: 479}
        w.default = {479: {"item": mid, "reminder": []}}
        w.book_events = {}
        w.book_inline = {}
        w.sync_strong([], True)
        ck("F4 用真机快照跑修复版同步：不新建兜底，系统日历仍只有 1 条", w.count_for(mid) == 1 and not w.strong)
else:
    print("SKIP  真机诊断副本不存在，跳过 F2-F4")

print(f"\n=== todo calendar dedup ({ROOT}): {passed} passed, {failed} failed ===")
sys.exit(1 if failed else 0)