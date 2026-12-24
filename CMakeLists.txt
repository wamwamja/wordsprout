cmake_minimum_required(VERSION 3.24)

project(WordSprout
    VERSION 1.6.4
    DESCRIPTION "WordSprout local vocabulary flashcards"
    LANGUAGES C CXX)

if(APPLE AND NOT CMAKE_OSX_ARCHITECTURES)
    set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64" CACHE STRING
        "Universal binary for Apple Silicon and Intel Macs" FORCE)
endif()

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
if(APPLE)
    set(CMAKE_OSX_DEPLOYMENT_TARGET "13.0" CACHE STRING "Minimum macOS version")
endif()

option(WORDSROUT_BUILD_TESTS "Build C++ unit and integration tests" ON)
option(WORDSROUT_BUILD_CLI "Build the wscli development tool" ON)
option(WORDSROUT_WERROR "Treat compiler warnings as errors" OFF)

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE Debug CACHE STRING "Build type" FORCE)
endif()

list(APPEND CMAKE_MODULE_PATH "${PROJECT_SOURCE_DIR}/cmake")
include(CompilerWarnings)

add_subdirectory(third_party)
add_subdirectory(core)

if(WORDSROUT_BUILD_TESTS)
    enable_testing()
    add_subdirectory(tests)
endif()

if(WORDSROUT_BUILD_CLI)
    add_subdirectory(tools/wscli)
endif()
