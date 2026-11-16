cmake_minimum_required(VERSION 3.20)

set(THIRDPARTY_ROOT "${CMAKE_CURRENT_LIST_DIR}/../shared/third_party")
set(MANIFOLD_ROOT ${THIRDPARTY_ROOT}/manifold)
include("${CMAKE_CURRENT_LIST_DIR}/../shared/cmake/RubySdk.cmake")
seoulspace_resolve_ruby_sdk(RUBY_ROOT RUBY_LIBRARY)
set(SEOULSPACE_NATIVE_OUTPUT_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}" CACHE PATH "Native module output directory")

project(SeoulSpaceVerifyNative LANGUAGES CXX)

add_library(seoulspace_verify_native MODULE)

target_sources(seoulspace_verify_native PRIVATE
    include/native_api.h
    include/inspection_session.h
    include/solid_data.h
    include/overlap_result.h
    include/manifold_adapter.h
    include/overlap_thickness.h
    src/native_entry.cpp
    src/native_api.cpp
    src/inspection_session.cpp
    src/solid_data.cpp
    src/overlap_result.cpp
    src/manifold_adapter.cpp
    src/overlap_thickness.cpp
)

target_include_directories(seoulspace_verify_native PRIVATE
    "${CMAKE_CURRENT_LIST_DIR}/include"
    "${RUBY_ROOT}/include"
    "${MANIFOLD_ROOT}/include"
)

target_link_libraries(seoulspace_verify_native PRIVATE
    "${RUBY_LIBRARY}"
    "${MANIFOLD_ROOT}/lib/manifold.lib"
)

target_compile_definitions(seoulspace_verify_native PRIVATE
    NOMINMAX # manifold의 linalg.h의 min() max() 템플릿과 Windows의 min/max 매크로와 충돌하는 것을 방지.
)

target_compile_features(seoulspace_verify_native PRIVATE
    cxx_std_17
)

if(MSVC)
    target_compile_options(seoulspace_verify_native PRIVATE
        "/EHsc"
    )
    target_link_options(seoulspace_verify_native PRIVATE
        "/NOIMPLIB"
        "/NOEXP"
    )
endif()

set_target_properties(seoulspace_verify_native PROPERTIES
    PREFIX ""
    OUTPUT_NAME "solid_overlap_inspector"
    SUFFIX ".so"
    LIBRARY_OUTPUT_DIRECTORY "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
    RUNTIME_OUTPUT_DIRECTORY "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
)

foreach(CONFIGURATION Debug Release RelWithDebInfo MinSizeRel)
    string(TOUPPER "${CONFIGURATION}" CONFIGURATION_UPPER)
    set_target_properties(seoulspace_verify_native PROPERTIES
        "LIBRARY_OUTPUT_DIRECTORY_${CONFIGURATION_UPPER}" "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
        "RUNTIME_OUTPUT_DIRECTORY_${CONFIGURATION_UPPER}" "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
    )
endforeach()

include(CTest)

if(BUILD_TESTING)
    add_executable(seoulspace_verify_native_test
        test/inspection_session_test.cpp
        src/inspection_session.cpp
        src/solid_data.cpp
        src/overlap_result.cpp
        src/manifold_adapter.cpp
        src/overlap_thickness.cpp
    )
    target_include_directories(seoulspace_verify_native_test PRIVATE
        "${CMAKE_CURRENT_LIST_DIR}/include"
        "${MANIFOLD_ROOT}/include"
    )
    target_link_libraries(seoulspace_verify_native_test PRIVATE
        "${MANIFOLD_ROOT}/lib/manifold.lib"
    )
    target_compile_definitions(seoulspace_verify_native_test PRIVATE NOMINMAX)
    target_compile_features(seoulspace_verify_native_test PRIVATE cxx_std_17)
    if(MSVC)
        target_compile_options(seoulspace_verify_native_test PRIVATE "/EHsc")
    endif()
    add_test(NAME native_inspection_session COMMAND seoulspace_verify_native_test)
endif()
