"""Check the generated projection, even without distributing the large OM files."""
import re
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
import kirin_ctc as ctc


def blob(name):
    src = ctc.OUTPUT.read_text()
    body = src.split('k' + name + '[] = {')[1].split('};')[0]
    return bytes.fromhex(''.join(re.findall(r'0x([0-9a-f]{2})', body)))


class KirinCtc(unittest.TestCase):
    def test_pinned_models(self):
        manifest = (ROOT / 'entry/src/main/ets/core/NpuManifest.ets').read_text()
        for folder, sha in ctc.SOURCES.items():
            frames = '128' if folder.endswith('128') else '404'
            self.assertIn(sha, manifest)
            self.assertEqual(blob('Source' + frames).hex(), sha)
            self.assertEqual(len(blob('Result' + frames)), 32)
        with tempfile.TemporaryDirectory() as td:
            unknown = Path(td) / 'sv_chunk6.om'
            unknown.write_bytes(b'not an approved model')
            with self.assertRaises(ValueError):
                ctc.descriptors(unknown, ctc.SOURCES['npu_om'], 404)

    def test_folded_shapes_and_inputs(self):
        for frames in (404, 128):
            constants = blob('Constants' + str(frames))
            projection = blob('Projection' + str(frames))
            self.assertEqual((len(constants), len(projection)), (312, 519))
            pads, weights = ctc.values(constants, 6)
            pad, mul = ctc.values(projection, 6)
            self.assertEqual(ctc.values(pads, 1), [b'ctc_pads'])
            self.assertEqual(ctc.values(pad, 2), [b'PadV2'])
            self.assertEqual(ctc.values(pad, 5)[1:], [b'ctc_pads:0', b'tao_bias_one:0'])
            self.assertEqual(ctc.values(mul, 2), [b'BatchMatMul'])
            self.assertEqual(ctc.values(mul, 5), [b'/ctc_lo/Pad:0', ctc.values(weights, 1)[0] + b':0'])
            self.assertEqual(ctc.values(pad, 34), ctc.values(mul, 33)[:1])
            for desc, shape in zip(ctc.values(mul, 33) + ctc.values(mul, 34),
                                   [(1, frames, 513), (513, 25055), (1, frames, 25055)], strict=True):
                self.assertEqual(ctc.values(desc, 3), [ctc.field(1, b''.join(map(ctc.varint, shape)))])
