#!/usr/bin/env python3
"""从指定的涛声 Android 源码准备同版 Audio Tiny 端侧引擎与模型。"""
from __future__ import annotations

import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
SOURCE = '3f7c60d7365f7e0b42d5304e3bc1b559f6c26ba3d8835164c72d2c2661e362a6'
ORT = 'https://raw.githubusercontent.com/microsoft/onnxruntime/v1.16.3/include/onnxruntime/core/session/'
HEADERS = {
    'onnxruntime_cxx_api.h': '637d059cd1b9c20500c40c9edf6377dedfd74c09ad2497c0fe963cf4fd6033c2',
    'onnxruntime_cxx_inline.h': '919f6287d4b4bfd96e005d78c6c312cce49f4738b1151cc86b4e532a6f796c97',
    'onnxruntime_float16.h': 'ecdcb4a53176c8b3bbcf674788fcf5ec923fb2b5c762c3f6cfb56fdb6c259aa1',
}
ASSETS = {
    'taosheng-scene.onnx': '258d37ee3e371110a624babffc1daceaba40a8f79dc923b18eac52331e42dea1',
    'NOTICE.txt': '68ecf4cbf79e8fbf05d182d8146a7b881b238bc9bc695cc72a7297e9f50df9ab',
    'EfficientAT-LICENSE.txt': '7a45b1641304427db80df436cab61c04ddb634d97e9a8b7a93de41db940fa8b5',
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--android', type=Path, required=True)
    parser.add_argument('--dest', type=Path, default=ROOT)
    parser.add_argument('--headers', type=Path, help='离线 ORT 1.16.3 C++ 头文件目录')
    args = parser.parse_args()
    main_dir = args.dest / 'entry/src/main'
    src = args.android / 'tools/taosheng-tiny/src'
    assets = args.android / 'app/src/main/assets/taosheng-tiny'
    digest = hashlib.sha256()
    inputs = [p for p in sorted(src.glob('*')) if p.suffix in ('.h', '.hpp', '.cpp', '.py')]
    for p in inputs:
        digest.update(p.name.encode() + b'\0' + p.read_bytes())
    if digest.hexdigest() != SOURCE:
        raise ValueError('Audio Tiny 源码版本不匹配，请检查 Android 目录与版本')
    for name, sha in ASSETS.items():
        if hashlib.sha256((assets / name).read_bytes()).hexdigest() != sha:
            raise ValueError(name)
    with tempfile.TemporaryDirectory() as tmp:
        build = Path(tmp)
        for p in inputs:
            if p.suffix != '.py' and p.name != 'tiny_jni.cpp':
                shutil.copyfile(p, build / p.name)
        # 只保留固定版本的 C++ 推理部分，移除 Java 异常处理及 JNI 入口。
        code = (src / 'tiny_jni.cpp').read_text().split('extern "C" JNIEXPORT', 1)[0]
        code = code[:code.index('void fail(JNIEnv')] + code[code.index('void initializeOrt()'):]
        # ORT 1.16 的空 Value 构造函数是 explicit。
        code = code.replace('{nullptr, nullptr, nullptr, nullptr}', '{' + ', '.join(['Ort::Value(nullptr)'] * 4) + '}')
        (build / 'tiny_engine.hpp').write_text(code.replace('#include <jni.h>', ''))
        subprocess.run([sys.executable, '-B', src / 'weights.py', build / 'parameters.hpp'], check=True)
        for name, sha in HEADERS.items():
            if args.headers:
                data = (args.headers / name).read_bytes()
            else:
                with urllib.request.urlopen(ORT + name, timeout=60) as response:
                    data = response.read()
            if hashlib.sha256(data).hexdigest() != sha:
                raise ValueError(name)
            (build / name).write_bytes(data)
        shutil.copytree(build, main_dir / 'cpp/generated/tiny', dirs_exist_ok=True)
        raw = main_dir / 'resources/rawfile/taosheng-tiny'
        raw.mkdir(parents=True, exist_ok=True)
        for name in ASSETS:
            shutil.copyfile(assets / name, raw / name)
    print('OK  TaoSheng Audio Tiny')


if __name__ == '__main__':
    main()
