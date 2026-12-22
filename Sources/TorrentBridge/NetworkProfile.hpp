#pragma once
#include <algorithm>
#include <cctype>
#include <string>
#include <vector>

namespace tfnet {
struct Interface {
    std::string name;
    unsigned index = 0;
    std::vector<std::string> addresses;
    std::string signature() const {
        auto sorted = addresses;
        std::sort(sorted.begin(), sorted.end());
        sorted.erase(std::unique(sorted.begin(), sorted.end()), sorted.end());
        std::string result = std::to_string(index);
        for (auto const& address : sorted) result += "|" + address;
        return result;
    }
};
struct Inventory {
    bool available = false;
    std::vector<Interface> interfaces;
};
inline bool validName(std::string const& name) {
    return !name.empty() && name.size() <= 15 && std::all_of(name.begin(), name.end(), [](unsigned char c) {
        return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-' || c == '_';
    });
}
enum class Status { automatic, bound, missing, changed, unavailable, unconfirmed };
inline char const* statusName(Status status) {
    switch(status) {
        case Status::automatic: return "automatic";
        case Status::bound: return "bound";
        case Status::missing: return "missing";
        case Status::changed: return "changed";
        case Status::unavailable: return "unavailable";
        case Status::unconfirmed: return "unconfirmed";
    }
    return "unconfirmed";
}
// Blocking is latched for this session. An adapter with a reused utun number,
// changed interface index, or different addresses is not silently trusted.
struct Guard {
    bool selected = false;
    std::string name;
    std::string signature;
    Status status = Status::automatic;
    bool blocked() const { return selected && status != Status::bound; }
    bool latched = false;
    Status observe(Inventory const& inventory) {
        if (!selected) return status = Status::automatic;
        if (latched) return status;
        if (!validName(name) || signature.empty()) status = Status::unconfirmed;
        else if (!inventory.available) status = Status::unavailable;
        else {
            auto it = std::find_if(inventory.interfaces.begin(), inventory.interfaces.end(), [&](auto const& i) { return i.name == name; });
            if (it == inventory.interfaces.end() || it->index == 0 || it->addresses.empty()) status = Status::missing;
            else if (it->signature() != signature) status = Status::changed;
            else status = Status::bound;
        }
        latched = status != Status::bound;
        return status;
    }
    std::string outgoing() const { return selected ? (validName(name) ? name : "tf-not-selected") : ""; }
    std::string listen(int port) const {
        if (blocked()) return "";
        if (selected) return name + ":" + std::to_string(port);
        return "0.0.0.0:" + std::to_string(port) + ",[::]:" + std::to_string(port);
    }
};
}
