#pragma once
// 本机导入专用。平台解码器和 PCM WAV 的样本都经过同一条流式降混、重采样和静音切段路径。
#include <algorithm>
#include <array>
#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>
#include <vector>

namespace taoimport {
constexpr int kRate = 16000;
constexpr int kLookahead = kRate;
constexpr int kMax = kRate * 25;

inline uint16_t Read16(const uint8_t *p) { return p[0] | (uint16_t(p[1]) << 8); }
inline uint32_t Read32(const uint8_t *p) { return Read16(p) | (uint32_t(Read16(p + 2)) << 16); }
inline void Set16(uint8_t *p, uint16_t v) { p[0] = v & 255; p[1] = v >> 8; }
inline void Set32(uint8_t *p, uint32_t v) { Set16(p, v & 65535); Set16(p + 2, v >> 16); }

inline bool ReadAt(int fd, int64_t offset, void *buf, size_t size)
{
    auto *p = static_cast<uint8_t *>(buf);
    while (size > 0) {
        ssize_t got = pread(fd, p, size, offset);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) return false;
        p += got;
        size -= got;
        offset += got;
    }
    return true;
}

inline bool WriteAll(int fd, const void *buf, size_t size)
{
    auto *p = static_cast<const uint8_t *>(buf);
    while (size > 0) {
        ssize_t put = write(fd, p, size);
        if (put < 0 && errno == EINTR) continue;
        if (put <= 0) return false;
        p += put;
        size -= put;
    }
    return true;
}

// 与 OH_AudioSampleFormat 的 U8、S16、S24、S32、F32 和分平面排列一致。
struct Format {
    int rate = 0;
    int channels = 0;
    int kind = -1;
    int bytes() const {
        static constexpr int widths[] = {1, 2, 3, 4, 4};
        return kind >= 0 && kind < 10 ? widths[kind % 5] : 0;
    }
    bool valid() const {
        return rate >= 4000 && rate <= 384000 && channels >= 1 && channels <= 32 && bytes() > 0;
    }
    float sample(const uint8_t *p) const {
        switch (kind % 5) {
            case 0: return (int(p[0]) - 128) / 128.f;
            case 1: return static_cast<int16_t>(Read16(p)) / 32768.f;
            case 2: {
                int n = int(Read16(p)) | (int(p[2]) << 16);
                return (n - ((n & 0x800000) ? 0x1000000 : 0)) / 8388608.f;
            }
            case 3: return static_cast<int32_t>(Read32(p)) / 2147483648.f;
            default: {
                float value;
                std::memcpy(&value, p, sizeof(value));
                return std::isfinite(value) ? std::clamp(value, -1.f, 1.f) : 0.f;
            }
        }
    }
};

struct Wave {
    Format fmt;
    int64_t offset = 0;
    int64_t length = 0;

    // 不能把固定 44 字节当成所有 WAV 的音频起点。跳过 LIST、JUNK、fact 等块和奇数长度填充。
    bool open(int fd, int64_t size) {
        uint8_t head[12];
        if (size < 44 || !ReadAt(fd, 0, head, sizeof(head)) || memcmp(head, "RIFF", 4) ||
            memcmp(head + 8, "WAVE", 4)) return false;
        int64_t end = int64_t(Read32(head + 4)) + 8;
        if (end > size || end < 44) return false;
        int64_t pos = 12;
        while (pos <= end - 8) {
            if (!ReadAt(fd, pos, head, 8)) return false;
            int64_t n = Read32(head + 4);
            pos += 8;
            if (n > end - pos) return false;
            if (!memcmp(head, "fmt ", 4)) {
                uint8_t b[40]{};
                if (n < 16 || !ReadAt(fd, pos, b, std::min<int64_t>(n, sizeof(b)))) return false;
                uint16_t type = Read16(b);
                if (type == 0xfffe && n >= 40) type = Read16(b + 24);
                const int bits = Read16(b + 14);
                fmt.channels = Read16(b + 2);
                fmt.rate = int(Read32(b + 4));
                if (type == 1 && (bits == 8 || bits == 16 || bits == 24 || bits == 32)) {
                    fmt.kind = bits / 8 - 1;
                } else if (type == 3 && bits == 32) {
                    fmt.kind = 4;
                } else return false;
                if (!fmt.valid() || fmt.bytes() * fmt.channels != Read16(b + 12)) return false;
            } else if (!memcmp(head, "data", 4) && n > 0) {
                offset = pos;
                length = n;
            }
            if (length > 0 && fmt.valid()) return length % (fmt.bytes() * fmt.channels) == 0;
            pos += n + (n & 1);
        }
        return false;
    }
};

inline bool WriteWave(const std::string &path, const int16_t *samples, size_t n)
{
    uint8_t header[44]{};
    std::memcpy(header, "RIFF", 4);
    Set32(header + 4, 36 + n * 2);
    std::memcpy(header + 8, "WAVEfmt ", 8);
    Set32(header + 16, 16);
    Set16(header + 20, 1);
    Set16(header + 22, 1);
    Set32(header + 24, kRate);
    Set32(header + 28, kRate * 2);
    Set16(header + 32, 2);
    Set16(header + 34, 16);
    std::memcpy(header + 36, "data", 4);
    Set32(header + 40, n * 2);
    int fd = open(path.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) return false;
    bool ok = WriteAll(fd, header, sizeof(header)) && WriteAll(fd, samples, n * 2) && fsync(fd) == 0;
    if (close(fd) != 0) ok = false;
    if (!ok) unlink(path.c_str());
    return ok;
}

class Chunks {
public:
    explicit Chunks(std::string path): directory(std::move(path)) { pending.reserve(kMax + kLookahead); }
    int count = 0;
    int64_t samples = 0;

    bool add(float value) {
        const float bounded = std::clamp(value, -1.f, 32767.f / 32768.f);
        pending.push_back(static_cast<int16_t>(std::lround(bounded * 32768.f)));
        if (pending.size() < kMax + kLookahead) return true;
        // 优先取 18–25 秒之间最安静的 30ms 窗口，在中间切开。所有样本各写一次。
        int best = kMax;
        int64_t level = INT64_MAX;
        constexpr int half = 240;
        for (int i = kRate * 18; i <= kMax; i += 160) {
            int64_t power = 0;
            for (int j = i - half; j < i + half; ++j) power += int64_t(pending[j]) * pending[j];
            if (power <= level) {
                level = power;
                best = i;
            }
        }
        return emit(best);
    }

    bool finish() {
        if (pending.size() > kMax && !emit(int(pending.size()) - kLookahead)) return false;
        return (pending.empty() || emit(int(pending.size()))) && count > 0;
    }

private:
    std::string directory;
    std::vector<int16_t> pending;
    bool emit(int length) {
        // 容器声明时长可能缺失或偏短，逐段复核磁盘，给正在进行的录音和队列留空间。
        struct statvfs space {};
        if (statvfs(directory.c_str(), &space) != 0 || space.f_frsize == 0 ||
            space.f_bavail <= (16 * 1024 * 1024 + 44 + length * 2) / space.f_frsize) return false;
        const std::string name = directory + "/" + std::to_string(count) + ".wav";
        if (!WriteWave(name, pending.data(), length)) return false;
        pending.erase(pending.begin(), pending.begin() + length);
        ++count;
        samples += length;
        return true;
    }
};

// 以整型相位记录时钟，跨解码帧保持滤波历史。窗函数低通在降采样前抑制高频混叠。
class Normalizer {
    static constexpr int kHalf = 32;
    static constexpr int kTaps = kHalf * 2;
    static constexpr int kPhases = 512;
    using Kernel = std::array<float, kTaps>;
    int rate = 0;
    int64_t position = 0;
    std::vector<float> mono;
    std::vector<Kernel> kernels;
    Chunks &out;

    void init(int sampleRate) {
        rate = sampleRate;
        if (rate == kRate) return;
        mono.assign(kHalf, 0.f);
        constexpr double pi = 3.14159265358979323846;
        const double cutoff = .9 * std::min(1., double(kRate) / rate);
        kernels.resize(kPhases);
        for (int f = 0; f < kPhases; ++f) {
            auto &kernel = kernels[f];
            double total = 0;
            for (int j = 0; j < kTaps; ++j) {
                const double x = j - (kHalf - 1) - double(f) / kPhases;
                const double s = pi * cutoff * x;
                const double win = .42 + .5 * cos(pi * x / kHalf) + .08 * cos(2 * pi * x / kHalf);
                kernel[j] = float(cutoff * (std::abs(s) < 1e-12 ? 1. : sin(s) / s) * win);
                total += kernel[j];
            }
            for (auto &tap : kernel) tap = float(tap / total);
        }
    }

    bool drain() {
        const int64_t available = int64_t(mono.size()) - 2 * kHalf;
        while (position / kRate < available) {
            const int base = int(position / kRate) + 1;
            const auto &kernel = kernels[(position % kRate) * kPhases / kRate];
            float sum = 0;
            for (int i = 0; i < kTaps; ++i) sum += mono[base + i] * kernel[i];
            if (!out.add(sum)) return false;
            position += rate;
        }
        const int64_t skip = std::min(position / kRate, int64_t(mono.size() - kHalf));
        mono.erase(mono.begin(), mono.begin() + skip);
        position -= skip * kRate;
        return true;
    }

public:
    explicit Normalizer(Chunks &chunks): out(chunks) {}

    bool feed(const uint8_t *data, size_t bytes, Format fmt) {
        if (!fmt.valid() || !data || bytes % (fmt.channels * fmt.bytes()) != 0) return false;
        if (rate == 0) init(fmt.rate);
        if (fmt.rate != rate) return false;
        const size_t frames = bytes / (fmt.channels * fmt.bytes());
        for (size_t f = 0; f < frames; ++f) {
            float mix = 0;
            for (int c = 0; c < fmt.channels; ++c) {
                const size_t index = fmt.kind >= 5 ? c * frames + f : f * fmt.channels + c;
                mix += fmt.sample(data + index * fmt.bytes());
            }
            mix /= fmt.channels;
            if (rate == kRate) {
                if (!out.add(mix)) return false;
            } else {
                mono.push_back(mix);
                if (mono.size() >= 8192 && !drain()) return false;
            }
        }
        return true;
    }

    bool finish() {
        if (rate == 0) return false;
        if (rate != kRate) {
            mono.insert(mono.end(), kHalf, 0.f);
            if (!drain()) return false;
        }
        return out.finish();
    }
};
} // namespace taoimport
