#pragma once

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
#endif

#include <cerrno>
#include <cstring>
#include <string>
#include <vector>

namespace ws::lan {

#ifdef _WIN32
using Socket = SOCKET;
using Length = int;
using BufferSize = int;
inline constexpr Socket invalid = INVALID_SOCKET;
inline constexpr int no_sigpipe = 0;
inline bool initialize() {
    // Winsock stays initialized for the lifetime of the process.
    static const bool ready = [] {
        WSADATA data{};
        return WSAStartup(MAKEWORD(2, 2), &data) == 0;
    }();
    return ready;
}
inline void close(Socket fd) { ::closesocket(fd); }
inline bool interrupted() { return WSAGetLastError() == WSAEINTR; }
inline std::string last_error() { return std::to_string(WSAGetLastError()); }
inline int poll(pollfd* descriptors, unsigned long count, int timeout) {
    return WSAPoll(descriptors, count, timeout);
}
#else
using Socket = int;
using Length = socklen_t;
using BufferSize = std::size_t;
inline constexpr Socket invalid = -1;
inline constexpr int no_sigpipe = MSG_NOSIGNAL;
inline bool initialize() { return true; }
inline void close(Socket fd) { ::close(fd); }
inline bool interrupted() { return errno == EINTR; }
inline std::string last_error() { return std::strerror(errno); }
inline int poll(pollfd* descriptors, nfds_t count, int timeout) {
    return ::poll(descriptors, count, timeout);
}
#endif

inline int set_option(Socket fd, int option, int value) {
    return ::setsockopt(fd, SOL_SOCKET, option,
                        reinterpret_cast<const char*>(&value), sizeof(value));
}

inline void set_timeout(Socket fd, int option, int milliseconds) {
#ifdef _WIN32
    set_option(fd, option, milliseconds);
#else
    const timeval timeout{milliseconds / 1000, (milliseconds % 1000) * 1000};
    ::setsockopt(fd, SOL_SOCKET, option, &timeout, sizeof(timeout));
#endif
}

struct Adapter {
    in_addr address;
    in_addr netmask;
    int rank;
};

std::vector<Adapter> adapters();
std::string ipv4_text(in_addr address);

}  // namespace ws::lan
