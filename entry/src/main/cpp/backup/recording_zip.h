#pragma once
#include <cstdint>
#include <string>
#include <vector>

namespace taobackup {
constexpr uint32_t MAX_RECORDING_ENTRIES = 300000;
constexpr uint64_t MAX_RECORDING_METADATA = 96ULL * 1024 * 1024;
uint64_t RecordingZip(const std::string &root, const std::vector<std::string> &names,
                      const std::vector<std::string> &sources, const std::string &target);
}  // namespace taobackup
