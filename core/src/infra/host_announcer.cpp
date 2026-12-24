#include "wordsprout/infra/host_announcer.h"

#include "wordsprout/infra/lan_socket.h"

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "nlohmann/json.hpp"
#include "wordsprout/common/time.h"

namespace ws {
namespace {

using json = nlohmann::json;

constexpr int kIntervalMs = 2000;

Timestamp system_now() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::system_clock::now().time_since_epoch())
        .count();
}

// Send directed broadcasts as well as the limited broadcast, which some
// routers drop.
std::vector<std::string> broadcast_addresses() {
    std::set<std::string> seen{"255.255.255.255"};
    for (const auto& adapter : lan::adapters()) {
        const auto netmask = adapter.netmask.s_addr;
        if (netmask == 0) continue;
        in_addr broadcast{};
        broadcast.s_addr = (adapter.address.s_addr & netmask) | ~netmask;
        const auto address = lan::ipv4_text(broadcast);
        if (!address.empty()) seen.insert(address);
    }
    return {seen.begin(), seen.end()};
}

void send_packet(lan::Socket fd, const std::vector<sockaddr_in>& targets,
                 const std::string& payload) {
    for (const auto& target : targets) {
        // Best effort: an unreachable interface must not stop the loop.
        ::sendto(fd, payload.data(), static_cast<lan::BufferSize>(payload.size()), 0,
                 reinterpret_cast<const sockaddr*>(&target), sizeof(target));
    }
}

}  // namespace

struct HostAnnouncer::Impl {
    std::thread thread;
    std::mutex mutex;
    std::condition_variable wake;
    bool stopping = true;
    std::string device_id;
    std::string name;
    int http_port = 0;

    ~Impl() { stop(); }

    void stop() {
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (stopping) return;
            stopping = true;
        }
        wake.notify_all();
        if (thread.joinable()) {
            thread.join();
        }
    }

    void run() {
        if (!lan::initialize()) return;
        const auto fd = ::socket(AF_INET, SOCK_DGRAM, 0);
        if (fd == lan::invalid) {
            return;
        }
        lan::set_option(fd, SO_BROADCAST, 1);
        const std::vector<std::string> addresses = broadcast_addresses();
        std::vector<sockaddr_in> targets;
        targets.reserve(addresses.size());
        for (const auto& address : addresses) {
            sockaddr_in target{};
            target.sin_family = AF_INET;
            target.sin_port = htons(static_cast<std::uint16_t>(kDiscoveryPort));
            if (::inet_pton(AF_INET, address.c_str(), &target.sin_addr) == 1) {
                targets.push_back(target);
            }
        }

        std::unique_lock<std::mutex> lock(mutex);
        while (!stopping) {
            const json packet{{"service", "wordsprout-host"},
                              {"proto", 1},
                              {"desktop_device_id", device_id},
                              {"name", name},
                              {"port", http_port},
                              {"ts", system_now()}};
            const std::string payload = packet.dump();
            lock.unlock();
            send_packet(fd, targets, payload);
            lock.lock();
            wake.wait_for(lock, std::chrono::milliseconds(kIntervalMs),
                          [this] { return stopping; });
        }
        lock.unlock();
        lan::close(fd);
    }
};

HostAnnouncer::HostAnnouncer() : impl_(std::make_unique<Impl>()) {}
HostAnnouncer::~HostAnnouncer() = default;

Status HostAnnouncer::start(const std::string& device_id, const std::string& name,
                            int http_port) {
    if (device_id.empty()) {
        return Status::fail(ErrorCode::kInvalidArgument, "设备标识不能为空");
    }
    if (http_port < 1024 || http_port > 65535) {
        return Status::fail(ErrorCode::kInvalidArgument, "共享端口无效");
    }
    impl_->stop();
    {
        std::lock_guard<std::mutex> lock(impl_->mutex);
        impl_->device_id = device_id;
        impl_->name = name;
        impl_->http_port = http_port;
        impl_->stopping = false;
    }
    impl_->thread = std::thread([impl = impl_.get()] { impl->run(); });
    return Status::ok();
}

void HostAnnouncer::stop() { impl_->stop(); }

bool HostAnnouncer::running() const {
    std::lock_guard<std::mutex> lock(impl_->mutex);
    return !impl_->stopping;
}

}  // namespace ws
