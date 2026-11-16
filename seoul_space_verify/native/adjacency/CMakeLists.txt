cmake_minimum_required(VERSION 3.20)

include("${CMAKE_CURRENT_LIST_DIR}/../shared/cmake/RubySdk.cmake")
seoulspace_resolve_ruby_sdk(RUBY_ROOT RUBY_LIBRARY)
set(SEOULSPACE_NATIVE_OUTPUT_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}" CACHE PATH "Native module output directory")

project(SeoulSpaceVerifyAdjacencyNative LANGUAGES CXX)

add_library(seoulspace_verify_adjacency_native MODULE)

target_sources(seoulspace_verify_adjacency_native PRIVATE
    include/native_api.h
    include/adjacency_data.h
    include/adjacency_checker.h
    include/adjacency_session.h
    src/native_entry.cpp
    src/native_api.cpp
    src/adjacency_data.cpp
    src/adjacency_checker.cpp
    src/adjacency_session.cpp
)

target_include_directories(seoulspace_verify_adjacency_native PRIVATE
    "${CMAKE_CURRENT_LIST_DIR}/include"
    "${RUBY_ROOT}/include"
)

target_link_libraries(seoulspace_verify_adjacency_native PRIVATE
    "${RUBY_LIBRARY}"
)

target_compile_features(seoulspace_verify_adjacency_native PRIVATE cxx_std_17)

if(MSVC)
    target_compile_definitions(seoulspace_verify_adjacency_native PRIVATE NOMINMAX)
    target_compile_options(seoulspace_verify_adjacency_native PRIVATE "/EHsc")
    target_link_options(seoulspace_verify_adjacency_native PRIVATE "/NOIMPLIB" "/NOEXP")
endif()

set_target_properties(seoulspace_verify_adjacency_native PROPERTIES
    PREFIX ""
    OUTPUT_NAME "rm_door_adjacency_inspector"
    SUFFIX ".so"
    LIBRARY_OUTPUT_DIRECTORY "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
    RUNTIME_OUTPUT_DIRECTORY "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
)

foreach(CONFIGURATION Debug Release RelWithDebInfo MinSizeRel)
    string(TOUPPER "${CONFIGURATION}" CONFIGURATION_UPPER)
    set_target_properties(seoulspace_verify_adjacency_native PROPERTIES
        "LIBRARY_OUTPUT_DIRECTORY_${CONFIGURATION_UPPER}" "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
        "RUNTIME_OUTPUT_DIRECTORY_${CONFIGURATION_UPPER}" "${SEOULSPACE_NATIVE_OUTPUT_DIRECTORY}"
    )
endforeach()

include(CTest)

if(BUILD_TESTING)
    add_executable(seoulspace_verify_adjacency_native_test
        test/adjacency_test.cpp
        src/adjacency_data.cpp
        src/adjacency_checker.cpp
        src/adjacency_session.cpp
    )
    target_include_directories(seoulspace_verify_adjacency_native_test PRIVATE
        "${CMAKE_CURRENT_LIST_DIR}/include"
    )
    target_compile_features(seoulspace_verify_adjacency_native_test PRIVATE cxx_std_17)
    if(MSVC)
        target_compile_definitions(seoulspace_verify_adjacency_native_test PRIVATE NOMINMAX)
        target_compile_options(seoulspace_verify_adjacency_native_test PRIVATE "/EHsc")
    endif()
    add_test(NAME native_adjacency_session COMMAND seoulspace_verify_adjacency_native_test)
endif()
