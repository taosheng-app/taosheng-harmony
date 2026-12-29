# -*- coding: utf-8 -*-
"""待办底栏默认落栏：无待确认为空时直接进「进行中」，不停空待确认页。

2026-12-28：预热的待办常驻实例在后台提前消费了一次性 todoTabInited；
等用户点底栏「待办」时待确认已清空，页面仍停在空的待确认栏。
修复：每次从别的页签进入待办（active 变真）都按盘上最新待确认数重选初始栏：
有待确认 → 待确认；没有 → 直接进行中。待确认逐条清空后也自动落到进行中。
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MP = ROOT / "entry" / "src" / "main" / "ets" / "pages" / "MemoryPage.ets"

passed = failed = 0


def ck(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print("PASS  " + name)
    else:
        failed += 1
        print("FAIL  " + name + ("  " + str(detail) if detail else ""))


def apply_landing(active, land_pending, pending):
    """对应 loadDay 的落栏逻辑；返回 (land_pending, todoMode 是否改动/新值)。"""
    if land_pending and active:
        return False, (2 if pending > 0 else 0)
    return land_pending, None


def leave_empty_pending(todo_mode, pending, todo_instance=True):
    if not todo_instance or todo_mode != 2 or pending > 0:
        return todo_mode
    return 0


def main():
    src = MP.read_text(encoding="utf-8")
    ck("S1 移除一次性 todoTabInited，改为每次进入待办的一次性落栏标记",
       "todoTabInited" not in src and "private todoLandPending: boolean = true;" in src)
    ck("S2 loadDay 只在 active 时按最新待确认数落栏：有待确认→待确认，无→进行中",
       "if (this.isTodoMode() && this.todoLandPending && this.active) {" in src and
       "this.todoMode = this.pendingTodos.length > 0 ? 2 : 0;" in src and
       "this.includeDone = false;" in src)
    ck("S3 不再无待确认时回退到已完成栏",
       "this.todoMode = 1;" not in src and
       "this.pendingTodos.length === 0 && this.visibleTodos().length === 0" not in src)
    ck("S4 激活待办（含带导航参数进入）时置 todoLandPending 并 reloadDays",
       src.count("this.todoLandPending = true;") >= 2 and
       "if (this.isTodoMode()) {\n        this.todoLandPending = true;\n      }\n      this.reloadDays();" in src and
       "if (this.isTodoMode()) {\n          this.todoLandPending = true;\n          this.reloadDays();" in src)
    ck("S5 待确认逐条清空后自动落进行中，且各清理入口都接 leaveEmptyPending",
       "private leaveEmptyPending(): void" in src and
       "if (!this.isTodoMode() || this.todoMode !== 2 || this.pendingTodos.length > 0)" in src and
       src.count("this.leaveEmptyPending();") >= 5)
    ck("S6 再点待办底栏且无待确认时回进行中并回顶",
       "SHELL_TAB_TODO" in src and
       "if (this.pendingTodos.length === 0 && this.todoMode !== 0)" in src and
       "this.reselectTab !== SHELL_TAB_TODO" in src)

    # 预热时 active=false，即使当时有待确认也不能提前消费标记
    lp, mode = apply_landing(False, True, 3)
    ck("B1 预热阶段不消费初始栏，不记下旧待确认状态", lp is True and mode is None)
    # 用户把待确认清完后首次点待办：active=true 且 pending=0 -> 进行中
    lp, mode = apply_landing(True, lp, 0)
    ck("B2 首次点击待办且无待确认 → 直接进行中（0）", lp is False and mode == 0, (lp, mode))
    # 有待确认时首次点击 -> 待确认
    lp, mode = apply_landing(True, True, 3)
    ck("B3 有待确认 → 初始落待确认（2）", lp is False and mode == 2, (lp, mode))
    # 没有待确认但只有已完成项 -> 仍进行中，不落已完成
    lp, mode = apply_landing(True, True, 0)
    ck("B4 无待确认、只有已完成项也直接落进行中", lp is False and mode == 0)
    # 用户已在待办内手动切到已完成，普通刷新不应被抢回
    lp, mode = apply_landing(True, False, 0)
    ck("B5 待办页内普通刷新保持用户手动所选栏", lp is False and mode is None)
    # 每次重新点击待办菜单都重置标记并按最新 pending 落栏
    lp, mode = apply_landing(True, True, 0)
    ck("B6 再次从别的页签点待办且无待确认 → 进行中", mode == 0)
    # 待确认栏逐条接受/忽略最后一条后自动去进行中
    ck("B7 待确认剩最后一条清掉后 → 进行中", leave_empty_pending(2, 0) == 0)
    ck("B8 待确认仍有余项时停留在待确认", leave_empty_pending(2, 2) == 2)
    ck("B9 用户手动点待确认空栏不被自动弹走（非动作路径）",
       leave_empty_pending(2, 0, todo_instance=False) == 2)

    print(f"\n{passed}/{passed + failed} PASS")
    raise SystemExit(0 if failed == 0 else 1)


if __name__ == "__main__":
    main()