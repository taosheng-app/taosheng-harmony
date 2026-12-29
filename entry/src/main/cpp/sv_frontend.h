/*
 * SenseVoice NPU 链前端（与 sherpa-onnx / kaldi-native-fbank 参考逐项对齐）：
 *   16k mono float32(-1..1) → ×32768 → 去 DC → 预加重 0.97 → Hamming(400) → 512 点 FFT 功率谱
 *   → 80 维 Mel 三角滤波（20Hz..Nyquist，仅 0..255 bin，log(max(e, FLT_EPSILON))）
 *   → LFR(7 窗 / 6 移，左 3 帧上下文，越界夹到首尾) → CMVN（(v+neg_mean)*inv_stddev）
 *   → CTC 贪心解码（blank=0，去重去 blank，跳过前 4 个特殊 token，▁→空格）。
 * 该头文件可被 HarmonyOS 原生端与 Windows 单元测试共用（纯 C++17，无平台依赖）。
 */
#ifndef SV_FRONTEND_H
#define SV_FRONTEND_H

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

#if defined(__aarch64__)
#include <arm_neon.h>
#endif
#include "sv_npu_data.h"

namespace svfe {

constexpr int kSampleRate = 16000;
constexpr int kFrameLength = 400;   // 25ms
constexpr int kFrameShift = 160;    // 10ms
constexpr int kFftSize = 512;
constexpr int kNumBins = 80;
constexpr int kNumFftBins = 256;
constexpr int kLfrWindow = 7;
constexpr int kLfrShift = 6;
constexpr int kFeatDim = 560;
constexpr int kMaxLfrFrames = 400;
constexpr int kVocab = 25055;
constexpr float kPi = 3.14159265358979323846f;

inline bool ValidView(size_t bytes, size_t offset, size_t length, size_t reported)
{
    return length > 0 && length <= INT32_MAX && offset % sizeof(float) == 0 &&
           offset <= bytes && length <= (bytes - offset) / sizeof(float) &&
           (reported == length || reported == length * sizeof(float));
}

struct MelBank {
    int first;
    int len;
    float weights[kNumFftBins];  // weights[0..len-1] 对应第 first..first+len-1 个 bin
};

struct FrontendTables {
    float window[kFrameLength];
    MelBank banks[kNumBins];
    FrontendTables()
    {
        for (int i = 0; i < kFrameLength; i++) {
            double a = 2.0 * 3.14159265358979323846 / static_cast<double>(kFrameLength - 1);
            window[i] = static_cast<float>(0.54 - 0.46 * std::cos(a * static_cast<double>(i)));
        }
        const double nyquist = 0.5 * static_cast<double>(kSampleRate);
        const double highFreq = nyquist;  // high_freq=0 → Nyquist
        const double lowFreq = 20.0;
        auto melScale = [](double f) { return 1127.0 * std::log(1.0 + f / 700.0); };
        const double melLow = melScale(lowFreq);
        const double melHigh = melScale(highFreq);
        const double delta = (melHigh - melLow) / static_cast<double>(kNumBins + 1);
        const double fftBinWidth = static_cast<double>(kSampleRate) / static_cast<double>(kFftSize);
        for (int b = 0; b < kNumBins; b++) {
            MelBank &mb = banks[b];
            mb.first = -1;
            mb.len = 0;
            double left = melLow + b * delta;
            double center = melLow + (b + 1) * delta;
            double right = melLow + (b + 2) * delta;
            std::memset(mb.weights, 0, sizeof(mb.weights));
            for (int i = 0; i < kNumFftBins; i++) {
                double mel = melScale(fftBinWidth * static_cast<double>(i));
                if (mel > left && mel < right) {
                    double w = (mel <= center) ? (mel - left) / (center - left)
                                               : (right - mel) / (right - center);
                    if (mb.first < 0) {
                        mb.first = i;
                    }
                    mb.weights[mb.len++] = static_cast<float>(w);
                }
            }
            if (mb.first < 0) {
                mb.len = 0;
            }
        }
    }
};

inline const FrontendTables &Tables()
{
    static const FrontendTables t;
    return t;
}

/** 512 点基 2 复数 FFT（输入实序列 512，输出完整 re/im；double 运算降低舍入误差）。 */
struct FftPlan {
    uint16_t reverse[kFftSize]{};
    double real[kFftSize]{};
    double imag[kFftSize]{};

    FftPlan()
    {
        for (int i = 0; i < kFftSize; ++i) {
            for (int bit = 1; bit < kFftSize; bit <<= 1) {
                reverse[i] = (reverse[i] << 1) | ((i & bit) != 0);
            }
        }
        // 层内所有蝶形组共用相同的系数。保持原 double 递推顺序，不引入近似三角函数。
        for (int half = 1; half < kFftSize; half *= 2) {
            const double angle = -3.14159265358979323846 / half;
            const double wr = std::cos(angle), wi = std::sin(angle);
            double a = 1.0, b = 0.0;
            for (int i = half; i < 2 * half; ++i) {
                real[i] = a;
                imag[i] = b;
                const double next = a * wr - b * wi;
                b = a * wi + b * wr;
                a = next;
            }
        }
    }
};

inline void Fft512(const double *in, double *re, double *im)
{
    static const FftPlan plan;
    for (int i = 0; i < kFftSize; ++i) re[i] = in[plan.reverse[i]];
    std::fill_n(im, kFftSize, 0.0);
    for (int half = 1; half < kFftSize; half *= 2) {
        for (int base = 0; base < kFftSize; base += 2 * half) {
            for (int j = 0; j < half; ++j) {
                const int u = base + j, v = u + half;
                const double a = plan.real[half + j], b = plan.imag[half + j];
                const double x = re[v] * a - im[v] * b;
                const double y = re[v] * b + im[v] * a;
                re[v] = re[u] - x;
                im[v] = im[u] - y;
                re[u] += x;
                im[u] += y;
            }
        }
    }
}

/**
 * 提取 fbank 帧（nframes × 80 float32）。samples 为归一化到 [-1,1] 的 16k 单声道。
 * 返回帧数；样本不足 400 时返回 0。
 */
inline int ComputeFbank(const float *samples, int numSamples, std::vector<float> *out)
{
    out->clear();
    if (samples == nullptr || numSamples < kFrameLength) {
        return 0;
    }
    const int nFrames = 1 + (numSamples - kFrameLength) / kFrameShift;
    out->resize(static_cast<size_t>(nFrames) * kNumBins);
    const FrontendTables &t = Tables();
    float frame[kFrameLength];
    double fftIn[kFftSize];
    double fftRe[kFftSize];
    double fftIm[kFftSize];
    float power[kNumFftBins];

    for (int fi = 0; fi < nFrames; fi++) {
        const int s = fi * kFrameShift;
        float sum = 0.0f;
        for (int i = 0; i < kFrameLength; i++) {
            float v = samples[s + i] * 32768.0f;
            frame[i] = v;
            sum += v;
        }
        const float mean = sum / static_cast<float>(kFrameLength);
        for (int i = 0; i < kFrameLength; i++) {
            frame[i] -= mean;
        }
        // 预加重：必须从后往前，避免覆盖前一个样本
        for (int i = kFrameLength - 1; i >= 1; i--) {
            frame[i] = frame[i] - 0.97f * frame[i - 1];
        }
        frame[0] = frame[0] - 0.97f * frame[0];
        for (int i = 0; i < kFrameLength; i++) {
            frame[i] = frame[i] * t.window[i];
            fftIn[i] = static_cast<double>(frame[i]);
        }
        for (int i = kFrameLength; i < kFftSize; i++) {
            fftIn[i] = 0.0;
        }
        Fft512(fftIn, fftRe, fftIm);
        for (int i = 0; i < kNumFftBins; i++) {
            double re = fftRe[i];
            double im = fftIm[i];
            power[i] = static_cast<float>(re * re + im * im);
        }
        float *dst = out->data() + static_cast<size_t>(fi) * kNumBins;
        for (int b = 0; b < kNumBins; b++) {
            const MelBank &mb = t.banks[b];
            double acc = 0.0;
            if (mb.len > 0) {
                const float *pw = power + mb.first;
                for (int k = 0; k < mb.len; k++) {
                    acc += static_cast<double>(pw[k]) * static_cast<double>(mb.weights[k]);
                }
            }
            float val = static_cast<float>(acc);
            float floored = val > 1.1920929e-7f ? val : 1.1920929e-7f;
            dst[b] = std::log(floored);
        }
    }
    return nFrames;
}

/**
 * fbank 帧 → LFR(560) + CMVN。返回输出帧数 nout=1+(nin-1)/6（nin<=0 时返回 0）。
 * 调用方保证 nout <= 400（音频不超过约 24s）。
 */
inline int LfrCmvn(const std::vector<float> &fbank, int nInFrames, std::vector<float> *out)
{
    out->clear();
    if (nInFrames <= 0) {
        return 0;
    }
    const int nOut = 1 + (nInFrames - 1) / kLfrShift;
    out->resize(static_cast<size_t>(nOut) * kFeatDim);
    for (int i = 0; i < nOut; i++) {
        const int center = i * kLfrShift;
        float *dst = out->data() + static_cast<size_t>(i) * kFeatDim;
        for (int j = 0; j < kLfrWindow; j++) {
            int idx = center - 3 + j;
            if (idx < 0) {
                idx = 0;
            }
            if (idx >= nInFrames) {
                idx = nInFrames - 1;
            }
            const float *src = fbank.data() + static_cast<size_t>(idx) * kNumBins;
            std::memcpy(dst + j * kNumBins, src, sizeof(float) * kNumBins);
        }
        for (int k = 0; k < kFeatDim; k++) {
            dst[k] = (dst[k] + kSvNegMean[k]) * kSvInvStd[k];
        }
    }
    return nOut;
}

/** 解析 tokens.txt（每行 "token id"，token 本身可含空格，以最后一个空格分隔）。 */
inline void ParseTokens(const std::string &text, std::vector<std::string> *tokens)
{
    tokens->clear();
    size_t pos = 0;
    int maxId = 0;
    std::vector<std::pair<int, std::string>> items;
    while (pos < text.size()) {
        size_t end = text.find('\n', pos);
        if (end == std::string::npos) {
            end = text.size();
        }
        std::string line = text.substr(pos, end - pos);
        pos = end + 1;
        if (!line.empty() && line.back() == '\r') {
            line.pop_back();
        }
        if (line.empty()) {
            continue;
        }
        size_t sp = line.rfind(' ');
        if (sp == std::string::npos) {
            continue;
        }
        int id = std::atoi(line.c_str() + sp + 1);
        std::string tok = line.substr(0, sp);
        if (id < 0 || id >= 100000) {
            continue;
        }
        if (id > maxId) {
            maxId = id;
        }
        items.emplace_back(id, tok);
    }
    tokens->assign(static_cast<size_t>(maxId) + 1, std::string());
    for (const auto &it : items) {
        (*tokens)[static_cast<size_t>(it.first)] = it.second;
    }
}

/** 把 UTF-8 的 ▁ (E2 96 81) 替换成空格。 */
inline std::string ReplaceLowerOne(const std::string &s)
{
    std::string out;
    out.reserve(s.size());
    for (size_t i = 0; i < s.size();) {
        if (i + 2 < s.size() && static_cast<unsigned char>(s[i]) == 0xE2 &&
            static_cast<unsigned char>(s[i + 1]) == 0x96 && static_cast<unsigned char>(s[i + 2]) == 0x81) {
            out.push_back(' ');
            i += 3;
        } else {
            out.push_back(s[i]);
            i++;
        }
    }
    return out;
}

inline std::string TrimAscii(const std::string &s)
{
    size_t b = 0;
    size_t e = s.size();
    while (b < e && (s[b] == ' ' || s[b] == '\t' || s[b] == '\r' || s[b] == '\n')) {
        b++;
    }
    while (e > b && (s[e - 1] == ' ' || s[e - 1] == '\t' || s[e - 1] == '\r' || s[e - 1] == '\n')) {
        e--;
    }
    return s.substr(b, e - b);
}

// 先并行求最大值再取首个相同位置，保留原有同分、正负零规则。
// 非有限值表示这次输出不可用，交给上层重试，不能当作静音。
inline int BestToken(const float *row, int size)
{
    if (size <= 0) return -1;
    int i = 0;
    float peak = row[0];
#if defined(__aarch64__)
    float32x4_t maxima = vdupq_n_f32(peak);
    uint32x4_t magnitudes = vdupq_n_u32(0);
    for (; i <= size - 4; i += 4) {
        const float32x4_t scores = vld1q_f32(row + i);
        maxima = vmaxq_f32(maxima, scores);
        magnitudes = vmaxq_u32(magnitudes, vreinterpretq_u32_f32(vabsq_f32(scores)));
    }
    if (vmaxvq_u32(magnitudes) >= 0x7f800000u) return -1;
    peak = vmaxvq_f32(maxima);
#endif
    for (; i < size; ++i) {
        if (!std::isfinite(row[i])) return -1;
        peak = std::max(peak, row[i]);
    }
    return static_cast<int>(std::find(row, row + size, peak) - row);
}

// 按行读取有效帧。半精度输出只需暂存一行，测试时仍可保留完整 logits。
template<class ReadRow>
inline bool CtcGreedy(int validFrames, int vocab, ReadRow readRow, std::vector<int> &tokens)
{
    tokens.clear();
    int prev = -1;
    for (int t = 0; t < validFrames; ++t) {
        const int best = BestToken(readRow(t), vocab);
        if (best < 0 || best >= vocab) {
            tokens.clear();
            return false;
        }
        if (best != prev && best != 0) tokens.push_back(best);
        prev = best;
    }
    return true;
}

inline std::string TokenText(const std::vector<std::string> &tokens, int id)
{
    if (id < 0 || static_cast<size_t>(id) >= tokens.size()) {
        return std::string();
    }
    return tokens[static_cast<size_t>(id)];
}

/** 对齐 sherpa ConvertSenseVoiceResult：跳过前 4 个 token，▁→空格并 trim。 */
inline std::string SenseVoiceText(const std::vector<std::string> &tokens, const std::vector<int> &toks)
{
    if (toks.size() <= 4) {
        return std::string();
    }
    std::string raw;
    for (size_t i = 4; i < toks.size(); i++) {
        raw += TokenText(tokens, toks[i]);
    }
    return TrimAscii(ReplaceLowerOne(raw));
}

/** 前 4 个 token 里的语言标记（如 <|zh|> → zh）；无法识别时返回空串。 */
inline std::string SenseVoiceLang(const std::vector<std::string> &tokens, const std::vector<int> &toks)
{
    if (toks.empty()) {
        return std::string();
    }
    std::string t = TokenText(tokens, toks[0]);
    if (t.size() >= 6 && t[0] == '<' && t[1] == '|' && t[t.size() - 2] == '|' && t.back() == '>') {
        return t.substr(2, t.size() - 4);
    }
    return t;
}

}  // namespace svfe

#endif  // SV_FRONTEND_H