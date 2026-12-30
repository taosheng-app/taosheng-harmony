#!/usr/bin/env python3
"""检查事先构建的涛声 HAP。只读包内数据，不下载模型，也不处理签名。"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import zipfile
from pathlib import Path

from check_i18n import check_languages
from prepare_tiny import ASSETS as TINY_ASSETS
from fetch_models import CHUNK, GROUPS, KIRIN, REPO_ROOT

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


RAW = "resources/rawfile/"


def check_npu(hap: zipfile.ZipFile) -> None:
    # Only this exact packed pair may accompany the CPU base. GROUPS also checks its hash.
    entries = [f for f in hap.infolist() if f.filename.lower().endswith((".q8", ".om"))]
    if len(entries) != 1 or entries[0].filename != RAW + KIRIN.path:
        raise ValueError("缺少双档麒麟加速文件，或包含重复及未声明的加速模型")
    if entries[0].compress_type != zipfile.ZIP_STORED or entries[0].file_size != KIRIN.size:
        raise ValueError("麒麟加速文件大小不符或无法直接读取")


def check_tiny(hap: zipfile.ZipFile, audio: bytes, required: bool) -> None:
    folder = RAW + 'taosheng-tiny/'
    digest = TINY_ASSETS['taosheng-scene.onnx'].encode()
    names = hap.namelist()
    if not required and digest not in audio and not any(n.startswith(folder) for n in names):
        print('环境音使用 Zipformer Small')
        return
    if digest not in audio or b'tinyInfer' not in audio:
        raise ValueError('缺少匹配的 Audio Tiny 原生引擎')
    for name, expected in TINY_ASSETS.items():
        if names.count(folder + name) != 1 or hashlib.sha256(hap.read(folder + name)).hexdigest() != expected:
            raise ValueError(f'Audio Tiny 文件缺失、重复或校验失败 {name}')
    print('OK  TaoSheng Audio Tiny 原生引擎、模型与声明')


def check_hap(path: Path, require_tiny: bool = False) -> None:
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
        check_tiny(hap, audio, require_tiny)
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
        check_npu(hap)
        check_languages(hap)
        for group in GROUPS:
            for model in group.files:
                name = "resources/rawfile/" + model.path
                if hap.namelist().count(name) != 1:
                    raise ValueError(f"{name} 缺失或重复")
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
    parser.add_argument("--require-tiny", action="store_true", help="缺少 Audio Tiny 时校验失败")
    args = parser.parse_args()
    try:
        check_hap(args.hap, args.require_tiny)
    except (OSError, KeyError, ValueError, zipfile.BadZipFile) as error:
        print(f"HAP 检查失败，{error}", file=sys.stderr)
        return 1
    print("应用标识、运行库、标准模型和转写自检样音检查通过。签名与设备运行需另行验证。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
