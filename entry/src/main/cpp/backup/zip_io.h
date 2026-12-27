#pragma once
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <array>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <stdexcept>
#include <string>

namespace taobackup::zipio {
using Bytes = std::array<unsigned char, 64 * 1024>;
using File = std::unique_ptr<FILE, decltype(&fclose)>;
constexpr uint32_t LOCAL = 0x04034b50, CENTRAL = 0x02014b50, END = 0x06054b50;
constexpr uint16_t UTF8 = 0x0800, DESCRIPTOR = 8;

inline void Check(bool ok)
{
    if (!ok) throw std::runtime_error("Invalid backup archive or I/O error");
}

inline File Open(int fd, const char *mode)
{
    Check(fd >= 0);
    FILE *f = fdopen(fd, mode);
    if (!f) close(fd);
    Check(f != nullptr);
    return File(f, fclose);
}

inline void Finish(File &file)
{
    Check(fclose(file.release()) == 0);
}

inline void Put(FILE *f, const void *p, size_t n)
{
    Check(fwrite(p, 1, n, f) == n);
}

inline void U16(FILE *f, uint16_t v)
{
    const unsigned char b[] = {static_cast<unsigned char>(v), static_cast<unsigned char>(v >> 8)};
    Put(f, b, 2);
}

inline void U32(FILE *f, uint32_t v)
{
    U16(f, v); U16(f, v >> 16);
}

// Always traverse inside the requested app-private directory, without following
// symlinks. Exclusive creation also rejects case/normalization collisions.
inline File Relative(const std::string &root, const std::string &name, bool writing)
{
    Check(!name.empty() && name.size() <= 1024 && name.find_first_of("\\:\0", 0, 3) == std::string::npos);
    constexpr int flags = O_CLOEXEC | O_NOFOLLOW;
    struct Directory {
        int fd;
        ~Directory() { if (fd >= 0) close(fd); }
    } dir{open(root.c_str(), O_RDONLY | O_DIRECTORY | flags)};
    Check(dir.fd >= 0);
    size_t pos = 0;
    for (unsigned level = 0; level < 8; ++level) {
        const size_t end = name.find('/', pos);
        const std::string part = name.substr(pos, end - pos);
        Check(!part.empty() && part != "." && part != ".." && part.size() <= 255);
        if (end == std::string::npos) {
            const int mode = writing ? O_CREAT | O_EXCL | O_WRONLY : O_RDONLY | O_NONBLOCK;
            auto file = Open(openat(dir.fd, part.c_str(), mode | flags, 0600), writing ? "wb" : "rb");
            struct stat info{};
            Check(fstat(fileno(file.get()), &info) == 0 && S_ISREG(info.st_mode));
            return file;
        }
        if (writing && mkdirat(dir.fd, part.c_str(), 0700) != 0) Check(errno == EEXIST);
        const int child = openat(dir.fd, part.c_str(), O_RDONLY | O_DIRECTORY | flags);
        Check(child >= 0);
        close(dir.fd);
        dir.fd = child;
        pos = end + 1;
    }
    throw std::runtime_error("Backup path too deep");
}
}  // namespace taobackup::zipio
