#include <napi/native_api.h>
#ifdef TAO_TINY
#include "tiny_engine.hpp"
#endif

namespace {
napi_value Undefined(napi_env env) {
    napi_value value = nullptr;
    napi_get_undefined(env, &value);
    return value;
}

#ifdef TAO_TINY
struct Session {
    std::unique_ptr<Engine> engine;
    std::vector<int16_t> pcm;
};

void Finalize(napi_env, void* ptr, void*) {
    delete static_cast<Session*>(ptr);
}

// ArkTS 的 subarray 共享底层缓冲区。用视图的元素数和字节偏移共同校验。
template<class T>
T* View(napi_env env, napi_value value, napi_typedarray_type type, uint32_t& count) {
    napi_value length, buffer;
    napi_typedarray_type actual;
    size_t offset, size, ignored;
    void* data = nullptr;
    void* base = nullptr;
    if (napi_get_typedarray_info(env, value, &actual, &ignored, &data, &buffer, &offset) != napi_ok ||
        actual != type || !data || napi_get_named_property(env, value, "length", &length) != napi_ok ||
        napi_get_value_uint32(env, length, &count) != napi_ok ||
        napi_get_arraybuffer_info(env, buffer, &base, &size) != napi_ok || !base ||
        offset > size || offset % alignof(T) || count > (size - offset) / sizeof(T)) return nullptr;
    return reinterpret_cast<T*>(static_cast<uint8_t*>(base) + offset);
}

Session* Unwrap(napi_env env, napi_value value) {
    void* ptr = nullptr;
    if (napi_unwrap(env, value, &ptr) != napi_ok) return nullptr;
    return static_cast<Session*>(ptr);
}
#endif

napi_value Bundled(napi_env env, napi_callback_info) {
    napi_value value;
#ifdef TAO_TINY
    napi_get_boolean(env, true, &value);
#else
    napi_get_boolean(env, false, &value);
#endif
    return value;
}

napi_value Open(napi_env env, napi_callback_info info) {
#ifdef TAO_TINY
    size_t argc = 1;
    napi_value arg, obj;
    uint32_t count;
    if (napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr) != napi_ok || argc != 1) return Undefined(env);
    const auto* data = View<uint8_t>(env, arg, napi_uint8_array, count);
    if (!data || count != kModelBytes) return Undefined(env);
    try {
        initializeOrt();
        auto session = std::make_unique<Session>();
        session->engine = std::make_unique<Engine>(data);
        if (napi_create_object(env, &obj) != napi_ok ||
            napi_wrap(env, obj, session.get(), Finalize, nullptr, nullptr) != napi_ok) return Undefined(env);
        session.release();
        return obj;
    } catch (...) {}
#endif
    return Undefined(env);
}

napi_value Infer(napi_env env, napi_callback_info info) {
#ifdef TAO_TINY
    size_t argc = 3;
    napi_value args[3], buf, out;
    bool whole;
    uint32_t n;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 3 ||
        napi_get_value_bool(env, args[2], &whole) != napi_ok) return Undefined(env);
    auto* session = Unwrap(env, args[0]);
    auto* samples = View<float>(env, args[1], napi_float32_array, n);
    if (!session || !session->engine || !samples || !n || n > TS_MAX_BLOCK) return Undefined(env);
    try {
        auto& pcm = session->pcm;
        pcm.resize(n);
        for (uint32_t i = 0; i < n; ++i) {
            if (!std::isfinite(samples[i])) return Undefined(env);
            pcm[i] = static_cast<int16_t>(std::lrintf(std::clamp(samples[i] * 32768.f, -32768.f, 32767.f)));
        }
        float report[kHeader + TS_MAX_ROWS * TS_ROW];
        const int count = session->engine->run(pcm.data(), n, whole, report);
        void* dst = nullptr;
        if (napi_create_arraybuffer(env, count * sizeof(float), &dst, &buf) != napi_ok || !dst) return Undefined(env);
        std::memcpy(dst, report, count * sizeof(float));
        if (napi_create_typedarray(env, napi_float32_array, count, buf, 0, &out) == napi_ok) return out;
    } catch (...) {}
#endif
    return Undefined(env);
}

napi_value Close(napi_env env, napi_callback_info info) {
#ifdef TAO_TINY
    size_t argc = 1;
    napi_value arg;
    if (napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr) == napi_ok && argc == 1) {
        void* ptr = nullptr;
        if (napi_remove_wrap(env, arg, &ptr) == napi_ok) Finalize(env, ptr, nullptr);
    }
#endif
    return Undefined(env);
}
} // namespace

extern "C" void RegisterTaoTiny(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"tinyBundled", nullptr, Bundled, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"tinyOpen", nullptr, Open, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"tinyInfer", nullptr, Infer, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"tinyClose", nullptr, Close, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
}
