#include "wordsprout/infra/lan_socket.h"

#ifdef _WIN32
#include <iphlpapi.h>
#else
#include <ifaddrs.h>
#endif

#include <cstddef>
#include <cstdint>

namespace ws::lan {

std::string ipv4_text(in_addr address) {
    char buffer[INET_ADDRSTRLEN]{};
    if (::inet_ntop(AF_INET, &address, buffer, sizeof(buffer)) == nullptr) return {};
    return buffer;
}

std::vector<Adapter> adapters() {
    std::vector<Adapter> result;
#ifdef _WIN32
    if (!initialize()) return result;
    ULONG size = 16 * 1024;
    // GetAdaptersAddresses writes structures and pointers into the buffer.
    std::vector<std::max_align_t> buffer;
    IP_ADAPTER_ADDRESSES* list = nullptr;
    ULONG status;
    do {
        buffer.resize((size + sizeof(std::max_align_t) - 1) / sizeof(std::max_align_t));
        list = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data());
        status = GetAdaptersAddresses(AF_INET, GAA_FLAG_SKIP_ANYCAST |
            GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER, nullptr, list, &size);
    } while (status == ERROR_BUFFER_OVERFLOW);
    if (status != NO_ERROR) return result;
    for (auto* adapter = list; adapter != nullptr; adapter = adapter->Next) {
        if (adapter->OperStatus != IfOperStatusUp ||
            adapter->IfType == IF_TYPE_SOFTWARE_LOOPBACK ||
            adapter->IfType == IF_TYPE_TUNNEL || adapter->IfType == IF_TYPE_PPP) continue;
        const int rank = adapter->IfType == IF_TYPE_IEEE80211 ? 0 :
                         adapter->IfType == IF_TYPE_ETHERNET_CSMACD ? 1 : 9;
        for (auto* unicast = adapter->FirstUnicastAddress; unicast; unicast = unicast->Next) {
            const auto* address = unicast->Address.lpSockaddr;
            const auto prefix = unicast->OnLinkPrefixLength;
            if (!address || address->sa_family != AF_INET || prefix > 32) continue;
            const auto* ipv4 = reinterpret_cast<const sockaddr_in*>(address);
            in_addr mask{};
            if (prefix != 0) mask.s_addr = htonl(std::uint32_t{0xffffffff} << (32 - prefix));
            result.push_back({ipv4->sin_addr, mask, rank});
        }
    }
#else
    ifaddrs* list = nullptr;
    if (::getifaddrs(&list) != 0) return result;
    for (auto* entry = list; entry != nullptr; entry = entry->ifa_next) {
        if (!entry->ifa_addr || entry->ifa_addr->sa_family != AF_INET) continue;
        const std::string name = entry->ifa_name ? entry->ifa_name : "";
        const char* skip[] = {"tun", "utun", "tap", "ppp", "rmnet",
                              "ccmni", "pdp", "dummy", "lo"};
        bool excluded = false;
        for (const char* prefix : skip) {
            if (name.starts_with(prefix)) {
                excluded = true;
                break;
            }
        }
        if (excluded) continue;
        int rank = 9;
        if (name.starts_with("wlan") || name.starts_with("ap")) rank = 0;
        else if (name.starts_with("en") || name.starts_with("eth")) rank = 1;
        else if (name.starts_with("rndis") || name.starts_with("usb")) rank = 2;
        const auto* address = reinterpret_cast<const sockaddr_in*>(entry->ifa_addr);
        const auto* mask = reinterpret_cast<const sockaddr_in*>(entry->ifa_netmask);
        result.push_back({address->sin_addr, mask ? mask->sin_addr : in_addr{}, rank});
    }
    ::freeifaddrs(list);
#endif
    return result;
}

}  // namespace ws::lan
