#include "recorder_opus.h"
#include <napi/native_api.h>

namespace {
using taorecorder::PacketDecoder;

void finalize(napi_env, void *data, void *) {
    delete static_cast<PacketDecoder *>(data);
}

// A closure keeps the decoder private. No native pointer crosses the ArkTS boundary.
napi_value decode(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value packet = nullptr;
    void *opaque = nullptr;
    if (napi_get_cb_info(env, info, &argc, &packet, nullptr, &opaque) != napi_ok || !opaque) {
        napi_throw_error(env, nullptr, "card_decode");
        return nullptr;
    }
    auto *codec = static_cast<PacketDecoder *>(opaque);
    napi_value result = nullptr;
    if (argc == 0) {
        codec->close();
        napi_get_undefined(env, &result);
        return result;
    }
    napi_value buffer;
    void *pcm = nullptr;
    void *data = nullptr;
    size_t size = 0;
    if (napi_get_arraybuffer_info(env, packet, &data, &size) != napi_ok ||
        napi_create_arraybuffer(env, PacketDecoder::SAMPLES * sizeof(float), &pcm, &buffer) != napi_ok ||
        !codec->decode(static_cast<const unsigned char *>(data), size, static_cast<float *>(pcm)) ||
        napi_create_typedarray(env, napi_float32_array, PacketDecoder::SAMPLES, buffer, 0, &result) != napi_ok) {
        napi_throw_error(env, nullptr, "card_decode");
        return nullptr;
    }
    return result;
}

napi_value create(napi_env env, napi_callback_info) {
    napi_value function;
    auto codec = std::make_unique<PacketDecoder>();
    if (!codec->ready() ||
        napi_create_function(env, "decodeRecorder", NAPI_AUTO_LENGTH, decode, codec.get(), &function) != napi_ok ||
        napi_add_finalizer(env, function, codec.get(), finalize, nullptr, nullptr) != napi_ok) {
        napi_throw_error(env, nullptr, "card_decode");
        return nullptr;
    }
    codec.release();
    return function;
}
} // namespace

extern "C" void RegisterRecorderOpus(napi_env env, napi_value exports) {
    napi_property_descriptor item = {"newRecorderDecoder", nullptr, create, nullptr, nullptr, nullptr, napi_default, nullptr};
    napi_define_properties(env, exports, 1, &item);
}
