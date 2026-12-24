file(GLOB_RECURSE WORDSROUT_CORE_SOURCES CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/src/*.cpp")

# Android-only sources (JNI bridge and the TTS provider) cannot compile on the
# host because <jni.h> and Kotlin classes only exist inside the NDK build.
if(NOT ANDROID)
    list(FILTER WORDSROUT_CORE_SOURCES EXCLUDE REGEX "/src/(infra/speech_android|c_api/android_jni)\\.cpp$")
endif()

add_library(wordsprout_core STATIC ${WORDSROUT_CORE_SOURCES})
target_include_directories(wordsprout_core
    PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include
    PRIVATE ${PROJECT_SOURCE_DIR}/third_party)
target_link_libraries(wordsprout_core PUBLIC sqlite3 wordsprout_json)
wordsprout_set_warnings(wordsprout_core)

# The Flutter client loads this shared library through dart:ffi.
if(NOT WORDSPROUT_SHARED_TARGET)
    set(WORDSPROUT_SHARED_TARGET wordsprout)
endif()
add_library(${WORDSPROUT_SHARED_TARGET} SHARED ${WORDSROUT_CORE_SOURCES})
target_include_directories(${WORDSPROUT_SHARED_TARGET}
    PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include
    PRIVATE ${PROJECT_SOURCE_DIR}/third_party)
target_link_libraries(${WORDSPROUT_SHARED_TARGET} PRIVATE sqlite3 wordsprout_json)
target_compile_definitions(${WORDSPROUT_SHARED_TARGET} PRIVATE WORDSROUT_BUILD_SHARED=1)
set_target_properties(${WORDSPROUT_SHARED_TARGET} PROPERTIES
    OUTPUT_NAME "wordsprout"
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN YES)

if(ANDROID)
    # JNI entry points and the TTS bridge live in the same .so; liblog is the
    # NDK's logging library.
    target_link_libraries(${WORDSPROUT_SHARED_TARGET} PRIVATE log)
elseif(WIN32)
    set_target_properties(${WORDSPROUT_SHARED_TARGET} PROPERTIES PREFIX "")
    foreach(target ${WORDSPROUT_SHARED_TARGET} wordsprout_core)
        target_compile_definitions(${target} PUBLIC NOMINMAX WIN32_LEAN_AND_MEAN _WIN32_WINNT=0x0A00)
        target_link_libraries(${target} PRIVATE ws2_32 iphlpapi ole32 sapi uuid)
    endforeach()
elseif(APPLE)
    set_target_properties(${WORDSPROUT_SHARED_TARGET} PROPERTIES
        MACOSX_RPATH ON
        BUILD_WITH_INSTALL_RPATH OFF
        INSTALL_RPATH "@loader_path")
endif()
wordsprout_set_warnings(${WORDSPROUT_SHARED_TARGET})
