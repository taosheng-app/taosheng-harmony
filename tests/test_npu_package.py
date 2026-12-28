"""Validate the two packed graphs and test native decoding if a signed HAP is supplied."""
import hashlib
import io
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import check_hap
import fetch_models as fetch


def target(path, data):
    return fetch.TargetFile(path, len(data), hashlib.sha256(data).hexdigest())


class NpuPackage(unittest.TestCase):
    def test_layout(self):
        files = list(fetch.kirin_shards())
        self.assertEqual(len(files), 14)
        self.assertEqual(sum(f.size for f in files[:7]), 5372056)
        self.assertEqual(sum(f.size for f in files[7:]), 4753816)
        self.assertEqual(sum(f.size for f in files), fetch.KIRIN.size)
        self.assertEqual(len({f.sha256 for f in files}), 14)

    def test_merge_is_ordered_and_atomic(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shards = [target("404/a", b"a"), target("128/b", b"b")]
            for shard in shards:
                path = root / "q8-v1" / shard.path
                path.parent.mkdir(parents=True)
                path.write_bytes(shard.path[-1].encode())
            dest = root / "output" / "p.q8"
            with patch.object(fetch, "KIRIN", target("p.q8", b"ab")), \
                    patch.object(fetch, "kirin_shards", return_value=shards), \
                    patch.object(fetch, "download_one", return_value=False):
                self.assertTrue(fetch.assemble_kirin(dest, root, False))
                self.assertEqual(dest.read_bytes(), b"ab")
                shards.reverse()
                self.assertFalse(fetch.assemble_kirin(dest, root, False))
                (root / "q8-v1/128/b").write_bytes(b"c")
                self.assertFalse(fetch.assemble_kirin(dest, root, False))
                self.assertEqual(dest.read_bytes(), b"ab")

    def test_only_complete_uncompressed_pair_is_accepted(self):
        path = check_hap.RAW + fetch.KIRIN.path

        def run(items, compression=zipfile.ZIP_STORED):
            buf = io.BytesIO()
            with zipfile.ZipFile(buf, "w", compression=compression) as z:
                for name, data in items:
                    z.writestr(name, data)
            with patch.object(check_hap, "KIRIN", target(fetch.KIRIN.path, b"ab")), zipfile.ZipFile(buf) as z:
                check_hap.check_npu(z)

        good = [(path, b"ab")]
        run(good)
        for invalid in [[], [(path, b"a")], good + [("other.q8", b"")], good + [("a.om", b"")]]:
            with self.assertRaises(ValueError):
                run(invalid)
        with self.assertRaises(ValueError):
            run(good, zipfile.ZIP_DEFLATED)


def verify_native(hap, executable):
    def offset(z, name):
        entry = z.getinfo(name)
        if entry.compress_type != zipfile.ZIP_STORED:
            raise ValueError(name)
        z.fp.seek(entry.header_offset + 26)
        return str(entry.header_offset + 30 + sum(struct.unpack("<HH", z.fp.read(4))))

    with zipfile.ZipFile(hap) as z:
        base = next(n for n in z.namelist() if "/sherpa-onnx-sense-voice-" in n and n.endswith(".onnx"))
        subprocess.run([executable, hap, offset(z, base), offset(z, check_hap.RAW + fetch.KIRIN.path)], check=True)


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "--native":
        verify_native(sys.argv[2], sys.argv[3])
    else:
        unittest.main()
