#pragma once

#include <atomic>
#include <functional>
#include <string>
#include <thread>
#include <vector>

#include "wordsprout/common/result.h"
#include "wordsprout/domain/sync.h"
#include "wordsprout/infra/lan_socket.h"

namespace ws {

struct SyncHttpRequest {
    std::string method;
    std::string path;
    std::string query;
    std::string body;
    std::string authorization;
};

struct SyncHttpResponse {
    int status = 200;
    std::string content_type = "application/json; charset=utf-8";
    std::string body;
    std::string file_path;  // when set, body is ignored and the file is streamed
};

/// A tiny HTTP/1.1 server used only for the LAN TV protocol. It has no TLS and
/// no routing framework: routes live in the C ABI, which also enforces the
/// single mutex shared with the Flutter FFI calls.
class SyncServer {
public:
    using Handler = std::function<SyncHttpResponse(const SyncHttpRequest&)>;

    SyncServer() = default;
    ~SyncServer();

    SyncServer(const SyncServer&) = delete;
    SyncServer& operator=(const SyncServer&) = delete;

    Status start(int port, Handler handler);
    void stop();
    bool running() const { return running_.load(); }
    int port() const { return port_; }

    /// Listens on UDP 47830 for pairing announcements. Blocks up to timeout_ms.
    Result<std::vector<SyncDiscoveredTv>> discover(int timeout_ms);

    /// Blocking request used during pairing and by tests.
    static Result<SyncHttpResponse> request_json(const std::string& method,
                                                 const std::string& host, int port,
                                                 const std::string& path,
                                                 const std::string& body = {},
                                                 const std::string& authorization = {},
                                                 int timeout_ms = 4000);
    static Result<SyncHttpResponse> post_json(const std::string& host, int port,
                                              const std::string& path,
                                              const std::string& body,
                                              const std::string& authorization = {},
                                              int timeout_ms = 4000);

    static std::vector<std::string> local_ipv4_addresses();

private:
    void run();
    void handle_connection(lan::Socket fd);

    std::atomic<bool> running_{false};
    lan::Socket listen_fd_ = lan::invalid;
    int port_ = 0;
    Handler handler_;
    std::thread thread_;
};

}  // namespace ws
