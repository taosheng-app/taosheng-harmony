#!/usr/bin/env python3
"""Regenerate the NPU CTC compatibility descriptors from the two pinned community OMs.

Run with a local directory containing npu_om/ and npu_om128/. No model is
modified. Only the two changed pairs of operator descriptions and SHA-256
digests go into the C++ header. This is not a general OM converter.
"""
import argparse
import hashlib
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / 'entry/src/main/cpp/kirin_ctc_data.h'
SOURCES = {
    'npu_om': 'afc1e7b6a5bda5e66f7ac31194707ca11fcd789e28d2f814aabdc123e4d55a22',
    'npu_om128': 'c6c2d16533de6f53e01e54757a2426f4d4455336ac3be72a463f4bd7f47498c7',
}
WEIGHTS = 177626360
VOCAB = 25055
PAD = struct.pack('<6i', 0, 0, 0, 0, 1, 0)


def varint(n):
    return bytes([n]) if n < 128 else bytes([128 + n % 128]) + varint(n >> 7)


def field(key, value):
    if isinstance(value, int):
        return varint(key * 8) + varint(value)
    return varint(key * 8 + 2) + varint(len(value)) + value


def fields(data):
    """Read only the protobuf wire types present in the pinned OM descriptors."""
    p = 0

    def number():
        nonlocal p
        n = 0
        for shift in range(0, 70, 7):
            byte = data[p]
            p += 1
            n |= (byte & 127) << shift
            if byte < 128:
                return n
        raise ValueError('bad varint')

    while p < len(data):
        start = p
        key, wire = divmod(number(), 8)
        if wire == 0:
            value = number()
        else:
            size = number() if wire == 2 else {1: 8, 5: 4}[wire]
            value = data[p:p + size]
            p += size
        yield key, value, data[start:p]


def values(data, key):
    return [v for k, v, _ in fields(data) if k == key]


def edit(data, changes):
    """Replace (field number, occurrence) without reordering unrelated fields."""
    seen = {}
    out = bytearray()
    for key, _, raw in fields(data):
        i = seen.get(key, 0)
        seen[key] = i + 1
        out.extend(field(key, changes[key, i]) if (key, i) in changes else raw)
    return bytes(out)


def resized(desc, dims):
    return edit(desc, {(3, 0): field(1, b''.join(map(varint, dims)))})


def constant(op, dims, offset, size):
    attrs = values(op, 10)
    i = next(i for i, a in enumerate(attrs) if values(a, 1) == [b'value'])
    desc = values(values(values(attrs[i], 2)[0], 12)[0], 1)[0]
    meta = field(1, b'merged_offset') + field(2, field(3, offset))
    desc = edit(resized(desc, dims), {(5, 0): meta, (11, 0): size})
    attr = field(1, b'value') + field(2, field(12, field(1, desc)))
    return edit(op, {(10, i): attr, (34, 0): resized(values(op, 34)[0], dims)})


def fold(graph, frames):
    # Reuse an existing PadV2 definition, the scalar one and contiguous [b;W].
    # Keep IDs, output references and the logits tensor descriptor stable.
    ops = values(graph, 6)
    names = {values(op, 1)[0]: i for i, op in enumerate(ops)}
    bias = names[b'ctc.ctc_lo.bias']
    weight = names[b'onnx::MatMul_13464']
    matmul, add = ops[-3:-1]
    pad = next(op for op in ops if values(op, 2) == [b'PadV2'])
    pads = ops[names[values(pad, 5)[1][:-2]]]
    ops[bias] = edit(constant(pads, [3, 2], WEIGHTS, len(PAD)), {
        (1, 0): b'ctc_pads', (21, 0): values(ops[bias], 21)[0],
    })
    ops[weight] = constant(ops[weight], [513, VOCAB], 86976, 513 * VOCAB * 4)
    hidden = values(matmul, 33)[0]
    padded = resized(hidden, [1, frames, 513])
    ops[-3] = edit(pad, {
        (1, 0): b'/ctc_lo/Pad', (5, 0): values(matmul, 5)[0],
        (5, 1): b'ctc_pads:0', (5, 2): b'tao_bias_one:0',
        (21, 0): values(matmul, 21)[0], (33, 0): hidden, (34, 0): padded,
    })
    ops[-2] = edit(matmul, {
        (1, 0): values(add, 1)[0], (5, 0): b'/ctc_lo/Pad:0',
        (21, 0): values(add, 21)[0], (33, 0): padded,
        (33, 1): resized(values(matmul, 33)[1], [513, VOCAB]),
        (34, 0): values(add, 34)[0],
    })
    return edit(graph, {(6, i): ops[i] for i in (bias, weight, len(ops) - 3, len(ops) - 2)})


def descriptors(path, expected, frames):
    with path.open('rb') as src:
        digest = hashlib.sha256()
        for block in iter(lambda: src.read(1024 * 1024), b''):
            digest.update(block)
        if digest.hexdigest() != expected:
            raise ValueError(f'unrecognized model: {path}')
        src.seek(0)
        header = bytearray(src.read(284))
        model = src.read(249428)
        graph = fold(values(model, 7)[0], frames)
        model = edit(model, {(7, 0): graph})
        for offset, n in [(76, 28 + len(model) + WEIGHTS + len(PAD)), (268, len(model)),
                          (276, len(model)), (280, WEIGHTS + len(PAD))]:
            struct.pack_into('<I', header, offset, n)
        prefix = header + model
        result = hashlib.sha256(prefix)
        for block in iter(lambda: src.read(1024 * 1024), b''):
            result.update(block)
        result.update(PAD)
    return [('Source', digest.digest()), ('Result', result.digest()),
            ('Constants', prefix[24677:24989]), ('Projection', prefix[195558:196077])]


def generate(root):
    lines = ['// Generated by scripts/kirin_ctc.py. No learned weights. See docs/HARMONY_NOTES.md.',
             '#pragma once', '#include <cstdint>', '', 'namespace kirin::ctc {', '']
    for folder, sha in SOURCES.items():
        frames = 128 if folder.endswith('128') else 404
        for key, blob in descriptors(root / folder / 'sv_chunk6.om', sha, frames):
            lines.append(f'inline constexpr uint8_t k{key}{frames}[] = {{')
            for i in range(0, len(blob), 16):
                lines.append('    ' + ', '.join(f'0x{b:02x}' for b in blob[i:i+16]) + ',')
            lines.append('};')
    return '\n'.join(lines) + '\n}  // namespace kirin::ctc\n'


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', type=Path)
    parser.add_argument('--write', action='store_true')
    args = parser.parse_args()
    output = generate(args.root)
    if args.write:
        OUTPUT.write_text(output, encoding='utf-8')
    elif output != OUTPUT.read_text(encoding='utf-8'):
        raise SystemExit('CTC descriptor mismatch')
    print('CTC descriptors verified for T404 and T128')
