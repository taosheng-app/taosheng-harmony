#pragma once
#include "sherpa_c_api.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <vector>

// 环境声只需要区间。保留原有逐帧喂入、末帧补零、flush 的顺序，不复制语音回 ArkTS。
inline bool DetectSpeechRanges(const SherpaOnnxVoiceActivityDetector* vad, const float* samples,
                               int32_t n, std::vector<int32_t>& bounds)
{
    constexpr int32_t frame = 512;
    if (!vad || !samples || n <= 0) return false;
    auto drain = [&]() {
        while (!SherpaOnnxVoiceActivityDetectorEmpty(vad)) {
            const auto* seg = SherpaOnnxVoiceActivityDetectorFront(vad);
            if (!seg) return false;
            const int32_t start = std::max(0, seg->start);
            const int32_t count = std::min(n - start, seg->n);
            SherpaOnnxDestroySpeechSegment(seg);
            SherpaOnnxVoiceActivityDetectorPop(vad);
            if (count > 0) {
                bounds.push_back(start);
                bounds.push_back(start + count);
            }
        }
        return true;
    };
    int32_t off = 0;
    while (n - off >= frame) {
        SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, samples + off, frame);
        if (!drain()) return false;
        off += frame;
    }
    if (off < n) {
        std::array<float, frame> tail{};
        std::copy_n(samples + off, n - off, tail.begin());
        SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, tail.data(), frame);
    }
    SherpaOnnxVoiceActivityDetectorFlush(vad);
    if (!drain()) return false;
    SherpaOnnxVoiceActivityDetectorReset(vad);
    return true;
}
