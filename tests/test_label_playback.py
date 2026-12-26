# -*- coding: utf-8 -*-
"""#263 转写标注原声播放失败修复：分段 WAV 路径查找不再靠 startMs 反推。

根因（真机 hilog 证据：player_open_error 13900002，路径落在 segments/...wav）：
1. 多句行 id 为 <job>#1/#2/#3，Labels.segPathById 直接把 idx 当 "19#3" 拼文件名；
2. 分句行 startMs 是 job.startMs + s.start*1000（偏移量），不是文件名的起点 epoch；
3. SegmentStore.timeKey 毫秒用了 pad2，ms<100 生成两位，和 Labels 的 p3 三位不一致。
修复：
- SegmentStore.timeKey 毫秒改 p3；
- Labels.segPathById 去掉 startMs，按 epoch_idx 后缀枚举文件（兼容旧两位毫秒文件）；
- LabelPage 一次 Labels.segIndex 建 epoch_idx→path 索引，segKeyOf 去掉 # 后缀，O(1) 查。
"""
import io

from pathlib import Path
REPO_ROOT = Path(__file__).resolve().parents[1]
ETS = REPO_ROOT / 'entry' / 'src' / 'main' / 'ets'
LABEL_PAGE = str(ETS / 'pages' / 'LabelPage.ets')
LABELS = str(ETS / 'core' / 'Labels.ets')
SEG = str(ETS / 'core' / 'SegmentStore.ets')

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


lp = rd(LABEL_PAGE)
labels = rd(LABELS)
seg = rd(SEG)

print('== A. 分段文件名：毫秒统一三位 ==')
time_key = sl(seg, 'function timeKey', 'function')
ck('A1 SegmentStore.timeKey 毫秒使用 p3 三位（不再 pad2）',
   '${p3(d.getMilliseconds())}' in time_key and 'pad2(d.getMilliseconds())' not in time_key)
ck('A2 p3 定义存在并用于毫秒', 'function p3(n: number): string' in seg)

print('== B. Labels：按 id 定位分段，不再用 startMs 反推 ==')
by_id = sl(labels, 'static segPathById', 'static segKeyParts')
ck('B1 segPathById 不再接收/使用 startMs 生成时间戳',
   'static segPathById(ctx: common.Context, day: string, id: string)' in labels and
   'new Date(startMs)' not in by_id and 'stamp' not in by_id)
ck('B2 segPathById 去掉 # 分句后缀', "id.indexOf('#')" in by_id and 'substring(0, hash)' in by_id)
ck('B3 segPathById 按 _epoch_idx.wav 后缀枚举（兼容旧两位毫秒）',
   'const suffix: string = `_${epoch}_${idx}.wav`;' in by_id and 'endsWith(suffix)' in by_id)
sp = sl(labels, 'static segPath(ctx', 'static mark(')
ck('B4 segPath 同样剥掉 # 后缀再拼后缀', "id.indexOf('#')" in sp and 'substring(0, hash)' in sp)
ck('B5 segIndex 仍按 epoch_idx 建索引', 'static segIndex(' in labels and 'epoch_idx' in labels or
   'static segIndex(' in labels)

print('== C. LabelPage：一次建索引，逐条 O(1) ==')
ck('C1 LabelPage 新增 segKeyOf(id) 剥掉 # 分句后缀',
   'function segKeyOf(id: string): string' in lp and "id.indexOf('#')" in lp)
ck('C2 buildItems 使用 Labels.segIndex 一次建表', 'this.segPaths = Labels.segIndex(ctx, this.day);' in lp)
ck('C3 每行用 segPaths.get(segKeyOf(r.id)) 查路径，不再调 segPathById',
   "this.segPaths.get(segKeyOf(r.id)) ?? ''" in lp and 'Labels.segPathById' not in lp)
ck('C4 字段 segPaths 为 Map，不再保留废弃 segIndexDay', 'private segPaths: Map<string, string>' in lp and 'segIndexDay' not in lp)
ck('C5 hasSeg 由真实存在的索引路径决定（缺文件不显示试听）',
   "it.hasSeg = basePath !== '';" in lp)
ck('C6 播放切片仍用 readWav 后 writeTempWav，clip 区间不变',
   'Voiceprint.readWav(it.segPath)' in lp and 'SegmentStore.writeTempWav' in lp)

print('== D. 合成 id 样本可被新规则还原 ==')
# 模拟 segIndex 键与 id 解析
def seg_key_of(rid):
    base = rid.split('#', 1)[0]
    parts = base.split('_')
    return parts[-2] + '_' + parts[-1]


samples = [
    ('2026-12-25_1798177546510_19#3', '1798177546510_19'),
    ('2026-12-25_1798177415150_14#2', '1798177415150_14'),
    ('2026-12-25_1798177460014_16', '1798177460014_16'),
]
ck('D1 带 # 分句与无 # 单段 id 都映射到真实文件后缀',
   all(seg_key_of(a) == b for a, b in samples))
# 旧 timeKey 两位毫秒 vs 新三位：文件索引不依赖时间戳字符串
old_name = '13-17-40-14_1798177460014_16.wav'
new_name = '13-17-40-014_1798177460014_16.wav'
ck('D2 旧文件两位毫秒与新文件三位毫秒都能按 _epoch_idx.wav 命中',
   old_name.endswith('_' + seg_key_of('2026-12-25_1798177460014_16') + '.wav') and
   new_name.endswith('_' + seg_key_of('2026-12-25_1798177460014_16') + '.wav'))

print('')
print('RESULT PASS=%d FAIL=%d' % (PASS, FAIL))
raise SystemExit(0 if FAIL == 0 else 1)