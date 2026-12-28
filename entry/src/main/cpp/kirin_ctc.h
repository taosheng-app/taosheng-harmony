#pragma once

#include "kirin_ctc_data.h"
#include <cstring>
#include <fstream>
#include <memory>
#include <new>
#include <string>

namespace kirin::ctc {
inline constexpr size_t kSourceSize = 177876072;
inline constexpr size_t kResultSize = kSourceSize + 30;

// These offsets belong exclusively to the two pinned community OM files.
// The new PadV2 prepends 1 to each hidden row. The original bias is already
// immediately before W, so [1, hidden] @ [bias; W] needs no new weights.
template<class Digest>
bool Load(const std::string &path, std::unique_ptr<uint8_t[]> &model, Digest digest)
{
    std::ifstream file(path, std::ios::binary | std::ios::ate);
    if (!file || file.tellg() != kSourceSize) return false;
    file.seekg(0);
    // The folded graph grows by six bytes. Read with that much headroom so
    // that the entire weight block starts at its final address.
    std::unique_ptr<uint8_t[]> buffer(new (std::nothrow) uint8_t[kResultSize]);
    if (!buffer) return false;
    auto *p = buffer.get();
    auto *source = p + 6;
    if (!file.read(reinterpret_cast<char *>(source), kSourceSize)) return false;

    uint8_t hash[32];
    if (!digest(source, kSourceSize, hash)) return false;
    const bool shortModel = std::memcmp(hash, kSource128, sizeof(hash)) == 0;
    if (!shortModel && std::memcmp(hash, kSource404, sizeof(hash)) != 0) return false;

    // Replace the two constant descriptors (-18 bytes) and the last two
    // operators (+24 bytes). Bytes from source offset 196071 onwards stay put.
    static_assert(sizeof(kConstants128) == 312 && sizeof(kConstants404) == 312);
    static_assert(sizeof(kProjection128) == 519 && sizeof(kProjection404) == 519);
    std::memmove(p, source, 24677);
    std::memmove(p + 24989, source + 25007, 195576 - 25007);
    std::memcpy(p + 24677, shortModel ? kConstants128 : kConstants404, 312);
    std::memcpy(p + 195558, shortModel ? kProjection128 : kProjection404, 519);
    // IMOD payload size, graph size, weight offset and size, protobuf graph length.
    p[76] = 0x86;
    p[268] = p[276] = 0x5a;
    p[280] = 0x10;
    p[281] = 0x5d;
    p[299] = 0xff;
    constexpr int32_t pads[] = {0, 0, 0, 0, 1, 0};
    std::memcpy(p + kSourceSize + 6, pads, sizeof(pads));
    if (!digest(p, kResultSize, hash) ||
        std::memcmp(hash, shortModel ? kResult128 : kResult404, sizeof(hash)) != 0) return false;
    model = std::move(buffer);
    return true;
}
}  // namespace kirin::ctc
