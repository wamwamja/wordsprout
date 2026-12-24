#pragma once

#include <memory>
#include <string>

#include "wordsprout/common/result.h"

namespace ws {

/// Broadcasts the v1.6 `wordsprout-host` presence packet while LAN TV sharing
/// is enabled. TVs use it to discover hosts, follow address changes and show
/// online state; the packet never contains a token, so authentication is still
/// the paired bearer token.
class HostAnnouncer {
public:
    /// The port both sides agreed on for presence packets (v1.6, 3.5).
    static constexpr int kDiscoveryPort = 47830;

    HostAnnouncer();
    ~HostAnnouncer();

    HostAnnouncer(const HostAnnouncer&) = delete;
    HostAnnouncer& operator=(const HostAnnouncer&) = delete;

    /// Starts (or restarts) the two-second broadcast. Safe to call repeatedly.
    Status start(const std::string& device_id, const std::string& name, int http_port);
    /// Stops and joins the broadcast thread. Safe when not running.
    void stop();
    bool running() const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace ws
