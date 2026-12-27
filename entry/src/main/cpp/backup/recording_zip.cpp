// Recording packs may exceed 4 GiB in aggregate. Each individual WAV is a
// short recording. Keep it byte-for-byte, and use ZIP64 offsets when needed.
#include "recording_zip.h"
#include "zip_io.h"
#include <zlib.h>
#include <set>

namespace taobackup {
namespace {
using namespace zipio;

struct Clip {
    const std::string &name;
    uint64_t offset;
    uint32_t crc = 0, bytes = 0;
};

uint64_t At(FILE *out)
{
    const off_t pos = ftello(out);
    Check(pos >= 0);
    return static_cast<uint64_t>(pos);
}

void U64(FILE *out, uint64_t v)
{
    U32(out, v);
    U32(out, v >> 32);
}

bool Ends(const std::string &name, const char *suffix)
{
    return name.size() > 4 && name.compare(name.size() - 4, 4, suffix) == 0;
}

void CheckEntry(const std::string &name)
{
    Check(!name.empty() && name.size() <= 1024 && name.front() != '/' && name.back() != '/');
    for (unsigned char c : name) Check(c >= 32 && c != '\\' && c != ':' && c != 127);
    size_t pos = 0;
    for (;;) {
        const auto end = name.find('/', pos);
        const auto part = name.substr(pos, end - pos);
        Check(!part.empty() && part.size() <= 255 && part != "." && part != "..");
        if (end == std::string::npos) break;
        pos = end + 1;
    }
}

void ClipHeader(FILE *f, const Clip &clip, bool directory)
{
    const bool large = directory && clip.offset >= UINT32_MAX;
    U32(f, directory ? CENTRAL : LOCAL);
    if (directory) U16(f, large ? 45 : 20);
    U16(f, large ? 45 : 20);
    U16(f, UTF8);
    U16(f, 0);
    U16(f, 0);
    U16(f, 33);
    U32(f, clip.crc);
    U32(f, clip.bytes);
    U32(f, clip.bytes);
    U16(f, clip.name.size());
    U16(f, large ? 12 : 0);
    if (directory) {
        U16(f, 0); U16(f, 0); U16(f, 0); U32(f, 0);
        U32(f, large ? UINT32_MAX : static_cast<uint32_t>(clip.offset));
    }
    Put(f, clip.name.data(), clip.name.size());
    if (large) {
        U16(f, 1); U16(f, 8); U64(f, clip.offset);
    }
}

void Directory(FILE *out, const std::vector<Clip> &clips)
{
    const auto start = At(out);
    for (const auto &c : clips) ClipHeader(out, c, true);
    const auto end = At(out), size = end - start;
    const uint64_t count = clips.size();
    if (count >= UINT16_MAX || size >= UINT32_MAX || start >= UINT32_MAX) {
        U32(out, 0x06064b50); U64(out, 44);
        U16(out, 45); U16(out, 45); U32(out, 0); U32(out, 0);
        U64(out, count); U64(out, count); U64(out, size); U64(out, start);
        U32(out, 0x07064b50); U32(out, 0); U64(out, end); U32(out, 1);
    }
    U32(out, END); U32(out, 0);
    U16(out, count >= UINT16_MAX ? UINT16_MAX : count);
    U16(out, count >= UINT16_MAX ? UINT16_MAX : count);
    U32(out, size >= UINT32_MAX ? UINT32_MAX : size);
    U32(out, start >= UINT32_MAX ? UINT32_MAX : start);
    U16(out, 0);
}

void CopyClip(FILE *out, Clip &c, const std::string &root, const std::string &path,
              Bytes &buf, const std::string &cancel)
{
    Check(Ends(path, ".wav") && (path.rfind("segments/", 0) == 0 || path.rfind("sleep/", 0) == 0));
    File src = Relative(root, path, false);
    struct stat st{};
    Check(fstat(fileno(src.get()), &st) == 0 && st.st_size > 44 && static_cast<uint64_t>(st.st_size) < UINT32_MAX);
    ClipHeader(out, c, false);
    while (size_t n = fread(buf.data(), 1, buf.size(), src.get())) {
        if ((c.bytes & 0xfffff) == 0) Check(access(cancel.c_str(), F_OK) != 0 && errno == ENOENT);
        Check(c.bytes + static_cast<uint64_t>(n) <= static_cast<uint64_t>(st.st_size));
        c.crc = crc32(c.crc, buf.data(), n);
        c.bytes += n;
        Put(out, buf.data(), n);
    }
    Check(!ferror(src.get()) && c.bytes == st.st_size);
    const uint64_t next = At(out);
    Check(fseeko(out, static_cast<off_t>(c.offset), SEEK_SET) == 0);
    ClipHeader(out, c, false);
    Check(fseeko(out, static_cast<off_t>(next), SEEK_SET) == 0);
}
}  // namespace

uint64_t RecordingZip(const std::string &root, const std::vector<std::string> &names,
                      const std::vector<std::string> &sources, const std::string &target)
{
    using namespace zipio;
    Check(!names.empty() && names.size() <= MAX_RECORDING_ENTRIES && sources.size() == names.size());
    const auto cancel = target + ".cancel";
    auto output = Open(open(target.c_str(), O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0600), "wb");
    try {
        auto buffer = std::make_unique<Bytes>();
        std::set<std::string> seen;
        std::vector<Clip> clips;
        clips.reserve(names.size());
        FILE *out = output.get();
        uint64_t metadata = 0;
        for (size_t i = 0; i < names.size(); ++i) {
            const auto &name = names[i], &src = sources[i];
            metadata += name.size() + src.size();
            Check(metadata <= MAX_RECORDING_METADATA && seen.insert(name).second);
            CheckEntry(name);
            Clip c{name, At(out)};
            if (Ends(name, ".txt")) {
                c.bytes = src.size();
                c.crc = crc32(0, reinterpret_cast<const unsigned char *>(src.data()), c.bytes);
                ClipHeader(out, c, false);
                Put(out, src.data(), c.bytes);
            } else {
                Check(Ends(name, ".wav"));
                CopyClip(out, c, root, src, *buffer, cancel);
            }
            clips.push_back(c);
        }
        Directory(out, clips);
        const auto size = At(out);
        Finish(output);
        Check(access(cancel.c_str(), F_OK) != 0 && errno == ENOENT);
        return size;
    } catch (...) {
        unlink(target.c_str());
        throw;
    }
}
}  // namespace taobackup
