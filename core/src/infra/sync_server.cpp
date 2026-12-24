#include "wordsprout/infra/sync_server.h"

#include <algorithm>
#include <cerrno>
#include <chrono>
#include <cstring>
#include <fstream>
#include <iterator>
#include <map>
#include <sstream>
#include <utility>

#include "nlohmann/json.hpp"

namespace ws {
namespace {

using json = nlohmann::json;

constexpr int kDiscoveryPort = 47830;
constexpr std::size_t kMaxRequestBytes = 1024 * 1024;
constexpr std::size_t kMaxResponseBytes = 32 * 1024 * 1024;

Timestamp system_now() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::system_clock::now().time_since_epoch())
        .count();
}

std::string lower(std::string value) {
    std::transform(value.begin(), value.end(), value.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return value;
}

std::string header_value(const std::string& headers, const std::string& name) {
    const std::string needle = lower(name) + ":";
    std::size_t start = 0;
    while (start < headers.size()) {
        const std::size_t end = headers.find("\r\n", start);
        const std::string line =
            headers.substr(start, end == std::string::npos ? std::string::npos : end - start);
        if (lower(line).rfind(needle, 0) == 0) {
            std::size_t value_start = needle.size();
            while (value_start < line.size() && line[value_start] == ' ') ++value_start;
            return line.substr(value_start);
        }
        if (end == std::string::npos) break;
        start = end + 2;
    }
    return {};
}

Status io_failure(const std::string& message, const std::string& detail = {}) {
    return Status::fail(ErrorCode::kIo, message, detail);
}

bool send_all(lan::Socket fd, const std::string& data) {
    std::size_t sent = 0;
    while (sent < data.size()) {
        const auto result =
            ::send(fd, data.data() + sent, static_cast<lan::BufferSize>(data.size() - sent), lan::no_sigpipe);
        if (result <= 0) {
            if (lan::interrupted()) continue;
            return false;
        }
        sent += static_cast<std::size_t>(result);
    }
    return true;
}

std::string read_file(const std::string& path, std::int64_t* size_out) {
    std::ifstream stream(path, std::ios::binary);
    if (!stream) return {};
    std::string data((std::istreambuf_iterator<char>(stream)),
                     std::istreambuf_iterator<char>());
    if (size_out != nullptr) *size_out = static_cast<std::int64_t>(data.size());
    return data;
}

lan::Socket connect_with_timeout(const std::string& host, int port, int timeout_ms) {
    if (!lan::initialize()) return lan::invalid;
    addrinfo hints{};
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    addrinfo* results = nullptr;
    const std::string service = std::to_string(port);
    if (::getaddrinfo(host.c_str(), service.c_str(), &hints, &results) != 0) {
        return lan::invalid;
    }
    lan::Socket fd = lan::invalid;
    for (addrinfo* entry = results; entry != nullptr; entry = entry->ai_next) {
        fd = ::socket(entry->ai_family, entry->ai_socktype, entry->ai_protocol);
        if (fd == lan::invalid) continue;
        lan::set_timeout(fd, SO_RCVTIMEO, timeout_ms);
        lan::set_timeout(fd, SO_SNDTIMEO, timeout_ms);
        if (::connect(fd, entry->ai_addr, static_cast<lan::Length>(entry->ai_addrlen)) == 0) {
            break;
        }
        lan::close(fd);
        fd = lan::invalid;
    }
    ::freeaddrinfo(results);
    return fd;
}

}  // namespace

SyncServer::~SyncServer() { stop(); }

Status SyncServer::start(int port, Handler handler) {
    if (running_.load()) {
        return Status::ok();
    }
    if (!handler) {
        return Status::fail(ErrorCode::kInvalidArgument, "同步处理器为空");
    }
    if (!lan::initialize()) return io_failure("无法初始化局域网");
    const auto fd = ::socket(AF_INET, SOCK_STREAM, 0);
    if (fd == lan::invalid) {
        return io_failure("无法创建局域网监听", lan::last_error());
    }
#ifdef _WIN32
    lan::set_option(fd, SO_EXCLUSIVEADDRUSE, 1);
#else
    lan::set_option(fd, SO_REUSEADDR, 1);
#endif
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_ANY);
    address.sin_port = htons(static_cast<std::uint16_t>(port));
    if (::bind(fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
        const auto detail = lan::last_error();
        lan::close(fd);
        return io_failure("局域网端口被占用，请换一个端口", detail);
    }
    if (::listen(fd, 16) != 0) {
        const auto detail = lan::last_error();
        lan::close(fd);
        return io_failure("无法监听局域网端口", detail);
    }
    lan::Length length = sizeof(address);
    if (::getsockname(fd, reinterpret_cast<sockaddr*>(&address), &length) == 0) {
        port_ = ntohs(address.sin_port);
    } else {
        port_ = port;
    }
    handler_ = std::move(handler);
    listen_fd_ = fd;
    running_.store(true);
    thread_ = std::thread([this] { run(); });
    return Status::ok();
}

void SyncServer::stop() {
    running_.store(false);
    if (thread_.joinable()) thread_.join();
    if (listen_fd_ != lan::invalid) {
        lan::close(listen_fd_);
        listen_fd_ = lan::invalid;
    }
    handler_ = nullptr;
}

void SyncServer::run() {
    while (running_.load()) {
        const auto listener = listen_fd_;
        pollfd descriptor{listener, POLLIN, 0};
        const int ready = lan::poll(&descriptor, 1, 200);
        if (!running_.load()) break;
        if (ready <= 0) continue;
        if ((descriptor.revents & POLLIN) == 0) continue;
        sockaddr_in peer{};
        lan::Length length = sizeof(peer);
        const auto client = ::accept(listener, reinterpret_cast<sockaddr*>(&peer), &length);
        if (client == lan::invalid) {
            if (lan::interrupted()) continue;
            if (!running_.load()) break;
            continue;
        }
        handle_connection(client);
        lan::close(client);
    }
}

void SyncServer::handle_connection(lan::Socket fd) {
    lan::set_timeout(fd, SO_RCVTIMEO, 5000);
    lan::set_timeout(fd, SO_SNDTIMEO, 5000);
    std::string buffer;
    buffer.reserve(8192);
    char chunk[8192];
    std::size_t header_end = std::string::npos;
    std::size_t content_length = 0;
    while (buffer.size() < kMaxRequestBytes) {
        const auto read = ::recv(fd, chunk, sizeof(chunk), 0);
        if (read <= 0) return;
        buffer.append(chunk, static_cast<std::size_t>(read));
        if (header_end == std::string::npos) {
            const std::size_t found = buffer.find("\r\n\r\n");
            if (found != std::string::npos) {
                header_end = found;
                const std::string headers = buffer.substr(0, found);
                const std::string content_length_header =
                    header_value(headers, "content-length");
                if (!content_length_header.empty()) {
                    try {
                        content_length = static_cast<std::size_t>(
                            std::stoull(content_length_header));
                    } catch (...) {
                        content_length = 0;
                    }
                }
                if (content_length > kMaxRequestBytes) {
                    static const std::string too_large =
                        "HTTP/1.1 413 Payload Too Large\r\nContent-Length: 0\r\n"
                        "Connection: close\r\n\r\n";
                    send_all(fd, too_large);
                    return;
                }
                if (buffer.size() >= header_end + 4 + content_length) {
                    break;
                }
            }
        } else if (buffer.size() >= header_end + 4 + content_length) {
            break;
        }
    }
    if (header_end == std::string::npos) {
        static const std::string bad =
            "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        send_all(fd, bad);
        return;
    }

    const std::string headers = buffer.substr(0, header_end);
    std::istringstream stream(headers);
    std::string request_line;
    std::getline(stream, request_line);
    if (!request_line.empty() && request_line.back() == '\r') request_line.pop_back();
    std::istringstream line(request_line);
    SyncHttpRequest request;
    line >> request.method >> request.path;
    std::string version;
    line >> version;
    const std::size_t question = request.path.find('?');
    if (question != std::string::npos) {
        request.query = request.path.substr(question + 1);
        request.path = request.path.substr(0, question);
    }
    request.authorization = header_value(headers, "authorization");
    request.body = buffer.substr(header_end + 4, content_length);

    SyncHttpResponse response;
    try {
        response = handler_(request);
    } catch (const std::exception& exception) {
        response.status = 500;
        response.body = json{{"ok", false},
                             {"error", "internal"},
                             {"message", exception.what()}}
                            .dump();
    } catch (...) {
        response.status = 500;
        response.body =
            json{{"ok", false}, {"error", "internal"}, {"message", "内部错误"}}.dump();
    }

    std::string payload = response.body;
    if (!response.file_path.empty()) {
        std::int64_t size = 0;
        payload = read_file(response.file_path, &size);
        if (payload.empty() && size == 0) {
            response.status = 404;
            payload = json{{"ok", false}, {"error", "media_missing"}}.dump();
            response.content_type = "application/json; charset=utf-8";
        } else {
            response.content_type = response.content_type.empty()
                                        ? "application/octet-stream"
                                        : response.content_type;
        }
    }
    const char* reason = "OK";
    if (response.status == 400) reason = "Bad Request";
    if (response.status == 401) reason = "Unauthorized";
    if (response.status == 403) reason = "Forbidden";
    if (response.status == 404) reason = "Not Found";
    if (response.status == 405) reason = "Method Not Allowed";
    if (response.status == 409) reason = "Conflict";
    if (response.status == 410) reason = "Gone";
    if (response.status == 413) reason = "Payload Too Large";
    if (response.status == 503) reason = "Service Unavailable";
    if (response.status >= 500) reason = "Internal Server Error";
    std::ostringstream head;
    head << "HTTP/1.1 " << response.status << " " << reason << "\r\n"
         << "Content-Type: " << response.content_type << "\r\n"
         << "Content-Length: " << payload.size() << "\r\n"
         << "Cache-Control: no-store\r\n"
         << "Connection: close\r\n\r\n";
    send_all(fd, head.str());
    send_all(fd, payload);
}

Result<std::vector<SyncDiscoveredTv>> SyncServer::discover(int timeout_ms) {
    const auto fd = lan::initialize() ? ::socket(AF_INET, SOCK_DGRAM, 0) : lan::invalid;
    if (fd == lan::invalid) {
        return Result<std::vector<SyncDiscoveredTv>>::fail(ErrorCode::kIo,
                                                           "无法监听电视广播");
    }
    lan::set_option(fd, SO_REUSEADDR, 1);
    lan::set_option(fd, SO_BROADCAST, 1);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_ANY);
    address.sin_port = htons(kDiscoveryPort);
    if (::bind(fd, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
        lan::close(fd);
        return Result<std::vector<SyncDiscoveredTv>>::fail(
            ErrorCode::kIo, "无法接收电视配对广播，请确认没有其他词芽在运行");
    }

    timeout_ms = std::clamp(timeout_ms, 500, 5000);
    const auto deadline = system_now() + timeout_ms;
    std::map<std::string, SyncDiscoveredTv> found;
    while (system_now() < deadline) {
        pollfd descriptor{fd, POLLIN, 0};
        const int ready = lan::poll(&descriptor, 1, 200);
        if (ready <= 0) continue;
        char buffer[4096];
        sockaddr_in from{};
        lan::Length length = sizeof(from);
        const auto read = ::recvfrom(fd, buffer, sizeof(buffer) - 1, 0,
                                        reinterpret_cast<sockaddr*>(&from), &length);
        if (read <= 0) continue;
        buffer[read] = '\0';
        json packet = json::parse(buffer, nullptr, false);
        if (packet.is_discarded() || !packet.is_object()) continue;
        if (packet.value("service", std::string()) != "wordsprout-tv") continue;
        if (packet.value("proto", 0) != 1) continue;
        SyncDiscoveredTv tv;
        tv.pairing_id = packet.value("pairing_id", std::string());
        tv.name = packet.value("name", std::string("电视"));
        tv.port = packet.value("port", 47831);
        tv.expires_at = packet.value("expires_at", static_cast<Timestamp>(0));
        if (tv.pairing_id.empty() || tv.expires_at <= system_now()) continue;
        char host[INET_ADDRSTRLEN] = {0};
        if (::inet_ntop(AF_INET, &from.sin_addr, host, sizeof(host)) != nullptr) {
            tv.host = host;
        }
        if (tv.host.empty()) continue;
        found[tv.pairing_id] = std::move(tv);
    }
    lan::close(fd);
    std::vector<SyncDiscoveredTv> result;
    for (auto& [id, tv] : found) {
        (void)id;
        result.push_back(std::move(tv));
    }
    return Result<std::vector<SyncDiscoveredTv>>::ok(std::move(result));
}

Result<SyncHttpResponse> SyncServer::request_json(const std::string& method,
                                                  const std::string& host, int port,
                                                  const std::string& path,
                                                  const std::string& body,
                                                  const std::string& authorization,
                                                  int timeout_ms) {
    if (host.empty() || port <= 0 || port > 65535) {
        return Result<SyncHttpResponse>::fail(ErrorCode::kInvalidArgument, "电视地址无效");
    }
    const auto fd = connect_with_timeout(host, port, timeout_ms);
    if (fd == lan::invalid) {
        return Result<SyncHttpResponse>::fail(ErrorCode::kIo,
                                              "无法连接电视，请确认电视和电脑在同一网络",
                                              host + ":" + std::to_string(port));
    }
    std::ostringstream request;
    request << method << " " << path << " HTTP/1.1\r\n"
            << "Host: " << host << ":" << port << "\r\n"
            << "Content-Type: application/json; charset=utf-8\r\n"
            << "Content-Length: " << body.size() << "\r\n";
    if (!authorization.empty()) {
        request << "Authorization: " << authorization << "\r\n";
    }
    request << "Connection: close\r\n\r\n" << body;
    if (!send_all(fd, request.str())) {
        lan::close(fd);
        return Result<SyncHttpResponse>::fail(ErrorCode::kIo, "向电视发送配对请求失败");
    }
    std::string response;
    char chunk[8192];
    while (response.size() < kMaxResponseBytes) {
        const auto read = ::recv(fd, chunk, sizeof(chunk), 0);
        if (read <= 0) break;
        response.append(chunk, static_cast<std::size_t>(read));
    }
    lan::close(fd);
    const std::size_t header_end = response.find("\r\n\r\n");
    if (header_end == std::string::npos) {
        return Result<SyncHttpResponse>::fail(ErrorCode::kIo, "电视返回了无效的配对响应");
    }
    SyncHttpResponse parsed;
    std::istringstream status_line(response.substr(0, response.find("\r\n")));
    std::string protocol;
    status_line >> protocol >> parsed.status;
    parsed.body = response.substr(header_end + 4);
    return Result<SyncHttpResponse>::ok(std::move(parsed));
}

Result<SyncHttpResponse> SyncServer::post_json(const std::string& host, int port,
                                               const std::string& path,
                                               const std::string& body,
                                               const std::string& authorization,
                                               int timeout_ms) {
    return request_json("POST", host, port, path, body, authorization, timeout_ms);
}

std::vector<std::string> SyncServer::local_ipv4_addresses() {
    struct Candidate {
        std::string address;
        int rank;
    };
    std::vector<Candidate> candidates;
    for (const auto& adapter : lan::adapters()) {
        auto address = lan::ipv4_text(adapter.address);
        if (address.empty() || address.starts_with("127.") || address == "0.0.0.0") continue;
        candidates.push_back({std::move(address), adapter.rank});
    }
    const auto is_lan = [](const std::string& value) {
        if (value.rfind("10.", 0) == 0) return true;
        if (value.rfind("192.168.", 0) == 0) return true;
        if (value.rfind("172.", 0) == 0) {
            try {
                const int second = std::stoi(value.substr(4));
                return second >= 16 && second <= 31;
            } catch (...) {
                return false;
            }
        }
        if (value.rfind("169.254.", 0) == 0) return false;
        return false;
    };
    std::stable_sort(candidates.begin(), candidates.end(),
                     [&](const Candidate& a, const Candidate& b) {
                         if (a.rank != b.rank) return a.rank < b.rank;
                         return is_lan(a.address) && !is_lan(b.address);
                     });
    std::vector<std::string> addresses;
    for (const auto& candidate : candidates) {
        if (std::find(addresses.begin(), addresses.end(), candidate.address) ==
            addresses.end()) {
            addresses.push_back(candidate.address);
        }
    }
    return addresses;
}

}  // namespace ws
