add_executable(wordsprout_tests
    scheduler_test.cpp
    calendar_test.cpp
    database_test.cpp
    core_test.cpp
    c_api_test.cpp
    dictionary_test.cpp
    sync_test.cpp
    sync_server_test.cpp
    illustration_test.cpp)
if(MSVC)
    target_sources(wordsprout_tests PRIVATE "${PROJECT_SOURCE_DIR}/app/windows/runner/runner.exe.manifest")
endif()
target_link_libraries(wordsprout_tests PRIVATE wordsprout_core catch2)
target_include_directories(wordsprout_tests PRIVATE ${CMAKE_SOURCE_DIR}/third_party)
wordsprout_set_warnings(wordsprout_tests)

add_test(NAME wordsprout_tests COMMAND wordsprout_tests)
set_tests_properties(wordsprout_tests PROPERTIES TIMEOUT 120)
