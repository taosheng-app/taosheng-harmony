// Validate the same byte ranges that the worker obtains from the signed HAP.
#include "kirin_q8.h"
#include <fcntl.h>
#include <iostream>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#endif

static bool Digest(uint8_t *p, size_t n, uint8_t *out)
{
#ifdef __APPLE__
    return CC_SHA256(p, static_cast<CC_LONG>(n), out) != nullptr;
#else
    return SHA256(p, n, out) != nullptr;
#endif
}

int main(int argc, char **argv)
{
    using namespace kirin::q8;
    if (argc != 4) return 2;
    Base base{open(argv[1], O_RDONLY), std::stoll(argv[2]), open(argv[1], O_RDONLY), std::stoll(argv[3])};
    if (base.fd < 0 || base.packFd < 0) return 2;
    for (int group = 0; group < 2; ++group) {
        if (group == 1) {
            // Match the short worker after ArkTS has released the borrowed handles.
            Base copy{dup(base.fd), base.offset, dup(base.packFd), base.packOffset};
            close(base.fd);
            close(base.packFd);
            base = copy;
        }
        for (size_t i = 0; i < 7; ++i) {
            std::unique_ptr<uint8_t[]> decoded;
            if (!Load("", group == 1, i, base, decoded, Digest)) return 1;
            std::cout << (group == 1 ? "128" : "404") << "/" << i << " OK\n";
        }
    }
    std::unique_ptr<uint8_t[]> decoded;
    ++base.packOffset;
    if (Load("", false, 0, base, decoded, Digest)) return 1;
    close(base.fd);
    close(base.packFd);
}
