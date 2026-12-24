#include "../Sources/TorrentBridge/WorkloadOptions.hpp"
#include <cassert>
#include <cstring>
#include <iostream>
#include <limits>
using namespace tfwork;
int main() {
    Limits defaults;
    assert(defaults.downBytes()==0 && defaults.upBytes()==0);
    assert(defaults.activeDownloads()==3 && defaults.activeSeeds()==5 && defaults.activeTotal()==8);
    Limits requested{1024,128,1,2};
    assert(requested.downBytes()==1048576 && requested.upBytes()==131072);
    assert(requested.activeDownloads()==1 && requested.activeSeeds()==2 && requested.activeTotal()==3);
    Limits malformed{std::numeric_limits<int>::max(),-1,-40,900};
    assert(malformed.downBytes()==1024000000 && malformed.upBytes()==0);
    assert(malformed.activeDownloads()==1 && malformed.activeSeeds()==50 && malformed.activeTotal()==51);
    TrackerEvidence observation;
    auto state=[&](char const* value){ assert(std::strcmp(observation.state(),value)==0); };
    state("unknown"); observation.pending=true; state("pending");
    observation.dns=true; state("dns"); observation.route=true; state("error");
    observation.success=true; state("mixed"); observation.dns=false; observation.route=false; state("responded");
    observation.success=false; observation.pending=false; observation.route=true; state("route");
    observation.error=true; state("error");
    std::cout << "PASS workload defaults, clamped values and passive tracker observations\n";
}
