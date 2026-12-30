#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <vector>
#include <onnxruntime_c_api.h>

// 同一段内三条轨道已由 pyannote 给出。短句不用再跑跨窗的 CAM++ 聚类。
// 仅在 diarize 的互斥锁内使用，模型、会话与输入不会跨线程写入。
class SingleWindow {
public:
    static constexpr int kRate = 16000;
    static constexpr int kWindow = 10 * kRate;
    SingleWindow() = default;
    SingleWindow(const SingleWindow &) = delete;
    SingleWindow &operator=(const SingleWindow &) = delete;
    ~SingleWindow() { Reset(); }

    void Reset()
    {
        if (session_) api_->ReleaseSession(session_);
        if (memory_) api_->ReleaseMemoryInfo(memory_);
        if (env_) api_->ReleaseEnv(env_);
        session_ = nullptr;
        memory_ = nullptr;
        env_ = nullptr;
    }

    bool Open(const void *model, size_t size)
    {
        Reset();
        api_ = OrtGetApiBase()->GetApi(ORT_API_VERSION);
        if (!api_ || !Ok(api_->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "speaker", &env_))) return false;
        OrtSessionOptions *opt = nullptr;
        if (!Ok(api_->CreateSessionOptions(&opt))) return false;
        bool ok = Ok(api_->SetIntraOpNumThreads(opt, 1)) && Ok(api_->SetInterOpNumThreads(opt, 1)) &&
                  Ok(api_->DisableMemPattern(opt)) && Ok(api_->DisableCpuMemArena(opt)) &&
                  Ok(api_->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memory_)) &&
                  Ok(api_->CreateSessionFromArray(env_, model, size, opt, &session_));
        api_->ReleaseSessionOptions(opt);
        if (!ok) Reset();
        return ok;
    }

    bool Run(const float *samples, size_t n, std::vector<float> &out)
    {
        if (!session_ || !samples || n < 2 * kRate || n > kWindow) return false;
        const size_t padded = n <= 5 * kRate ? n + kRate / 2 : kWindow;
        std::vector<float> audio(padded, 0);
        std::copy_n(samples, n, audio.data());
        const int64_t shape[] = {1, 1, static_cast<int64_t>(padded)};
        OrtValue *x = nullptr, *y = nullptr;
        if (!Ok(api_->CreateTensorWithDataAsOrtValue(memory_, audio.data(), padded * sizeof(float),
                shape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &x))) return false;
        const char *input = "x", *output = "y";
        const OrtValue *inputs[] = {x};
        bool ok = Ok(api_->Run(session_, nullptr, &input, inputs, 1, &output, 1, &y));
        api_->ReleaseValue(x);
        if (ok && y) ok = Decode(y, out);
        else ok = false;
        if (y) api_->ReleaseValue(y);
        return ok;
    }

private:
    const OrtApi *api_ = nullptr;
    OrtEnv *env_ = nullptr;
    OrtMemoryInfo *memory_ = nullptr;
    OrtSession *session_ = nullptr;
    bool Ok(OrtStatus *status)
    {
        if (!status) return true;
        api_->ReleaseStatus(status);
        return false;
    }

    bool Decode(OrtValue *y, std::vector<float> &out)
    {
        OrtTensorTypeAndShapeInfo *info = nullptr;
        if (!Ok(api_->GetTensorTypeAndShape(y, &info))) return false;
        ONNXTensorElementDataType type;
        int64_t dims[3] = {};
        size_t rank = 0;
        bool valid = Ok(api_->GetTensorElementType(info, &type)) && type == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT &&
                     Ok(api_->GetDimensionsCount(info, &rank)) && rank == 3 &&
                     Ok(api_->GetDimensions(info, dims, rank)) && dims[0] == 1 && dims[1] > 0 &&
                     dims[1] <= 600 && dims[2] == 7;
        api_->ReleaseTensorTypeAndShapeInfo(info);
        void *data = nullptr;
        if (!valid || !Ok(api_->GetTensorMutableData(y, &data)) || !data) return false;
        const float *scores = static_cast<const float *>(data);
        const int frames = static_cast<int>(dims[1]);
        constexpr int tracks[] = {0, 1, 2, 4, 3, 5, 6};
        std::array<int, 600> mask{};
        for (int i = 0; i < frames; ++i, scores += 7) {
            int best = 0;
            for (int k = 0; k < 7; ++k) {
                if (!std::isfinite(scores[k])) return false;
                if (scores[k] > scores[best]) best = k;
            }
            mask[i] = tracks[best];
        }
        // 与原引擎相同的 0.3 秒开、关门槛。Diarize.runNative 统一裁边、排序。
        auto seconds = [](int frame) { return (frame * 270 + 495.5f) / kRate; };
        for (int id = 0; id < 3; ++id) {
            int start = -1, end = -1;
            auto append = [&]() {
                if (start >= 0 && (end - start) * 270 > 4800) {
                    out.insert(out.end(), {seconds(start), seconds(end), static_cast<float>(id)});
                }
            };
            for (int i = 0; i < frames; ++i) {
                if ((mask[i] & (1 << id)) == 0) continue;
                if (start == -1 || (i - end) * 270 >= 4800) {
                    append();
                    start = i;
                }
                end = std::min(i + 1, frames - 1);
            }
            append();
        }
        return true;
    }
};
