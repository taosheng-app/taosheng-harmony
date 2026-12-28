#pragma once
#include "kirin_q8_data.h"
#include <algorithm>
#include <cstring>
#include <fstream>
#include <memory>
#include <new>
#include <string>
#include <unistd.h>

namespace kirin::q8
{
// K8S1 shares the bundled SenseVoice INT8 weights across both frame sizes.
// One uncompressed rawfile stores the seven general shards followed by seven short shards.
// Base.offset is the position of the uncompressed ONNX entry in the HAP.
constexpr uint32_t kBaseSize = 239233841;
constexpr int64_t PackSize()
{
    int64_t bytes = 0;
    for (const auto &group : models)
        for (const auto &spec : group) bytes += spec.bytes;
    return bytes;
}
struct Base {
    int fd = -1;
    int64_t offset = 0;
    int packFd = -1;
    int64_t packOffset = 0;
};
struct Header {
    uint32_t magic, bytes, count, literal;
};
struct Range {
    uint32_t start, count, reserved;
};
struct Predictor {
    uint32_t offset, zero;
    float scale;
};
static_assert(sizeof(Header) == 16 && sizeof(Range) == 12 && sizeof(Predictor) == 12);

// The file descriptor may point to any position in the HAP. Never move its shared cursor.
inline bool ReadShard(const std::string &file, Base cpu, bool shortGraph, size_t index,
                      uint8_t *dst, size_t bytes)
{
    if (cpu.packFd < 0) {
        std::ifstream f(file, std::ios::binary | std::ios::ate);
        if (!f || f.tellg() != static_cast<std::streamoff>(bytes)) return false;
        f.seekg(0);
        return static_cast<bool>(f.read(reinterpret_cast<char *>(dst), bytes));
    }
    if (cpu.packOffset < 0 || cpu.packOffset > INT64_MAX - PackSize()) return false;
    int64_t start = cpu.packOffset;
    if (shortGraph)
        for (const auto &spec : models[0]) start += spec.bytes;
    for (size_t i = 0; i < index; ++i) start += models[shortGraph][i].bytes;
    return pread(cpu.packFd, dst, bytes, start) == static_cast<ssize_t>(bytes);
}

inline bool Expand(const Range &r, const Predictor &pred, Base cpu, uint8_t *out)
{
    constexpr size_t block = 16384;
    uint8_t base[block];

    if (cpu.fd < 0 || cpu.offset < 0 || cpu.offset > INT64_MAX - kBaseSize || pred.zero > 255 ||
        !(pred.scale > 0 && pred.scale < 1000) || r.count > kBaseSize || pred.offset > kBaseSize - r.count)
        return false;
    for (size_t i = 0; i < r.count; i += block) {
        size_t n = std::min<size_t>(block, r.count - i);
        if (pread(cpu.fd, base, n, cpu.offset + pred.offset + i) != static_cast<ssize_t>(n)) return false;
        for (size_t j = 0; j < n; ++j) {
            const float value = (int(base[j]) - int(pred.zero)) * pred.scale;
            std::memcpy(out + (i + j) * sizeof(float), &value, sizeof(float));
        }
    }
    return true;
}

template <class Digest>
bool Load(const std::string &file, bool shortGraph, size_t index, Base cpu,
          std::unique_ptr<uint8_t[]> &output, Digest digest)
{
    if (index >= 7) return false;
    const Spec &spec = models[shortGraph][index];
    Header h{};
    auto src = std::unique_ptr<uint8_t[]>(new (std::nothrow) uint8_t[spec.bytes]);
    if (!src || !ReadShard(file, cpu, shortGraph, index, src.get(), spec.bytes)) return false;
    std::memcpy(&h, src.get(), sizeof(h));
    if (h.magic != 0x3153384b || h.bytes != spec.decoded || h.count > 64 || h.literal >= h.bytes)
        return false;
    const size_t meta = sizeof(Header) + h.count * (sizeof(Range) + sizeof(Predictor));
    if (meta + h.literal != spec.bytes) return false;
    auto buf = std::unique_ptr<uint8_t[]>(new (std::nothrow) uint8_t[h.bytes]);
    if (!buf) return false;
    size_t cursor = 0, lit = 0;
    for (size_t k = 0; k < h.count; ++k) {
        Range r{};
        Predictor pred{};
        const auto *record = src.get() + sizeof(h) + k * (sizeof(r) + sizeof(pred));
        std::memcpy(&r, record, sizeof(r));
        std::memcpy(&pred, record + sizeof(r), sizeof(pred));
        if (r.start < cursor || r.start >= h.bytes || !r.count || r.count % 16 ||
            r.count > (h.bytes - r.start) / 4 || r.reserved != 0)
            return false;
        size_t gap = r.start - cursor;
        if (gap > h.literal - lit) return false;
        std::memcpy(buf.get() + cursor, src.get() + meta + lit, gap);
        lit += gap;
        if (!Expand(r, pred, cpu, buf.get() + r.start)) return false;
        cursor = r.start + r.count * 4;
    }
    if (h.bytes - cursor != h.literal - lit) return false;
    std::memcpy(buf.get() + cursor, src.get() + meta + lit, h.bytes - cursor);
    uint8_t sha[32];
    if (!digest(buf.get(), h.bytes, sha) || std::memcmp(sha, spec.hash, 32) != 0) return false;
    output = std::move(buf);
    return true;
}
} // namespace kirin::q8
