#include "volume_zip.h"
#ifdef TAO_HOST
#include <node_api.h>
#else
#include <napi/native_api.h>
#endif
#include <cmath>
#include <memory>

namespace {
struct Job {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    std::string source, target;
    std::vector<std::string> files;
    uint64_t limit = 0, bytes = 0;
    bool write = false, ok = false;
};

bool String(napi_env env, napi_value value, std::string &out)
{
    size_t size = 0, copied = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &size) != napi_ok || !size || size > 4096) return false;
    out.resize(size);
    return napi_get_value_string_utf8(env, value, out.data(), size + 1, &copied) == napi_ok &&
           copied == size && out.find('\0') == std::string::npos;
}

bool Parse(napi_env env, napi_callback_info info, Job &job)
{
    size_t n = 3;
    napi_value args[3];
    if (napi_get_cb_info(env, info, &n, args, nullptr, nullptr) != napi_ok || n != 3 ||
        !String(env, args[0], job.source) || !String(env, args[job.write ? 2 : 1], job.target)) return false;
    if (job.write) {
        uint32_t length = 0;
        bool array = false;
        if (napi_is_array(env, args[1], &array) != napi_ok || !array ||
            napi_get_array_length(env, args[1], &length) != napi_ok || !length || length > taobackup::MAX_FILES) return false;
        job.files.resize(length);
        for (uint32_t i = 0; i < length; ++i) {
            napi_value name;
            if (napi_get_element(env, args[1], i, &name) != napi_ok || !String(env, name, job.files[i])) return false;
        }
    } else {
        double cap = 0;
        if (napi_get_value_double(env, args[2], &cap) != napi_ok || !std::isfinite(cap) ||
            cap < 0 || cap > taobackup::MAX_BYTES || std::floor(cap) != cap) return false;
        job.limit = static_cast<uint64_t>(cap);
    }
    return true;
}

void Execute(napi_env, void *data)
{
    auto &job = *static_cast<Job *>(data);
    try {
        job.bytes = job.write ? taobackup::WriteZip(job.source, job.files, job.target)
                              : taobackup::ReadZip(job.source, job.target, job.limit);
        job.ok = true;
    } catch (...) {
        job.ok = false;
    }
}

void Complete(napi_env env, napi_status status, void *data)
{
    std::unique_ptr<Job> job(static_cast<Job *>(data));
    napi_value result = nullptr;
    if (status == napi_ok && job->ok && napi_create_double(env, job->bytes, &result) == napi_ok) {
        napi_resolve_deferred(env, job->deferred, result);
    } else {
        napi_value error = nullptr;
        napi_create_string_utf8(env, "Backup ZIP operation failed", NAPI_AUTO_LENGTH, &result);
        napi_create_error(env, nullptr, result, &error);
        napi_reject_deferred(env, job->deferred, error);
    }
    napi_delete_async_work(env, job->work);
}

template<bool Write>
napi_value Queue(napi_env env, napi_callback_info info)
{
    auto job = std::make_unique<Job>();
    job->write = Write;
    if (!Parse(env, info, *job)) {
        napi_throw_type_error(env, nullptr, "Invalid ZIP arguments");
        return nullptr;
    }
    napi_value task = nullptr, promise = nullptr;
    if (napi_create_string_utf8(env, "TaoBackup", NAPI_AUTO_LENGTH, &task) != napi_ok ||
        napi_create_promise(env, &job->deferred, &promise) != napi_ok ||
        napi_create_async_work(env, nullptr, task, Execute, Complete, job.get(), &job->work) != napi_ok ||
        napi_queue_async_work(env, job->work) != napi_ok) {
        if (job->work) napi_delete_async_work(env, job->work);
        napi_throw_error(env, nullptr, "Cannot schedule ZIP operation");
        return nullptr;
    }
    job.release();
    return promise;
}

napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        {"writeZip", nullptr, Queue<true>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"readZip", nullptr, Queue<false>, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, 2, desc);
    return exports;
}
}  // namespace

#ifdef TAO_HOST
NAPI_MODULE(taobackup, Init)
#else
static napi_module module = {1, 0, nullptr, Init, "taobackup", nullptr, {0}};
extern "C" __attribute__((constructor)) void RegisterBackupModule()
{
    napi_module_register(&module);
}
#endif
