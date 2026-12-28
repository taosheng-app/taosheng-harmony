// Optional integration test against the original, locally supplied OM files.
// No model output is written. See docs/HARMONY_NOTES.md.
#include "kirin_ctc.h"
#include <cassert>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#endif

bool Digest(uint8_t *p, size_t n, uint8_t *out)
{
#ifdef __APPLE__
    return CC_SHA256(p, static_cast<CC_LONG>(n), out) != nullptr;
#else
    return SHA256(p, n, out) != nullptr;
#endif
}

int main(int argc, char **argv)
{
    using namespace kirin::ctc;
    if (argc != 2) return 2;
    const std::string root = argv[1];
    for (bool shortModel : {false, true}) {
        const auto path = root + (shortModel ? "/npu_om128/" : "/npu_om/") + "sv_chunk6.om";
        std::unique_ptr<uint8_t[]> model;
        assert(Load(path, model, Digest));
        uint8_t hash[32];
        assert(Digest(model.get(), kResultSize, hash));
        assert(std::memcmp(hash, shortModel ? kResult128 : kResult404, 32) == 0);
        model.reset();

        // Corrupt a byte in memory before hashing each side of the conversion.
        for (size_t corruptAt : {kSourceSize, kResultSize}) {
            bool touched = false;
            const bool accepted = Load(path, model, [&](uint8_t *p, size_t n, uint8_t *out) {
                if (n == corruptAt) {
                    p[n - 1] ^= 1;
                    touched = true;
                }
                return Digest(p, n, out);
            });
            assert(touched && !accepted && !model);
        }
    }
}
