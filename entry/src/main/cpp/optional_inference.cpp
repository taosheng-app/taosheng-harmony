// CANN and MindSpore are device capabilities. A missing backend must not
// prevent loading recording, VAD, Opus, speaker or CPU inference bindings.
#include <dlfcn.h>
#include <initializer_list>
#include <napi/native_api.h>

namespace {
using Register = void (*)(napi_env, napi_value);

Register Load(const char *library, const char *symbol)
{
    // The registered N-API callbacks must stay valid for the life of the VM.
    void *handle = dlopen(library, RTLD_NOW | RTLD_LOCAL);
    if (!handle) return nullptr;
    auto reg = reinterpret_cast<Register>(dlsym(handle, symbol));
    if (!reg) dlclose(handle);
    return reg;
}

napi_value Unavailable(napi_env env, napi_callback_info)
{
    napi_value message = nullptr;
    napi_create_string_utf8(env, "ERR\tbackend_unavailable", NAPI_AUTO_LENGTH, &message);
    return message;
}

napi_value UnavailableAsync(napi_env env, napi_callback_info info)
{
    napi_deferred deferred = nullptr;
    napi_value promise = nullptr;
    if (napi_create_promise(env, &deferred, &promise) != napi_ok) return nullptr;
    napi_resolve_deferred(env, deferred, Unavailable(env, info));
    return promise;
}

napi_value Release(napi_env env, napi_callback_info)
{
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

void Bind(napi_env env, napi_value exports, const char *name, napi_callback fn)
{
    napi_property_descriptor desc = {name, nullptr, fn, nullptr, nullptr, nullptr, napi_default, nullptr};
    napi_define_properties(env, exports, 1, &desc);
}
} // namespace

void RegisterTaoAccelerators(napi_env env, napi_value exports)
{
    static const auto cann = Load("libtaocann.so", "RegisterTaoCann");
    static const auto mindspore = Load("libtaomslite.so", "RegisterTaoMslite");
    if (cann) {
        cann(env, exports);
    } else {
        for (auto name : {"cannProbe", "cannChain", "cannScale", "cannRealAlign", "cannDyn1"}) {
            Bind(env, exports, name, UnavailableAsync);
        }
        Bind(env, exports, "npuInit", Unavailable);
        Bind(env, exports, "npuResumeShort", Unavailable);
        Bind(env, exports, "npuTrimShort", [](napi_env env, napi_callback_info) {
            napi_value result = nullptr;
            napi_get_boolean(env, false, &result);
            return result;
        });
        Bind(env, exports, "npuDevice", Unavailable);
        Bind(env, exports, "npuStatus", Unavailable);
        Bind(env, exports, "npuTranscribe", Unavailable);
        Bind(env, exports, "npuRelease", Release);
    }
    if (mindspore) {
        mindspore(env, exports);
    } else {
        Bind(env, exports, "msliteProbe", Unavailable);
        Bind(env, exports, "msliteChain", UnavailableAsync);
    }
}
