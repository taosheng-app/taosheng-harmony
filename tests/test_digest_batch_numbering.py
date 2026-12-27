# -*- coding: utf-8 -*-
"""整理模块对齐原版 DigestPrompt/DigestEvidence 的回归检查。

覆盖：
1. 多批整理批内编号与越界防护（2026-12-27 真机 17:09 截断事故）；
2. normalize 契约：缺失 events 报格式错、排序去重叠、coverAll 补全、20 行零事件重试；
3. evidence 校验、标题/摘要/要点/人物/地点清洗、items 类别与媒体过滤、done_hints 校验；
4. 坐标按整天原始原话（coordRows）换算；待整理数扣除环境音段；
5. 整理结果原子落盘；情境读取批内缓存。
"""
import io
import re

from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
DIGEST = REPO_ROOT / 'entry' / 'src' / 'main' / 'ets' / 'core' / 'Digest.ets'
MARKS = REPO_ROOT / 'entry' / 'src' / 'main' / 'ets' / 'core' / 'Marks.ets'
STORE = REPO_ROOT / 'entry' / 'src' / 'main' / 'ets' / 'core' / 'MemoryStore.ets'
RECORD = REPO_ROOT / 'entry' / 'src' / 'main' / 'ets' / 'pages' / 'Record.ets'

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


src = rd(DIGEST)
marks = rd(MARKS)
store = rd(STORE)
record = rd(RECORD)
build = sl(src, 'static buildTranscript', 'static debugSituation')
norm = sl(src, 'private static normalize', 'private static dayRowNo')
helpers = sl(src, 'private static cleanStr', 'private static normalize')
run = sl(src, 'static async run(', 'private static async reconcilePlaces')
save = sl(src, 'static save(', 'function clockSec')

print('== A. 模型输入按批内编号 ==')
ck('A1 buildTranscript 原话行号改为批内 i-start+1',
   'transcript += `[${i - start + 1}]' in build and 'transcript += `[${i + 1}]' not in build)
ck('A2 情境日志行号也改为批内编号',
   "log('digest_situation', `${i - start + 1}" in build)
ck('A3 Marks 仍是批内 1 起编号（口径一致）', 'lines.push(k - start + 1);' in marks)

print('== B. normalize 坐标换算与越界防护 ==')
ck('B1 normalize 接收批次 end 与证据开关',
   'normalize(rd: RawDigest, feed: TranscriptRow[], start: number, end: number,' in src and
   'requireEvidence: boolean = false' in src)
ck('B2 调用 normalize 时传入 end 和 requireEvidence',
   'Digest.normalize(rd, feed, start, end, requireEvidence)' in src)
ck('B3 事件编号先钳到 1..本批行数，越界丢弃而非算成 0',
   'if (f < 1)' in norm and 'if (t > total)' in norm and 'if (f > total || t < f)' in norm)
ck('B4 行号无效/越界时不产出 0 坐标事件',
   'if (Number.isNaN(rawF) || Number.isNaN(rawT))' in norm and
   'if (nf <= 0 || ntRaw <= 0 || atF < 0 || atT >= feed.length || atT < atF)' in norm)
ck('B5 事件起止下标按批内编号换算', 'const atF: number = start + range.from - 1;' in norm and
   'const atT: number = start + range.to - 1;' in norm)
ck('B6 lineRowId 支持 end 边界，items/done_hints 不会串到下一批',
   'private static lineRowId(feed: TranscriptRow[], start: number, line?: number, end?: number)' in src and
   'Digest.lineRowId(feed, start, line, end)' in norm and
   'Digest.lineRowId(feed, start, Number.isNaN(ln) ? undefined : ln, end)' in src)
ck('B7 lineRowId 拒绝小数行号', 'Math.floor(n) !== n' in src)

print('== C. 两批坐标模拟 ==')
feed_ids = ['id0', 'id1', 'id2', 'id3', 'id4', 'id5']
row_no = {rid: i + 1 for i, rid in enumerate(feed_ids)}
start, end = 3, 6
total = end - start


def line_row_id(line):
    if line is None or line < 1 or int(line) != line:
        return ''
    at = start + line - 1
    if at < 0 or at >= min(end, len(feed_ids)):
        return ''
    return feed_ids[at]


e_from, e_to = 1, 3
nf = row_no[line_row_id(e_from)]
nt = row_no[line_row_id(e_to)]
atF = start + e_from - 1
atT = start + e_to - 1
ck('C1 第2批 from=1,to=3 正确映射到 feed 4..6 行',
   (nf, nt, atF, atT) == (4, 6, 3, 5), str((nf, nt, atF, atT)))
old_at = start + 4 - 1
ck('C2 旧口径 start+绝对行号 会越界', old_at >= end)
ck('C3 新口径不会出现 0 坐标事件（模拟有效事件）', nf > 0 and nt > 0)
ck('C4 越界行号被丢弃（0 或大于本批总行数）', line_row_id(0) == '' and line_row_id(total + 1) == '')

print('== D. normalize 对齐原版 DigestPrompt.parse ==')
ck('D1 events 缺失/非数组抛格式错误', 'if (!Array.isArray(rd.events))' in norm and
   "throw new DigestFormatError('missing_events')" in norm)
ck('D2 事件按 from 排序并去重叠', 'rawRanges.sort(' in norm and
   'Math.max(rawRanges[i].from, covered + 1)' in norm and 'covered = rawRanges[i].to' in norm)
ck('D3 20 行以上零事件按格式错误拆批重试', 'EMPTY_RESULT_MIN_LINES' in norm and
   "throw new DigestFormatError('empty_events')" in norm)
ck('D4 coverAll 补齐全部行（首尾钳制+最长停顿切点）', 'static coverAll' in helpers and
   'starts[0] = 1' in helpers and 'ends[ranges.length - 1] = total' in helpers and
   'bestPause' in helpers and 'ends[i] = cut - 1' in helpers)
ck('D5 标题空兜底未命名并截断 30 字', "title = '未命名'" in norm and 'title.length > 30' in norm)
ck('D6 摘要空/证据驳回回退前两条要点', 'Digest.summaryOf(points)' in norm and
   'static summaryOf' in helpers)
ck('D7 场景空或未知枚举归其他', 'static sceneOf' in helpers and "return '其他'" in helpers and
   'DIGEST_SCENES.indexOf(value) < 0' in helpers and 'Digest.sceneOf(e.scene, enumerated)' in norm)
ck('D8 证据点数按事件模型原始范围校验', 'Digest.parsePoints(e, modelRange.from, modelRange.to, requireEvidence)' in norm and
   'static evidenceSupported' in helpers and 'Digest.evidenceSupported(refs[i], modelFrom, modelTo)' in helpers)
ck('D9 摘要证据驳回清空', 'e.evidence.summary' in norm and 'Digest.evidenceSupported(sref, modelRange.from, modelRange.to)' in norm)
ck('D10 人物过滤说话人标签并按原话具名校验', "p.startsWith('说话人')" in norm and
   'Digest.namedIn(p, sliceF, sliceT, feed)' in norm)
ck('D11 地点未在原话出现时清空', 'mentioned' in norm and "place = ''" in norm)
ck('D12 items 仅接收原版提取类别', 'DIGEST_EXTRACTED.indexOf(category) < 0' in norm)
ck('D13 排除别人答应我的待办', "category === '待办' && kind === DIGEST_OTHERS_PROMISED" in norm)
ck('D14 媒体事件不提取条目', 'DIGEST_NO_ITEMS_SCENES.indexOf(out.events[evIdx].scene) >= 0' in norm)
ck('D15 非待办条目 kind 清空', "category === '待办' ? Digest.cleanStr(it.kind) : ''" in norm)
ck('D16 条目 who 非待办且需证据时按事件原话校验', 'Digest.namedIn(who, start + evRange.from - 1' in norm)
ck('D17 条目 line 必须为批内整数', 'Math.floor(rawLine) === rawLine' in norm and 'rawLine <= total' in norm)
ck('D18 done_hints item_id 限定本轮待办白名单、line_id 必须在本批',
   'allowedIds.indexOf(n) < 0' in src and "if (rowId === '')" in src and
   'if (Array.isArray(rd.done_hints))' in src)
ck('D19 模型 JSON 前后有客套话时截取首个 { 到末个 } 重试', "content.indexOf('{')" in src and
   "content.lastIndexOf('}')" in src)

print('== E. 坐标、待整理数、落盘与性能 ==')
ck('E1 Digest.run 支持 coordRows 建立整天坐标映射',
   'coordRows?: TranscriptRow[]' in run and 'const mapRows: TranscriptRow[] = coordRows' in run and
   'Digest.rowNo.set(rid, i + 1)' in run)
ck('E2 MemoryStore 传入整天原话 all 作为坐标基准并据此继承 peopleEdits',
   'Digest.run(ctx, rows, day, context, ignored, undefined, undefined, undefined, true, all)' in store and
   'MemoryStore.applyPeopleEditsToBatch(all, prevEvents, res.events, res.items)' in store)
ck('E3 首页待整理数也剔除环境音不整理段',
   'EnvSound.filterForDigest(ctx, outRows).length' in record)
ck('E4 整理结果原子写盘（防闪退半截 JSON）', 'AtomicFile.readText(path)' in save and
   'AtomicFile.writeText(path, JSON.stringify(saved))' in save and 'TRUNC' not in save)
ck('E5 情境读取按批缓存，不再每行重读整份 JSONL',
   'spanCache: Map<string, ContextSpan[]>' in build and "spansOf('env', dk)" in build and
   'SituationStore.spans(ctx, dk, kind)' in build)
ck('E6 超长单行保护在分批阶段生效',
   'MAX_SINGLE_ROW_CHARS' in src and 'throw new DigestFormatError' in src)
ck('E7 时间线标题 LazyForEach 键含数据版本与筛选，整理后事件计数不沿用旧组件',
   "tlhead_${day}_${this.timelineRev}_${this.timelineFilter}" in record)

print('== F. coverAll 停顿切点模拟 ==')
# 4 行，两事件 [1,1] [4,4]，中间空档 2..3；第 2→3 行停顿最长，切点 k=3，空档 2 归前、3 归后。
rows_ms = [(0, 1000), (1000, 1000), (7000, 1000), (8000, 1000)]
starts, ends = [1, 4], [1, 4]
starts[0] = 1
ends[-1] = 4
cut = 4
best = -10**18
for k in range(4, 1, -1):
    prev_end = rows_ms[k - 2][0] + rows_ms[k - 2][1]
    pause = rows_ms[k - 1][0] - prev_end
    if pause > best:
        best = pause
        cut = k
ends[0], starts[1] = cut - 1, cut
ck('F1 空档按最长停顿切开且每行都归属一个事件',
   starts == [1, 3] and ends == [2, 4] and starts[1] == ends[0] + 1, str((starts, ends)))

print()
print('RESULT PASS=%d FAIL=%d' % (PASS, FAIL))
raise SystemExit(0 if FAIL == 0 else 1)