// 在主机验证同一份流式处理代码。只使用合成样本，临时文件留在调用方指定的构建目录。
#include "import_pcm.h"
#include <cassert>
#include <cstdio>

using namespace taoimport;
constexpr double PI = 3.14159265358979323846;

static std::vector<int16_t> Read(Chunks &chunks, const std::string &dir)
{
    std::vector<int16_t> all;
    for (int i = 0; i < chunks.count; ++i) {
        auto path = dir + "/" + std::to_string(i) + ".wav";
        int fd = open(path.c_str(), O_RDONLY);
        assert(fd >= 0);
        struct stat st{};
        assert(fstat(fd, &st) == 0);
        Wave wave;
        assert(wave.open(fd, st.st_size));
        assert(wave.fmt.channels == 1 && wave.fmt.rate == kRate && wave.fmt.kind == 1);
        assert(wave.length <= kMax * 2 && wave.length > 0 && wave.offset == 44);
        auto before = all.size();
        all.resize(before + wave.length / 2);
        assert(ReadAt(fd, wave.offset, all.data() + before, wave.length));
        assert(!wave.open(fd, st.st_size - 1)); // 模拟复制中断
        close(fd);
        assert(unlink(path.c_str()) == 0);
    }
    assert(int64_t(all.size()) == chunks.samples);
    return all;
}

static void Tone(const std::string &dir, int rate, int seconds, int frequency, int block, bool reject)
{
    Chunks writer(dir);
    Normalizer track(writer);
    Format stereo{rate, 2, 1};
    std::vector<int16_t> signal(block * 2);
    const int length = rate * seconds + 7;
    for (int first = 0; first < length; first += block) {
        int n = std::min(length - first, block);
        for (int i = 0; i < n; ++i) {
            signal[2 * i] = int16_t(24000 * sin(2 * PI * (first + i) * frequency / rate));
            signal[2 * i + 1] = 0;
        }
        assert(track.feed(reinterpret_cast<uint8_t *>(signal.data()), n * 4, stereo));
    }
    assert(track.finish());
    auto result = Read(writer, dir);
    assert(int64_t(result.size()) == (int64_t(length) * kRate + rate - 1) / rate);
    if (seconds > 25) assert(writer.count > 1);
    double sum = 0;
    for (size_t i = 100; i + 100 < result.size(); ++i) {
        double expected = reject ? 0 : 12000 * sin(2 * PI * frequency * i / kRate);
        double error = result[i] - expected;
        sum += error * error;
    }
    double rms = sqrt(sum / result.size());
    assert(rms < 15.0);
    printf("  %d Hz -> 16 kHz, %d s, %d clips, %zu samples, RMS error %.2f\n",
        rate, seconds, writer.count, result.size(), rms);
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    const std::string dir = argv[1];
    Tone(dir, 44100, 69, 1200, 773, false);
    Tone(dir, 48000, 26, 400, 1024, false);
    Tone(dir, 8000, 25, 900, 73, false);
    Tone(dir, 16000, 1, 2200, 1, false);
    Tone(dir, 48000, 2, 11000, 813, true);
    Tone(dir, 96000, 2, 500, 883, false);
    Chunks exact(dir);
    Normalizer direct(exact);
    std::vector<int16_t> src(54 * kRate, -8192);
    std::fill(src.begin() + 19 * kRate, src.begin() + 20 * kRate, 0);
    assert(direct.feed(reinterpret_cast<uint8_t *>(src.data()), src.size() * 2, {kRate, 1, 1}));
    assert(direct.finish());
    struct stat st{};
    assert(stat((dir + "/0.wav").c_str(), &st) == 0);
    assert(st.st_size > 19 * 32000 && st.st_size < 20 * 32000 + 44);
    assert(Read(exact, dir) == src); // 切点前后逐样本一致
    Chunks planar(dir);
    Normalizer floats(planar);
    float stereo[] = {0.5f, -1.0f, 0.f, -1.f, 0.f, 1.0f};
    assert(floats.feed(reinterpret_cast<uint8_t *>(stereo), sizeof(stereo), {kRate, 2, 9}));
    assert(floats.finish());
    assert(Read(planar, dir) == std::vector<int16_t>({-8192, -16384, 16384}));
    uint8_t bytes[] = {0, 0, 128};
    Format wide{kRate, 1, 2};
    assert(wide.sample(bytes) == -1.0f);
    assert(!floats.feed(bytes, 2, wide));
    assert(!floats.feed(bytes, 3, {kRate, 0, 2}));
    assert(!floats.feed(bytes, 3, {0, 1, 2}));
    puts("PASS  sample counts, downmix, alias rejection, clip boundaries, truncation and input checks");
}
