# -*- coding: utf-8 -*-
"""定时推送录音停顿回归守护（2026-12-27 12:01 主线程被分类汇总堵 13 秒）。

现象：23:00 / 12:00 定时推送启动后，录音看门狗报 watchdog_mic_stall_ms=13058、
XCollie BlockMonitor Duration Time: 13040 ms（uv_io_cb），期间少采约 13.6s / 16.3s。
根因：PushDaily.run 到点构建分类汇总 MemoryDocs.buildCatalog(ctx, ...)；
该函数对全部历史条目标题/重点逐条同步 MemoryStore.transcripts()（loadTranscripts）和
MemoryStore.loadDay()，60 天数据反复读盘 + JSON.parse，主线程被串成十几秒的长阻塞。

修复：buildCatalog 改 async，用已有 Coop.Slicer 时间片每处理一项让出事件循环，并按天缓存
原话/digest，避免同一天多个条目重复 loadTranscripts。所有调用方正确 await；
记忆页 buildExtras 异步返回后按 extrasSeq 丢弃过期结果。
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ETS = ROOT / "entry" / "src" / "main" / "ets"
MEMDOCS = (ETS / "core" / "MemoryDocs.ets").read_text(encoding="utf-8")
PUSH = (ETS / "core" / "PushDaily.ets").read_text(encoding="utf-8")
HIGHLIGHTS = (ETS / "core" / "Highlights.ets").read_text(encoding="utf-8")
MEMPAGE = (ETS / "pages" / "MemoryPage.ets").read_text(encoding="utf-8")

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


check("B1 MemoryDocs 引入 Slicer", "import { Slicer } from './Coop';" in MEMDOCS)
check("B2 buildCatalog 改为 async Promise<CatalogDoc[]>",
      "static async buildCatalog(ctx: common.Context, flags: CatalogFlags, now: number = Date.now()): Promise<CatalogDoc[]> {"
      in MEMDOCS)
cat = slice_between(MEMDOCS, "static async buildCatalog", "return out;\n  }\n}")
check("B3 buildCatalog 内创建 Slicer 并 await step",
      "const slicer: Slicer = new Slicer();" in cat and cat.count("await slicer.step();") >= 3,
      f"steps={cat.count('await slicer.step();')}")
check("B4 条目循环按天缓存 rows/digest，不再每个条目重复读盘",
      "let rowsDay: string = '';" in cat and "let dgDay: string = '';" in cat and
      "if (it.day !== rowsDay) {" in cat and "if (it.day !== dgDay) {" in cat)
check("B5 重点与最近 30 天索引同样走缓存",
      "if (rec.day !== rowsDay) {" in cat and "if (d !== dgDay) {" in cat)
check("B6 PushDaily 正确 await buildCatalog",
      "const cats: CatalogDoc[] = await MemoryDocs.buildCatalog(ctx, {" in PUSH)
check("B7 Highlights.build 改为 async 并 await buildCatalog",
      "static async build(ctx: common.Context, now: number = Date.now()): Promise<string> {" in HIGHLIGHTS and
      "const docs: CatalogDoc[] = await MemoryDocs.buildCatalog(ctx," in HIGHLIGHTS)
check("B8 MemoryPage.buildExtras 改为 async，并在 await 后检查 seq 防止旧结果回写",
      "private async buildExtras(): Promise<void> {" in MEMPAGE and
      "const seq: number = this.extrasSeq;" in MEMPAGE and
      "const hl: string = await Highlights.build(ctx);" in MEMPAGE and
      "if (seq !== this.extrasSeq || this.byDay || this.cat !== 10) {" in MEMPAGE)
check("B9 MemoryPage 不再同步 fire-and-forget 设置 extrasLoading",
      "this.buildExtras().then(() => {" in MEMPAGE and
      "this.buildExtras();\n      this.extrasLoading = false;" not in MEMPAGE)

fails = [n for n, ok in results if not ok]
print(f"\nRESULT: {len(results) - len(fails)} passed / {len(fails)} failed")
raise SystemExit(1 if fails else 0)