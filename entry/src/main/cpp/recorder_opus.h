#pragma once

#include <opus.h>
#include <cstddef>
#include <memory>

// One decoder per live session. Both supported transports carry exactly 20 ms per packet.
namespace taorecorder {
class PacketDecoder {
public:
    static constexpr int RATE = 16000;
    static constexpr int SAMPLES = RATE / 50;

    PacketDecoder() : decoder(opus_decoder_create(RATE, 1, nullptr), opus_decoder_destroy) {}
    bool ready() const { return decoder != nullptr; }
    void close() { decoder.reset(); }

    bool decode(const unsigned char *data, size_t bytes, float *pcm) {
        if (!decoder || !data || !pcm || (bytes != 40 && bytes != 160)) return false;
        const int length = static_cast<int>(bytes);
        if (opus_packet_get_nb_samples(data, length, RATE) != SAMPLES) return false;
        return opus_decode_float(decoder.get(), data, length, pcm, SAMPLES, 0) == SAMPLES;
    }

private:
    std::unique_ptr<OpusDecoder, decltype(&opus_decoder_destroy)> decoder;
};
} // namespace taorecorder
