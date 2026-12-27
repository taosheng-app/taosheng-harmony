// Android DayVolumes uses ZipInputStream, which rejects directory records and
// stored files with data descriptors. Write regular files only, with known
// lengths in the local header. Android's ZipOutputStream uses descriptors.
#include "volume_zip.h"
#include <zlib.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <algorithm>
#include <array>
#include <cstdio>
#include <cstdlib>
#include <cerrno>
#include <memory>
#include <set>
#include <stdexcept>
#include <utility>

namespace taobackup {
namespace {
using Bytes = std::array<unsigned char, 64 * 1024>;
using File = std::unique_ptr<FILE, decltype(&fclose)>;
constexpr uint32_t LOCAL = 0x04034b50, CENTRAL = 0x02014b50, END = 0x06054b50;
constexpr uint16_t UTF8 = 0x0800, DESCRIPTOR = 8;

void Check(bool ok)
{
    if (!ok) throw std::runtime_error("Invalid backup archive or I/O error");
}

File Open(int fd, const char *mode)
{
    Check(fd >= 0);
    FILE *f = fdopen(fd, mode);
    if (!f) close(fd);
    Check(f != nullptr);
    return File(f, fclose);
}

void Finish(File &file)
{
    Check(fclose(file.release()) == 0);
}

uint32_t Position(FILE *f)
{
    const off_t n = ftello(f);
    Check(n >= 0 && static_cast<uint64_t>(n) < UINT32_MAX);
    return static_cast<uint32_t>(n);
}

void Seek(FILE *f, uint64_t pos)
{
    Check(pos < UINT32_MAX && fseeko(f, static_cast<off_t>(pos), SEEK_SET) == 0);
}

void Put(FILE *f, const void *p, size_t n)
{
    Check(fwrite(p, 1, n, f) == n);
}

void Get(FILE *f, void *p, size_t n)
{
    Check(fread(p, 1, n, f) == n);
}

void U16(FILE *f, uint16_t v)
{
    const unsigned char b[] = {static_cast<unsigned char>(v), static_cast<unsigned char>(v >> 8)};
    Put(f, b, 2);
}

void U32(FILE *f, uint32_t v)
{
    U16(f, v); U16(f, v >> 16);
}

uint16_t Read16(FILE *f)
{
    unsigned char b[2];
    Get(f, b, 2);
    return b[0] | (static_cast<uint16_t>(b[1]) << 8);
}

uint32_t Read32(FILE *f)
{
    const uint32_t lo = Read16(f);
    return lo | (static_cast<uint32_t>(Read16(f)) << 16);
}

std::string Name(FILE *f, uint16_t len)
{
    Check(len > 0 && len <= 1024);
    std::string name(len, '\0');
    Get(f, name.data(), len);
    return name;
}

// Always traverse inside a private staging directory, without following
// symlinks. Exclusive creation also rejects case/normalization collisions.
File Relative(const std::string &root, const std::string &name, bool writing)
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

struct Entry {
    std::string name;
    bool directory = false;
    uint16_t flags = UTF8;
    uint16_t method = Z_DEFLATED;
    uint32_t crc = 0, packed = 0, size = 0, offset = 0;
};

void Header(FILE *f, const Entry &e, bool central)
{
    U32(f, central ? CENTRAL : LOCAL);
    if (central) U16(f, 20);
    U16(f, 20); U16(f, e.flags); U16(f, e.method);
    U16(f, 0); U16(f, 33);  // DOS date 1980-01-01
    U32(f, e.crc); U32(f, e.packed); U32(f, e.size);
    U16(f, e.name.size()); U16(f, 0);
    if (central) {
        U16(f, 0); U16(f, 0); U16(f, 0); U32(f, 0); U32(f, e.offset);
    }
    Put(f, e.name.data(), e.name.size());
}

struct Codec {
    z_stream stream{};
    bool encoding;
    explicit Codec(bool encode) : encoding(encode) {
        const int status = encode ? deflateInit2(&stream, 6, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY)
                                  : inflateInit2(&stream, -MAX_WBITS);
        Check(status == Z_OK);
    }
    ~Codec() { if (encoding) deflateEnd(&stream); else inflateEnd(&stream); }
};

void Encode(FILE *src, FILE *dest, Entry &e, uint64_t remaining, const std::string *body)
{
    const uint32_t start = Position(dest);
    auto in = std::make_unique<Bytes>(), out = std::make_unique<Bytes>();
    Codec codec(true);
    auto &z = codec.stream;
    while (true) {
        const size_t n = body ? body->copy(reinterpret_cast<char *>(in->data()), in->size(), e.size)
                              : fread(in->data(), 1, in->size(), src);
        Check((body || !ferror(src)) && n <= remaining);
        remaining -= n;
        e.size += n;
        e.crc = crc32(e.crc, in->data(), n);
        if (!e.method) {
            Put(dest, in->data(), n);
            if (!n) break;
            continue;
        }
        z.next_in = in->data(); z.avail_in = n;
        int status;
        do {
            z.next_out = out->data(); z.avail_out = out->size();
            status = deflate(&z, n ? Z_NO_FLUSH : Z_FINISH);
            Check(status == Z_OK || status == Z_STREAM_END);
            Put(dest, out->data(), out->size() - z.avail_out);
        } while (z.avail_in || (!n && status != Z_STREAM_END));
        if (!n) break;
    }
    e.packed = Position(dest) - start;
}

void Decode(FILE *src, FILE *dest, const Entry &e)
{
    auto in = std::make_unique<Bytes>(), out = std::make_unique<Bytes>();
    uint32_t remaining = e.packed, size = 0, crc = 0;
    auto consume = [&](const unsigned char *p, size_t n) {
        Check(n <= e.size - size);
        if (n) Put(dest, p, n);
        size += n;
        crc = crc32(crc, p, n);
    };
    Codec codec(false);
    auto &z = codec.stream;
    while (true) {
        if (!z.avail_in && remaining) {
            z.avail_in = std::min<size_t>(remaining, in->size());
            Get(src, in->data(), z.avail_in);
            remaining -= z.avail_in;
            z.next_in = in->data();
        }
        if (!e.method) {
            consume(in->data(), z.avail_in);
            z.avail_in = 0;
            if (!remaining) break;
            continue;
        }
        z.next_out = out->data(); z.avail_out = out->size();
        const int status = inflate(&z, Z_NO_FLUSH);
        Check(status == Z_OK || status == Z_STREAM_END);
        consume(out->data(), out->size() - z.avail_out);
        if (status == Z_STREAM_END) break;
    }
    Check(!remaining && !z.avail_in && size == e.size && crc == e.crc);
}

std::vector<Entry> Directory(FILE *f, uint32_t &start, uint64_t limit, uint64_t &total)
{
    // Both producers write a single disk without a comment or ZIP64 records.
    Check(fseeko(f, -22, SEEK_END) == 0);
    const uint32_t end = Position(f);
    Check(Read32(f) == END && Read32(f) == 0);
    const uint16_t count = Read16(f);
    Check(count > 0 && count <= MAX_FILES && Read16(f) == count);
    const uint32_t length = Read32(f);
    start = Read32(f);
    Check(start < end && length == end - start && Read16(f) == 0);
    Seek(f, start);
    std::vector<Entry> entries(count);
    std::set<std::string> seen;
    for (Entry &e : entries) {
        Check(Read32(f) == CENTRAL);
        Read32(f);  // versions
        e.flags = Read16(f);
        e.method = Read16(f);
        Check((e.flags & ~(UTF8 | DESCRIPTOR | 6)) == 0 && (e.method == Z_DEFLATED || e.method == 0));
        Read32(f);  // timestamp
        e.crc = Read32(f); e.packed = Read32(f); e.size = Read32(f);
        total += e.size;
        Check(total <= limit && (e.method || e.size == e.packed));
        const uint16_t len = Read16(f), extra = Read16(f), comment = Read16(f);
        Check(Read16(f) == 0);
        Read16(f);
        const uint32_t attrs = Read32(f), type = (attrs >> 16) & S_IFMT;
        Check(!type || type == S_IFREG || type == S_IFDIR);
        e.offset = Read32(f);
        e.name = Name(f, len);
        e.directory = e.name.back() == '/';
        if (e.directory) {
            Check(e.size == 0 && !e.crc && e.name.front() != '/' && e.name.find("..") == std::string::npos &&
                  e.name.find_first_of("\\\x00", 0, 2) == std::string::npos);
        } else {
            Check(!(attrs & 16) && type != S_IFDIR);
        }
        Check(e.offset < start && seen.insert(e.name).second);
        Seek(f, uint64_t{Position(f)} + extra + comment);
    }
    Check(Position(f) == end);
    // System zlib writes explicit directories for older Harmony archives.
    // No such record is allowed in the Android interchange format.
    const bool legacy = seen.count("manifest.json") && !seen.count("rows.jsonl") &&
        !seen.count("resound-state.zip") && !seen.count("resound-state.zip.enc");
    if (!legacy) for (const auto &entry : entries) Check(!entry.directory);
    std::sort(entries.begin(), entries.end(), [](const Entry &a, const Entry &b) { return a.offset < b.offset; });
    return entries;
}

void Extract(FILE *f, const Entry &e, uint32_t boundary, const std::string &root)
{
    Check(Position(f) == e.offset && Read32(f) == LOCAL);
    Read16(f);
    Check(Read16(f) == e.flags && Read16(f) == e.method);
    Read32(f);
    const uint32_t crc = Read32(f), packed = Read32(f), size = Read32(f);
    if (!(e.flags & DESCRIPTOR)) Check(crc == e.crc && packed == e.packed && size == e.size);
    const uint16_t len = Read16(f), extra = Read16(f);
    Check(Name(f, len) == e.name);
    const uint64_t data = uint64_t{Position(f)} + extra;
    Check(data + e.packed <= boundary);
    Seek(f, data);
    File target = e.directory ? File(nullptr, fclose) : Relative(root, e.name, true);
    Decode(f, target.get(), e);
    if (target) Finish(target);
    if (e.flags & DESCRIPTOR) {
        if (boundary - Position(f) == 16) Check(Read32(f) == 0x08074b50);
        Check(Read32(f) == e.crc && Read32(f) == e.packed && Read32(f) == e.size);
    }
    Check(Position(f) == boundary);
}
}  // namespace

uint64_t ReadZip(const std::string &source, const std::string &root, uint64_t limit)
{
    Check(limit <= MAX_BYTES);
    File input = Open(open(source.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW), "rb");
    uint32_t start = 0;
    uint64_t total = 0;
    const auto entries = Directory(input.get(), start, limit, total);
    Seek(input.get(), 0);
    for (size_t i = 0; i < entries.size(); ++i) {
        const uint32_t next = i + 1 == entries.size() ? start : entries[i + 1].offset;
        Extract(input.get(), entries[i], next, root);
    }
    return total;
}

static uint32_t WriteEntries(FILE *f, const std::string &root, const std::vector<std::string> &names,
                             const std::vector<std::string> *documents)
{
    Check(!names.empty() && names.size() <= MAX_FILES);
    Check(!documents || (documents->size() == names.size() && names.size() <= 64));
    uint64_t total = 0;
    std::vector<Entry> entries;
    std::set<std::string> seen;
    for (const auto &name : names) {
        Check(seen.insert(name).second);
        File input(nullptr, fclose);
        if (documents) {
            Check(!name.empty() && name.size() <= 128 && name.front() != '/' && name.back() != '/' &&
                  name.find_first_not_of("abcdefghijklmnopqrstuvwxyz0123456789./_-") == std::string::npos &&
                  name.find("..") == std::string::npos && name.find("//") == std::string::npos &&
                  name.find("/.") == std::string::npos && name.front() != '.');
        } else {
            input = Relative(root, name, false);
        }
        Entry e{name};
        if ((name.size() >= 4 && name.compare(name.size() - 4, 4, ".zip") == 0) ||
            (name.size() >= 4 && name.compare(name.size() - 4, 4, ".enc") == 0)) e.method = 0;
        e.offset = Position(f);
        Header(f, e, false);
        const std::string *body = documents ? &(*documents)[entries.size()] : nullptr;
        Encode(input.get(), f, e, (documents ? MAX_DOCUMENTS : MAX_BYTES) - total, body);
        total += e.size;
        const uint32_t end = Position(f);
        Seek(f, e.offset);
        Header(f, e, false);
        Seek(f, end);
        entries.push_back(std::move(e));
    }
    const uint32_t start = Position(f);
    for (const auto &e : entries) Header(f, e, true);
    const uint32_t end = Position(f);
    U32(f, END); U32(f, 0);
    U16(f, entries.size()); U16(f, entries.size());
    U32(f, end - start); U32(f, start); U16(f, 0);
    return Position(f);
}

uint64_t WriteZip(const std::string &root, const std::vector<std::string> &names, const std::string &target)
{
    Check(!names.empty() && names.size() <= MAX_FILES);
    File output = Open(open(target.c_str(), O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0600), "wb");
    const auto bytes = WriteEntries(output.get(), root, names, nullptr);
    Finish(output);
    return bytes;
}

std::string DocumentZip(const std::vector<std::string> &names, const std::vector<std::string> &contents)
{
    // Weekly documents may contain private transcripts. Never stage a plaintext ZIP on disk.
    struct Memory {
        char *data = nullptr;
        size_t size = 0;
        ~Memory() { std::free(data); }
    } bytes;
    File output(open_memstream(&bytes.data, &bytes.size), fclose);
    Check(output != nullptr);
    const auto written = WriteEntries(output.get(), "", names, &contents);
    Finish(output);
    Check(bytes.size == written && bytes.data != nullptr);
    return std::string(bytes.data, bytes.size);
}
}  // namespace taobackup
