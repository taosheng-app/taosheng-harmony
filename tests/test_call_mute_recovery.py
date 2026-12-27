# -*- coding: utf-8 -*-
"""通话并发录音：静音打断 + 通话结束后自动恢复（2026-12-27 微信实测复盘）。

背景：
- 微信语音占用麦克风时，系统给涛声录音流发 InterruptHint.STOP，readData 停回调，
  samples 冻结，但应用侧仍以为在录音。
- 官方能力：AudioCapturer 在 create 后、start 前配置
  setIndependentAudioSessionStrategy(..., MUTE_WHEN_INTERRUPTED)（API 24+），
  被打断时系统改为持续给静音帧并下发 MUTE/UNMUTE，而不是 STOP；
  API 20+ 可用 setWillMuteWhenInterrupted(true) 回退。
- 本测试用源码契约 + 合成状态机守护：
  1) 策略配置与回退、audioInterrupt 监听；
  2) 静音期间强制零填充但 samples/seq/时间轴继续前进；
  3) 常驻采集与独立录音都写 mic_gap_begin/end，心跳带 muted 等字段；
  4) 看门狗在系统静音期间不误报、不重建，恢复瞬间重置 lastPcmAt；
  5) 通话结束后 muted 清零、恢复真实 PCM、第二次通话计数正确。
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RECORDER = (ROOT / "entry" / "src" / "main" / "ets" / "core" / "Recorder.ets").read_text(encoding="utf-8")
RECORD = (ROOT / "entry" / "src" / "main" / "ets" / "pages" / "Record.ets").read_text(encoding="utf-8")
NOTES = (ROOT / "docs" / "HARMONY_NOTES.md").read_text(encoding="utf-8")
TESTING = (ROOT / "docs" / "TESTING.md").read_text(encoding="utf-8")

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


print("== A. Recorder 源码契约：静音打断策略与中断监听 ==")
init_body = slice_between(RECORDER, "async init(): Promise<void> {", "private async configureInterruptMute")
check("A1 init 注册 audioInterrupt 并调用静音打断配置",
      "this.capturer.on('audioInterrupt'" in init_body and
      "await this.configureInterruptMute();" in init_body and
      init_body.find("this.capturer.on('audioInterrupt'") < init_body.find("await this.configureInterruptMute();"))

cfg_body = slice_between(RECORDER, "private async configureInterruptMute", "private onAudioInterrupt")
check("A2 优先 API24 独立会话 MUTE_WHEN_INTERRUPTED，失败回退 setWillMuteWhenInterrupted(true)",
      "cap.setIndependentAudioSessionStrategy(strategy, audio.AudioSessionBehaviorFlags.MUTE_WHEN_INTERRUPTED);" in cfg_body and
      "concurrencyMode: audio.AudioConcurrencyMode.CONCURRENCY_DEFAULT," in cfg_body and
      "await cap.setWillMuteWhenInterrupted(true);" in cfg_body and
      cfg_body.find("setIndependentAudioSessionStrategy") < cfg_body.find("setWillMuteWhenInterrupted") and
      "this.muteMode = 'session_mute';" in cfg_body and
      "this.muteMode = 'will_mute';" in cfg_body)

interrupt_body = slice_between(RECORDER, "private onAudioInterrupt", "private interruptHintName")
check("A3 MUTE/UNMUTE/PAUSE/RESUME/STOP 均有分支，STOP 退出静音占位而非假装可恢复",
      all(k in interrupt_body for k in [
          "INTERRUPT_HINT_MUTE", "INTERRUPT_HINT_UNMUTE",
          "INTERRUPT_HINT_PAUSE", "INTERRUPT_HINT_RESUME", "INTERRUPT_HINT_STOP",
      ]) and
      "this.beginSystemMute(now, 'mute');" in interrupt_body and
      "this.endSystemMute(now, 'unmute');" in interrupt_body and
      "this.beginSystemMute(now, 'pause');" in interrupt_body and
      "if (this.systemMuted) {\n        this.endSystemMute(now, 'stop');\n      }" in interrupt_body)

mute_body = slice_between(RECORDER, "private beginSystemMute", "private endSystemMute")
check("A4 beginSystemMute 幂等计数并回调 onMicGap(true)",
      "if (this.systemMuted) {\n      return;\n    }" in mute_body and
      "this.systemMuted = true;" in mute_body and
      "this.muteCount += 1;" in mute_body and
      "this.onMicGap(true, now, 0, reason);" in mute_body)

end_body = slice_between(RECORDER, "private endSystemMute", "private resumeFromPause")
check("A5 endSystemMute 计算 gapMs、累计总静音时长并回调 onMicGap(false)",
      "const gapMs: number = this.mutedSince > 0 ? Math.max(0, now - this.mutedSince) : 0;" in end_body and
      "this.systemMuted = false;" in end_body and
      "this.muteTotalMs += gapMs;" in end_body and
      "this.onMicGap(false, now, gapMs, reason);" in end_body)

resume_body = slice_between(RECORDER, "private resumeFromPause", "private handle")
check("A6 PAUSE 模式的 RESUME 会主动 cap.start() 恢复出帧（非 pause 仅清静音态）",
      "if (this.muteReason !== 'pause' || !this.running)" in resume_body and
      "cap.start().then(() => {" in resume_body and
      "this.endSystemMute(Date.now(), 'resume');" in resume_body and
      "log('mic_resume_error'" in resume_body)

handle_body = slice_between(RECORDER, "private handle(buffer", "private drainPending")
zero_idx = handle_body.find("if (this.systemMuted) {")
zero_block = handle_body[zero_idx:zero_idx + 260] if zero_idx >= 0 else ""
samples_idx = handle_body.find("this.samples += f32.length;")
check("A7 系统静音时 handle 强制 f32.fill(0) 且 samples 仍继续增长",
      zero_idx >= 0 and samples_idx > zero_idx and
      "f32.fill(0);" in zero_block and
      "this.mutedBySystemSamples += f32.length;" in zero_block and
      "this.samples += f32.length;" in handle_body and
      "this.seq += 1;" in handle_body)

start_body = slice_between(RECORDER, "async start(sink?: PcmSink)", "addSink(sink: PcmSink)")
check("A8 每次 start 重置静音统计，不把上一轮通话计数带进新会话",
      all(s in start_body for s in [
          "this.systemMuted = false;", "this.mutedSince = 0;", "this.muteReason = '';",
          "this.muteCount = 0;", "this.muteTotalMs = 0;", "this.mutedBySystemSamples = 0;",
          "this.interruptEvents = 0;",
      ]))
check("A9 stop 前为未结束的通话缺口收尾，避免 auto.log 只有 begin 没有 end",
      "async stop(): Promise<void> {\n    if (this.systemMuted) {\n      this.endSystemMute(Date.now(), 'stop');\n    }" in RECORDER)

getters = slice_between(RECORDER, "isSystemMuted(): boolean", "}\n")
check("A10 对外提供静音状态/策略/次数/时长/清零样本诊断接口",
      all(k in RECORDER for k in [
          "isSystemMuted(): boolean", "muteInterruptMode(): string", "muteInterruptCount(): number",
          "mutedDurationMs(nowMs: number): number", "mutedSystemSamples(): number",
      ]))

print("\n== B. Record 源码契约：心跳、缺口日志、看门狗 ==")
hb_iface = slice_between(RECORD, "interface HeartbeatRow {", "}\n\nclass PageSink")
check("B1 HeartbeatRow 与 JSON 写入 muted/muteMode/muteGaps/muteMs/muteSamples",
      all(f in hb_iface for f in ["muted: boolean;", "muteMode: string;", "muteGaps: number;",
                                  "muteMs: number;", "muteSamples: number;"]) and
      "muted: mutedNow," in RECORD and
      "muteMode: this.recorder.muteInterruptMode()," in RECORD and
      "muteGaps: this.recorder.muteInterruptCount()," in RECORD and
      "muteMs: muteMs," in RECORD and
      "muteSamples: this.recorder.mutedSystemSamples()," in RECORD and
      "log('hb_muted'" in RECORD)

bind_body = slice_between(RECORD, "private bindMicGap(rec: Recorder)", "private onRecorderMicGap")
check("B2 常驻采集与独立录音都绑定 onMicGap（openKeeper + 共享/私有两条路径）",
      "rec.onMicGap = (muted: boolean, atMs: number, gapMs: number, reason: string): void => {" in bind_body and
      "this.onRecorderMicGap(rec, muted, atMs, gapMs, reason);" in bind_body and
      RECORD.count("this.bindMicGap(") >= 3 and
      "this.bindMicGap(this.keeperRecorder);" in slice_between(RECORD, "private async openKeeper", "private async stopKeeper") and
      slice_between(RECORD, "private async openKeeper", "private async stopKeeper").find("this.bindMicGap(this.keeperRecorder);") <
      slice_between(RECORD, "private async openKeeper", "private async stopKeeper").find("await this.keeperRecorder.init();") and
      "this.bindMicGap(this.recorder);" in slice_between(RECORD, "if (sharedRecorder)", "const sink: PcmSink = new PageSink") and
      slice_between(RECORD, "if (sharedRecorder)", "const sink: PcmSink = new PageSink").count("this.bindMicGap(this.recorder);") >= 2)

gap_body = slice_between(RECORD, "private onRecorderMicGap", "private autoGateLog")
check("B3 静音开始/结束写 auto.log 与 hilog，恢复瞬间重置 lastPcmAt",
      "log('mic_gap_begin', detail);" in gap_body and
      "this.autoLog('mic_gap_begin', detail);" in gap_body and
      "log('mic_gap_end', detail);" in gap_body and
      "this.autoLog('mic_gap_end', detail);" in gap_body and
      "this.lastPcmAt = Date.now();" in gap_body and
      "const shared: boolean = rec === this.keeperRecorder;" in gap_body and
      "this.status = '录音中（通话占用，暂静音）…';" in gap_body)
check("B3b 启动录音时若常驻采集已处于静音态，首页状态直接显示暂静音而不是普通录音中",
      "this.status = this.recorder.isSystemMuted() ? '录音中（通话占用，暂静音）…' : '录音中…';" in RECORD)

wd_body = slice_between(RECORD, "private watchdogTick(): void {", "private switchTier")
muted_guard_idx = wd_body.find("if (this.recorder.isSystemMuted()) {")
idle_idx = wd_body.find("const idleMs: number = Date.now() - this.lastPcmAt;")
stall_idx = wd_body.find("if (idleMs > 12000) {")
check("B4 watchdogTick 在 systemMuted 时先于停顿判定 return，不累计/不重建",
      muted_guard_idx >= 0 and idle_idx > muted_guard_idx and stall_idx > idle_idx and
      "return;" in wd_body[muted_guard_idx:wd_body.find("}", muted_guard_idx) + 1])

print("\n== C. 合成状态机模拟（与 Recorder/Record 同一判定口径） ==")


class CallMuteModel:
    """按 Recorder.ets 的静音策略 + Record.ets 的看门狗/心跳字段做最小模拟。"""

    FRAME = 320  # 20ms @ 16kHz

    def __init__(self):
        self.running = False
        self.system_muted = False
        self.muted_since = 0
        self.mute_reason = ""
        self.mute_count = 0
        self.mute_total_ms = 0
        self.muted_samples = 0
        self.samples = 0
        self.seq = 0
        self.events = []
        self.last_pcm_at = 0
        self.watchdog = 0
        self.resume_starts = 0
        self.pcm = []

    def start(self, now):
        self.samples = 0
        self.seq = 0
        self.system_muted = False
        self.muted_since = 0
        self.mute_reason = ""
        self.mute_count = 0
        self.mute_total_ms = 0
        self.muted_samples = 0
        self.events = []
        self.last_pcm_at = now
        self.watchdog = 0
        self.running = True

    def begin_mute(self, now, reason):
        if self.system_muted:
            return
        self.system_muted = True
        self.muted_since = now
        self.mute_reason = reason
        self.mute_count += 1
        self.events.append(("begin", reason, now, 0))

    def end_mute(self, now, reason):
        if not self.system_muted:
            return
        gap_ms = max(0, now - self.muted_since) if self.muted_since > 0 else 0
        self.system_muted = False
        self.muted_since = 0
        self.mute_reason = ""
        self.mute_total_ms += gap_ms
        self.events.append(("end", reason, now, gap_ms))
        # Record.onRecorderMicGap: 恢复瞬间重置看门狗基准
        self.last_pcm_at = now

    def on_interrupt(self, hint, now):
        if hint == "MUTE":
            self.begin_mute(now, "mute")
        elif hint == "UNMUTE":
            self.end_mute(now, "unmute")
        elif hint == "PAUSE":
            self.begin_mute(now, "pause")
        elif hint == "RESUME":
            if self.mute_reason == "pause" and self.running:
                self.resume_starts += 1
            self.end_mute(now, "resume")
        elif hint == "STOP":
            if self.system_muted:
                self.end_mute(now, "stop")

    def frame(self, now, base_value=0.25):
        self.samples += self.FRAME
        self.seq += 1
        if self.system_muted:
            data = [0.0] * self.FRAME
            self.muted_samples += self.FRAME
        else:
            data = [base_value] * self.FRAME
        self.pcm.append(data)
        self.last_pcm_at = now

    def watchdog_tick(self, now):
        if not self.running:
            return
        if self.system_muted:
            return  # 预期静音：不累计、不重建
        if now - self.last_pcm_at > 12000:
            self.watchdog += 1

    def muted_duration_ms(self, now):
        total = self.mute_total_ms
        if self.system_muted and self.muted_since > 0:
            total += max(0, now - self.muted_since)
        return total

    def heartbeat(self, now):
        return {
            "samples": self.samples,
            "reads": self.seq,
            "watchdog": self.watchdog,
            "muted": self.system_muted,
            "muteMode": "session_mute",
            "muteGaps": self.mute_count,
            "muteMs": self.muted_duration_ms(now),
            "muteSamples": self.muted_samples,
        }


# 场景 1：录音中 10:00 微信来电，10:00:10 到 10:00:40 持续静音 30 秒，随后恢复。
m = CallMuteModel()
m.start(0)
m.frame(1000, 0.25)
m.on_interrupt("MUTE", 10000)
for i in range(1500):  # 30s，每 20ms 一帧
    m.frame(10000 + i * 20 + 20)
hb_mid = m.heartbeat(40000)
check("C1 静音中 samples 持续增长、muted 为真、muteSamples 等于全部新增样本",
      hb_mid["samples"] == (1 + 1500) * 320 and hb_mid["reads"] == 1501 and
      hb_mid["muted"] is True and hb_mid["muteGaps"] == 1 and
      hb_mid["muteMs"] >= 29980 and hb_mid["muteSamples"] == 1500 * 320,
      str({k: hb_mid[k] for k in ("samples", "reads", "muted", "muteGaps", "muteMs")}))

check("C2 静音期间全部 PCM 为零，恢复前不会漏入 VAD/转写",
      all(all(v == 0.0 for v in block) for block in m.pcm[1:]))

# 静音中即使 60 秒没有新帧，看门狗也不误报；STOP 不当作静音（退出后由看门狗处理）。
m2 = CallMuteModel()
m2.start(0)
m2.on_interrupt("MUTE", 1000)
m2.watchdog_tick(100000)
check("C3 静音期间超过 12s 没有新帧也不累计看门狗",
      m2.watchdog == 0 and m2.system_muted is True)

m.on_interrupt("UNMUTE", 40000)
hb_end = m.heartbeat(40000)
m.frame(40040, 0.25)
m.watchdog_tick(40040)
check("C4 恢复后 muted=false、muteMs=完整 30 秒、新帧恢复真实电平且看门狗不报警",
      hb_end["muted"] is False and hb_end["muteMs"] == 30000 and
      m.pcm[-1][0] == 0.25 and m.last_pcm_at == 40040 and m.watchdog == 0 and
      [e[0:2] for e in m.events] == [("begin", "mute"), ("end", "unmute")],
      f"muteMs={hb_end['muteMs']}, events={m.events}")

# 场景 2：静音开始时没有新帧，恢复瞬间重置基准；之后真正的 12s 停顿仍会被看门狗抓住。
m3 = CallMuteModel()
m3.start(0)
m3.frame(1000, 0.25)
m3.on_interrupt("MUTE", 5000)
m3.on_interrupt("UNMUTE", 50000)
m3.last_pcm_at = 50000  # 与 onRecorderMicGap 的恢复重置一致
m3.watchdog_tick(51000)
check("C5 恢复瞬间重置 lastPcmAt，避免把静音期间旧时刻误判为卡死",
      m3.watchdog == 0 and m3.last_pcm_at == 50000)
m3.watchdog_tick(63000)  # 距离恢复 13 秒，仍无新帧 → 真正的停顿
check("C6 恢复后若真的不再出帧，超过 12s 看门狗照常累计（回归到原有兜底）",
      m3.watchdog == 1)

# 场景 3：重复 MUTE 不重复计次；第二次通话重新计次；STOP 退出静音占位。
m4 = CallMuteModel()
m4.start(0)
m4.on_interrupt("MUTE", 1000)
m4.on_interrupt("MUTE", 2000)
m4.on_interrupt("UNMUTE", 11000)
m4.on_interrupt("STOP", 12000)
check("C7 重复 MUTE 幂等；STOP 不会让应用永久停在静音态",
      m4.mute_count == 1 and m4.system_muted is False and m4.mute_total_ms == 10000 and
      [e[1] for e in m4.events] == ["mute", "unmute"])

m4.on_interrupt("MUTE", 50000)
m4.on_interrupt("UNMUTE", 52000)
hb2 = m4.heartbeat(52000)
check("C8 同一采集会话第二次通话：muteGaps=2，muteMs 累加为 12 秒",
      hb2["muteGaps"] == 2 and hb2["muteMs"] == 12000 and hb2["muted"] is False)

# 场景 4：回退到 PAUSE/RESUME 的机型，RESUME 必须主动 cap.start()。
m5 = CallMuteModel()
m5.start(0)
m5.on_interrupt("PAUSE", 1000)
m5.frame(1020)  # 静音占位期间即使来帧也清零
before = m5.muted_samples
m5.on_interrupt("RESUME", 4000)
check("C9 PAUSE→RESUME 路径主动 start() 一次，并结束静音缺口",
      m5.resume_starts == 1 and m5.system_muted is False and
      m5.mute_total_ms == 3000 and before == 320 and m5.events[-1][1] == "resume")

# 场景 5：新一轮 start() 重置上一轮计数。
m4.start(60000)
hb_new = m4.heartbeat(60000)
check("C10 新一轮 start() 后 heartbeat 的 muted/muteGaps/muteMs/muteSamples 全部归零",
      hb_new["muted"] is False and hb_new["muteGaps"] == 0 and
      hb_new["muteMs"] == 0 and hb_new["muteSamples"] == 0 and hb_new["samples"] == 0)

print("\n== D. 研究结论与文档记录 ==")
check("D1 HARMONY_NOTES 记录官方依据、隐私边界、实现口径与真机回归点",
      "## 9. 通话并发录音：静音打断与结束后恢复" in NOTES and
      "Two Stream Cannot Mix" in NOTES and
      "MUTE_WHEN_INTERRUPTED" in NOTES and
      "setWillMuteWhenInterrupted(true)" in NOTES and
      "不能录到通话内容" in NOTES and
      "watchdog_mic_stall_ms" in NOTES and
      "tests/test_call_mute_recovery.py" in NOTES)
check("D2 TESTING 已登记新测试并补齐仓库现有测试清单",
      "test_call_mute_recovery.py" in TESTING and
      "test_night_wake_window.py" in TESTING and
      "test_push_catalog_yield.py" in TESTING)

fails = [n for n, ok in results if not ok]
print(f"\nRESULT: {len(results) - len(fails)} passed / {len(fails)} failed")
raise SystemExit(1 if fails else 0)