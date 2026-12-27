# -*- coding: utf-8 -*-
"""多批整理：模型输入行号必须按批内 1..N 编号，落盘坐标才能正确翻回当天行号。

真机复现（2026-12-27 20:34）：
- 当天整理 feed=476 行，切成 2 批（1-317 / 318-476）。
- buildTranscript 原来用 feed 绝对下标 [i+1]，第 2 批提示词从 [318] 开始。
- normalize/Marks/digest.md 都按“本批编号从 1 开始”解析（start + line - 1），
  第 2 批所有事件越界成 from=0/to=0/startMs=0，再被 Coalesce 吞进上一件事件，
  首页最新事件一直停在第一批结尾 17:09。
"""
import io
import re

from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
DIGEST = REPO_ROOT / 'entry' / 'src' / 'main' / 'ets' / 'core' / 'Digest.ets'
MARKS = REPO_ROOT / 'entry' / 'src' / 'main' / 'ets' / 'core' / 'Marks.ets'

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
build = sl(src, 'static buildTranscript', 'static debugSituation')
norm = sl(src, 'private static normalize', 'private static dayRowNo')

print('== A. 模型输入按批内编号 ==')
ck('A1 buildTranscript 原话行号改为批内 i-start+1',
   'transcript += `[${i - start + 1}]' in build and 'transcript += `[${i + 1}]' not in build)
ck('A2 情境日志行号也改为批内编号',
   "log('digest_situation', `${i - start + 1}" in build)
ck('A3 Marks 仍是批内 1 起编号（口径一致）', 'lines.push(k - start + 1);' in marks)

print('== B. normalize 坐标换算与越界防护 ==')
ck('B1 normalize 接收批次 end 以限制批内行号', 'normalize(rd: RawDigest, feed: TranscriptRow[], start: number, end: number)' in src)
ck('B2 调用 normalize 时传入 end', 'Digest.normalize(rd, feed, start, end)' in src)
ck('B3 事件编号先钳到 1..本批行数，越界丢弃而非算成 0',
   'if (f < 1)' in norm and 'if (t > total)' in norm and 'if (f > total || t < f)' in norm)
ck('B4 行号无效/越界时不产出 0 坐标事件',
   'if (Number.isNaN(rawF) || Number.isNaN(rawT))' in norm and
   'if (nf <= 0 || ntRaw <= 0)' in norm)
ck('B5 事件起止下标按批内编号换算', 'const atF: number = start + f - 1;' in norm and
   'const atT: number = start + t - 1;' in norm)
ck('B6 lineRowId 支持 end 边界，items/done_hints 不会串到下一批',
   'private static lineRowId(feed: TranscriptRow[], start: number, line?: number, end?: number)' in src and
   'Digest.lineRowId(feed, start, it.line, end)' in norm and
   'Digest.lineRowId(feed, start, Number.isNaN(ln) ? undefined : ln, end)' in src)

print('== C. 两批坐标模拟 ==')
# 模拟 feed 6 行，批1 [0,3) 批2 [3,6)，批2 的模型编号是 1..3。
feed_ids = ['id0', 'id1', 'id2', 'id3', 'id4', 'id5']
row_no = {rid: i + 1 for i, rid in enumerate(feed_ids)}
start, end = 3, 6
total = end - start

def line_row_id(line):
    if line is None or line < 1:
        return ''
    at = start + line - 1
    if at < 0 or at >= min(end, len(feed_ids)):
        return ''
    return feed_ids[at]

# 模型按提示词返回批内 1..3
e_from, e_to = 1, 3
nf = row_no[line_row_id(e_from)]
nt = row_no[line_row_id(e_to)]
atF = start + e_from - 1
atT = start + e_to - 1
ck('C1 第2批 from=1,to=3 正确映射到 feed 4..6 行', (nf, nt, atF, atT) == (4, 6, 3, 5), str((nf, nt, atF, atT)))

# 旧口径：提示词给 [4]..[6]，normalize 再 start+line-1 => 越界 -> dayRowNo=0
old_at = start + 4 - 1
ck('C2 旧口径 start+绝对行号 会越界', old_at >= end)
ck('C3 新口径不会出现 0 坐标事件（模拟有效事件）', nf > 0 and nt > 0)
ck('C4 越界行号被丢弃（0 或大于本批总行数）', line_row_id(0) == '' and line_row_id(total + 1) == '')

print()
print('RESULT PASS=%d FAIL=%d' % (PASS, FAIL))
raise SystemExit(0 if FAIL == 0 else 1)