#!/usr/bin/env python3
"""检查事先构建的涛声 HAP。只读包内数据，不下载模型，也不处理签名。"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
import zipfile
from pathlib import Path

from check_i18n import check_languages
from fetch_models import CHUNK, GROUPS, REPO_ROOT

DEFAULT_HAP = REPO_ROOT / "entry/build/default/outputs/default/entry-default-unsigned.hap"
BUNDLE = "app.resound.hmos"
EXPECTED_SPKI_SHA256 = "64da2502096a56ac4db43d1013dd2050b0d6f2446a86579a0880c2227b52f72f"
RUNTIME_FILES = (
    "ets/modules.abc",
    "ets/widgets.abc",
    "libs/arm64-v8a/libtaoaac.so",
    "libs/arm64-v8a/libtaocann.so",
    "libs/arm64-v8a/libtaomslite.so",
    "libs/arm64-v8a/libtaobackup.so",
    "libs/arm64-v8a/libsherpa_onnx.so",
    "libs/arm64-v8a/libsherpa-onnx-c-api.so",
    "libs/arm64-v8a/libonnxruntime.so",
)


# 与 LocalAsrWorker 中两组静态分片对应，列表只表示结构，不代表已取得原始文件。
OM_TAIL = (126448359, 126448633, 126448633, 126448633, 126459740, 177876072)
OM_LAYOUT = {"npu_om": (127646492, *OM_TAIL), "npu_om128": (127028252, *OM_TAIL)}
RAW = "resources/rawfile/"


def check_npu(hap: zipfile.ZipFile, sums: Path | None) -> None:
    if any(name.lower().endswith(".q8") for name in hap.namelist()):
        raise ValueError("麒麟加速分片只应按需下载")
    entries = [f for f in hap.infolist()
               if f.filename.startswith(RAW) and f.filename.lower().endswith(".om")]
    if not entries and sums is None:
        print("INFO  未内置麒麟 OM，默认使用 CPU。按需下载与 NPU 推理须另行核实")
        return
    sizes = {f.filename[len(RAW):]: f.file_size for f in entries}
    if len(sizes) != len(entries):
        raise ValueError("OM 路径重复")
    expected = {f"{directory}/sv_chunk{i}.om": size
                for directory, group in OM_LAYOUT.items()
                if directory == "npu_om" or any(k.startswith(directory + "/") for k in sizes)
                for i, size in enumerate(group)}
    for name, size in expected.items():
        if sizes.get(name) != size:
            raise ValueError(f"{name} 缺失或大小不符")
    if sizes.keys() != expected.keys():
        raise ValueError("含未声明的 OM 文件")
    if sums is None:
        raise ValueError("含 OM 模型的包需使用 --npu-sha256 提供来源确认的 SHA256SUMS")
    hashes = {}
    for line in sums.read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.startswith("#"):
            continue
        match = re.fullmatch(r"([0-9a-fA-F]{64})\s+\*?(?:\./)?(\S+)", line)
        if not match or match[2] in hashes:
            raise ValueError("OM 校验清单格式错误或含重复路径")
        hashes[match[2]] = match[1].lower()
    for name in expected:
        digest = hashlib.sha256()
        with hap.open(RAW + name) as src:
            for chunk in iter(lambda: src.read(CHUNK), b""):
                digest.update(chunk)
        if digest.hexdigest() != hashes.get(name):
            raise ValueError(f"{name} SHA-256 缺失或不符")
    print(f"OK  麒麟 OM 文件完整性 ({len(expected)})，执行设备需在真机核实")


def check_hap(path: Path, sums: Path | None = None) -> None:
    with zipfile.ZipFile(path) as hap:
        manifest = json.loads(hap.read("module.json"))
        app = manifest["app"]
        if app["bundleName"] != BUNDLE or manifest["module"]["name"] != "entry":
            raise ValueError("应用包名或入口模块不符")
        print(f"{BUNDLE} {app['versionName']} ({app['versionCode']})")
        for name in RUNTIME_FILES:
            if hap.getinfo(name).file_size == 0:
                raise ValueError(f"{name} 为空")
        audio = hap.read("libs/arm64-v8a/libtaoaac.so")
        for optional in (b"libhiai_foundation.so", b"libneural_network_core.so", b"libmindspore_lite_ndk.so"):
            if optional + b"\0" in audio:
                raise ValueError(f"通用音频库依赖可选硬件 {optional.decode()}")
        for engine, symbol in (("taocann", b"RegisterTaoCann"), ("taomslite", b"RegisterTaoMslite")):
            if symbol + b"\0" not in hap.read(f"libs/arm64-v8a/lib{engine}.so"):
                raise ValueError(f"可选加速模块缺少注册入口 {engine}")
        print("OK  通用音频与可选加速模块隔离")
        notice = "resources/rawfile/licenses/OPUS_LICENSE.txt"
        if hap.read(notice) != (REPO_ROOT / "entry/src/main" / notice).read_bytes():
            raise ValueError("录音解码器许可文件与源码不一致")
        print("OK  Opus 解码器许可文件")
        key = bytes.fromhex(hap.read("resources/rawfile/device-cards-public-key.hex").decode().strip())
        if hashlib.sha256(key).hexdigest() != EXPECTED_SPKI_SHA256:
            raise ValueError("服务配置验签公钥与客户端约定不符")
        print("OK  服务配置验签公钥")
        check_npu(hap, sums)
        check_languages(hap)
        for group in GROUPS:
            for model in group.files:
                name = "resources/rawfile/" + model.path
                if (group.name == "sensevoice" and name.endswith(".onnx")
                        and hap.getinfo(name).compress_type != zipfile.ZIP_STORED):
                    raise ValueError("共享权重需要可直接读取的 SenseVoice 模型")
                if hap.getinfo(name).file_size != model.size:
                    raise ValueError(f"{name} 大小不符")
                digest = hashlib.sha256()
                with hap.open(name) as src:
                    for chunk in iter(lambda: src.read(CHUNK), b""):
                        digest.update(chunk)
                if digest.hexdigest() != model.sha256:
                    raise ValueError(f"{name} SHA-256 不符")
            print(f"OK  {group.name} ({len(group.files)})")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("hap", type=Path, nargs="?", default=DEFAULT_HAP)
    parser.add_argument("--npu-sha256", type=Path, help="核对 T404 及可选的 T128，路径相对 rawfile")
    args = parser.parse_args()
    try:
        check_hap(args.hap, args.npu_sha256)
    except (OSError, KeyError, ValueError, zipfile.BadZipFile) as error:
        print(f"HAP 检查失败，{error}", file=sys.stderr)
        return 1
    print("应用标识、运行库、标准模型和转写自检样音检查通过。签名与设备运行需另行验证。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
