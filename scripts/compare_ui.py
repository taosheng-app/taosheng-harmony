"""Measure native screenshots without resizing, warping, or changing the input files."""
import argparse
import base64
import hashlib
import io
import json
import os
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image


def load(root, name):
    path = (root / name).resolve()
    if not path.is_relative_to(root) or not path.is_file():
        raise ValueError(f"找不到清单目录内的截图 {name}")
    raw = path.read_bytes()
    with Image.open(io.BytesIO(raw)) as img:
        if img.format != "PNG" or getattr(img, "is_animated", False):
            raise ValueError("需要原始单帧 PNG")
        if img.width * img.height > 16_000_000:
            raise ValueError("截图分辨率超出单页上限")
        pixels = np.array(img.convert("RGBA"))
    if pixels[:, :, 3].min() != 255:
        raise ValueError("截图包含透明区域，请截取实际窗口")
    packed = pixels[:, :, :3]
    if not np.any(np.ptp(packed, axis=(0, 1))):
        raise ValueError("截图整页纯色，请检查启动状态")
    return packed, hashlib.sha256(raw).hexdigest(), base64.b64encode(raw).decode("ascii")


def compare(root, item):
    info = {"name": item["name"], "note": item.get("note", ""), "focus": item.get("focus", ""),
            "exclude": item.get("exclude", [])}
    encoded = {}
    inputs = []
    for side in ["android", "harmony"]:
        frame, digest, content = load(root, item[side])
        inputs.append(frame)
        encoded[side] = content
        info[side] = {"sha256": digest, "w": frame.shape[1], "h": frame.shape[0]}
    a, h = inputs
    if a.shape != h.shape:
        raise ValueError(f"两端尺寸不同 {a.shape[1]}×{a.shape[0]} 和 {h.shape[1]}×{h.shape[0]}")
    height, width = a.shape[:2]
    keep = np.ones((height, width), dtype=bool)
    for region in info["exclude"]:
        x, y, w, ht = region["rect"]
        if (not all(type(n) is int for n in (x, y, w, ht)) or x < 0 or y < 0 or w <= 0 or ht <= 0
                or x + w > width or y + ht > height):
            raise ValueError("排除区域越界")
        if region["kind"] not in ("system", "unsupported") or not region["reason"].strip():
            raise ValueError("只允许排除有说明的系统区域和平台不支持的功能")
        keep[y:y + ht, x:x + w] = False
    pixels = int(keep.sum())
    if not pixels:
        raise ValueError("排除后没有可比像素")
    delta = np.abs(a.astype(np.int16) - h).max(axis=2)
    valid = delta[keep]
    diff = int(np.count_nonzero(valid))
    info.update({
        "pixels": pixels, "excluded": int(delta.size - pixels),
        "fullDifferent": int(np.count_nonzero(delta)), "different": diff,
        "over16": int(np.count_nonzero(valid > 16)),
        "over64": int(np.count_nonzero(valid > 64)),
        "meanMaxError": round(float(valid.mean()), 4), "maxError": int(valid.max()),
        "exact": diff == 0,
    })
    return info, encoded


def run(manifest, output):
    config = json.loads(manifest.read_text(encoding="utf-8"))
    if not config["pages"]:
        raise ValueError("截图页清单为空")
    sections, images = [], []
    for page in config["pages"]:
        try:
            root = manifest.resolve().parent
            info, data = compare(root, page)
            if page.get("previous"):
                before, original = compare(root, dict(page, android=page["previous"]))
                info["previous"] = before
                data["previous"] = original["android"]
        except (KeyError, ValueError, TypeError, OSError) as exc:
            info = {"name": page.get("name", ""), "error": str(exc), "exact": False}
            data = {}
        sections.append(info)
        images.append(data)
        print(info["name"], info.get("error") or f"{info['different']:,} / {info['pixels']:,} 像素不同")
    report = {"source": config["source"], "pages": sections}
    output.mkdir(mode=0o700, parents=True, exist_ok=True)
    (output / "metrics.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    template = Path(__file__).with_name("compare_ui.html").read_text(encoding="utf-8")
    payload = json.dumps(dict(report, images=images), ensure_ascii=False).replace("<", "\\u003c")
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=output, delete=False) as tmp:
        tmp.write(template.replace("/*__REPORT__*/null", payload))
    os.replace(tmp.name, output / "index.html")
    return sections


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--require-exact", action="store_true")
    args = parser.parse_args()
    pages = run(args.manifest, args.output)
    if any("error" in p for p in pages):
        raise SystemExit(2)
    if args.require_exact and any(not p["exact"] for p in pages):
        raise SystemExit(1)
