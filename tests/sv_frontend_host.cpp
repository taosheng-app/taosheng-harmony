// clang++ -std=c++17 -O3 -Ientry/src/main/cpp tests/sv_frontend_host.cpp -o /tmp/sv-test && /tmp/sv-test
#include "sv_frontend.h"
#include <cassert>
#include <limits>

int main()
{
    using namespace svfe;
    assert(ValidView(32, 4, 7, 7) && ValidView(32, 0, 8, 8));
    assert(!ValidView(32, 4, 8, 8) && !ValidView(32, 2, 3, 3));
    assert(!ValidView(32, 36, 1, 1) && !ValidView(32, 0, 0, 0));
    assert(!ValidView(SIZE_MAX, 0, SIZE_MAX, SIZE_MAX) && !ValidView(32, SIZE_MAX - 3, 1, 1));

    assert(ValidView(32, 4, 3, 12) && ValidView(32, 4, 3, 3));
    assert(!ValidView(32, 4, 3, 7) && !ValidView(32, 4, 8, 32));

    // A shifted impulse checks permutation, phase, sign and re-use of the plan.
    for (int shift : {0, 17, 511}) {
        double signal[kFftSize]{}, re[kFftSize], im[kFftSize];
        signal[shift] = 1;
        Fft512(signal, re, im);
        for (int k = 0; k < kFftSize; k++) {
            const double angle = -2 * std::acos(-1.0) * shift * k / kFftSize;
            assert(std::abs(re[k] - std::cos(angle)) < 1e-11);
            assert(std::abs(im[k] - std::sin(angle)) < 1e-11);
        }
    }

    std::vector<float> scores(kVocab, -2);
    scores[7] = -0.0f;
    scores[kVocab - 1] = 0.0f;
    assert(BestToken(scores.data(), kVocab) == 7);
    assert(BestToken(scores.data(), 1) == 0);
    for (int i : {0, 7, kVocab - 1}) {
        for (float bad : {NAN, INFINITY, -INFINITY}) {
            scores[i] = bad;
            assert(BestToken(scores.data(), kVocab) == -1);
        }
        scores[i] = -2;
    }
    float rows[][3] = {{0, 1, 0}, {0, 1, 0}, {1, 0, 0}, {0, 1, 0}, {0, 0, 1}};
    std::vector<int> tokens;
    auto read = [&](int i) { return rows[i]; };
    assert(CtcGreedy(5, 3, read, tokens));
    assert((tokens == std::vector<int>{1, 1, 2}));
    rows[4][1] = NAN;
    assert(!CtcGreedy(5, 3, read, tokens));
    assert(tokens.empty());
}
