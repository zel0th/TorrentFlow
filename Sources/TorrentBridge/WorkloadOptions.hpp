#pragma once
#include <algorithm>

namespace tfwork {
struct Limits {
    int downloadKiB = 0;
    int uploadKiB = 0;
    int downloads = 3;
    int seeds = 5;
    int downBytes() const { return std::clamp(downloadKiB, 0, 1000000) * 1024; }
    int upBytes() const { return std::clamp(uploadKiB, 0, 1000000) * 1024; }
    int activeDownloads() const { return std::clamp(downloads, 1, 50); }
    int activeSeeds() const { return std::clamp(seeds, 1, 50); }
    int activeTotal() const { return activeDownloads() + activeSeeds(); }
};
// Aggregate observed tracker endpoint/protocol reports. A single healthy
// endpoint does not erase another endpoint's failure. Unknown is not success.
struct TrackerEvidence {
    bool success = false, pending = false, dns = false, route = false, error = false;
    const char* state() const {
        if (success && (dns || route || error)) return "mixed";
        if (success) return "responded";
        if (error || (dns && route)) return "error";
        if (dns) return "dns";
        if (route) return "route";
        if (pending) return "pending";
        return "unknown";
    }
};
}
