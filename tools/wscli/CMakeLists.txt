add_executable(wscli main.cpp)
target_link_libraries(wscli PRIVATE wordsprout_core)
wordsprout_set_warnings(wscli)
