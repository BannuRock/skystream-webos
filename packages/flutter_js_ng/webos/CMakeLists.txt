# LG webOS cross-compilation build for QuickJS-NG (`flutter_js_ng`).
#
# Uses the active webOS NDK toolchain (`$WEBOS_FLUTTER_NDK_ENV`) instead of hardcoded
# host `gcc`/`g++` and omits GTK so the pure C/C++ QuickJS-NG runtime builds cleanly
# into `libflutter_js_plugin.so` for AArch64 LG TVs (e.g. LG UA82, webOS 26).
cmake_minimum_required(VERSION 3.13)

set(PROJECT_NAME "flutter_js_ng")
project(${PROJECT_NAME} LANGUAGES CXX C)

set(PLUGIN_NAME "${PROJECT_NAME}_plugin")
set(QUICKJS_SRC_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../cxx")

add_definitions(-DCONFIG_VERSION="2024-01-01" -DQUICKJS -D_GNU_SOURCE)

add_library(${PLUGIN_NAME} SHARED
  "${QUICKJS_SRC_DIR}/quickjs/dtoa.c"
  "${QUICKJS_SRC_DIR}/quickjs/libregexp.c"
  "${QUICKJS_SRC_DIR}/quickjs/libunicode.c"
  "${QUICKJS_SRC_DIR}/quickjs/quickjs.c"
  "${QUICKJS_SRC_DIR}/libfastdev_quickjs_runtime.cpp"
)

set_target_properties(${PLUGIN_NAME} PROPERTIES
  OUTPUT_NAME "flutter_js_plugin"
  CXX_VISIBILITY_PRESET hidden
  C_VISIBILITY_PRESET hidden
)

target_compile_options(${PLUGIN_NAME} PRIVATE
  $<$<COMPILE_LANGUAGE:C>:-funsigned-char -Wno-unused-but-set-variable -O2>
  $<$<COMPILE_LANGUAGE:CXX>:-std=c++17 -O2>
)

target_include_directories(${PLUGIN_NAME} PRIVATE "${QUICKJS_SRC_DIR}/quickjs")
target_link_libraries(${PLUGIN_NAME} PRIVATE m dl pthread)
