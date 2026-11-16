cmake_minimum_required(VERSION 3.20)

include("${CMAKE_CURRENT_LIST_DIR}/../shared/cmake/RubySdk.cmake")
seoulspace_resolve_ruby_sdk(RUBY_ROOT RUBY_LIBRARY)
set(SEOULSPACE_NATIVE_OUTPUT_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}" CACHE PATH "Native module output directory")

project(SeoulSpaceVerifyEdgeNative LANGUAGES CXX)

add_library(seoulspace_verify_edge_native MODULE)

target_sources(seoulspace_verify_edge_native PRIVATE
    include/native_api.h
    include/edge_data.h
    include/edge_checker.h
    include/edge_session.h
    src/native_entry.cpp
    src/native_api.cpp
    src/edge_data.cpp
    src/edge_checker.cpp
    src/edge_session.cpp
)

target_include_directories(seoulspace_verify_edge_native PRIVATE
    "${CMAKE_CURRENT_LIST_DIR}/include"
    "${RUBY_ROOT}/include"
)

target_link_libraries(seoulspace_verify_edge_native PRIVATE
    "${RUBY_LIBRARY}"
)

target_compile_features(seoulspace_verify_edge_native PRIVATE cxx_std_17)

if(MSVC)
    target_compile_options(seoulspace_verify_edge_native PRIVATE "/EHsc")
    target_link_options(seoulspace_verify_edge_native PRIVATE "/NOIMPLIB" "/NOEXP")
endif()

set_target_properties(seoulspace_verify_edge_native PROPERTIES
    PREFIX ""
    OUTPUT_NAME "edge_classification_inspector"
    SUFFIX ".so"
    LIBRARY_OUTPUT_DIRECTORY "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
    RUNTIME_OUTPUT_DIRECTORY "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
)

foreach(CONFIGURATION Debug Release RelWithDebInfo MinSizeRel)
    string(TOUPPER "${CONFIGURATION}" CONFIGURATION_UPPER)
    set_target_properties(seoulspace_verify_edge_native PROPERTIES
        "LIBRARY_OUTPUT_DIRECTORY_${CONFIGURATION_UPPER}" "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
        "RUNTIME_OUTPUT_DIRECTORY_${CONFIGURATION_UPPER}" "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
    )
endforeach()

include(CTest)

if(BUILD_TESTING)
    add_executable(seoulspace_verify_edge_native_test
        test/edge_test.cpp
        src/edge_data.cpp
        src/edge_checker.cpp
        src/edge_session.cpp
    )
    target_include_directories(seoulspace_verify_edge_native_test PRIVATE
        "${CMAKE_CURRENT_LIST_DIR}/include"
    )
    target_compile_features(seoulspace_verify_edge_native_test PRIVATE cxx_std_17)
    if(MSVC)
        target_compile_options(seoulspace_verify_edge_native_test PRIVATE "/EHsc")
    endif()
    add_test(NAME native_edge_session COMMAND seoulspace_verify_edge_native_test)
endif()
