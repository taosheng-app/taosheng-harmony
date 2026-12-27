// 文件由 ArkTS 以只读方式打开。全部读取、解码、降混和切分均在异步工作线程执行。
#include "import_pcm.h"
#include <napi/native_api.h>
#include <multimedia/player_framework/native_avcodec_audiocodec.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_avsource.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avformat.h>
#include <chrono>
#include <memory>

namespace {
using namespace taoimport;
using AVFormat = std::unique_ptr<OH_AVFormat, decltype(&OH_AVFormat_Destroy)>;
using Clock = std::chrono::steady_clock;

enum Status : int32_t { OK, OPEN, NO_AUDIO, CODEC, FRAME, WRITE, CANCELLED, TIMEOUT, INTERNAL };

struct Job {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    int fd = -1;
    std::string directory;
    std::string created;
    Status code = INTERNAL;
    int rate = 0;
    int channels = 0;
    int64_t duration = 0;
    int count = 0;
    bool cancelled() const { return !directory.empty() && access((directory + "/cancel").c_str(), F_OK) == 0; }
    ~Job() { if (fd >= 0) close(fd); }
};

struct AudioTrack {
    OH_AVSource *source = nullptr;
    OH_AVDemuxer *demux = nullptr;
    OH_AVCodec *decoder = nullptr;
    AVFormat format{nullptr, OH_AVFormat_Destroy};
    bool started = false;
    uint32_t track = 0;

    ~AudioTrack() {
        if (decoder) {
            if (started) OH_AudioCodec_Stop(decoder);
            OH_AudioCodec_Destroy(decoder);
        }
        if (demux) OH_AVDemuxer_Destroy(demux);
        if (source) OH_AVSource_Destroy(source);
    }

    bool read(Job &job, int64_t size) {
        source = OH_AVSource_CreateWithFD(job.fd, 0, size);
        if (!source) return false;
        AVFormat meta(OH_AVSource_GetSourceFormat(source), OH_AVFormat_Destroy);
        if (!meta) return false;
        int32_t tracks = 0;
        int64_t micros = 0;
        const char *date = nullptr;
        if (OH_AVFormat_GetStringValue(meta.get(), OH_MD_KEY_CREATION_TIME, &date) && date && strlen(date) <= 64) {
            job.created = date;
        }
        OH_AVFormat_GetLongValue(meta.get(), OH_MD_KEY_DURATION, &micros);
        if (!OH_AVFormat_GetIntValue(meta.get(), OH_MD_KEY_TRACK_COUNT, &tracks) || tracks < 1) return false;
        for (int32_t index = 0; index < std::min(tracks, 256); ++index) {
            format.reset(OH_AVSource_GetTrackFormat(source, index));
            int32_t type = -1;
            if (!format || !OH_AVFormat_GetIntValue(format.get(), OH_MD_KEY_TRACK_TYPE, &type) ||
                type != MEDIA_TYPE_AUD) continue;
            track = index;
            OH_AVFormat_GetIntValue(format.get(), OH_MD_KEY_AUD_SAMPLE_RATE, &job.rate);
            OH_AVFormat_GetIntValue(format.get(), OH_MD_KEY_AUD_CHANNEL_COUNT, &job.channels);
            if (micros <= 0) OH_AVFormat_GetLongValue(format.get(), OH_MD_KEY_DURATION, &micros);
            job.duration = std::max<int64_t>(0, micros / 1000);
            return true;
        }
        return false;
    }

    bool start() {
        demux = OH_AVDemuxer_CreateWithSource(source);
        if (!demux || OH_AVDemuxer_SelectTrackByID(demux, track) != AV_ERR_OK) return false;
        const char *mime = nullptr;
        if (!OH_AVFormat_GetStringValue(format.get(), OH_MD_KEY_CODEC_MIME, &mime) || !mime) return false;
        decoder = OH_AudioCodec_CreateByMime(mime, false);
        if (!decoder) return false;
        OH_AVFormat_SetIntValue(format.get(), OH_MD_KEY_AUDIO_SAMPLE_FORMAT, SAMPLE_S16LE);
        OH_AVFormat_SetIntValue(format.get(), OH_MD_KEY_ENABLE_SYNC_MODE, 1);
        if (OH_AudioCodec_Configure(decoder, format.get()) != AV_ERR_OK ||
            OH_AudioCodec_Prepare(decoder) != AV_ERR_OK || OH_AudioCodec_Start(decoder) != AV_ERR_OK) return false;
        started = true;
        return true;
    }

    bool outputFormat(Format &fmt) const {
        AVFormat info(OH_AudioCodec_GetOutputDescription(decoder), OH_AVFormat_Destroy);
        if (!info) return false;
        OH_AVFormat_GetIntValue(info.get(), OH_MD_KEY_AUD_SAMPLE_RATE, &fmt.rate);
        OH_AVFormat_GetIntValue(info.get(), OH_MD_KEY_AUD_CHANNEL_COUNT, &fmt.channels);
        OH_AVFormat_GetIntValue(info.get(), OH_MD_KEY_AUDIO_SAMPLE_FORMAT, &fmt.kind);
        return fmt.valid();
    }

    Status decode(Job &job, Normalizer &trackOut) {
        if (!start()) return CODEC;
        bool sentEnd = false, haveFormat = false;
        auto progress = Clock::now();
        Format fmt{job.rate, job.channels, SAMPLE_S16LE};
        for (;;) {
            if (job.cancelled()) return CANCELLED;
            if (Clock::now() - progress > std::chrono::seconds(15)) return TIMEOUT;
            bool pushed = false;
            if (!sentEnd) {
                uint32_t input = 0;
                OH_AVErrCode rc = OH_AudioCodec_QueryInputBuffer(decoder, &input, 1000);
                if (rc == AV_ERR_OK) {
                    OH_AVBuffer *buffer = OH_AudioCodec_GetInputBuffer(decoder, input);
                    OH_AVCodecBufferAttr attr{};
                    if (!buffer || OH_AVDemuxer_ReadSampleBuffer(demux, track, buffer) != AV_ERR_OK ||
                        OH_AVBuffer_GetBufferAttr(buffer, &attr) != AV_ERR_OK) return FRAME;
                    sentEnd = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
                    if (OH_AudioCodec_PushInputBuffer(decoder, input) != AV_ERR_OK) return CODEC;
                    pushed = true;
                } else if (rc != AV_ERR_TRY_AGAIN_LATER) return CODEC;
            }
            uint32_t output = 0;
            OH_AVErrCode rc = OH_AudioCodec_QueryOutputBuffer(decoder, &output, pushed ? 0 : 5000);
            if (rc == AV_ERR_TRY_AGAIN_LATER) continue;
            if (rc == AV_ERR_STREAM_CHANGED) {
                haveFormat = outputFormat(fmt);
                if (!haveFormat) return CODEC;
                continue;
            }
            if (rc != AV_ERR_OK) return CODEC;
            OH_AVBuffer *buffer = OH_AudioCodec_GetOutputBuffer(decoder, output);
            OH_AVCodecBufferAttr attr{};
            Status status = OK;
            if (!buffer || OH_AVBuffer_GetBufferAttr(buffer, &attr) != AV_ERR_OK || attr.size < 0 ||
                attr.offset < 0 || int64_t(attr.size) + attr.offset > OH_AVBuffer_GetCapacity(buffer)) {
                status = FRAME;
            } else if (attr.size > 0) {
                if (!haveFormat) haveFormat = outputFormat(fmt);
                const uint8_t *data = OH_AVBuffer_GetAddr(buffer);
                if (!data || !haveFormat || attr.size % (fmt.channels * fmt.bytes()) != 0) status = FRAME;
                else if (!trackOut.feed(data + attr.offset, attr.size, fmt)) status = WRITE;
                progress = Clock::now();
            }
            if (OH_AudioCodec_FreeOutputBuffer(decoder, output) != AV_ERR_OK) return CODEC;
            if (status != OK) return status;
            if (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) return OK;
        }
    }
};

Status run(Job &job)
{
    struct stat stat{};
    if (job.fd < 0 || fstat(job.fd, &stat) != 0 || stat.st_size <= 0 || !S_ISREG(stat.st_mode)) return OPEN;
    Wave wav;
    Chunks chunks(job.directory);
    Normalizer normalizer(chunks);
    if (wav.open(job.fd, stat.st_size)) {
        job.rate = wav.fmt.rate;
        job.channels = wav.fmt.channels;
        const int frameBytes = wav.fmt.channels * wav.fmt.bytes();
        job.duration = int64_t(1000.0 * (wav.length / frameBytes) / job.rate);
        if (job.directory.empty()) return OK;
        std::vector<uint8_t> buffer(8192 * frameBytes);
        for (int64_t offset = 0; offset < wav.length; ) {
            if (job.cancelled()) return CANCELLED;
            const size_t n = std::min<int64_t>(wav.length - offset, buffer.size());
            if (!ReadAt(job.fd, wav.offset + offset, buffer.data(), n)) return FRAME;
            if (!normalizer.feed(buffer.data(), n, wav.fmt)) return WRITE;
            offset += n;
        }
    } else {
        AudioTrack audio;
        if (!audio.read(job, stat.st_size)) return NO_AUDIO;
        if (job.directory.empty()) return OK;
        Status status = audio.decode(job, normalizer);
        if (status != OK) return status;
    }
    if (job.cancelled()) return CANCELLED;
    if (!normalizer.finish()) return chunks.count == 0 ? FRAME : WRITE;
    job.count = chunks.count;
    job.duration = (chunks.samples * 1000 + kRate / 2) / kRate;
    return OK;
}

void execute(napi_env, void *opaque)
{
    auto *job = static_cast<Job *>(opaque);
    try {
        job->code = run(*job);
    } catch (...) {
        job->code = INTERNAL;
    }
}

void setNumber(napi_env env, napi_value result, const char *key, int64_t value)
{
    napi_value n;
    napi_create_int64(env, value, &n);
    napi_set_named_property(env, result, key, n);
}

void complete(napi_env env, napi_status status, void *opaque)
{
    std::unique_ptr<Job> job(static_cast<Job *>(opaque));
    napi_value result, created;
    napi_create_object(env, &result);
    setNumber(env, result, "code", status == napi_ok ? job->code : INTERNAL);
    setNumber(env, result, "count", job->count);
    setNumber(env, result, "durationMs", job->duration);
    setNumber(env, result, "rate", job->rate);
    setNumber(env, result, "channels", job->channels);
    napi_create_string_utf8(env, job->created.c_str(), job->created.size(), &created);
    napi_set_named_property(env, result, "created", created);
    napi_resolve_deferred(env, job->deferred, result);
    napi_delete_async_work(env, job->work);
}

napi_value convert(napi_env env, napi_callback_info info)
{
    size_t argc = 2;
    napi_value args[2]{};
    int32_t fd = -1;
    size_t len = 0;
    char folder[4096]{};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 2 ||
        napi_get_value_int32(env, args[0], &fd) != napi_ok || fd < 0 ||
        napi_get_value_string_utf8(env, args[1], folder, sizeof(folder), &len) != napi_ok ||
        len >= sizeof(folder) - 1 || len != strlen(folder)) {
        napi_throw_type_error(env, nullptr, "import_arguments");
        return nullptr;
    }
    auto job = std::make_unique<Job>();
    job->directory = std::string(folder, len);
    job->fd = dup(fd);
    napi_value promise, label;
    if (job->fd < 0 || napi_create_string_utf8(env, "ImportRecording", NAPI_AUTO_LENGTH, &label) != napi_ok ||
        napi_create_promise(env, &job->deferred, &promise) != napi_ok ||
        napi_create_async_work(env, nullptr, label, execute, complete, job.get(), &job->work) != napi_ok ||
        napi_queue_async_work(env, job->work) != napi_ok) {
        if (job->work) napi_delete_async_work(env, job->work);
        napi_throw_error(env, nullptr, "import_unavailable");
        return nullptr;
    }
    job.release();
    return promise;
}
} // namespace

extern "C" void RegisterTaoImport(napi_env env, napi_value exports)
{
    napi_property_descriptor item = {"readRecording", nullptr, convert, nullptr, nullptr, nullptr, napi_default, nullptr};
    napi_define_properties(env, exports, 1, &item);
}
