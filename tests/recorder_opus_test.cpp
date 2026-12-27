#include "recorder_opus.h"
#include <cassert>
#include <cmath>
#include <iostream>
#include <vector>

using taorecorder::PacketDecoder;
constexpr int N = PacketDecoder::SAMPLES;

static void run(int bytes) {
    int error = 0;
    auto encoder = opus_encoder_create(PacketDecoder::RATE, 1, OPUS_APPLICATION_VOIP, &error);
    assert(encoder && error == OPUS_OK);
    assert(opus_encoder_ctl(encoder, OPUS_SET_VBR(0)) == OPUS_OK);
    assert(opus_encoder_ctl(encoder, OPUS_SET_BITRATE(8 * bytes * 50)) == OPUS_OK);
    PacketDecoder decoder;
    assert(decoder.ready());
    float input[N]{}, output[N]{};
    std::vector<unsigned char> packet(bytes);
    double steady = 0;
    for (int frame = 0; frame < 160; ++frame) {
        for (int i = 0; i < N; ++i) {
            const double t = double(frame * N + i) / PacketDecoder::RATE;
            input[i] = frame < 40 ? 0.0f : 0.34f * std::sin(2.0 * 3.14159265 * 320.0 * t);
        }
        assert(opus_encode_float(encoder, input, N, packet.data(), bytes) == bytes);
        assert(decoder.decode(packet.data(), bytes, output));
        for (const float v : output) {
            assert(std::isfinite(v));
            if (frame > 60) steady += v * v;
            if (frame < 40) assert(std::abs(v) < 0.002);
        }
    }
    assert(steady / (99 * N) > 0.012);
    assert(!decoder.decode(nullptr, bytes, output));
    assert(!decoder.decode(packet.data(), bytes - 1, output));
    assert(!decoder.decode(packet.data(), bytes, nullptr));
    packet[0] = 0; // one 10 ms SILK frame
    assert(!decoder.decode(packet.data(), bytes, output));
    decoder.close();
    decoder.close();
    assert(!decoder.ready() && !decoder.decode(packet.data(), bytes, output));
    opus_encoder_destroy(encoder);
    std::cout << bytes << " bytes, 160 frames, 51200 samples, invalid packet and close OK\n";
}

int main() {
    run(40);
    run(160);
}
