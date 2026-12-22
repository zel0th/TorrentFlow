#pragma once
#include "NetworkProfile.hpp"
#include <ifaddrs.h>
#include <net/if.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <map>
#include <memory>
#include <cstdint>

namespace tfnet {
inline Inventory inventory() {
    Inventory result;
    ifaddrs* head = nullptr;
    if (getifaddrs(&head) != 0) return result;
    std::unique_ptr<ifaddrs, decltype(&freeifaddrs)> cleanup(head, &freeifaddrs);
    result.available = true;
    std::map<std::string, Interface> adapters;
    for (auto p = head; p; p = p->ifa_next) {
        if (!p->ifa_addr || !p->ifa_name || !(p->ifa_flags & IFF_UP) ||
            !(p->ifa_flags & IFF_RUNNING) || (p->ifa_flags & IFF_LOOPBACK)) continue;
        std::string name(p->ifa_name);
        if (!validName(name)) continue;
        auto family = p->ifa_addr->sa_family;
        const void* address = nullptr;
        if (family == AF_INET) {
            auto a = reinterpret_cast<sockaddr_in const*>(p->ifa_addr);
            auto n = ntohl(a->sin_addr.s_addr);
            // Reject unspecified, loopback, link-local and multicast addresses.
            if (!n || (n >> 24) == 127 || (n >> 16) == 0xa9fe || (n >> 28) >= 14) continue;
            address = &a->sin_addr;
        } else if (family == AF_INET6) {
            auto a = reinterpret_cast<sockaddr_in6 const*>(p->ifa_addr);
            if (IN6_IS_ADDR_UNSPECIFIED(&a->sin6_addr) || IN6_IS_ADDR_LOOPBACK(&a->sin6_addr) ||
                IN6_IS_ADDR_LINKLOCAL(&a->sin6_addr) || IN6_IS_ADDR_MULTICAST(&a->sin6_addr) ||
                IN6_IS_ADDR_V4MAPPED(&a->sin6_addr)) continue;
            address = &a->sin6_addr;
        } else continue;
        char text[INET6_ADDRSTRLEN] = {};
        if (!inet_ntop(family, address, text, sizeof(text))) continue;
        unsigned index = if_nametoindex(name.c_str());
        if (index == 0) continue;
        auto& adapter = adapters[name];
        adapter.name = name; adapter.index = index;
        adapter.addresses.emplace_back(text);
    }
    for (auto& [name, adapter] : adapters) {
        std::sort(adapter.addresses.begin(), adapter.addresses.end());
        adapter.addresses.erase(std::unique(adapter.addresses.begin(), adapter.addresses.end()), adapter.addresses.end());
        result.interfaces.push_back(std::move(adapter));
    }
    return result;
}
}
