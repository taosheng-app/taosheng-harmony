# -*- coding: utf-8 -*-
"""#282 位置足迹开启后长时任务模式同步（录音 -> 录音+定位）回归。

问题：录音/守护先启动、长时任务已按 audioRecording 申请；其后在位置足迹页打开
“记录全天位置”并授权，旧逻辑 requestLongTask() 看到 longTaskOn=true 直接返回，
长时任务不会升级成 ['audioRecording','location']，锁屏/后台定位可能停采。

修复约束：
- 正常路径用 backgroundTaskManager.updateBackgroundRunning(ctx, modes) 原地升级/降级；
- 热更新失败必须能停掉旧任务并按新期望重建；重建失败时保持 longTaskOn=false，让看门狗重试；
- 位置开关/授权变化通过 AppStorage('locationSeq') 通知 RecordView，同时看门狗每轮兜底比对模式；
- 关闭位置后要降回纯录音，避免一直占着定位长时任务。
"""
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
WORK = REPO_ROOT / "entry" / "src" / "main"
ROOTS = {"repo": WORK}


def read(root, rel):
    return (root / rel).read_text(encoding="utf-8")


def check_sources(label, root):
    record = read(root, "ets/pages/Record.ets")
    task = read(root, "ets/capture/CaptureRuntime.ets")
    loc = read(root, "ets/core/LocationStore.ets")
    view = read(root, "ets/pages/LocationFootprintView.ets")
    module = read(root, "module.json5")

    # 1. 初始化阶段按位置设置+权限计算期望模式，带 location 长时任务失败时退回纯录音
    assert "private desiredLongTaskModes(): string[]" in task, "缺 desiredLongTaskModes"
    assert "AppFlags.locationOn && LocationStore.hasPermission()" in task
    assert "return wantLoc ? ['audioRecording', 'location'] : ['audioRecording'];" in task
    assert "private async startLongTask(): Promise<void>" in task
    assert "backgroundTaskManager.startBackgroundRunning(ctx, modes, agent);" in task
    assert "backgroundTaskManager.startBackgroundRunning(ctx, ['audioRecording'], agent);" in task
    assert "this.longTaskModes = applied.join(',')" in task
    assert "resetLongTaskState(): void" in task

    # 2. 已在跑的长时任务可以热更新；失败停旧重建；有并发保护
    assert "private longTaskBusy: boolean = false;" in task
    assert "backgroundTaskManager.updateBackgroundRunning(ctx, want);" in task
    assert "log('bg_update', 'ok');" in task
    assert "log('bg_update_error'" in task
    assert "backgroundTaskManager.stopBackgroundRunning(ctx);" in task
    assert "log('bg_mode_rebuild', wantKey);" in task
    assert "await this.startLongTask();" in task
    # update/rebuild 都在空闲保护内
    sync_pos = task.index("async syncLongTaskModes(): Promise<void>")
    sync_body = task[sync_pos:task.index("async stopLongTask(): Promise<void>", sync_pos)]
    assert "if (!this.longTaskOn || this.longTaskBusy)" in sync_body
    assert "if (wantKey === this.longTaskModes)" in sync_body
    assert "this.longTaskBusy = true;" in sync_body
    assert "this.longTaskBusy = false;" in sync_body

    # 3. AppStorage 通知 + Watch；看门狗兜底比较
    assert "@StorageProp('locationSeq') @Watch('onLocationSeq') locationSeq: number = 0;" in record
    assert "private onLocationSeq(): void" in record
    assert "this.capture.syncLongTaskModes().catch" in record
    assert "this.capture.checkLongTask();" in record
    assert "else if (this.longTaskModes !== this.desiredLongTaskModes().join(','))" in task
    assert "log('watchdog_bg_mode_sync'" in task
    assert "this.capture.resetLongTaskState();" in record

    # 4. 位置侧发通知：核心通知函数 + 开关/重试/启动/停止 全覆盖
    assert "static notifyChanged(): void" in loc
    assert "AppStorage.setOrCreate<number>('locationSeq'" in loc
    assert "LocationStore.notifyChanged();" in loc[loc.index("static async start(ctx"):loc.index("static stop(): void")]
    stop_body = loc[loc.index("static stop(): void"):loc.index("private static once(): void")]
    assert "const wasActive: boolean = LocationTracker.active;" in stop_body
    assert "if (wasActive)" in stop_body and "LocationStore.notifyChanged();" in stop_body
    assert "Settings.saveLocationOn(ctx, true);" in view
    assert "LocationStore.notifyChanged();" in view
    assert "Settings.saveLocationOn(ctx, false);" in view
    assert "LocationStore.notifyChanged();" in view[view.index("private async retryStart"):]

    # 5. 长时任务声明仍齐全（不依赖后台定位权限，LOCATION 长时任务+前台定位即可）
    assert '"audioRecording"' in module and '"location"' in module

    # 6. 旧的“longTaskOn 就直接 return 且无模式跟踪”逻辑已不存在
    req_pos = task.index("async requestLongTask(): Promise<void>")
    req_body = task[req_pos:task.index("async syncLongTaskModes", req_pos)]
    assert "if (this.longTaskOn || this.longTaskBusy)" in req_body
    assert "await this.startLongTask();" in req_body
    print(f"PASS {label}: 源码约束全部满足")


class Sim:
    """按 CaptureRuntime 的算法模拟长时任务模式状态机。"""

    def __init__(self, loc_on=False, perm=False, update_ok=True):
        self.loc_on = loc_on
        self.perm = perm
        self.update_ok = update_ok
        self.on = False
        self.modes = ""
        self.calls = []

    def desired(self):
        return "audioRecording,location" if (self.loc_on and self.perm) else "audioRecording"

    def start(self):
        want = self.desired()
        self.calls.append(("start", want))
        self.on = True
        self.modes = want

    def sync(self):
        if not self.on:
            return
        want = self.desired()
        if want == self.modes:
            return
        if self.update_ok:
            self.calls.append(("update", want))
            self.modes = want
            return
        self.calls.append(("update_fail", want))
        self.calls.append(("stop", ""))
        self.on = False
        self.modes = ""
        self.calls.append(("rebuild", want))
        self.start()

    def toggle_loc(self, on, perm):
        self.loc_on = on
        self.perm = perm
        self.sync()  # notifyChanged -> Record.onLocationSeq
        # 下一次 watchdog 再 sync 一次应为 no-op

    def watchdog(self):
        if self.on and self.modes != self.desired():
            self.calls.append(("watchdog_sync", self.desired()))
            self.sync()


# 场景 1：先录音后开位置 -> 热更新为 录音+定位，不重建、不中断录音
s = Sim()
s.start()
assert s.modes == "audioRecording"
s.toggle_loc(True, True)
assert s.on and s.modes == "audioRecording,location", s.modes
assert ("update", "audioRecording,location") in s.calls
assert ("stop", "") not in s.calls
s.toggle_loc(True, True)  # 无变化不重复 update
assert len([c for c in s.calls if c[0] == "update"]) == 1

# 场景 2：热更新失败 -> 停旧重建成功 -> 仍为 录音+定位
s2 = Sim(update_ok=False)
s2.start()
s2.toggle_loc(True, True)
assert s2.on and s2.modes == "audioRecording,location"
kinds = [c[0] for c in s2.calls]
assert kinds == ["start", "update_fail", "stop", "rebuild", "start"], kinds

# 场景 3：通知丢失时看门狗兜底同步
s3 = Sim()
s3.start()
s3.loc_on = True
s3.perm = True
s3.watchdog()
assert s3.modes == "audioRecording,location"
assert ("watchdog_sync", "audioRecording,location") in s3.calls

# 场景 4：关闭位置 -> 降回纯录音
s4 = Sim()
s4.start()
s4.toggle_loc(True, True)
assert s4.modes == "audioRecording,location"
s4.toggle_loc(False, True)
assert s4.on and s4.modes == "audioRecording"
assert ("update", "audioRecording") in s4.calls

# 场景 5：无定位权限时不会错误申请 location 模式
s5 = Sim()
s5.start()
s5.toggle_loc(True, False)
assert s5.modes == "audioRecording"
assert ("update", "audioRecording,location") not in s5.calls

# 场景 6：位置授权后来补上（retry/系统设置）-> 下一次 watchdog 升级
s6 = Sim()
s6.start()
s6.loc_on = True
s6.perm = False
s6.watchdog()
assert s6.modes == "audioRecording"
s6.perm = True
s6.watchdog()
assert s6.modes == "audioRecording,location"

print("PASS 状态机模拟: 热更新/失败重建/关闭降级/无权限保护/看门狗兜底 全通过")

for label, root in ROOTS.items():
    check_sources(label, root)

print(f"ALL PASS test_location_longtask")