cmake_minimum_required(VERSION 3.24)
project(taoaac)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})

include_directories(${NATIVERENDER_ROOT_PATH})
include_directories(${HMOS_SDK_NATIVE}/sysroot/usr/include)

find_library(cann_lib hiai_foundation)

# 备份格式独立于音频和识别模型。只使用系统 zlib 和文件接口。
add_library(taobackup SHARED backup/volume_zip.cpp backup/recording_zip.cpp backup/zip_napi.cpp)
target_compile_features(taobackup PRIVATE cxx_std_17)
target_link_libraries(taobackup PRIVATE libace_napi.z.so libz.so)

add_library(taocann SHARED sv_cann.cpp)
target_compile_features(taocann PRIVATE cxx_std_17)
target_link_libraries(taocann PRIVATE libace_napi.z.so libhilog_ndk.z.so ${cann_lib} libneural_network_core.so libohcrypto.so)
add_library(taomslite SHARED sv_mslite.cpp)
target_compile_features(taomslite PRIVATE cxx_std_17)
target_link_libraries(taomslite PRIVATE libace_napi.z.so libhilog_ndk.z.so libmindspore_lite_ndk.so)

add_library(taoaac SHARED recorder_opus.cpp import_audio.cpp aac_export.cpp optional_inference.cpp audio_tagging_fix.cpp speaker_embed_fix.cpp diarize_fix.cpp vad_fix.cpp)

add_dependencies(taoaac taocann taomslite)
target_compile_features(taoaac PRIVATE cxx_std_17)

add_library(sherpa_c_api SHARED IMPORTED)
set_target_properties(sherpa_c_api PROPERTIES
    IMPORTED_LOCATION ${CMAKE_CURRENT_SOURCE_DIR}/../../../oh_modules/sherpa_onnx/libs/arm64-v8a/libsherpa-onnx-c-api.so)

add_library(onnxruntime SHARED IMPORTED)
set_target_properties(onnxruntime PROPERTIES
    IMPORTED_LOCATION ${CMAKE_CURRENT_SOURCE_DIR}/../../../oh_modules/sherpa_onnx/libs/arm64-v8a/libonnxruntime.so)

target_link_libraries(taoaac PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
    libnative_media_codecbase.so
    libnative_media_core.so
    libnative_media_acodec.so
    libnative_media_avmuxer.so
    libnative_media_avsource.so
    libnative_media_avdemuxer.so
    sherpa_c_api
    onnxruntime
)

include(opus.cmake)

# 只使用随 sherpa_onnx 链接的 ORT，构建时准备匹配的公开 C 接口。
set(ort_header_dir "${CMAKE_CURRENT_BINARY_DIR}/ort-1.16.3")
file(MAKE_DIRECTORY "${ort_header_dir}")
set(ort_header_url "https://raw.githubusercontent.com/microsoft/onnxruntime/v1.16.3/include/onnxruntime/core/session/onnxruntime_c_api.h")
if(DEFINED ENV{TAOSHENG_ORT_HEADER})
  set(ort_header_url "file://$ENV{TAOSHENG_ORT_HEADER}")
endif()
file(DOWNLOAD "${ort_header_url}" "${ort_header_dir}/onnxruntime_c_api.h"
     EXPECTED_HASH SHA256=3dec2d05c0fdddc02b131d207c30e8dc0dd9aa8a640f30249d32a52898c687c5
     TLS_VERIFY ON TIMEOUT 60)
target_include_directories(taoaac PRIVATE "${ort_header_dir}")
target_link_libraries(taoaac PRIVATE libohcrypto.so)

target_sources(taoaac PRIVATE tiny_napi.cpp)
set(tiny_dir "${CMAKE_CURRENT_SOURCE_DIR}/generated/tiny")
set(tiny_model "${CMAKE_CURRENT_SOURCE_DIR}/../resources/rawfile/taosheng-tiny/taosheng-scene.onnx")
if(EXISTS "${tiny_dir}/tiny_engine.hpp" AND EXISTS "${tiny_model}")
    target_sources(taoaac PRIVATE generated/tiny/library.cpp)
    target_include_directories(taoaac PRIVATE "${tiny_dir}")
    set_source_files_properties(tiny_napi.cpp generated/tiny/library.cpp
        PROPERTIES COMPILE_OPTIONS "-fexceptions;-O3" COMPILE_DEFINITIONS "TAO_TINY=1")
elseif(EXISTS "${tiny_dir}" OR EXISTS "${tiny_model}")
    message(FATAL_ERROR "Incomplete Audio Tiny assets. Run scripts/prepare_tiny.py.")
endif()
