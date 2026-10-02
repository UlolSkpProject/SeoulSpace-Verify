cmake_minimum_required(VERSION 3.20)

set(THIRDPARTY_ROOT "${CMAKE_CURRENT_LIST_DIR}/ThirdParty")
set(RUBY_ROOT ${THIRDPARTY_ROOT}/ruby)
set(MANIFOLD_ROOT ${THIRDPARTY_ROOT}/manifold)

project(SeoulSpaceVerifyNative LANGUAGES CXX)

add_library(seoulspace_verify_native MODULE)

target_sources(seoulspace_verify_native PRIVATE
    src/get_intersect.h
    src/get_volume.h
    src/get_intersect.cpp
    src/get_volume.cpp
)

target_include_directories(seoulspace_verify_native PRIVATE
    "${RUBY_ROOT}/include"
    "${MANIFOLD_ROOT}/include"
)

target_link_libraries(seoulspace_verify_native PRIVATE
    "${RUBY_ROOT}/lib/x64-ucrt-ruby320.lib"
    "${MANIFOLD_ROOT}/lib/manifold.lib"
)

target_compile_definitions(seoulspace_verify_native PRIVATE
    NOMINMAX # manifold의 linalg.h의 min() max() 템플릿과 Windows의 min/max 매크로와 충돌하는 것을 방지.
)

target_compile_features(seoulspace_verify_native PRIVATE
    cxx_std_17
)

if(MSVC)
    target_link_options(seoulspace_verify_native PRIVATE
        "/NOIMPLIB"
        "/NOEXP"
    )
endif()

set_target_properties(seoulspace_verify_native PROPERTIES
    PREFIX ""
    SUFFIX ".so"
    LIBRARY_OUTPUT_DIRECTORY_RELEASE "${CMAKE_CURRENT_SOURCE_DIR}"
)
