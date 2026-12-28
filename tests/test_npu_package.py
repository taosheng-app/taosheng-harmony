"""Exercise package admission on tiny synthetic data, without shipping any OM."""
import contextlib
import hashlib
import io
import re
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import check_hap


class NpuPackage(unittest.TestCase):
    def test_layout(self):
        source = (ROOT / "entry/src/main/ets/workers/LocalAsrWorker.ets").read_text()
        download = (ROOT / "entry/src/main/ets/core/NpuManifest.ets").read_text()
        for key, sizes in check_hap.OM_LAYOUT.items():
            suffix = "128" if key.endswith("128") else ""
            expr = rf"const NPU_OM{suffix}_SIZES: number\[\] = \[([0-9, ]+)\]"
            values = re.search(expr, source).group(1)
            self.assertEqual(tuple(map(int, values.split(","))), sizes)
            name = "SHORT" if suffix else "GENERAL"
            block = download.split(f"const {name}: NpuShard[] = [", 1)[1].split("];", 1)[0]
            entries = re.findall(r"size: (\d+), sha: '([a-f0-9]{64})'", block)
            self.assertEqual(tuple(int(size) for size, _ in entries), sizes)

    def run_check(self, names, bad=False, manifest=True):
        with tempfile.TemporaryDirectory() as work:
            sums = Path(work) / "hashes"
            with zipfile.ZipFile(io.BytesIO(), "w") as z:
                records = []
                for path in names:
                    data = b"valid"
                    z.writestr(check_hap.RAW + path, data)
                    digest = hashlib.sha256(b"other" if bad else data).hexdigest()
                    records.append(digest + "  " + path)
                sums.write_text("\n".join(records))
                data = z.fp
            sizes = {key: (5,) * 7 for key in check_hap.OM_LAYOUT}
            with patch.object(check_hap, "OM_LAYOUT", sizes), zipfile.ZipFile(data) as z:
                with contextlib.redirect_stdout(io.StringIO()):
                    check_hap.check_npu(z, sums if manifest else None)

    def test_shapes_and_trust(self):
        base, short = [[f"{key}/sv_chunk{i}.om" for i in range(7)] for key in check_hap.OM_LAYOUT]
        self.run_check([], manifest=False)
        with self.assertRaises(ValueError):
            self.run_check(["q8/404/sv_chunk0.q8"], manifest=False)
        self.run_check(base)
        self.run_check(base + short)
        for files in [[], short, base[:-1], base + short[:4], base + ["extra.om"]]:
            with self.assertRaises(ValueError):
                self.run_check(files)
        with self.assertRaises(ValueError):
            self.run_check(base, manifest=False)
        with self.assertRaises(ValueError):
            self.run_check(base, bad=True)


if __name__ == "__main__":
    unittest.main()
