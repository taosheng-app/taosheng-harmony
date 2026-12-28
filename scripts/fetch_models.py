#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""下载涛声 HarmonyOS 本地模型到 entry/src/main/resources/rawfile/。

模型文件体积较大（约 395 MB），不放进 Git 仓库。脚本只用 Python 标准库，
所有文件下载完成后都按 SHA-256 校验；校验不过不会移动到正式目录。

用法：
  python scripts/fetch_models.py                 下载全部标准模型和自检样音
  python scripts/fetch_models.py --only sensevoice 只下载指定项
  python scripts/fetch_models.py --check         只检查现有文件是否齐全
  python scripts/fetch_models.py --force         忽略缓存，重新下载

说明：
  * 标准模型覆盖本地转写（SenseVoice CPU / Paraformer 轻量档）、说话人分段、
    声纹嵌入、静音检测（Silero VAD）和环境声音识别。
  * 麒麟两档加速数据在构建前合并，和共享的 SenseVoice 权重一起随包提供。
"""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import tempfile
import shutil
import sys
import tarfile
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Iterable, Optional

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_RAWFILE = REPO_ROOT / "entry" / "src" / "main" / "resources" / "rawfile"
DEFAULT_CACHE = REPO_ROOT / ".model-cache"

USER_AGENT = "TaoSheng-Harmony-ModelFetcher/1.0"
CHUNK = 1024 * 256

# 模型下载源。固定提交或按 SHA-256 校验，避免上游覆盖同名文件后内容悄悄变化。
MODELSCOPE_COMMIT = "8c9fb74a04920e12bf1d43f49649a841469ad5ef"
MODELSCOPE_BASE = f"https://modelscope.cn/models/OpenRecode/TaoSheng-models/resolve/{MODELSCOPE_COMMIT}/"
MODELSCOPE_ENV_BASE = "https://modelscope.cn/models/OpenRecode/TaoSheng-models/resolve/master/"
HF_PARA_BASE = "https://hf-mirror.com/csukuangfj/sherpa-onnx-paraformer-zh-small-2024-03-09/resolve/main/"
HF_PARA_FALLBACK = "https://huggingface.co/csukuangfj/sherpa-onnx-paraformer-zh-small-2024-03-09/resolve/main/"
UPSTREAM_COMMIT = "0044b136ce91099f3ff8904169b37b05b0bb9f91"
UPSTREAM_TARBALL = (
    f"https://api.github.com/repos/0xCoach/TaoSheng/tarball/{UPSTREAM_COMMIT}"
)


@dataclass
class TargetFile:
    """rawfile 下的目标文件。"""
    path: str
    size: int
    sha256: str


@dataclass
class DownloadGroup:
    name: str
    title: str
    files: list[TargetFile]
    # 直接下载地址列表（每项 URL 列表，按顺序尝试）
    direct: list[tuple[list[str], TargetFile]] = field(default_factory=list)
    # 压缩包下载地址与内部文件映射： (urls, archive_sha256, member_suffix, TargetFile)
    archives: list[tuple[list[str], str, str, TargetFile]] = field(default_factory=list)
    # 从上游源码 tar.gz 中取文件： (member_suffix, TargetFile)
    upstream_assets: list[tuple[str, TargetFile]] = field(default_factory=list)


# 和安卓版共用 3 秒合成测试音。只用于用户主动发起的转写自检，不依赖私人录音。
ASR_SAMPLE = TargetFile("asr-test.wav", 96044, "9b88e316420b6b10365d5f8849a7af1d3b653de5f906a91d9ae6984d9e1ba842")
SAMPLE_REV = "08ea8f92d9d82aa62e001fe92e6987870d6a42b9"

KIRIN_REV = "82fbb034f90c1f7667849d54d4c70491967ad8ce"
KIRIN_BASE = f"https://modelscope.cn/models/OpenRecode/SenseVoiceSmall-Kirin-NPU/resolve/{KIRIN_REV}/q8-v1/"
KIRIN = TargetFile("kirin/sensevoice.q8", 10125872,
                   "64b8243d28980e05bc57c5da0ae07f323289d2695610e760ea804955494bd36f")
KIRIN_LICENSE = TargetFile("licenses/SenseVoiceSmall.txt", 9525,
                           "43e61671aac902b3b60ca4f86f66c0e2b682f1326140ff3a7a7f602b184d8f91")


def kirin_shards() -> Iterable[TargetFile]:
    """T404 then T128, each in native chunk order."""
    manifest = (REPO_ROOT / "entry/src/main/ets/core/NpuManifest.ets").read_text(encoding="utf-8")
    for frames, group in [(404, "Q8_GENERAL"), (128, "Q8_SHORT")]:
        block = manifest.partition(f"const {group}: NpuShard[] = [")[2].partition("];")[0]
        pins = re.findall(r"size: ([0-9]+), sha: '([a-f0-9]{64})'", block)
        if len(pins) != 7:
            raise ValueError(f"麒麟 {group} 清单不完整")
        for i, (size, sha) in enumerate(pins):
            yield TargetFile(f"{frames}/sv_chunk{i}.q8", int(size), sha)


GROUPS: list[DownloadGroup] = [
    DownloadGroup(
        name="kirin",
        title="麒麟通用和短句转写加速",
        files=[KIRIN, KIRIN_LICENSE],
        direct=[([KIRIN_BASE + "MODEL_LICENSE.md"], KIRIN_LICENSE)],
    ),
    DownloadGroup(
        name="asr-sample",
        title="转写自检合成样音",
        files=[ASR_SAMPLE],
        direct=[([f"https://raw.githubusercontent.com/0xCoach/TaoSheng/{SAMPLE_REV}/app/src/main/assets/asr-test.wav"],
                 ASR_SAMPLE)],
    ),
    DownloadGroup(
        name="sensevoice",
        title="SenseVoice 本地转写模型（CPU 主档）",
        files=[
            TargetFile(
                "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/model.int8.onnx",
                239233841,
                "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51",
            ),
            TargetFile(
                "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/tokens.txt",
                315894,
                "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc",
            ),
        ],
        # The release archive includes "-int8" in its root directory. ModelTier uses the shorter local path.
        archives=[
            (
                [
                    MODELSCOPE_BASE + "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2",
                    "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"
                    "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2",
                ],
                "7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e",
                "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17/model.int8.onnx",
                TargetFile(
                    "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/model.int8.onnx",
                    239233841,
                    "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51",
                ),
            ),
            (
                [
                    MODELSCOPE_BASE + "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2",
                    "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"
                    "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2",
                ],
                "7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e",
                "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17/tokens.txt",
                TargetFile(
                    "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/tokens.txt",
                    315894,
                    "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc",
                ),
            ),
        ],
    ),
    DownloadGroup(
        name="paraformer",
        title="Paraformer 轻量中文档（CPU 备用）",
        files=[
            TargetFile(
                "sherpa-onnx-paraformer-zh-small-2024-03-09/model.int8.onnx",
                81828675,
                "3ef6c19369b912f7caf3cef8e545c5ccd1a33d9d7ec792a46668dc41c4b229ec",
            ),
            TargetFile(
                "sherpa-onnx-paraformer-zh-small-2024-03-09/tokens.txt",
                75352,
                "4b2d964e18b9cf139b473003b6698fb2ed9a2a5ec55b93daa677b28f578897aa",
            ),
        ],
        direct=[
            (
                [HF_PARA_BASE + "model.int8.onnx", HF_PARA_FALLBACK + "model.int8.onnx"],
                TargetFile(
                    "sherpa-onnx-paraformer-zh-small-2024-03-09/model.int8.onnx",
                    81828675,
                    "3ef6c19369b912f7caf3cef8e545c5ccd1a33d9d7ec792a46668dc41c4b229ec",
                ),
            ),
            (
                [HF_PARA_BASE + "tokens.txt", HF_PARA_FALLBACK + "tokens.txt"],
                TargetFile(
                    "sherpa-onnx-paraformer-zh-small-2024-03-09/tokens.txt",
                    75352,
                    "4b2d964e18b9cf139b473003b6698fb2ed9a2a5ec55b93daa677b28f578897aa",
                ),
            ),
        ],
    ),
    DownloadGroup(
        name="speakers",
        title="说话人分段模型（pyannote segmentation 3.0）",
        files=[
            TargetFile(
                "speakers-v2/model.onnx",
                5992913,
                "220ad67ca923bef2fa91f2390c786097bf305bceb5e261d4af67b38e938e1079",
            ),
        ],
        archives=[
            (
                [
                    MODELSCOPE_BASE + "sherpa-onnx-pyannote-segmentation-3-0.tar.bz2",
                    "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/"
                    "sherpa-onnx-pyannote-segmentation-3-0.tar.bz2",
                ],
                "24615ee884c897d9d2ba09bb4d30da6bb1b15e685065962db5b02e76e4996488",
                "sherpa-onnx-pyannote-segmentation-3-0/model.onnx",
                TargetFile(
                    "speakers-v2/model.onnx",
                    5992913,
                    "220ad67ca923bef2fa91f2390c786097bf305bceb5e261d4af67b38e938e1079",
                ),
            ),
        ],
    ),
    DownloadGroup(
        name="env",
        title="环境声音识别模型（zipformer audio tagging）",
        files=[
            TargetFile(
                "env-tagging/model.int8.onnx",
                27038066,
                "69304b8a1b96bbe6b7d16c24079f0732c65faf3568a14cb82a8238c709afe76c",
            ),
            TargetFile(
                "env-tagging/class_labels_indices.csv",
                14675,
                "cdd1049833c4b86127c2773ac0d14a2754b6a6d0d1798002ed5c66e699708429",
            ),
        ],
        direct=[
            (
                [MODELSCOPE_ENV_BASE + "audio-tagging/zipformer-small-2024-04-15/model.int8.onnx"],
                TargetFile(
                    "env-tagging/model.int8.onnx",
                    27038066,
                    "69304b8a1b96bbe6b7d16c24079f0732c65faf3568a14cb82a8238c709afe76c",
                ),
            ),
            (
                [MODELSCOPE_ENV_BASE + "audio-tagging/zipformer-small-2024-04-15/class_labels_indices.csv"],
                TargetFile(
                    "env-tagging/class_labels_indices.csv",
                    14675,
                    "cdd1049833c4b86127c2773ac0d14a2754b6a6d0d1798002ed5c66e699708429",
                ),
            ),
        ],
    ),
    DownloadGroup(
        name="upstream_assets",
        title="随原版分发的 Silero VAD 与 CAM++ 声纹模型",
        files=[
            TargetFile(
                "silero_vad.onnx",
                2327524,
                "1a153a22f4509e292a94e67d6f9b85e8deb25b4988682b7e174c65279d8788e3",
            ),
            TargetFile(
                "campplus.onnx",
                28281138,
                "f682b514c05d947ee3fa91cd6ec6c5c7543479a128373fa29b1faedccd21fd11",
            ),
        ],
        upstream_assets=[
            (
                "app/src/main/assets/silero_vad.onnx",
                TargetFile(
                    "silero_vad.onnx",
                    2327524,
                    "1a153a22f4509e292a94e67d6f9b85e8deb25b4988682b7e174c65279d8788e3",
                ),
            ),
            (
                "app/src/main/assets/voiceprint/campplus.onnx",
                TargetFile(
                    "campplus.onnx",
                    28281138,
                    "f682b514c05d947ee3fa91cd6ec6c5c7543479a128373fa29b1faedccd21fd11",
                ),
            ),
        ],
    ),
]


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(CHUNK)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def file_ok(path: Path, target: TargetFile) -> bool:
    try:
        if path.stat().st_size != target.size:
            return False
    except FileNotFoundError:
        return False
    return sha256_file(path) == target.sha256


def human_size(n: int) -> str:
    value = float(n)
    for unit in ("B", "KB", "MB", "GB"):
        if value < 1024.0 or unit == "GB":
            return f"{value:.1f} {unit}" if unit != "B" else f"{int(value)} B"
        value /= 1024.0
    return f"{n} B"


def download_one(urls: Iterable[str], dest: Path, expected_sha: Optional[str],
                 expected_size: Optional[int] = None) -> bool:
    """下载到 dest.part（支持 Range 续传），校验 SHA 后改名为 dest。"""
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(dest.name + ".part")
    if expected_sha and dest.exists() and file_ok(dest, TargetFile(dest.name, expected_size or dest.stat().st_size, expected_sha)):
        return True

    urls = list(urls)
    for u_idx, url in enumerate(urls):
        for attempt in range(1, 3):
            try:
                existing = part.stat().st_size if part.exists() else 0
                if expected_size is not None and existing > expected_size:
                    part.unlink()
                    existing = 0
                headers = {"User-Agent": USER_AGENT}
                if existing:
                    headers["Range"] = f"bytes={existing}-"
                req = urllib.request.Request(url, headers=headers)
                print(f"  下载 {url}（第 {attempt} 次）")
                with urllib.request.urlopen(req, timeout=60) as resp:
                    status = getattr(resp, "status", 200)
                    if existing and status != 206:
                        # 服务端不支持续传，从头开始
                        existing = 0
                    mode = "ab" if existing and status == 206 else "wb"
                    total = expected_size
                    if total is None:
                        clen = resp.headers.get("Content-Length")
                        if clen and clen.isdigit():
                            total = existing + int(clen)
                    done = existing
                    t0 = time.time()
                    last_print = 0.0
                    with part.open(mode) as out:
                        while True:
                            buf = resp.read(CHUNK)
                            if not buf:
                                break
                            out.write(buf)
                            done += len(buf)
                            now = time.time()
                            if now - last_print >= 2.0:
                                last_print = now
                                speed = (done - existing) / max(0.001, now - t0) / 1024 / 1024
                                if total:
                                    print(f"    {human_size(done)} / {human_size(total)} "
                                          f"({done * 100 // total}%) {speed:.1f} MB/s")
                                else:
                                    print(f"    {human_size(done)} {speed:.1f} MB/s")
                if expected_size is not None:
                    got_size = part.stat().st_size
                    if got_size != expected_size:
                        raise IOError(f"大小不符：{got_size} != {expected_size}")
                if expected_sha:
                    got_sha = sha256_file(part)
                    if got_sha != expected_sha:
                        part.unlink()
                        raise IOError(f"SHA-256 不符：{got_sha} != {expected_sha}")
                os.replace(part, dest)
                print(f"  完成：{dest.name}（{human_size(dest.stat().st_size)}）")
                return True
            except (urllib.error.URLError, OSError, IOError) as exc:
                print(f"  失败（{url}）：{exc}")
                if attempt < 2:
                    time.sleep(2)
        if u_idx < len(urls) - 1:
            print("  尝试下一个下载源…")
    return False


def extract_archive_member(archive: Path, suffix: str, dest: Path, target: TargetFile) -> bool:
    """从 tar.bz2 / tar.gz 中流式取出以 suffix 结尾的成员，校验后落盘。"""
    suffix = suffix.replace("\\", "/").lstrip("/")
    try:
        with tarfile.open(archive, mode="r|*") as tf:
            matched = None
            for member in tf:
                name = member.name.replace("\\", "/").lstrip("./")
                if name.endswith("/" + suffix) or name == suffix:
                    matched = member
                    break
            if matched is None or not matched.isfile():
                print(f"  压缩包里找不到 {suffix}")
                return False
            src = tf.extractfile(matched)
            if src is None:
                return False
            dest.parent.mkdir(parents=True, exist_ok=True)
            part = dest.with_name(dest.name + ".part")
            h = hashlib.sha256()
            size = 0
            with part.open("wb") as out:
                while True:
                    buf = src.read(CHUNK)
                    if not buf:
                        break
                    out.write(buf)
                    h.update(buf)
                    size += len(buf)
            if size != target.size or h.hexdigest() != target.sha256:
                part.unlink()
                print(f"  解压校验失败：{suffix}")
                return False
            os.replace(part, dest)
            print(f"  解压完成：{dest.relative_to(REPO_ROOT) if str(dest).startswith(str(REPO_ROOT)) else dest}")
            return True
    except (tarfile.TarError, OSError) as exc:
        print(f"  读取压缩包失败（{archive.name}）：{exc}")
        return False


def assemble_kirin(dest: Path, cache: Path, force: bool) -> bool:
    """Only publish a complete, verified pack. Individual shards stay outside rawfile."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as work:
        temp = Path(work) / "pack"
        with temp.open("wb") as out:
            for shard in kirin_shards():
                source = cache / "q8-v1" / shard.path
                if force or not file_ok(source, shard):
                    if not download_one([KIRIN_BASE + shard.path], source, shard.sha256, shard.size):
                        return False
                with source.open("rb") as src:
                    shutil.copyfileobj(src, out)
        if not file_ok(temp, KIRIN):
            print("麒麟加速文件合并校验失败")
            return False
        temp.replace(dest)
    return True


def fetch_group(group: DownloadGroup, rawfile: Path, cache: Path, force: bool) -> bool:
    print(f"\n[{group.name}] {group.title}")
    missing = []
    for tf in group.files:
        dest = rawfile / tf.path
        if not force and file_ok(dest, tf):
            print(f"  已存在且校验通过：{tf.path}")
        else:
            missing.append(tf)
    if not missing:
        return True

    missing_paths = {t.path for t in missing}

    if KIRIN.path in missing_paths:
        if not assemble_kirin(rawfile / KIRIN.path, cache, force):
            return False
        missing_paths.discard(KIRIN.path)

    # 1) 直接文件下载
    for urls, tf in group.direct:
        if tf.path not in missing_paths:
            continue
        dest = rawfile / tf.path
        if download_one(urls, dest, tf.sha256, tf.size):
            missing_paths.discard(tf.path)
        else:
            return False

    # 2) 压缩包内提取
    for urls, archive_sha, suffix, tf in group.archives:
        if tf.path not in missing_paths:
            continue
        archive = cache / (hashlib.sha256(urls[0].encode("utf-8")).hexdigest()[:16] + "_" + urls[0].rsplit("/", 1)[-1])
        if not archive.exists() or not file_ok(archive, TargetFile(archive.name, archive.stat().st_size, archive_sha)):
            if archive.exists():
                archive.unlink()
            ok = download_one(urls, archive, archive_sha)
        else:
            ok = True
            print(f"  使用缓存压缩包：{archive.name}")
        if not ok:
            return False
        if not extract_archive_member(archive, suffix, rawfile / tf.path, tf):
            return False
        missing_paths.discard(tf.path)

    # 3) 上游源码包内文件
    if group.upstream_assets and missing_paths:
        tarball = cache / f"TaoSheng-{UPSTREAM_COMMIT}.tar.gz"
        if not tarball.exists() or tarball.stat().st_size == 0:
            print("  下载原版仓库源码包以获取随包分发的模型文件…")
            if not download_one([UPSTREAM_TARBALL], tarball, None):
                print("  下载上游源码包失败；请手动从原版仓库 app/src/main/assets/ 复制 "
                      "silero_vad.onnx 与 voiceprint/campplus.onnx 到 rawfile/。")
                return False
        for suffix, tf in group.upstream_assets:
            if tf.path not in missing_paths:
                continue
            if not extract_archive_member(tarball, suffix, rawfile / tf.path, tf):
                return False
            missing_paths.discard(tf.path)

    return all(file_ok(rawfile / tf.path, tf) for tf in group.files)


def main() -> int:
    ap = argparse.ArgumentParser(description="下载涛声 HarmonyOS 本地模型")
    ap.add_argument("--rawfile", default=str(DEFAULT_RAWFILE),
                    help="模型放置目录（默认：entry/src/main/resources/rawfile）")
    ap.add_argument("--cache-dir", default=str(DEFAULT_CACHE),
                    help="压缩包缓存目录（默认：harmony/.model-cache）")
    ap.add_argument("--only", action="append", choices=[g.name for g in GROUPS],
                    help="只处理指定项，可重复传入")
    ap.add_argument("--check", action="store_true", help="只检查，不下载")
    ap.add_argument("--force", action="store_true", help="忽略已有文件和缓存，重新下载")
    args = ap.parse_args()

    rawfile = Path(args.rawfile).resolve()
    cache = Path(args.cache_dir).resolve()
    selected = [g for g in GROUPS if not args.only or g.name in args.only]

    if args.check:
        all_ok = True
        print(f"检查目录：{rawfile}")
        for g in selected:
            print(f"\n[{g.name}] {g.title}")
            for tf in g.files:
                p = rawfile / tf.path
                ok = file_ok(p, tf)
                all_ok = all_ok and ok
                state = "OK" if ok else ("缺失" if not p.exists() else "大小或校验不符")
                print(f"  {state:8s} {tf.path}（{human_size(tf.size)}）")
        print("\n全部就绪。" if all_ok else "\n有模型缺失或校验不符，请运行 python scripts/fetch_models.py。")
        return 0 if all_ok else 1

    cache.mkdir(parents=True, exist_ok=True)
    all_ok = True
    for g in selected:
        ok = fetch_group(g, rawfile, cache, args.force)
        all_ok = all_ok and ok
        print(f"[{g.name}] {'完成' if ok else '失败'}")
    print("\n模型目录：", rawfile)
    if all_ok:
        print("全部模型已就绪，可以执行 ohpm install --all 并构建。")
        return 0
    print("有模型未就绪，请查看上面的错误信息。")
    return 1


if __name__ == "__main__":
    sys.exit(main())