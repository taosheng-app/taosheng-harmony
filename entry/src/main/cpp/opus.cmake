# For a network-free build, set TAOSHENG_OPUS_ARCHIVE to the exact release archive.
include(FetchContent)
set(opus_urls https://ftp.osuosl.org/pub/xiph/releases/opus/opus-1.6.1.tar.gz
              https://github.com/xiph/opus/releases/download/v1.6.1/opus-1.6.1.tar.gz)
if(DEFINED ENV{TAOSHENG_OPUS_ARCHIVE})
  set(opus_urls "$ENV{TAOSHENG_OPUS_ARCHIVE}")
endif()
FetchContent_Declare(recorder_opus
  URL ${opus_urls}
  URL_HASH SHA256=6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
  DOWNLOAD_EXTRACT_TIMESTAMP TRUE
  TLS_VERIFY ON
  TIMEOUT 120)
set(BUILD_SHARED_LIBS OFF)
set(BUILD_TESTING OFF)
set(OPUS_BUILD_SHARED_LIBRARY OFF)
set(OPUS_BUILD_PROGRAMS OFF)
set(OPUS_BUILD_TESTING OFF)
set(OPUS_INSTALL_PKG_CONFIG_MODULE OFF)
set(OPUS_INSTALL_CMAKE_CONFIG_MODULE OFF)
FetchContent_MakeAvailable(recorder_opus)
set_target_properties(opus PROPERTIES POSITION_INDEPENDENT_CODE ON C_VISIBILITY_PRESET hidden)
target_link_libraries(taoaac PRIVATE Opus::opus)
