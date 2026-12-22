#include "../Sources/TorrentBridge/NetworkInventory.hpp"
#include <cassert>
#include <iostream>

using tfnet::Guard; using tfnet::Interface; using tfnet::Inventory; using tfnet::Status;
static int checks;
static void check(bool ok, char const* msg) {
    if (!ok) { std::cerr << "FAIL " << msg << "\n"; std::exit(1); }
    ++checks;
    std::cout << "PASS " << msg << "\n";
}
static Guard selected(Interface const& adapter) {
    Guard guard; guard.selected = true; guard.name = adapter.name; guard.signature = adapter.signature();
    return guard;
}
int main() {
    Interface adapter{"utun77", 42, {"192.0.2.10", "2001:db8::a"}};
    Inventory good{true, {adapter, {"en0", 6, {"192.0.2.11"}}}};
    Guard automatic;
    check(automatic.observe({}) == Status::automatic && !automatic.blocked(), "automatic route remains available when local inventory unavailable");
    check(automatic.listen(51413) == "0.0.0.0:51413,[::]:51413" && automatic.outgoing().empty(), "automatic route uses ordinary dual-stack settings");
    auto guard = selected(adapter);
    check(guard.observe(good) == Status::bound && !guard.blocked(), "confirmed dual stack adapter is selected");
    check(guard.listen(54987) == "utun77:54987" && guard.outgoing() == "utun77", "selected adapter does not generate wildcard addresses");
    Inventory reordered = good; std::reverse(reordered.interfaces[0].addresses.begin(), reordered.interfaces[0].addresses.end());
    reordered.interfaces[0].addresses.push_back("192.0.2.10");
    check(guard.observe(reordered) == Status::bound, "address ordering and duplicate records are harmless");
    check(guard.observe({true, {good.interfaces[1]}}) == Status::missing && guard.blocked(), "removal pauses selected session even if Wi-Fi is available");
    check(guard.listen(51413).empty() && guard.outgoing() == "utun77", "blocked profile removes listen sockets and does not fall back to auto");
    check(guard.observe(good) == Status::missing && guard.latched, "same-name reconnect never silently resumes");
    guard = selected(adapter);
    Inventory changed = good; changed.interfaces[0].index++;
    check(guard.observe(changed) == Status::changed, "recycled adapter name with different index is blocked");
    guard = selected(adapter); changed = good; changed.interfaces[0].addresses = {"192.0.2.10"};
    check(guard.observe(changed) == Status::changed, "IPv6 loss is an address change");
    guard = selected(adapter); changed = good; changed.interfaces[0].addresses = {"192.0.2.12", "2001:db8::a"};
    check(guard.observe(changed) == Status::changed, "IPv4 address change is not accepted without confirmation");
    Interface ipv6{"utun5", 18, {"2001:db8::e"}};
    guard = selected(ipv6);
    check(guard.observe({true, {ipv6}}) == Status::bound, "IPv6-only interfaces allowed");
    guard = selected(adapter);
    check(guard.observe({}) == Status::unavailable && guard.blocked(), "inventory failure blocks selected session");
    guard = selected(adapter); guard.signature.clear();
    check(guard.observe(good) == Status::unconfirmed, "missing stored confirmation blocks");
    guard = selected(adapter); guard.name = "utun0,0.0.0.0";
    check(guard.observe(good) == Status::unconfirmed && guard.outgoing() == "tf-not-selected" && guard.listen(51413).empty(), "configuration injection rejected");
    guard = selected(adapter);
    Interface noAddress = adapter; noAddress.addresses.clear();
    check(guard.observe({true, {noAddress}}) == Status::missing, "up adapter without usable address is blocked");
    check(selected(adapter).observe(good) == Status::bound, "explicit new session can re-confirm unchanged adapter");
    std::cout << "ALL " << checks << " NETWORK PROFILE CHECKS PASSED\n";
}
