# -*- coding: utf-8 -*-
"""发布前隐私与包配置守护：开源副本不得包含调试默认开启、个人痕迹、签名或真实数据。"""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ETS = ROOT / "entry" / "src" / "main" / "ets"
results = []


def check(name, cond, detail=""):
    results.append((name, bool(cond)))
    print(("PASS" if cond else "FAIL"), name, detail)


runtime = (ETS / "core" / "Runtime.ets").read_text(encoding="utf-8")
entry = (ETS / "entryability" / "EntryAbility.ets").read_text(encoding="utf-8")
hilog = (ETS / "core" / "HilogDump.ets").read_text(encoding="utf-8")
mail = (ETS / "core" / "MailPush.ets").read_text(encoding="utf-8")
asr = (ETS / "workers" / "AsrWorker.ets").read_text(encoding="utf-8")
vad = (ETS / "workers" / "NonStreamingAsrWithVadWorker.ets").read_text(encoding="utf-8")
record = (ETS / "pages" / "Record.ets").read_text(encoding="utf-8")
loc = (ETS / "core" / "LocationStore.ets").read_text(encoding="utf-8")
things = (ETS / "core" / "ThingsWatch.ets").read_text(encoding="utf-8")
app_restart = (ETS / "core" / "AppRestart.ets").read_text(encoding="utf-8")
build_info = (ETS / "core" / "BuildInfo.ets").read_text(encoding="utf-8")

check("R1 Runtime.allowDebugHooks 默认 false", "static allowDebugHooks: boolean = false;" in runtime)
check("R2 EntryAbility 用 allowDebugHooks 包裹内部调试参数", entry.count("if (Runtime.allowDebugHooks) {") >= 2)
check("R3 spooltest 解析位于调试开关保护内",
      entry.index("if (Runtime.allowDebugHooks) {") < entry.index("Runtime.spoolTest") < entry.index("Runtime.widgetPage"))
check("R4 HilogDump 回放受 allowDebugHooks 保护", "!Runtime.allowDebugHooks" in hilog)
check("R5 MailPush 不留存 last_mail.eml 调试件", "!Runtime.allowDebugHooks" in mail)
check("L1 AsrWorker 不打印转写原文", "log('seg_text', text);" not in asr and "log('seg_text', `chars=${text.length}`);" in asr)
check("L2 VAD worker 不打印转写原文",
      "log('seg_text', result.text);" not in vad and "log('mic_seg_text', result.text);" not in vad and
      "chars=${result.text.length}" in vad)
check("L3 Record 日志不写原话片段",
      "text.substring(0, 8)" not in record.split("log('asr_junk_drop'", 1)[-1].split("\n", 1)[0] and
      "text.substring(0, 16)" not in record.split("log('diar_turn_row'", 1)[-1].split("\n", 1)[0] and
      "text.substring(0, 12)" not in record.split("log('silence15_probe'", 1)[-1].split("\n", 1)[0])
# 多行模板字符串也必须检查，避免下一行又打出转写或姓名。
diar_logs = re.findall(r"log\('diar_(?:turn_)?row',.*?\);", record, re.S)
check("L3a 普通录音与按句转写日志不包含姓名或原文",
      len(diar_logs) == 2 and all('text.length' in line and 'text.substring' not in line and
                                  not re.search(r"spkName\s*[}:]", line) for line in diar_logs))
search = (ETS / "pages" / "SearchPage.ets").read_text(encoding="utf-8")
check("L3b 搜索和逆地理编码日志不含查询或地点",
      "${this.query}" not in search.split("log('search_run'", 1)[-1].split(');', 1)[0] and
      "log('location_geocode', hit.source);" in loc)
check("L4 LocationStore 日志不写经纬度", "lat.toFixed(4)" not in loc.split("log('location_point'", 1)[-1].split("\n", 1)[0])
check("L5 ThingsWatch 日志不写原话片段", "r.text.substring(0, 12)" not in things)

check("B1 AppRestart 使用运行时 bundleName", "'app.resound.spike'" not in app_restart and "ctx.abilityInfo.bundleName" in app_restart)
check("B2 BuildInfo 兜底包名为 app.resound.hmos", "'app.resound.hmos'" in build_info and "'app.resound.spike'" not in build_info)

app_cfg = (ROOT / "AppScope" / "app.json5").read_text(encoding="utf-8")
build_cfg = (ROOT / "build-profile.json5").read_text(encoding="utf-8")
check("C1 鸿蒙原生版包名 app.resound.hmos", '"bundleName": "app.resound.hmos"' in app_cfg)
check("C2 仓库构建配置不含签名", '"signingConfigs": []' in build_cfg and "keyPassword" not in build_cfg)
check("C3 仓库不包含真实 doc_ids_seed.json", not (ROOT / "entry/src/main/resources/rawfile/doc_ids_seed.json").exists())
check("C4 仓库不包含未被引用的 Index/SleepRecorder",
      not (ETS / "pages" / "Index.ets").exists() and not (ETS / "core" / "SleepRecorder.ets").exists())
check("C5 未引用页面不在路由表", "pages/Index" not in
      (ROOT / "entry/src/main/resources/base/profile/main_pages.json").read_text(encoding="utf-8"))

# 个人痕迹：允许同音词词典（词表数据）与 licenses/项目协议本身
allowed = {"LICENSE.md", "CLA.md", "CONTRIBUTING.md", "README_EN.md", "SECURITY.md", "AGENTS.md"}
rx = re.compile("|".join([
    "兔" + "子", "小" + "雨",
    "YEW" + "-AL80", "8CUB" + "B26A14016834",
    "徐" + "真诚",
    "D:\\\\" + "tao" + "sheng", "spike\\\\" + "b3-" + "vadasr",
]))
SKIP_DIRS = {".git", "oh_modules", "build", ".cxx", ".hvigor", ".model-cache", "node_modules"}
hits = []
for p in ROOT.rglob("*"):
    if not p.is_file() or any(part in SKIP_DIRS for part in p.parts):
        continue
    rel = p.relative_to(ROOT).as_posix()
    if p.name in allowed or "rawfile/homophones" in rel or rel.startswith(".github/") or rel.startswith("tests/"):
        continue
    if p.suffix.lower() not in {".ets", ".ts", ".json", ".json5", ".md", ".txt", ".xml", ".py"}:
        continue
    try:
        text = p.read_text(encoding="utf-8", errors="ignore")
    except Exception:
        continue
    for i, line in enumerate(text.splitlines(), 1):
        if rx.search(line):
            hits.append(f"{rel}:{i}")
check("P1 源码/文档无个人昵称、设备号与本机路径", not hits, f"{len(hits)} hits: {hits[:5]}")

# 体积与危险二进制：不应有模型/音频/签名/构建缓存
bad_ext = {".onnx", ".om", ".q8", ".wav", ".ms", ".hap", ".har", ".jks", ".keystore", ".p12", ".p7b", ".cer", ".pem", ".key"}
bad_files = []
large = []
for p in ROOT.rglob("*"):
    if not p.is_file() or any(part in SKIP_DIRS for part in p.parts):
        continue
    if p.suffix.lower() in bad_ext:
        bad_files.append(p.relative_to(ROOT).as_posix())
    if p.stat().st_size > 1024 * 1024:
        large.append((p.relative_to(ROOT).as_posix(), p.stat().st_size))
check("P2 无模型/音频/签名/打包产物", not bad_files, str(bad_files[:5]))
check("P3 无超过 1 MiB 的单文件", not large, str(large[:5]))

fails = [n for n, ok in results if not ok]
print(f"\nRESULT: {len(results) - len(fails)} passed / {len(fails)} failed")
raise SystemExit(1 if fails else 0)