# -*- coding: utf-8 -*-
"""重做/合并面板对齐原版 RedoSheet：本地转写可选、模型纵向卡片不截断、排版像素级对齐。

背景（2026-12-27 兔子真机截图反馈）：
1. 原版 RedoSheet 的转写来源有 本地 / 豆包 / 自定义；鸿蒙版旧表单只有
   “默认（跟随）/ 自建服务 / 豆包”三个横向胶囊，缺 ASR_LOCAL，选不到本地。
2. 模型行用横向 Row 放 “默认（主备）+ 全部 provider · model”，不滚动，
   右侧截断；第三个模型直接点在屏外选不到。原版是纵向单选卡片列表，天然完整可见。
3. 旧表单分段是两颗橙色胶囊、标题 Bold、按钮 46 高圆角 23、面板底色 bg、
   高度 MEDIUM；原版是 track+trackThumb 分段、20/26 SemiBold 标题、
   16 圆角 ActionButton、elevated 面板、表单固定 92% 高度、估算提醒卡 + 单通栏“开始”。

修复：Record.ets 按原版 RedoViews.kt 重写首页重做/合并表单；颜色补
elevated / fill / warning 三个资源；本测试做源码契约 + 关键算法模拟。
"""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ETS = ROOT / "entry" / "src" / "main" / "ets"
RECORD = (ETS / "pages" / "Record.ets").read_text(encoding="utf-8")
REDO = (ETS / "core" / "Redo.ets").read_text(encoding="utf-8")
APUI = (ETS / "common" / "AppUi.ets").read_text(encoding="utf-8")
THEME = (ETS / "common" / "AppTheme.ets").read_text(encoding="utf-8")
LIGHT = json.loads((ROOT / "entry" / "src" / "main" / "resources" / "base" / "element" / "color.json").read_text(encoding="utf-8"))
DARK = json.loads((ROOT / "entry" / "src" / "main" / "resources" / "dark" / "element" / "color.json").read_text(encoding="utf-8"))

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


def color_map(doc):
    return {item["name"]: item["value"].upper() for item in doc["color"]}


LIGHT_COLORS = color_map(LIGHT)
DARK_COLORS = color_map(DARK)

STATE = slice_between(RECORD, "重做/合并时选的转写来源", "homeSheetOpen")
OPEN_REDO = slice_between(RECORD, "private openRedoSheet(", "private setRedoScope(")
RECALC = slice_between(RECORD, "private recalcRedoEstimate(", "private openRedoSheet(")
HELPERS = slice_between(RECORD, "private redoNeedsAsr()", "@Builder\n  redoFormView()")
FORM = slice_between(RECORD, "@Builder\n  redoFormView()", "@Builder\n  redoRunningView()")
SHEET = slice_between(RECORD, ".bindSheet($$this.homeSheetOpen", "}", )

print("== A. 本地转写可选 + 默认选中与就绪状态 ==")
check("A1 Record 导入 ASR_LOCAL", re.search(r"import \{[^}]*ASR_LOCAL[^}]*\} from '\.\./core/AsrRouter';", RECORD) is not None)
check("A2 redoAsrSource 注释与默认值对齐 local/doubao/custom（默认取全局当前）",
      "local/doubao/custom" in STATE and "@State redoAsrSource: string = ASR_LOCAL;" in STATE)
check("A3 openRedoSheet 从 AsrRouter.current 取默认转写，并检查自定义/豆包就绪",
      "this.redoAsrSource = AsrRouter.current();" in OPEN_REDO and
      "this.redoAsrReadyCustom = AsrRouter.ready(ctx, ASR_CUSTOM);" in OPEN_REDO and
      "this.redoAsrReadyDoubao = AsrRouter.ready(ctx, ASR_DOUBAO);" in OPEN_REDO)
check("A4 表单纵向卡片提供 本地/豆包/自定义 三项，顺序对齐原版",
      FORM.find("this.redoAsrOption(ASR_LOCAL, '本地')") >= 0 and
      FORM.find("this.redoAsrOption(ASR_LOCAL, '本地')") < FORM.find("this.redoAsrOption(ASR_DOUBAO, '豆包')") <
      FORM.find("this.redoAsrOption(ASR_CUSTOM, '自定义')"))
check("A5 本地恒就绪、次级行显示免费；未就绪显示服务未配置",
      "if (source === ASR_LOCAL) {\n      return true;\n    }" in HELPERS and
      "return '服务未配置';" in HELPERS and
      "if (source === ASR_LOCAL) {\n      return '免费';\n    }" in HELPERS)
check("A6 云端转写预计沿用原版 3000ms + 音频/5，豆包按单价估费用",
      "this.redoEtaText(3000 + Math.round(this.redoEstAudioMs / 5))" in HELPERS and
      "AsrUsage.price()" in HELPERS and "price.asrPerHour !== null" in HELPERS)
check("A7 Redo.ets 注释与失败文案覆盖 local", "local/doubao/custom" in REDO and
      "转写方式没配好，只能选「只重新整理」" in REDO)

print("\n== B. 模型纵向卡片、全部可见不截断 ==")
check("B1 删除旧横向胶囊 Builder 与“默认（跟随）/默认（主备）”",
      "redoAsrChip(" not in RECORD and "redoLlmChip(" not in RECORD and
      "默认（跟随）" not in FORM and "默认（主备）" not in FORM)
check("B2 转写/模型各用整行单选卡片 Builder，选中态在属性里直接读 @State（避免值参数不刷新）",
      "@Builder\n  redoAsrOption(" in RECORD and "@Builder\n  redoLlmOption(" in RECORD and
      "this.redoAsrSource === source && this.redoAsrReady(source) ? AppColors.selected : AppColors.line" in RECORD and
      "this.redoLlmProviderId === p.id ? AppColors.selected : AppColors.line" in RECORD)
check("B3 转写和模型列表均为 Column(space 8) 纵向排列，没有横向 Row 模型条",
      FORM.count("Column({ space: 8 })") >= 2 and
      "ForEach(Providers.ordered(), (p: ProviderRec) => {\n                this.redoLlmOption(p)" in FORM and
      "Row({ space: 8 }) {\n            this.redoLlmChip" not in FORM)
check("B4 模型卡片标题只用 provider.name（原版 preset.name），不再拼模型名截断",
      "Text(p.name).fontSize(15)" in RECORD and "p.name} · ${p.model}" not in RECORD)
check("B5 单选卡片对齐原版尺寸：18 圆点/7 内点、12 间距、14x11 内边距、16 圆角、选中 accentSoft/fill",
      "Circle().width(18).height(18)" in RECORD and
      "AppColors.selected : AppColors.line" in RECORD and
      "Circle().width(7).height(7).fill(AppColors.onSelected)" in RECORD and
      "margin({ left: 12 })" in RECORD and
      "padding({ left: 14, right: 14, top: 11, bottom: 11 })" in RECORD and
      "borderRadius(16)" in RECORD and
      "AppColors.primarySoft : AppColors.fill" in RECORD)
check("B6 默认整理模型取首个可用 provider，不再留空走主备",
      "const llms: ProviderRec[] = Providers.ordered();" in OPEN_REDO and
      "this.redoLlmProviderId = llms.length > 0 ? llms[0].id : '';" in OPEN_REDO)

print("\n== C. 原版排版像素级对齐：分段、标题、估算卡、按钮、面板 ==")
check("C1 分段控件是原版 track + trackThumb 胶囊滑块（非橙色双胶囊）",
      "borderRadius(999).backgroundColor(AppColors.track)" in FORM and
      "padding({ top: 8, bottom: 8 }).borderRadius(999)" in RECORD and
      "AppColors.trackThumb : Color.Transparent" in RECORD and
      "AppColors.text : AppColors.sub" in RECORD and "AppColors.onAccent" not in slice_between(RECORD, "redoSegItem(", "原版 AsrChoice"))
check("C2 标题 20/26 SemiBold(600)、正文说明 caption 12/16、Label 12 Medium 上留 4",
      ".fontSize(20).lineHeight(26).fontWeight(600)" in FORM and
      ".fontSize(12).lineHeight(16).fontColor(AppColors.sub)" in FORM and
      "Text('用哪个转写').fontSize(12).lineHeight(16).fontWeight(FontWeight.Medium)" in FORM and
      "padding({ top: 4 })" in FORM)
check("C3 新增估算提醒卡：fill 底、14 内边距、16 圆角、4 间距，包含录音/预计/转写费用行",
      "Column({ space: 4 })" in FORM and "padding(14).borderRadius(16).backgroundColor(AppColors.fill)" in FORM and
      "`录音 ${this.redoEtaText(this.redoEstAudioMs).replace('约 ', '')}`" in HELPERS and
      "`预计 ${this.redoEtaText(this.redoEstEtaMs).replace('约 ', '')}`" in HELPERS and
      "`转写 ${cost}`" in HELPERS)
check("C4 提醒行用原版 warning 色并带“· ”前缀；保留原版撤销提示",
      ".fontColor(AppColors.warning)" in FORM and "Text(`· ${w}`)" in FORM and
      "重点和已确认、已完成的待办会保留；${this.redoMerge ? '合并' : '做'}完可以撤销" in FORM)
check("C5 表单底部只有通栏“开始/合并成一件”按钮（无取消按钮），圆角 16、15 SemiBold、14 上下内边距",
      "Text('取消')" not in FORM and "Text(this.redoStartLabel())" in FORM and
      ".fontSize(15).lineHeight(21).fontWeight(600).fontColor(AppColors.onAccent)" in FORM and
      "padding({ top: 14, bottom: 14 })" in FORM and "borderRadius(16).backgroundColor(AppColors.primary)" in FORM)
check("C6 canStart 校验转写就绪/原声是否全过期/整理模型可用/合并条件；全过期文案同原版",
      "private redoCanStart(): boolean" in HELPERS and
      "if (this.redoNeedsAsr() && (this.redoAllExpired() || !this.redoAsrReady(this.redoAsrSource)))" in HELPERS and
      "if (!this.redoLlmReady())" in HELPERS and
      "if (this.redoMerge && (this.redoCount < 2 || this.redoEstReason !== ''))" in HELPERS and
      "return '原声都已过期，无法重新转写';" in HELPERS)
check("C7 重做表单面板高度 92%（原版 fillMaxHeight(0.92f)）、底色 elevated、内容顶部对齐可滚动、自绘原版拖动条并支持下滑关闭",
      "? '92%' : SheetSize.MEDIUM" in RECORD and
      "backgroundColor: AppColors.elevated" in RECORD and
      "dragBar: false" in RECORD and
      "Row().width(36).height(5).borderRadius(2.5).backgroundColor(AppColors.line)" in RECORD and
      "PanGesture({ direction: PanDirection.Down, distance: 4 })" in RECORD and
      "this.homeSheetOpen = false;" in RECORD and
      "Scroll() {\n      Column() {\n        this.redoHandle()" in FORM and ".scrollBar(BarState.Off).edgeEffect(EdgeEffect.None)" in FORM and
      ".align(Alignment.Top)" in FORM)
check("C8 标题与内容间距 26（12+Spacer2+12），内容左右 20、底部 28",
      "margin({ top: 26 })" in FORM and "padding({ left: 20, right: 20, top: 0, bottom: 28 })" in FORM)
check("C9 redoFormView 中 recalc 记录 audioMs/etaMs/expiredEvents/expiredParts 供估算卡与 canStart 使用",
      "this.redoEstAudioMs = est.audioMs;" in RECALC and "this.redoEstEtaMs = est.etaMs;" in RECALC and
      "this.redoEstExpiredEvents = est.expiredEvents;" in RECALC and "this.redoEstExpiredParts = est.expiredParts;" in RECALC)

print("\n== D. 色板与暗色对齐原版 Theme.kt ==")
check("D1 light elevated/fill/warning 色值", LIGHT_COLORS.get("ts_elevated") == "#FFFFFF" and
      LIGHT_COLORS.get("ts_fill") == "#F4F2EF" and LIGHT_COLORS.get("ts_warning") == "#E6A23C")
check("D2 dark elevated/fill/warning 色值", DARK_COLORS.get("ts_elevated") == "#2C2C2E" and
      DARK_COLORS.get("ts_fill") == "#1FFFFFFF" and DARK_COLORS.get("ts_warning") == "#D4A65E")
check("D3 AppColors / ThemeManager 暴露 elevated/fill/warning",
      "static readonly elevated: Resource = $r('app.color.ts_elevated');" in APUI and
      "static readonly fill: Resource = $r('app.color.ts_fill');" in APUI and
      "static readonly warning: Resource = $r('app.color.ts_warning');" in APUI and
      "case 'elevated':" in THEME and "case 'fill':" in THEME and "case 'warning':" in THEME)
check("D4 旧 amber（#B45309）不再用于重做表单提醒", "AppColors.amber" not in FORM)

print("\n== E. 原版 etaText / costText 口径模拟 ==")


def eta_text(ms):
    s = ms // 1000
    if s < 60:
        return f"约 {max(1, s)} 秒"
    if s < 3600:
        return f"约 {(s + 30) // 60} 分钟"
    return f"约 {s // 3600} 小时 {(s % 3600) // 60} 分"


def cost_text(yuan):
    if yuan is None:
        return None
    return "免费" if yuan < 0.005 else f"约 ¥{yuan:.2f}"


check("E1 etaText 边界：0.4s/59s/60s/90s/3600s/9000s",
      eta_text(400) == "约 1 秒" and eta_text(59000) == "约 59 秒" and
      eta_text(60000) == "约 1 分钟" and eta_text(90000) == "约 2 分钟" and
      eta_text(3600000) == "约 1 小时 0 分" and eta_text(9000000) == "约 2 小时 30 分")
check("E2 costText：0 元=免费、0.0049=免费、0.01=约 ¥0.01",
      cost_text(0.0) == "免费" and cost_text(0.0049) == "免费" and cost_text(0.01) == "约 ¥0.01")
check("E3 代码里的 etaText 分支与模拟一致",
      "if (s < 60)" in HELPERS and "return `约 ${Math.max(1, s)} 秒`;" in HELPERS and
      "return `约 ${Math.floor((s + 30) / 60)} 分钟`;" in HELPERS and
      "return `约 ${Math.floor(s / 3600)} 小时 ${Math.floor((s % 3600) / 60)} 分`;" in HELPERS)

fails = [n for n, ok in results if not ok]
print(f"\nRESULT: {len(results) - len(fails)} passed / {len(fails)} failed")
raise SystemExit(1 if fails else 0)