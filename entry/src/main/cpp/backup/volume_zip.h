#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace taobackup {
constexpr uint64_t MAX_BYTES = uint64_t{2} << 30;
constexpr uint32_t MAX_FILES = 65534;
constexpr uint64_t MAX_DOCUMENTS = 64ULL * 1024 * 1024;
std::string DocumentZip(const std::vector<std::string>& names, const std::vector<std::string>& contents);
uint64_t WriteZip(const std::string& root, const std::vector<std::string>& names, const std::string& target);
uint64_t ReadZip(const std::string& source, const std::string& root, uint64_t limit);
}  // namespace taobackup
