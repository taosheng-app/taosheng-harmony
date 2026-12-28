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
