# 构建脚本把这份放成 inference/src/app/CMakeLists.txt(替掉上游的命令行示例),ZSTD_SOURCE 由它传进来。
enable_language(OBJCXX)

# marian 的架构定义和选项(ARM / FMA / SSE、-march、BLAS)只设在它自己的目录里,而外面的 translator 和本文件都包含它的头文件:
# 两边不一致时 arm64 编不过,x86_64 会编出布局不同的同名类型。这里让它们跟着 marian 目标传出来。
# marian-fork 在本目录之后才加进来,所以推迟到顶层目录处理完再做。
function(export_marian_settings)
  set(dir ${PROJECT_SOURCE_DIR}/marian-fork)
  get_property(definitions DIRECTORY ${dir} PROPERTY COMPILE_DEFINITIONS)
  get_property(options DIRECTORY ${dir} PROPERTY COMPILE_OPTIONS)
  get_directory_property(flags DIRECTORY ${dir} DEFINITION CMAKE_CXX_FLAGS)
  separate_arguments(flags)
  # marian 自己按 C++11 编,translator 和 ssplit 要 C++17:标准不能跟着传出去,告警选项也不用。
  list(FILTER flags EXCLUDE REGEX "^-(std=|W)")
  list(FILTER options EXCLUDE REGEX "^-(std=|W)")
  target_compile_definitions(marian PUBLIC ${definitions})
  target_compile_options(marian PUBLIC ${options} "$<$<COMPILE_LANGUAGE:CXX,OBJCXX>:${flags}>")
endfunction()
cmake_language(DEFER DIRECTORY ${PROJECT_SOURCE_DIR} CALL export_marian_settings)

file(GLOB ZSTD_FILES ${ZSTD_SOURCE}/lib/common/*.c ${ZSTD_SOURCE}/lib/decompress/*.c)
add_library(zstd-decompress STATIC ${ZSTD_FILES})
target_include_directories(zstd-decompress PUBLIC ${ZSTD_SOURCE}/lib)
target_compile_definitions(zstd-decompress PRIVATE ZSTD_DISABLE_ASM=1 ZSTD_LEGACY_SUPPORT=0)

add_executable(lyrics-translate-bergamot lyrics-translate-bergamot.mm)
set_source_files_properties(lyrics-translate-bergamot.mm PROPERTIES COMPILE_FLAGS "-fobjc-arc")
target_link_libraries(lyrics-translate-bergamot PRIVATE
  bergamot-translator-source zstd-decompress "-framework Foundation" "-framework NaturalLanguage" -Wl,-dead_strip)
