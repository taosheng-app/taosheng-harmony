# -*- coding: utf-8 -*-
"""d296 定时整理调度对齐原版（PipelineDue / PipelineRunRules / TimedDigestRecovery / DigestWindows）。

用户反馈：设置 30 分钟整理一次，实际没有每半小时整理。对照原版后补齐：
- core/DigestSchedule.ets 纯规则：按模式持久化 lastAttempt/lastSuccess/failure/failures；
  可重试失败 5/10/20… 退避封顶一个间隔，密钥/额度阻塞仍按间隔重试；
  lastAttempt 取本轮开始时刻，不随整理耗时漂移；时间点用代次+since+完成凭据补最近漏点。
- Settings：按模式读写历史；开定时重置当前模式；同模式重复点击不再重置计时；改模式/时间点换新代次。
- Record.tickAutoDigest：到点先补转写（跳过“还没到转写时间”，保留 WiFi-only），
  待转写段邻近时 DigestReadiness 不算说完；成功/无新内容也推进 lastAttempt，失败按类型落历史。
- 恢复备份时清理新调度水位。
"""
import io
import re

from pathlib import Path
REPO_ROOT = Path(__file__).resolve().parents[1]
ROOT = REPO_ROOT / 'entry' / 'src' / 'main' / 'ets'
SCHED = str(ROOT / 'core' / 'DigestSchedule.ets')
SETTINGS = str(ROOT / 'core' / 'Settings.ets')
RECORD = str(ROOT / 'pages' / 'Record.ets')
SETPAGE = str(ROOT / 'pages' / 'SettingsPage.ets')
READY = str(ROOT / 'core' / 'DigestReadiness.ets')
ASRSCH = str(ROOT / 'core' / 'AsrSchedule.ets')
RESTORE = str(ROOT / 'core' / 'RestorePending.ets')

PASS = 0
FAIL = 0


def rd(p):
    with io.open(p, encoding='utf-8') as f:
        return f.read()


def ck(name, cond, detail=''):
    global PASS, FAIL
    if cond:
        PASS += 1
        print('PASS ', name)
    else:
        FAIL += 1
        print('FAIL ', name, detail)


def sl(src, a, b):
    i = src.find(a)
    if i < 0:
        return ''
    j = src.find(b, i + len(a))
    return src[i:] if j < 0 else src[i:j]


sch = rd(SCHED)
settings = rd(SETTINGS)
record = rd(RECORD)
setpage = rd(SETPAGE)
ready = rd(READY)
asrsch = rd(ASRSCH)
restore = rd(RESTORE)

print('== A. DigestSchedule 纯规则 ==')
ck('A1 nextAttemptAt 按间隔与指数退避封顶实现',
   "delay = Math.min(interval, DigestSchedule.RETRY_BASE_MS * Math.pow(2, exp));" in sch)
ck('A2 started 先落 lastAttempt 并标 retryable/failures+1',
   'failure: \'retryable\',' in sl(sch, 'static started', 'static completed') and
   'failures: before.failures + 1' in sl(sch, 'static started', 'static completed'))
ck('A3 completed 用 started 时刻作为 lastAttempt',
   'lastAttempt: startedAt,' in sl(sch, 'static completed', 'static consumeTicket'))
ck('A4 completed 失败保留旧 lastSuccess 且按原版 failures=before+1',
   'lastSuccess: failure === \'none\' ? now : before.lastSuccess' in sch and
   'failures: failure === \'none\' ? 0 : before.failures + 1' in sch)
ck('A5 consumeTicket 失败可重试不消费、成功或阻塞消费',
   'return !retry || blocked;' in sch)
ck('A6 pendingTimed 用水位 max(since, completed) 且取最近到期点',
   'Math.max(since, completed)' in sch and 't > watermark && t <= now' in sch)
ck('A7 nextPoint 严格晚于 now 最多看 3 天',
   'dayOff <= 2' in sl(sch, 'static nextPoint', 'static decide') and
   't > now' in sl(sch, 'static nextPoint', 'static decide'))
ck('A8 decide 可重试时间点取 max(ticket.target, retryAt)',
   'Math.max(ticket.target, retryAt)' in sch)

print('== B. Settings 持久化与重置边界 ==')
ck('B1 按模式保存 lastAttempt/lastSuccess/failure/failures',
   "Settings.dsKey(m, 'lastAttempt')" in settings and "Settings.dsKey(m, 'lastSuccess')" in settings and
   "Settings.dsKey(m, 'failure')" in settings and "Settings.dsKey(m, 'failures')" in settings)
ck('B2 旧版只有 autoDigestLastAt 时迁移为间隔模式 lastAttempt',
   "m === 'interval' && AppFlags.autoDigestLastAt > 0" in settings)
ck('B3 同模式重复点击 saveAutoDigestMode 直接返回（不重置计时）',
   'if (AppFlags.autoDigestMode === next)' in sl(settings, 'saveAutoDigestMode', 'saveAutoDigestInterval'))
ck('B4 改模式/时间点轮换时间点代次',
   'Settings.rotateDigestTimed(ctx, Date.now());' in settings and
   'Settings.rotateDigestTimed(ctx, Date.now());' in sl(settings, 'saveAutoDigestTimes', 'saveAutoDigestLastAt'))
ck('B5 开启定时整理重置当前模式历史并清 deferred',
   "Settings.saveDigestHistory(ctx, mode, { lastAttempt: now, lastSuccess: 0, failure: 'none', failures: 0 });" in settings)
ck('B6 时间点完成凭据按代次隔离',
   'gen !== ticket.generation' in settings and "KEY_DS_TIMED_DONE_PREFIX + ticket.generation" in settings)
ck('B7 设置页切换模式不再重置 lastAt',
   'saveAutoDigestLastAt(ctx, Date.now())' not in setpage)
ck('B8 设置页文案按新语义更新', '按这次开始整理的时间计间隔' in setpage and '补最近一个到期点' in setpage)

print('== C. Record 定时整理流水线 ==')
tick = sl(record, 'private async tickAutoDigest', 'private async tickQuiet')
ck('C1 tick 用模式历史 + DigestSchedule.decide',
   'Settings.loadDigestHistory(ctx, mode)' in tick and 'DigestSchedule.decide(mode, nowMs, intervalMin, before, ticket)' in tick)
ck('C2 到点先补转写再读原话整理',
   tick.find('await this.drainTranscribeForDigest();') > 0 and
   tick.find('await this.drainTranscribeForDigest();') < tick.find('SegmentStore.loadTranscripts(ctx, today)'))
ck('C3 转写阶段调用 pumpUploads(true) 跳过时间等待',
   'await this.pumpUploads(true);' in record and 'AsrSchedule.gate(Date.now(), ignoreIntervalWait || !!job.importId, source, !!job.importId)' in record)
ck('C4 AsrSchedule.gate 支持 ignoreIntervalWait 且仍保留 WiFi 门控',
   'static gate(now: number, ignoreIntervalWait?: boolean, source: string = AppFlags.asrSource,' in asrsch and
   '!AppFlags.asrRealtime && ignoreIntervalWait !== true' in asrsch and
   "source !== 'local' && AppFlags.asrWifiOnly && !AsrSchedule.onWifi()" in asrsch)
ck('C5 DigestReadiness.readyRows 接收 pendingStarts 并检查邻近待转写段',
   'pendingStarts?: number[]' in ready and 'session[0].startMs - gapMs, maxEnd + gapMs' in ready)
ck('C6 no_rows/not_settled/no_new 都推进 lastAttempt（不原地每分钟重试）',
   tick.count('DigestSchedule.completed(before, startedAt, Date.now(), false, false)') >= 3)
ck('C7 成功后 completed 用完成时间更新 lastSuccess、保存 sig、清 deferred',
   'DigestSchedule.completed(before, startedAt, finishedAt, false, false)' in tick and
   'Settings.saveAutoDigestLastSig(ctx, sig);' in tick and 'Settings.saveDigestDeferred(ctx, []);' in tick)
ck('C8 抛错按阻塞/可重试落历史并决定是否消费时间点凭据',
   'DigestSchedule.consumeTicket(retry, blocked)' in tick and
   'DigestSchedule.completed(before, startedAt, finishedAt, retry, blocked)' in tick)
ck('C9 catch/finally 释放 digestTickBusy', 'finally {' in tick and 'this.digestTickBusy = false;' in tick)
ck('C10 启动 3 秒仍触发一次检查（跨启动接续）', 'this.tickAutoDigest();' in record)
ck('C11 夜间睡眠监测不再拦截定时整理（对齐原版流水线无 sleeping 门控）',
   'this.sleeping' not in tick)

print('== D. 规则数值模拟（与 ArkTS 实现同公式） ==')
MIN = 60000
RETRY_BASE = 5 * MIN


def next_attempt_at(interval_min, h):
    interval = interval_min * MIN
    delay = interval
    if h['failure'] == 'retryable':
        exp = min(max(h['failures'] - 1, 0), 30)
        delay = min(interval, RETRY_BASE * (2 ** exp))
    return h['lastAttempt'] + delay


def started(before, at):
    return {'lastAttempt': at, 'lastSuccess': before['lastSuccess'], 'failure': 'retryable',
            'failures': before['failures'] + 1}


def completed(before, started_at, now, retry, blocked):
    failure = 'blocked' if blocked else ('retryable' if retry else 'none')
    return {'lastAttempt': started_at,
            'lastSuccess': now if failure == 'none' else before['lastSuccess'],
            'failure': failure, 'failures': 0 if failure == 'none' else before['failures'] + 1}


# D1 30 分钟整点：19:10:51 开始 -> 19:40:51 到点；即使整理耗时 3 分钟，下一次仍按开始时刻 +30m
t0 = 1798197051273
h0 = {'lastAttempt': t0, 'lastSuccess': 0, 'failure': 'none', 'failures': 0}
ck('D1 30 分钟边界按 lastAttempt 精确到毫秒', next_attempt_at(30, h0) == t0 + 30 * MIN)
done = completed(h0, t0 + 30 * MIN, t0 + 33 * MIN, False, False)
ck('D2 整理耗时 3 分钟不漂移：下次=本轮开始+30m', next_attempt_at(30, done) == t0 + 60 * MIN)
# D3 可重试失败退避：5、10、20、30、30 分钟
h = h0
gaps = []
for i in range(5):
    s = started(h, t0)
    h = completed(h, t0, t0 + 10000, True, False)
    gaps.append((next_attempt_at(30, h) - t0) // MIN)
ck('D3 可重试失败退避 5/10/20/30/30 分钟', gaps == [5, 10, 20, 30, 30], str(gaps))
# D4 阻塞错误按设定间隔重试（不缩短为 5 分钟）
h = h0
s = started(h, t0)
h = completed(h, t0, t0 + 10000, False, True)
ck('D4 密钥/额度阻塞仍按 30 分钟再试', next_attempt_at(30, h) == t0 + 30 * MIN)
# D5 成功清零失败
h = {'lastAttempt': t0, 'lastSuccess': 1, 'failure': 'retryable', 'failures': 3}
h = completed(h, t0, t0 + 999, False, False)
ck('D5 成功清零 failures 并更新 lastSuccess', h['failures'] == 0 and h['lastSuccess'] == t0 + 999)
print()
print('RESULT PASS=%d FAIL=%d' % (PASS, FAIL))
raise SystemExit(0 if FAIL == 0 else 1)