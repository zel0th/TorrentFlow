#import <Foundation/Foundation.h>
#include "TorrentBridge.h"
#include "NetworkInventory.hpp"
#include "WorkloadOptions.hpp"
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/write_resume_data.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/announce_entry.hpp>
#include <boost/asio/error.hpp>
#include <libtorrent/version.hpp>
#include <libtorrent/peer_info.hpp>
#if __has_include("GeoIP.hpp")
#include "GeoIP.hpp"
#endif
#include <libtorrent/hex.hpp>
#include <filesystem>
#include <fstream>
#include <map>
#include <memory>
#include <deque>
#include <chrono>
#include <thread>
#include <algorithm>
#include <functional>
#include <set>
#include <cctype>
#include <limits>
#include <tuple>

namespace lt = libtorrent;
namespace path = std::filesystem;
static NSString *ns(std::string const& s) { return [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding] ?: @"�"; }
static char *json(id obj) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    if (!data) return strdup("{\"ok\":false,\"error\":\"JSON encoding failed\"}");
    return strndup((const char *)data.bytes, data.length);
}
static char *ok() { return json(@{@"ok":@YES}); }
static char *failure(std::string const& message) { return json(@{@"ok":@NO, @"error":ns(message)}); }
static bool isTrackerDNSError(lt::error_code const& error) {
    return error == boost::asio::error::host_not_found
        || error == boost::asio::error::host_not_found_try_again
        || error == boost::asio::error::no_data
        || error == boost::asio::error::no_recovery;
}

static bool isTrackerRouteError(lt::error_code const& error) {
    return error == boost::asio::error::host_unreachable
        || error == boost::asio::error::network_unreachable
        || error == boost::asio::error::network_down;
}
static void applyWorkload(lt::settings_pack& p, tfwork::Limits const& limits) {
    p.set_int(lt::settings_pack::download_rate_limit, limits.downBytes());
    p.set_int(lt::settings_pack::upload_rate_limit, limits.upBytes());
    p.set_int(lt::settings_pack::active_downloads, limits.activeDownloads());
    p.set_int(lt::settings_pack::active_seeds, limits.activeSeeds());
    p.set_int(lt::settings_pack::active_limit, limits.activeTotal());
    p.set_bool(lt::settings_pack::dont_count_slow_torrents, false);
    p.set_int(lt::settings_pack::auto_manage_interval, 5);
}
static const char* trackerState(lt::announce_entry const& tracker) {
    tfwork::TrackerEvidence evidence;
    for (auto const& endpoint : tracker.endpoints) {
        if (!endpoint.enabled) continue;
        for (auto const& hash : endpoint.info_hashes) {
            evidence.pending |= hash.updating;
            if (hash.last_error) {
                if (isTrackerDNSError(hash.last_error)) evidence.dns = true;
                else if (isTrackerRouteError(hash.last_error)) evidence.route = true;
                else evidence.error = true;
            } else if (hash.start_sent) evidence.success = true;
        }
    }
    return evidence.state();
}
static bool trackerHasFailure(lt::announce_entry const& tracker, bool (*predicate)(lt::error_code const&)) {
    bool failed = false;
    for (auto const& endpoint : tracker.endpoints) {
        for (auto const& hash : endpoint.info_hashes) {
            if (hash.start_sent && !hash.last_error) return false;
            failed |= predicate(hash.last_error);
        }
    }
    return failed;
}
struct Entry {
    std::string id;
    bool draft = true;
    lt::add_torrent_params params;
    lt::torrent_handle handle;
    bool removing = false;
};
struct LogRecord {
    std::uint64_t id;
    double timestamp;
    std::string level, message, torrentID;
    std::string dnsTracker;
    int occurrences = 1;
};
struct Engine {
    std::unique_ptr<lt::session> session;
    std::map<std::string, Entry> entries;
    std::string state, staging;
    double ratioLimit = 0;
    const bool usesSOCKS5;
    tfnet::Guard route;
    std::chrono::steady_clock::time_point lastRouteCheck{};
    void restrictNetwork(lt::settings_pack& cfg, int port) {
        if (!route.selected) return;
        cfg.set_str(lt::settings_pack::outgoing_interfaces, route.outgoing());
        cfg.set_str(lt::settings_pack::listen_interfaces, route.listen(port));
        // Keep local discovery and router mappings off for a chosen interface.
        cfg.set_bool(lt::settings_pack::enable_lsd, false);
        cfg.set_bool(lt::settings_pack::enable_upnp, false);
        cfg.set_bool(lt::settings_pack::enable_natpmp, false);
        if (route.blocked()) {
            cfg.set_bool(lt::settings_pack::enable_dht, false);
            cfg.set_bool(lt::settings_pack::enable_incoming_tcp, false);
            cfg.set_bool(lt::settings_pack::enable_outgoing_tcp, false);
            cfg.set_bool(lt::settings_pack::enable_incoming_utp, false);
            cfg.set_bool(lt::settings_pack::enable_outgoing_utp, false);
        }
    }
    void checkRoute() {
        if (!route.selected || route.blocked()) return;
        const auto now = std::chrono::steady_clock::now();
        if (now - lastRouteCheck < std::chrono::milliseconds(250)) return;
        lastRouteCheck = now;
        route.observe(tfnet::inventory());
        if (route.blocked()) {
            // A session pause does not change manually paused torrent flags.
            // Close listen sockets and disable outgoing connections/discovery as well.
            session->pause();
            lt::settings_pack blocked;
            restrictNetwork(blocked, 51413);
            session->apply_settings(blocked);
            log("warning", "Сетевой интерфейс изменился или отключён. Сеанс приостановлен.");
        }
    }
    std::deque<LogRecord> logs;
    std::uint64_t nextLogID = 1;
    std::size_t logBytes = 0;
    std::chrono::steady_clock::time_point lastDHTSave{};
    void log(std::string level, std::string message, std::string torrentID = {}, std::string dnsTracker = {}) {
        if(message.empty()) return;
        if(message.size()>4096) message.resize(4096);
        double now=std::chrono::duration<double>(std::chrono::system_clock::now().time_since_epoch()).count();
        if(!dnsTracker.empty()) {
            // Interface and protocol variants are one tracker failure in this burst.
            // Keep the first engine message as evidence, and count the repeated reports.
            for(auto it=logs.rbegin();it!=logs.rend() && now-it->timestamp<5;++it) {
                if(it->torrentID==torrentID && it->dnsTracker==dnsTracker) {
                    if(it->occurrences<std::numeric_limits<int>::max()) ++it->occurrences;
                    return;
                }
            }
        } else if(!logs.empty()) {
            auto const& last=logs.back();
            if(last.level==level && last.message==message && last.torrentID==torrentID && now-last.timestamp<5) return;
        }
        logBytes+=message.size()+torrentID.size()+dnsTracker.size();
        logs.push_back({nextLogID++,now,std::move(level),std::move(message),std::move(torrentID),std::move(dnsTracker)});
        while(logs.size()>2000 || logBytes>1024*1024) {
            logBytes-=logs.front().message.size()+logs.front().torrentID.size()+logs.front().dnsTracker.size(); logs.pop_front();
        }
    }
    std::vector<lt::alert*> drain() {
        checkRoute();
        std::vector<lt::alert*> alerts; session->pop_alerts(&alerts);
        for(auto const* a:alerts) {
            if(a->type()==lt::cache_flushed_alert::alert_type || a->type()==lt::file_prio_alert::alert_type) continue;
            std::string id;
            if(auto const* ta=dynamic_cast<lt::torrent_alert const*>(a)) {
                for(auto const& [key,value]:entries) if(value.handle==ta->handle) { id=key; break; }
            }
            std::string level=bool(a->category() & lt::alert_category::error)?"error":"info";
            if(a->type()==lt::tracker_warning_alert::alert_type || bool(a->category() & lt::alert_category::performance_warning)) level="warning";
            if(auto const* error=lt::alert_cast<lt::tracker_error_alert>(a);
               !id.empty() && error && isTrackerDNSError(error->error)) {
                log("error",error->message(),id,error->tracker_url());
                continue;
            }
            log(level,a->message(),id);
        }
        return alerts;
    }
    template<typename Expected> void waitFor(lt::torrent_handle const& handle, std::string const& operation, std::function<bool(Expected const&)> matches = {}) {
        auto deadline=std::chrono::steady_clock::now()+std::chrono::seconds(20);
        while(std::chrono::steady_clock::now()<deadline) {
            auto alerts=drain();
            for(auto const* a:alerts) {
                auto const* t=dynamic_cast<lt::torrent_alert const*>(a);
                if(!t || t->handle!=handle) continue;
                if(auto const* expected=lt::alert_cast<Expected>(a)) { if(!matches || matches(*expected)) return; }
                if(auto const* failed=lt::alert_cast<lt::storage_moved_failed_alert>(a)) throw std::runtime_error(failed->message());
                if(auto const* failed=lt::alert_cast<lt::file_error_alert>(a)) throw std::runtime_error(failed->message());
                if(auto const* failed=lt::alert_cast<lt::file_rename_failed_alert>(a)) throw std::runtime_error(failed->message());
            }
            session->wait_for_alert(std::chrono::milliseconds(50));
        }
        throw std::runtime_error("Превышено время ожидания: "+operation);
    }
    Engine(std::string s, std::string d, std::string const& proxyHost = {}, int proxyPort = 0,
           tfnet::Guard selectedRoute = {}, int interfacePort = 51413, tfwork::Limits workload = {},
           bool dht = true, bool lsd = true, bool mapping = true, bool encryption = false)
        : state(s), staging(d), usesSOCKS5(!proxyHost.empty()), route(std::move(selectedRoute)) {
        if (usesSOCKS5 && route.selected) throw std::runtime_error("Нельзя объединить SOCKS5 и привязку к интерфейсу.");
        if (route.selected) {
            route.observe(tfnet::inventory());
            lastRouteCheck = std::chrono::steady_clock::now();
        }
        path::create_directories(state);
        path::create_directories(staging);
        lt::settings_pack cfg;
        cfg.set_str(lt::settings_pack::user_agent, std::string("TorrentFlow/0.2.10 libtorrent/") + LIBTORRENT_VERSION);
        cfg.set_int(lt::settings_pack::alert_mask, lt::alert_category::error | lt::alert_category::status | lt::alert_category::storage | lt::alert_category::tracker | lt::alert_category::port_mapping | lt::alert_category::performance_warning);
        cfg.set_int(lt::settings_pack::alert_queue_size, 1000);
        cfg.set_int(lt::settings_pack::connections_limit, 400);
        cfg.set_str(lt::settings_pack::listen_interfaces,"0.0.0.0:"+std::to_string(interfacePort)+",[::]:"+std::to_string(interfacePort));
        applyWorkload(cfg, workload);
        cfg.set_bool(lt::settings_pack::enable_dht, dht);
        cfg.set_str(lt::settings_pack::dht_bootstrap_nodes,"dht.libtorrent.org:25401,router.bittorrent.com:6881,dht.transmissionbt.com:6881");
        cfg.set_bool(lt::settings_pack::enable_lsd, lsd);
        cfg.set_bool(lt::settings_pack::enable_upnp, mapping);
        cfg.set_bool(lt::settings_pack::enable_natpmp, mapping);
        cfg.set_int(lt::settings_pack::out_enc_policy,encryption?lt::settings_pack::pe_forced:lt::settings_pack::pe_enabled);
        cfg.set_int(lt::settings_pack::in_enc_policy,encryption?lt::settings_pack::pe_forced:lt::settings_pack::pe_enabled);
        // Try all user-provided trackers in parallel instead of waiting for a dead
        // first tracker/tier before a healthy fallback can reveal a metadata peer.
        cfg.set_bool(lt::settings_pack::announce_to_all_tiers, true);
        cfg.set_bool(lt::settings_pack::announce_to_all_trackers, true);
        if (usesSOCKS5) {
            cfg.set_int(lt::settings_pack::proxy_type, lt::settings_pack::socks5);
            cfg.set_str(lt::settings_pack::proxy_hostname, proxyHost);
            cfg.set_int(lt::settings_pack::proxy_port, proxyPort);
            cfg.set_bool(lt::settings_pack::proxy_hostnames, true);
            cfg.set_bool(lt::settings_pack::proxy_peer_connections, true);
            cfg.set_bool(lt::settings_pack::proxy_tracker_connections, true);
            // Set these before instantiating the session: restored jobs must never
            // open a direct route (including early discovery/mapping on startup).
            cfg.set_bool(lt::settings_pack::enable_dht, false);
            cfg.set_str(lt::settings_pack::dht_bootstrap_nodes, "");
            cfg.set_bool(lt::settings_pack::enable_lsd, false);
            cfg.set_bool(lt::settings_pack::enable_upnp, false);
            cfg.set_bool(lt::settings_pack::enable_natpmp, false);
            cfg.set_bool(lt::settings_pack::enable_incoming_tcp, false);
            cfg.set_bool(lt::settings_pack::enable_incoming_utp, false);
            cfg.set_bool(lt::settings_pack::enable_outgoing_utp, false);
        }
        // Constrain networking before creating the session and before restoring any torrent.
        restrictNetwork(cfg, interfacePort);
        lt::session_params initial(cfg);
        auto cache=path::path(state)/"dht.session";
        try {
            if(path::is_regular_file(cache) && path::file_size(cache)<=4*1024*1024) {
                std::ifstream in(cache,std::ios::binary);
                std::vector<char> bytes((std::istreambuf_iterator<char>(in)),{});
                auto previous=lt::read_session_params(bytes,lt::session_handle::save_dht_state);
                auto nodes=previous.dht_state.nodes.size()+previous.dht_state.nodes6.size();
                initial.dht_state=std::move(previous.dht_state);
                log("info","Восстановлен локальный кэш DHT: "+std::to_string(nodes)+" узлов");
            }
        } catch(std::exception const& ex) { log("warning",std::string("Кэш DHT не прочитан; используется обычный запуск: ")+ex.what()); }
        session = std::make_unique<lt::session>(std::move(initial));
        if (route.blocked()) {
            session->pause();
            log("warning", "Сетевой интерфейс не подтверждён. Сеанс приостановлен.");
        }
        log("info",std::string("TorrentFlow: движок libtorrent ")+LIBTORRENT_VERSION+" запущен");
#if __has_include("GeoIP.hpp")
        std::string geoPath;
        if(char const* custom=std::getenv("TORRENTFLOW_GEOIP_DB")) geoPath=custom;
        else if(NSString *bundlePath=[NSBundle.mainBundle pathForResource:@"GeoIP" ofType:@"bin"]) geoPath=bundlePath.UTF8String;
        if(geoPath.empty() || !tfgeo::load(geoPath)) log("warning","Локальная база стран IP недоступна; страны пиров не определяются");
#endif
        // Recreate the saved native queue order by adding resume records in order.
        // Missing or damaged auxiliary order is not authority to change pause flags.
        std::map<std::string,std::size_t> order;
        std::set<std::string> managedIDs;
        try {
            auto queueFile=path::path(state)/"queue.order";
            if(path::is_regular_file(queueFile)&&path::file_size(queueFile)<=1024*1024) {
                std::ifstream in(queueFile); std::string line;
                while(std::getline(in,line)&&order.size()<20000) {
                    if(line.size()<3||line.size()>130||line[1]!='\t'||(line[0]!='M'&&line[0]!='N')) continue;
                    auto id=line.substr(2);
                    if(order.emplace(id,order.size()).second && line[0]=='M') managedIDs.insert(id);
                }
            }
        } catch(...) { order.clear(); managedIDs.clear(); }
        std::vector<path::path> resumes;
        for(auto const& file:path::directory_iterator(state)) if(file.path().extension()==".resume") resumes.push_back(file.path());
        auto rank=[&](path::path const& p) { auto i=order.find(p.stem().string());return i==order.end()?std::numeric_limits<std::size_t>::max():i->second; };
        std::sort(resumes.begin(),resumes.end(),[&](auto const& a,auto const& b){auto ar=rank(a),br=rank(b);return ar==br?a<b:ar<br;});
        for (auto const& file:resumes) {
            try {
                std::ifstream in(file, std::ios::binary);
                std::vector<char> bytes((std::istreambuf_iterator<char>(in)), {});
                lt::error_code ec;
                auto p = lt::read_resume_data(bytes, ec);
                if (ec || p.save_path.empty()) { log("warning","Не удалось прочитать сохранённую задачу: "+file.filename().string()); continue; }
                // Both the resume flags and the auxiliary membership record must agree.
                // Missing ledger, interrupted writes, and legacy resume data never
                // turn a manually paused job into an automatically started job.
                auto id=file.stem().string();
                if(bool(p.flags & lt::torrent_flags::auto_managed)) {
                    p.flags |= lt::torrent_flags::paused;
                    if(!managedIDs.count(id)) {
                        p.flags &= ~lt::torrent_flags::auto_managed;
                        log("warning","Очередь не подтверждена; задача восстановлена на паузе",id);
                    }
                }
                auto h = session->add_torrent(p, ec);
                if (!ec) { entries.emplace(id, Entry{id, false, std::move(p), h}); log("info","Задача восстановлена",id); }
                else log("error","Не удалось восстановить задачу: "+ec.message());
            } catch (std::exception const& ex) { log("warning",std::string("Ошибка восстановления задачи: ")+ex.what()); }
        }
    }
    void writeResume(std::string const& id, lt::add_torrent_params const& p) {
        auto bytes=lt::write_resume_data_buf(p);
        auto target=path::path(state)/(id+".resume"); auto tmp=target; tmp+=".tmp";
        { std::ofstream out(tmp,std::ios::binary|std::ios::trunc); out.write(bytes.data(),bytes.size()); if(!out) throw std::runtime_error("Не удалось сохранить состояние загрузок"); }
        path::rename(tmp,target);
    }
    void restoreRemoval(Entry& item) {
        auto params=item.params;
        params.flags |= lt::torrent_flags::paused | lt::torrent_flags::duplicate_is_error;
        params.flags &= ~lt::torrent_flags::auto_managed;
        lt::error_code ec; auto h=session->add_torrent(params,ec);
        if(ec) throw std::runtime_error("Не удалось восстановить задачу после удаления: "+ec.message());
        item.handle=h; item.params=std::move(params); item.removing=false;
        h.force_recheck(); h.pause();
        log("warning","Удаление файлов не завершено; задача восстановлена на паузе",item.id);
    }
    void save() {
        std::vector<std::tuple<int,std::string,bool>> queueOrder;
        for (auto& [id,e]: entries) {
            if (e.draft || !e.handle.is_valid()) continue;
            auto p = e.handle.get_resume_data(lt::torrent_handle::save_info_dict);
            // The bridge serializes commands; preserve the most recent requested
            // priorities even while asynchronous part-file accounting catches up.
            if(!e.params.file_priorities.empty()) p.file_priorities=e.params.file_priorities;
            writeResume(id,p);
            auto position=static_cast<int>(e.handle.queue_position());
            bool const managed=bool(p.flags & lt::torrent_flags::auto_managed);
            if(position>=0 || managed) queueOrder.emplace_back(position<0?std::numeric_limits<int>::max():position,id,managed);
        }
        std::sort(queueOrder.begin(),queueOrder.end());
        {
            auto target=path::path(state)/"queue.order", tmp=path::path(state)/"queue.order.tmp";
            { std::ofstream out(tmp,std::ios::trunc); for(auto const& [position,id,managed]:queueOrder) out<<(managed?'M':'N')<<'\t'<<id<<'\n'; if(!out) throw std::runtime_error("Не удалось сохранить порядок очереди"); }
            path::rename(tmp,target);
        }
        auto now=std::chrono::steady_clock::now();
        if(now-lastDHTSave>=std::chrono::seconds(15)) {
            try {
                auto params=session->session_state(lt::session_handle::save_dht_state);
                auto bytes=lt::write_session_params_buf(params,lt::session_handle::save_dht_state);
                auto target=path::path(state)/"dht.session",tmp=path::path(state)/"dht.session.tmp";
                // A disabled/offline session must not replace a useful warm cache
                // with an empty routing table.
                if(!params.dht_state.nodes.empty()||!params.dht_state.nodes6.empty()||!path::exists(target)) {
                    {std::ofstream out(tmp,std::ios::binary|std::ios::trunc);out.write(bytes.data(),bytes.size());if(!out)throw std::runtime_error("ошибка записи");}
                    path::rename(tmp,target);
                }
                lastDHTSave=now;
            } catch(std::exception const& ex) { log("warning",std::string("Кэш DHT пока не сохранён: ")+ex.what()); }
        }
    }
};
static Engine& engine(TFEngine e) {
    if (!e) throw std::runtime_error("Движок недоступен");
    auto& result = *static_cast<Engine*>(e);
    result.checkRoute();
    return result;
}
static NSDictionary* inventoryJSON(tfnet::Inventory const& inventory) {
    NSMutableArray* adapters = [NSMutableArray array];
    for (auto const& adapter : inventory.interfaces) {
        NSMutableArray* addresses = [NSMutableArray array];
        for (auto const& address : adapter.addresses) [addresses addObject:ns(address)];
        [adapters addObject:@{@"name":ns(adapter.name), @"signature":ns(adapter.signature()), @"addresses":addresses}];
    }
    return @{@"available":@(inventory.available), @"interfaces":adapters};
}
static NSDictionary* routeJSON(Engine& e) {
    std::string status = e.usesSOCKS5 ? "proxy" : tfnet::statusName(e.route.status);
    return @{@"state":ns(status), @"interfaceName":ns(e.route.name), @"blocked":@(e.route.blocked()), @"dhtRunning":@(!e.route.blocked() && e.session->is_dht_running())};
}
static char *loggedFailure(TFEngine opaque,std::string const& message,std::string const& id={}) {
    if(opaque) static_cast<Engine*>(opaque)->log("error",message,id);
    return failure(message);
}
static Entry& entry(Engine& e, const char *id) { auto i=e.entries.find(id); if(i==e.entries.end()) throw std::runtime_error("Задача уже удалена"); return i->second; }
static std::shared_ptr<lt::torrent_info const> metadata(Entry const& e) { return e.handle.is_valid() ? e.handle.torrent_file() : e.params.ti; }
static std::string hashOf(lt::info_hash_t const& hashes) {
    return hashes.has_v2() ? lt::aux::to_hex(hashes.v2) : lt::aux::to_hex(hashes.v1);
}
static void validatePriorities(lt::torrent_info const& ti, const int *values, int count, std::vector<lt::download_priority_t>& result) {
    auto const& files=ti.files();
    if(count != files.num_files()) throw std::runtime_error("Список файлов изменился. Повторите выбор.");
    bool any=false;
    for(int i=0;i<count;++i) {
        lt::file_index_t ix(i);
        bool excluded=files.pad_file_at(ix) || bool(files.file_flags(ix) & lt::file_storage::flag_symlink);
        int value=excluded?0:values[i];
        if(value!=0 && value!=1 && value!=4 && value!=7) throw std::runtime_error("Неверный приоритет файла");
        result.push_back(lt::download_priority_t(value)); any|=value>0;
    }
    if(!any) throw std::runtime_error("Выберите хотя бы один файл");
}
using RenameMap=std::map<lt::file_index_t,std::string>;
static RenameMap effectiveRenames(Entry const& item,lt::torrent_info const& ti) {
    if(item.handle.is_valid()) return item.handle.get_renamed_files().export_filenames(ti.files());
    return item.params.renamed_files;
}
static std::string filePath(lt::file_storage const& files,lt::file_index_t index,RenameMap const& renames) {
    auto found=renames.find(index);return found==renames.end()?files.file_path(index):found->second;
}
static std::string foldedPath(std::string const& input) {
    NSString *canonical=[ns(input) precomposedStringWithCanonicalMapping];
    return std::string([[canonical stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]] UTF8String]);
}
static void safeRelativePath(path::path const& value) {
    if(value.empty()||value.is_absolute()) throw std::runtime_error("Недопустимый путь файла в торренте");
    for(auto const& component:value) if(component==".."||component=="."||component.empty()) throw std::runtime_error("Недопустимый путь файла в торренте");
}
static path::file_status checkedStatus(path::path const& file) {
    std::error_code error;auto status=path::symlink_status(file,error);
    if(error && error!=std::errc::no_such_file_or_directory) throw std::runtime_error("Не удалось проверить путь: "+error.message());
    return status;
}
static RenameMap renamePlan(lt::torrent_info const& ti,RenameMap const& before,char const* input,path::path const& destination) {
    auto const& files=ti.files();RenameMap result=before;
    std::size_t length=input?strlen(input):0;
    if(length>1024*1024) throw std::runtime_error("Слишком большой список имён файлов");
    NSData *bytes=[NSData dataWithBytes:input?input:"{}" length:input?length:2];
    id object=[NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
    if(![object isKindOfClass:NSDictionary.class]) throw std::runtime_error("Имена файлов должны быть словарём индексов и новых имён");
    NSDictionary *names=object;
    if(names.count>std::size_t(files.num_files())) throw std::runtime_error("Неверное количество имён файлов");
    for(id key in names) {
        if(![key isKindOfClass:NSString.class]||![names[key] isKindOfClass:NSString.class]) throw std::runtime_error("Неверный индекс или имя файла");
        std::string text=[key UTF8String];
        if([key rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound||text.size()!=[key lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) throw std::runtime_error("Неверный индекс файла");
        if(text.empty()||!std::all_of(text.begin(),text.end(),[](unsigned char c){return c>='0'&&c<='9';})||(text.size()>1&&text.front()=='0')) throw std::runtime_error("Неверный индекс файла");
        auto number=std::stoull(text);if(number>=std::size_t(files.num_files())) throw std::runtime_error("Индекс файла вне списка торрента");
        lt::file_index_t index(static_cast<int>(number));
        if(files.pad_file_at(index)||bool(files.file_flags(index)&lt::file_storage::flag_symlink)) throw std::runtime_error("Служебные файлы и символьные ссылки нельзя переименовывать");
        NSString *name=[names[key] precomposedStringWithCanonicalMapping];
        auto value=std::string([name UTF8String]);
        if(value.empty()||value=="."||value==".."||value.find('/')!=std::string::npos||value.find('\\')!=std::string::npos||value.find(':')!=std::string::npos||[name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound||[name lengthOfBytesUsingEncoding:NSUTF8StringEncoding]>255) throw std::runtime_error("Введите имя файла без разделителей пути, управляющих символов и точек . или ..");
        auto relative=path::path(files.file_path(index)).parent_path()/value;
        if(relative.string()==files.file_path(index)) result.erase(index);else result[index]=relative.string();
    }
    std::set<std::string> fileKeys,directoryKeys;
    for(auto index:files.file_range()) {
        // Padding files are virtual piece-alignment gaps. Hybrid torrents may
        // legitimately repeat the same .pad/<size> path; no file is stored there.
        if(files.pad_file_at(index)) continue;
        auto relative=path::path(filePath(files,index,result));safeRelativePath(relative);
        auto key=foldedPath(relative.generic_string());
        if(!fileKeys.insert(key).second) throw std::runtime_error("Два файла имеют одинаковое имя с учётом регистра и Unicode");
        for(auto parent=relative.parent_path();!parent.empty();parent=parent.parent_path()) directoryKeys.insert(foldedPath(parent.generic_string()));
        auto current=destination;
        for(auto const& component:relative.parent_path()) {
            current/=component;auto status=checkedStatus(current);
            if(path::is_symlink(status)) throw std::runtime_error("Папка файла содержит символьную ссылку");
            if(path::exists(status)&&!path::is_directory(status)) throw std::runtime_error("Вместо папки назначения уже существует файл");
        }
        auto status=checkedStatus(destination/relative);
        if(path::is_symlink(status)) throw std::runtime_error("Вместо файла назначения находится символьная ссылка");
        if(path::exists(status)&&!path::is_regular_file(status)) throw std::runtime_error("Путь файла назначения уже занят");
        bool renamed=filePath(files,index,before)!=relative.string();
        if(renamed&&path::exists(status)) throw std::runtime_error("Файл с новым именем уже существует в папке назначения");
    }
    for(auto const& key:fileKeys) if(directoryKeys.count(key)) throw std::runtime_error("Имя файла совпадает с именем папки торрента");
    return result;
}
static std::string normalizedTracker(NSString *input) {
    if(![input isKindOfClass:NSString.class]) throw std::runtime_error("Трекер должен быть строкой URL");
    NSString *value=[input stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(value.length==0||[value lengthOfBytesUsingEncoding:NSUTF8StringEncoding]>4096||[value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound||[value rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location!=NSNotFound) throw std::runtime_error("Неверный URL трекера");
    NSURLComponents *parts=[NSURLComponents componentsWithString:value];
    NSString *scheme=parts.scheme.lowercaseString;
    if(!parts||!([scheme isEqual:@"http"]||[scheme isEqual:@"https"]||[scheme isEqual:@"udp"])||parts.host.length==0||parts.fragment!=nil) throw std::runtime_error("Поддерживаются URL трекеров http://, https:// и udp:// без фрагментов");
    if(parts.port&&(parts.port.longLongValue<1||parts.port.longLongValue>65535)) throw std::runtime_error("Порт трекера должен быть от 1 до 65535");
    if([scheme isEqual:@"udp"]&&!parts.port) throw std::runtime_error("Для UDP-трекера укажите порт");
    parts.scheme=scheme;parts.host=parts.host.lowercaseString;
    if(([scheme isEqual:@"http"]&&parts.port.intValue==80)||([scheme isEqual:@"https"]&&parts.port.intValue==443)) parts.port=nil;
    if(!parts.URL) throw std::runtime_error("Неверный URL трекера");
    return std::string(parts.URL.absoluteString.UTF8String);
}

extern "C" {
TFEngine tf_create_with_workload(const char *state, const char *staging, const char *proxyHost, int proxyPort,
                                 const char *interfaceName, const char *signature, int interfaceEnabled, int port,
                                 int downKiB, int upKiB, int downloads, int seeds,
                                 int dht, int lsd, int mapping, int encryption) {
    if(port<1024 || port>65535 || (proxyHost && *proxyHost && (interfaceEnabled || proxyPort<1 || proxyPort>65535))) return nullptr;
    try {
        tfnet::Guard route;
        route.selected = interfaceEnabled != 0; route.name = interfaceName?interfaceName:""; route.signature = signature?signature:"";
        return new Engine(state,staging,proxyHost?proxyHost:"",proxyPort,std::move(route),port,{downKiB,upKiB,downloads,seeds},dht!=0,lsd!=0,mapping!=0,encryption!=0);
    } catch(...) { return nullptr; }
}
TFEngine tf_create(const char *state, const char *staging) { try { return new Engine(state, staging); } catch (...) { return nullptr; } }
TFEngine tf_create_with_proxy(const char *state, const char *staging, const char *host, int port) {
    if (!host || !*host || port < 1 || port > 65535) return nullptr;
    try { return new Engine(state, staging, host, port); } catch (...) { return nullptr; }
}
TFEngine tf_create_with_interface(const char *state, const char *staging, const char *name, const char *signature, int port) {
    if (port < 1024 || port > 65535) return nullptr;
    try {
        tfnet::Guard guard;
        guard.selected = true; guard.name = name ? name : ""; guard.signature = signature ? signature : "";
        return new Engine(state, staging, {}, 0, std::move(guard), port);
    } catch (...) { return nullptr; }
}
char *tf_network_interfaces(void) {
    @autoreleasepool { try { return json(@{@"ok":@YES, @"inventory":inventoryJSON(tfnet::inventory())}); }
    catch (std::exception const& ex) { return failure(ex.what()); } }
}
void tf_poll_network(TFEngine opaque) {
    if (!opaque) return;
    @autoreleasepool { try { engine(opaque); } catch (...) {} }
}
void tf_destroy(TFEngine opaque) { if(!opaque)return; auto e=static_cast<Engine*>(opaque); try{e->save();}catch(...){} delete e; }
const char *tf_version(void) { return LIBTORRENT_VERSION; }
void tf_free(char *s) { free(s); }
char *tf_stage(TFEngine opaque, const char *source) {
    @autoreleasepool { try {
        auto& e=engine(opaque);
        Entry item; item.id=std::string([NSUUID.UUID.UUIDString UTF8String]);
        std::string src(source);
        lt::error_code ec;
        if(src.rfind("magnet:?",0)==0) {
            item.params=lt::parse_magnet_uri(src,ec);
            if(ec) return loggedFailure(opaque,"Некорректная magnet-ссылка: " + ec.message());
        } else {
            if(!path::is_regular_file(src)) return loggedFailure(opaque,"Торрент-файл не найден");
            if(path::file_size(src)>64*1024*1024) return loggedFailure(opaque,"Торрент-файл превышает 64 МБ");
            item.params=lt::load_torrent_file(src);
        }
        auto hashes=item.params.ti?item.params.ti->info_hashes():item.params.info_hashes;
        for(auto const& [id,old]:e.entries) {
            auto oldHash=old.handle.is_valid()?old.handle.info_hashes():(old.params.ti?old.params.ti->info_hashes():old.params.info_hashes);
            if((hashes.has_v1() && oldHash.has_v1() && hashes.v1==oldHash.v1) || (hashes.has_v2() && oldHash.has_v2() && hashes.v2==oldHash.v2)) return loggedFailure(opaque,"Этот торрент уже добавлен или открыт в окне выбора");
        }
        if(!item.params.ti) {
            // Defense in depth: no file payload may be requested during metadata discovery.
            item.params.save_path=(path::path(e.staging)/item.id).string();
            item.params.flags &= ~(lt::torrent_flags::paused | lt::torrent_flags::auto_managed | lt::torrent_flags::default_dont_download);
            // upload_mode prohibits every payload piece request. Keep normal
            // default priorities so the draft is not logically "finished": zero
            // priorities cause libtorrent to discard seed connection candidates.
            item.params.flags |= lt::torrent_flags::upload_mode | lt::torrent_flags::duplicate_is_error;
            item.params.file_priorities.clear();
            item.handle=e.session->add_torrent(item.params,ec);
            if(ec) return loggedFailure(opaque,ec.message());
            // Begin both supplied-tracker and DHT discovery immediately. The flags
            // above still prohibit payload requests until the user's confirmation.
            if (!e.route.blocked()) {
                item.handle.force_reannounce(0,lt::torrent_handle::high_priority);
                item.handle.force_dht_announce();
                item.handle.force_lsd_announce();
            }
        }
        auto id=item.id; e.entries.emplace(id,std::move(item)); e.log("info",src.rfind("magnet:?",0)==0?"Magnet открыт: получение метаданных без загрузки содержимого":"Торрент открыт: ожидание выбора файлов",id);
        return json(@{@"ok":@YES,@"id":ns(id)});
    } catch(std::exception const& ex) { return loggedFailure(opaque,ex.what()); } }
}
char *tf_snapshot_scoped(TFEngine opaque, const char *selected) {
    @autoreleasepool { try {
        auto& e=engine(opaque);
        e.drain();
        NSMutableArray *items=[NSMutableArray array];
        for(auto& [id,item]:e.entries) {
            auto ti=metadata(item);
            auto h=item.handle;
            lt::torrent_status s;
            if(h.is_valid()) s=h.status();
            else if(item.removing) { s.flags|=lt::torrent_flags::paused; s.save_path=item.params.save_path; }
            // Keep the live metadata handle in upload_mode so discovered peers survive confirmation.
            // upload_mode prevents all payload requests, even with normal priorities.
            std::string name=ti?ti->name():s.name;
            if(name.empty()) name=item.params.name.empty()?"Magnet · получение метаданных":item.params.name;
            bool paused=(h.is_valid() || item.removing) && bool(s.flags & lt::torrent_flags::paused);
            std::string phase="metadata";
            if(ti) {
                if(item.draft) phase="ready";
                else if(s.errc) phase="error";
                else if(paused) phase="paused";
                else if(s.state==lt::torrent_status::checking_files || s.state==lt::torrent_status::checking_resume_data) phase="checking";
                else if(s.is_finished) phase="seeding";
                else phase="downloading";
            }
            double ratio=s.all_time_download>0?double(s.all_time_upload)/s.all_time_download:0;
            if(!item.draft && !paused && s.is_finished && e.ratioLimit>0 && ratio>=e.ratioLimit) {
                h.unset_flags(lt::torrent_flags::auto_managed); h.pause();
            }
            NSMutableArray *files=[NSMutableArray array];
            if(ti && (!selected || item.draft || id==selected)) {
                auto const& f=ti->files();
                std::vector<std::int64_t> progress;
                std::vector<lt::download_priority_t> priorities;
                if(h.is_valid()) { h.file_progress(progress); priorities=h.get_file_priorities(); }
                else if(item.removing) priorities=item.params.file_priorities;
                if(!item.draft && item.params.file_priorities.size()==std::size_t(f.num_files())) priorities=item.params.file_priorities;
                auto renames=effectiveRenames(item,*ti);
                for(int i=0;i<f.num_files();++i) {
                    lt::file_index_t ix(i);
                    bool pad=f.pad_file_at(ix), link=bool(f.file_flags(ix) & lt::file_storage::flag_symlink);
                    int p=pad||link?0:(!item.draft && i<int(priorities.size())?int(static_cast<std::uint8_t>(priorities[i])):4);
                    [files addObject:@{@"index":@(i),@"path":ns(filePath(f,ix,renames)),@"originalPath":ns(f.file_path(ix)),@"size":@(f.file_size(ix)),@"done":@(i<int(progress.size())?progress[i]:0),@"priority":@(p),@"padding":@(pad),@"symlink":@(link)}];
                }
            }
            NSMutableArray *trackers=[NSMutableArray array];
            NSMutableArray *dnsFailedTrackers=[NSMutableArray array];
            NSMutableArray *routeFailedTrackers=[NSMutableArray array];
            NSMutableArray *trackerObservations=[NSMutableArray array];
            std::set<std::string> seenDNS, seenRoute;
            if(h.is_valid()) for(auto const& t:h.trackers()) {
                [trackers addObject:ns(t.url)];
                if((!selected || id==selected) && trackerObservations.count<200) [trackerObservations addObject:@{@"url":ns(t.url), @"state":ns(trackerState(t))}];
                if(trackerHasFailure(t, isTrackerDNSError) && seenDNS.insert(t.url).second) [dnsFailedTrackers addObject:ns(t.url)];
                if(trackerHasFailure(t, isTrackerRouteError) && seenRoute.insert(t.url).second) [routeFailedTrackers addObject:ns(t.url)];
            }
            else for(auto const& t:item.params.trackers) [trackers addObject:ns(t)];
            bool const dhtEligible=h.is_valid() && !(s.flags & lt::torrent_flags::disable_dht) && (!ti || !ti->priv());
            bool const dhtAvailable=dnsFailedTrackers.count>0 && dhtEligible && !e.route.blocked() && e.session->is_dht_running();
            // Discovery precedes the handshake. Keep the inspector's connected
            // peer count separate from the addresses known to this draft.
            bool const hasKnownPeers = item.draft && !ti && (s.list_peers > 0 || s.num_peers > 0);
            [items addObject:@{@"id":ns(id),@"draft":@(item.draft),@"name":ns(name),@"phase":ns(phase),@"hasMetadata":@(ti!=nullptr),@"hasKnownPeers":@(hasKnownPeers),@"size":@(ti?ti->total_size():0),@"wanted":@(s.total_wanted),@"done":@(s.total_wanted_done),@"downloadRate":@(e.route.blocked()?0:s.download_payload_rate),@"uploadRate":@(e.route.blocked()?0:s.upload_payload_rate),@"downloaded":@(s.all_time_download),@"uploaded":@(s.all_time_upload),@"peers":@(s.num_peers),@"seeds":@(s.num_seeds),@"ratio":@(ratio),@"destination":ns(s.save_path),@"error":ns(s.errc?s.errc.message():""),@"hash":ns(hashOf(h.is_valid()?h.info_hashes():item.params.ti->info_hashes())),@"files":files,@"trackers":trackers,@"dnsFailedTrackers":dnsFailedTrackers,@"routeFailedTrackers":routeFailedTrackers,@"networkPaused":@(e.route.blocked() && (!paused || bool(s.flags & lt::torrent_flags::auto_managed)) && (h.is_valid())),@"dhtAvailable":@(dhtAvailable),@"dhtEligible":@(dhtEligible),@"trackerObservations":trackerObservations,@"autoManaged":@(!item.draft && h.is_valid() && bool(s.flags & lt::torrent_flags::auto_managed)),@"queuePosition":@(h.is_valid()?int(s.queue_position):-1)}];
        }
        return json(@{@"ok":@YES,@"items":items,@"network":routeJSON(e)});
    } catch(std::exception const& ex) { return loggedFailure(opaque,ex.what()); } }
}
char *tf_snapshot(TFEngine opaque) { return tf_snapshot_scoped(opaque,nullptr); }
char *tf_commit(TFEngine opaque,const char *id,const char *destination,const int *values,int count,int start) {
    return tf_commit_with_names(opaque,id,destination,values,count,start,"{}");
}
char *tf_commit_with_names(TFEngine opaque,const char *id,const char *destination,const int *values,int count,int start,const char *jsonNames) {
    @autoreleasepool { try {
        auto& e=engine(opaque); auto& item=entry(e,id);
        if(!item.draft) return loggedFailure(opaque,"Задача уже добавлена");
        if(start<0||start>2) return loggedFailure(opaque,"Неверный режим запуска");
        bool const queued=start==2;
        auto ti=metadata(item); if(!ti) return loggedFailure(opaque,"Дождитесь списка файлов magnet-ссылки");
        std::vector<lt::download_priority_t> priorities; validatePriorities(*ti,values,count,priorities);
        path::path dest(destination);
        if(!dest.is_absolute()) return loggedFailure(opaque,"Выберите абсолютный путь папки загрузки");
        auto originalRenames=effectiveRenames(item,*ti);
        auto renames=renamePlan(*ti,originalRenames,jsonNames,dest); // Validate every name before any mutation.
        path::create_directories(dest);
        if(!path::is_directory(dest) || access(destination,W_OK)!=0) return loggedFailure(opaque,"Папка недоступна для записи");
        if(item.handle.is_valid()) {
            // Preserve discovered peers. Apply all names while payload is prohibited,
            // before switching to the user's folder or enabling file priorities.
            auto handle=item.handle;
            auto rollback=handle.get_resume_data(lt::torrent_handle::save_info_dict);
            try {
                handle.clear_error();
                handle.set_flags(lt::torrent_flags::upload_mode);
                for(auto index:ti->files().file_range()) {
                    auto target=filePath(ti->files(),index,renames);
                    if(target==filePath(ti->files(),index,originalRenames)) continue;
                    e.drain();handle.rename_file(index,target);
                    e.waitFor<lt::file_renamed_alert>(handle,"переименование файла",[&](auto const& alert) { return alert.index==index&&std::string(alert.new_name())==target; });
                }
                e.drain();
                bool existing=false;
                for(auto index:ti->files().file_range()) if(path::exists(dest/filePath(ti->files(),index,renames))) { existing=true; break; }
                handle.move_storage(dest.string(),lt::move_flags_t::reset_save_path_unchecked);
                e.waitFor<lt::storage_moved_alert>(handle,"перемещение в папку загрузки",[&](auto const& alert) { return path::weakly_canonical(alert.storage_path())==path::weakly_canonical(dest); });
                handle.prioritize_files(priorities);
                e.waitFor<lt::file_prio_alert>(handle,"применение приоритетов файлов",[&](auto const&) { return handle.get_file_priorities()==priorities; });
                if(existing) { handle.force_recheck(); e.log("info","Найдены существующие файлы; выполняется проверка перед загрузкой",item.id); }
                // Snapshot the complete mapping before opening the payload gate.
                auto committed=handle.get_resume_data(lt::torrent_handle::save_info_dict);
                committed.file_priorities=priorities;
                committed.flags &= ~(lt::torrent_flags::upload_mode|lt::torrent_flags::default_dont_download|lt::torrent_flags::auto_managed);
                if(start==1) committed.flags &= ~lt::torrent_flags::paused; else committed.flags |= lt::torrent_flags::paused;
                if(queued) committed.flags |= lt::torrent_flags::auto_managed;
                if(start!=1) handle.pause();
                handle.unset_flags(lt::torrent_flags::upload_mode | lt::torrent_flags::default_dont_download | lt::torrent_flags::auto_managed);
                if(queued) handle.set_flags(lt::torrent_flags::auto_managed);
                else if(start==1) handle.resume();
                item.params=std::move(committed); item.draft=false;
                e.log("info",queued?"Загрузка передана в очередь":start==1?"Magnet подтверждён: загрузка начата, найденные пиры сохранены":"Magnet подтверждён: добавлено на паузе",item.id);
            } catch(...) {
                if(item.draft) {
                    // A failed preflight must leave a reusable metadata-only draft.
                    // Recreate in its private staging folder; never rename any existing
                    // files in the user's destination during rollback.
                    try {
                        handle.set_flags(lt::torrent_flags::upload_mode);handle.pause();
                        e.session->remove_torrent(handle);item.handle={};
                        rollback.flags &= ~(lt::torrent_flags::paused|lt::torrent_flags::auto_managed|lt::torrent_flags::default_dont_download);
                        rollback.flags |= lt::torrent_flags::upload_mode|lt::torrent_flags::duplicate_is_error;
                        rollback.file_priorities.assign(ti->files().num_files(),lt::default_priority);
                        item.params=rollback;
                        lt::error_code ec;item.handle=e.session->add_torrent(rollback,ec);
                        if(ec)e.log("warning","Метаданные сохранены, но сетевое восстановление черновика не удалось: "+ec.message(),item.id);
                    } catch(std::exception const& ex) {e.log("error",std::string("Не удалось восстановить черновик: ")+ex.what(),item.id);}
                }
                throw;
            }
        } else {
            auto p=item.params;
            p.ti=std::make_shared<lt::torrent_info>(*ti);p.save_path=dest.string();p.file_priorities=priorities;p.renamed_files=renames;
            p.flags &= ~(lt::torrent_flags::auto_managed | lt::torrent_flags::upload_mode | lt::torrent_flags::default_dont_download);
            p.flags |= lt::torrent_flags::paused | lt::torrent_flags::duplicate_is_error;
            if(queued) p.flags |= lt::torrent_flags::auto_managed;
            lt::error_code ec;auto handle=e.session->add_torrent(p,ec);
            if(ec) return loggedFailure(opaque,ec.message(),item.id);
            item.handle=handle;item.params=std::move(p);item.draft=false;
            if(start==1) handle.resume();
            e.log("info",queued?"Загрузка передана в очередь":start==1?"Загрузка подтверждена и запущена":"Загрузка добавлена на паузе",item.id);
        }
        if(renames!=originalRenames) e.log("info","Применены пользовательские имена файлов до начала загрузки",item.id);
        try {e.save();}catch(std::exception const& ex){e.log("warning",std::string("Загрузка добавлена, но состояние пока не сохранено: ")+ex.what(),item.id);}
        return ok();
    } catch(std::exception const& ex) { return loggedFailure(opaque,ex.what(),id?id:""); } }
}
char *tf_command(TFEngine opaque,const char *id,const char *command) {
    @autoreleasepool { try {
        auto& e=engine(opaque); auto& item=entry(e,id); std::string cmd(command);
        if(cmd=="finalize-remove") {
            if(!item.removing) return loggedFailure(opaque,"Удаление файлов не было подготовлено",item.id);
            path::remove(path::path(e.state)/(item.id+".resume"));
            e.log("info","Загрузка и её файлы удалены в Корзину",item.id); e.entries.erase(id); return ok();
        }
        if(cmd=="restore-remove") {
            if(item.removing) e.restoreRemoval(item);
            return ok();
        }
        if(cmd=="prepare-remove") {
            if(item.draft) return loggedFailure(opaque,"Сначала подтвердите задачу",item.id);
            if(item.removing) return ok();
            auto handle=item.handle;
            auto params=handle.get_resume_data(lt::torrent_handle::save_info_dict);
            if(!item.params.file_priorities.empty())params.file_priorities=item.params.file_priorities;
            params.flags |= lt::torrent_flags::paused;
            params.flags &= ~lt::torrent_flags::auto_managed;
            e.writeResume(item.id,params); // Fail safely while the original task still exists.
            item.params=std::move(params); item.removing=true;
            e.drain(); e.session->remove_torrent(handle);
            // In libtorrent 2.1 async_stop_torrent completes through on_torrent_aborted(),
            // which releases m_storage and posts torrent_removed_alert. cache_flushed_alert
            // is not posted on this normal removal path (only on explicit flush/legacy paths).
            try { e.waitFor<lt::torrent_removed_alert>(handle,"освобождение файлов перед перемещением в Корзину"); }
            catch(...) { item.handle={}; try { e.restoreRemoval(item); } catch(std::exception const& ex) { e.log("error",ex.what(),item.id); } throw; }
            item.handle={};
            e.log("info","Файлы освобождены; сохранено состояние для восстановления при ошибке Корзины",item.id); return ok();
        }
        if(cmd=="cancel" || cmd=="remove") {
            bool draft=item.draft;
            if(cmd=="cancel" && !draft) return loggedFailure(opaque,"Нельзя отменить подтверждённую задачу");
            if(item.handle.is_valid()) e.session->remove_torrent(item.handle);
            if(!draft) path::remove(path::path(e.state)/(item.id+".resume"));
            e.log("info",cmd=="cancel"?"Добавление отменено":"Задача удалена из списка; файлы сохранены",item.id);
            e.entries.erase(id); return ok();
        }
        if(item.draft || !item.handle.is_valid()) return loggedFailure(opaque,"Сначала подтвердите выбор файлов");
        std::string message;
        if(cmd=="pause") { item.handle.unset_flags(lt::torrent_flags::auto_managed); item.handle.pause(); message="Загрузка приостановлена"; }
        else if(cmd=="resume") { item.handle.unset_flags(lt::torrent_flags::auto_managed); item.handle.resume(); message="Загрузка возобновлена"; }
        else if(cmd=="verify") { item.handle.force_recheck(); message="Запущена проверка файлов"; }
        else if(cmd=="enqueue") {
            // Enqueue is a separate explicit choice, never applied to a draft.
            item.handle.set_flags(lt::torrent_flags::auto_managed);
            message="Загрузка передана в очередь";
        } else if(cmd=="queue-up" || cmd=="queue-down" || cmd=="queue-top" || cmd=="queue-bottom") {
            auto current=item.handle.status(); auto position=int(current.queue_position);
            if(!(current.flags & lt::torrent_flags::auto_managed) || position<0) return loggedFailure(opaque,"Загрузка не в очереди скачивания",item.id);
            std::vector<int> managed;
            for(auto const& [otherID,other]:e.entries) if(!other.draft && other.handle.is_valid() && otherID!=item.id) {
                auto s=other.handle.status(); auto p=int(s.queue_position);
                if(p>=0 && bool(s.flags & lt::torrent_flags::auto_managed)) managed.push_back(p);
            }
            std::sort(managed.begin(),managed.end());
            int target=position;
            if(cmd=="queue-up") {auto i=std::lower_bound(managed.begin(),managed.end(),position);if(i!=managed.begin())target=*std::prev(i);}
            if(cmd=="queue-down") {auto i=std::upper_bound(managed.begin(),managed.end(),position);if(i!=managed.end())target=*i;}
            if(cmd=="queue-top" && !managed.empty()) target=std::min(position,managed.front());
            if(cmd=="queue-bottom" && !managed.empty()) target=std::max(position,managed.back());
            if(target!=position) item.handle.queue_position_set(lt::queue_position_t(target));
            message="Порядок очереди изменён";
        } else return loggedFailure(opaque,"Неизвестная команда");
        e.log("info",message,item.id);
        e.save(); return ok();
    } catch(std::exception const& ex) { return loggedFailure(opaque,ex.what()); } }
}
char *tf_priorities(TFEngine opaque,const char *id,const int *values,int count) {
    @autoreleasepool { try {
        auto& item=entry(engine(opaque),id); auto ti=metadata(item);
        if(item.draft || !ti) return loggedFailure(opaque,"Задача ещё не запущена");
        std::vector<lt::download_priority_t> p; validatePriorities(*ti,values,count,p);
        item.handle.prioritize_files(p); item.params.file_priorities=p; engine(opaque).log("info","Изменён выбор файлов и приоритеты",item.id); return ok();
    } catch(std::exception const& ex) { return loggedFailure(opaque,ex.what()); } }
}
char *tf_add_trackers(TFEngine opaque,const char *identifier,const char *jsonURLs) {
    @autoreleasepool { try {
        auto& e=engine(opaque);auto& item=entry(e,identifier);
        if(item.removing) return loggedFailure(opaque,"Задача ожидает удаления файлов",item.id);
        if(!jsonURLs||strlen(jsonURLs)>512*1024) return loggedFailure(opaque,"Слишком большой список трекеров",item.id);
        NSData *bytes=[NSData dataWithBytes:jsonURLs length:strlen(jsonURLs)];
        id object=[NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
        if(![object isKindOfClass:NSArray.class]||[object count]==0||[object count]>100) return loggedFailure(opaque,"Укажите от 1 до 100 URL трекеров",item.id);
        std::vector<std::string> requested;
        for(id value in (NSArray*)object) requested.push_back(normalizedTracker(value)); // Validate whole batch first.
        std::set<std::string> existing;
        auto remember=[&](std::string const& url){try{existing.insert(normalizedTracker(ns(url)));}catch(...){existing.insert(url);}};
        for(auto const& url:item.params.trackers)remember(url);
        if(item.handle.is_valid())for(auto const& tracker:item.handle.trackers())remember(tracker.url);
        std::vector<std::string> additions;int duplicates=0;
        for(auto const& url:requested) {if(existing.insert(url).second)additions.push_back(url);else ++duplicates;}
        for(auto const& url:additions) {
            item.params.trackers.push_back(url);item.params.tracker_tiers.push_back(0);
            if(item.handle.is_valid()) {item.handle.add_tracker(lt::announce_entry(url));if (!e.route.blocked()) item.handle.force_reannounce(0,url,lt::torrent_handle::high_priority);}
        }
        if(!additions.empty()) {
            e.log("info","Добавлено трекеров: "+std::to_string(additions.size())+"; запрос пиров отправлен",item.id);
            if(!item.draft&&item.handle.is_valid()) try {
                auto p=item.handle.get_resume_data(lt::torrent_handle::save_info_dict);
                if(!item.params.file_priorities.empty())p.file_priorities=item.params.file_priorities;
                e.writeResume(item.id,p);
            }catch(std::exception const& ex){e.log("warning",std::string("Трекеры добавлены, но сохранение пока не завершено: ")+ex.what(),item.id);}
        }
        return json(@{@"ok":@YES,@"added":@(additions.size()),@"duplicates":@(duplicates)});
    } catch(std::exception const& ex){return loggedFailure(opaque,ex.what(),identifier?identifier:"");} }
}
char *tf_set_file_priority(TFEngine opaque,const char *identifier,int number,int priority) {
    @autoreleasepool { try {
        auto& e=engine(opaque);auto& item=entry(e,identifier);auto ti=metadata(item);
        if(item.draft||!ti||!item.handle.is_valid()||item.removing) return loggedFailure(opaque,"Сначала подтвердите задачу",item.id);
        auto const& files=ti->files();
        if(number<0||number>=files.num_files())return loggedFailure(opaque,"Индекс файла вне списка торрента",item.id);
        if(priority!=0&&priority!=1&&priority!=4&&priority!=7)return loggedFailure(opaque,"Неверный приоритет файла",item.id);
        lt::file_index_t index(number);
        if(files.pad_file_at(index)||bool(files.file_flags(index)&lt::file_storage::flag_symlink))return loggedFailure(opaque,"Служебные файлы и символьные ссылки не загружаются",item.id);
        auto priorities=item.params.file_priorities;
        if(priorities.size()!=std::size_t(files.num_files()))priorities=item.handle.get_file_priorities();
        if(priorities.size()!=std::size_t(files.num_files()))return loggedFailure(opaque,"Список приоритетов ещё не готов",item.id);
        priorities[number]=lt::download_priority_t(priority);
        if(std::none_of(priorities.begin(),priorities.end(),[](auto p){return p!=lt::dont_download;}))return loggedFailure(opaque,"Оставьте выбранным хотя бы один файл",item.id);
        // A single-index command never replays a stale UI snapshot of other files.
        // Keep requested state for rapid edits while libtorrent applies disk accounting.
        item.handle.file_priority(index,lt::download_priority_t(priority));
        item.params.file_priorities=priorities;
        e.log("info","Изменён приоритет файла №"+std::to_string(number+1),item.id);
        try {auto p=item.handle.get_resume_data(lt::torrent_handle::save_info_dict);p.file_priorities=priorities;e.writeResume(item.id,p);}
        catch(std::exception const& ex){e.log("warning",std::string("Приоритет изменён, но сохранение пока не завершено: ")+ex.what(),item.id);}
        return ok();
    } catch(std::exception const& ex){return loggedFailure(opaque,ex.what(),identifier?identifier:"");} }
}

char *tf_configure(TFEngine opaque,const char *input) {
    @autoreleasepool { try {
        auto& e=engine(opaque);
        NSData *bytes=[NSData dataWithBytes:input length:strlen(input)];
        NSDictionary *d=[NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil];
        if(![d isKindOfClass:NSDictionary.class]) return loggedFailure(opaque,"Неверные настройки");
        lt::settings_pack p;
        bool alt=[d[@"alternate"] boolValue];
        int down=[d[alt?@"altDown":@"downLimit"] intValue], up=[d[alt?@"altUp":@"upLimit"] intValue];
        applyWorkload(p,{down,up,d[@"queueDownloads"]?[d[@"queueDownloads"] intValue]:3,d[@"queueSeeds"]?[d[@"queueSeeds"] intValue]:5});
        p.set_int(lt::settings_pack::connections_limit,std::max(20,[d[@"connections"] intValue]));
        p.set_bool(lt::settings_pack::enable_dht,!e.usesSOCKS5 && [d[@"dht"] boolValue]);
        p.set_bool(lt::settings_pack::enable_lsd,!e.usesSOCKS5 && [d[@"lsd"] boolValue]);
        p.set_bool(lt::settings_pack::enable_upnp,!e.usesSOCKS5 && [d[@"portMapping"] boolValue]);
        p.set_bool(lt::settings_pack::enable_natpmp,!e.usesSOCKS5 && [d[@"portMapping"] boolValue]);
        int port=[d[@"port"] intValue]; if(port<1024 || port>65535) return loggedFailure(opaque,"Порт должен быть от 1024 до 65535");
        p.set_str(lt::settings_pack::listen_interfaces, "0.0.0.0:"+std::to_string(port)+",[::]:"+std::to_string(port));
        e.restrictNetwork(p, port);
        int encryption=[d[@"requireEncryption"] boolValue]?lt::settings_pack::pe_forced:lt::settings_pack::pe_enabled;
        p.set_int(lt::settings_pack::out_enc_policy,encryption); p.set_int(lt::settings_pack::in_enc_policy,encryption);
        e.ratioLimit=[d[@"ratioLimit"] doubleValue]; e.session->apply_settings(p); return ok();
    } catch(std::exception const& ex) { return loggedFailure(opaque,ex.what()); } }
}
char *tf_details_filtered(TFEngine opaque,const char *identifier,int includePeers,int includeLogs) {
    @autoreleasepool { try {
        auto& e=engine(opaque); e.drain();
        std::string id=identifier?identifier:"";
        NSMutableArray *peers=[NSMutableArray array], *logs=[NSMutableArray array];
        auto found=e.entries.find(id);
        if(includePeers && found!=e.entries.end() && found->second.handle.is_valid()) {
            std::vector<lt::peer_info> infos; found->second.handle.get_peer_info(infos);
            for(auto const& p:infos) {
                bool i2p=bool(p.flags & lt::peer_info::i2p_socket);
                lt::tcp::endpoint remote;
                std::string address,endpoint,country;
                if(i2p) {
#if TORRENT_USE_I2P
                    endpoint="I2P:"+lt::aux::to_hex(p.i2p_destination());
#else
                    endpoint="I2P";
#endif
                } else {
                    remote=p.remote_endpoint(); address=remote.address().to_string();
                    endpoint=(remote.address().is_v6()?"["+address+"]":address)+":"+std::to_string(remote.port());
                }
#if __has_include("GeoIP.hpp")
                if(!i2p) country=tfgeo::country(address);
#else
                if(!i2p && (remote.address().is_loopback() || remote.address().is_unspecified())) country="LOCAL";
#endif
                [peers addObject:@{@"id":ns(endpoint),@"address":ns(endpoint),@"client":ns(p.client.empty()?"Определяется…":p.client),@"countryCode":ns(country),@"downloadRate":@(p.payload_down_speed),@"uploadRate":@(p.payload_up_speed),@"progress":@(p.progress),@"seed":@(bool(p.flags & lt::peer_info::seed))}];
            }
        }
        if(includeLogs) for(auto const& l:e.logs) {
            if(!id.empty() && !l.torrentID.empty() && id!=l.torrentID) continue;
            [logs addObject:@{@"id":@(l.id),@"timestamp":@(l.timestamp),@"level":ns(l.level),@"message":ns(l.message),@"torrentID":ns(l.torrentID),@"occurrences":@(l.occurrences)}];
        }
        return json(@{@"ok":@YES,@"peers":peers,@"logs":logs});
    } catch(std::exception const& ex) { return loggedFailure(opaque,ex.what()); } }
}
char *tf_details(TFEngine opaque,const char *identifier) { return tf_details_filtered(opaque,identifier,1,1); }
char *tf_clear_logs(TFEngine opaque,const char *identifier) {
    @autoreleasepool { try {
        auto& e=engine(opaque); e.drain(); std::string id=identifier?identifier:"";
        for(auto it=e.logs.begin();it!=e.logs.end();) {
            if(id.empty() || it->torrentID.empty() || it->torrentID==id) { e.logBytes-=it->message.size()+it->torrentID.size(); it=e.logs.erase(it); }
            else ++it;
        }
        return ok();
    } catch(std::exception const& ex) { return loggedFailure(opaque,ex.what()); } }
}
char *tf_note(TFEngine opaque,const char *message,const char *level) {
    @autoreleasepool { try {
        std::string severity=level?level:"info";
        if(severity!="error" && severity!="warning") severity="info";
        engine(opaque).log(severity,message?message:""); return ok();
    } catch(std::exception const& ex) { return loggedFailure(opaque,ex.what()); } }
}
char *tf_save(TFEngine opaque) { @autoreleasepool { try{engine(opaque).save();return ok();}catch(std::exception const& ex){return loggedFailure(opaque,ex.what());} } }
}
