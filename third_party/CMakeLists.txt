add_library(sqlite3 STATIC sqlite3/sqlite3.c)
target_include_directories(sqlite3 PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/sqlite3)
target_compile_definitions(sqlite3 PRIVATE
    SQLITE_THREADSAFE=1
    SQLITE_DQS=0
    SQLITE_DEFAULT_FOREIGN_KEYS=1
    SQLITE_OMIT_DEPRECATED=1
    SQLITE_USE_URI=0)
target_compile_options(sqlite3 PRIVATE $<IF:$<C_COMPILER_ID:MSVC>,/w,-w>)
# The SQLite static library is linked into a shared core on Android.
set_target_properties(sqlite3 PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(wordsprout_json INTERFACE)
target_include_directories(wordsprout_json INTERFACE ${CMAKE_CURRENT_SOURCE_DIR})

if(WORDSROUT_BUILD_TESTS)
    add_library(catch2 STATIC catch2/catch_amalgamated.cpp)
    target_include_directories(catch2 PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/catch2)
    target_compile_options(catch2 PRIVATE $<IF:$<CXX_COMPILER_ID:MSVC>,/w,-w>)
endif()
