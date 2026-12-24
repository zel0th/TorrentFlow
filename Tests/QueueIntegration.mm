#import <Foundation/Foundation.h>
#include "TorrentBridge.h"
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/bencode.hpp>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <thread>
namespace lt=libtorrent;
namespace fs=std::filesystem;
static int checks=0;
static void check(bool result,char const* message) { if(!result) throw std::runtime_error(message); ++checks; std::cout<<"PASS "<<message<<std::endl; }
static NSDictionary* decode(char* response) {
    if(!response) throw std::runtime_error("bridge response missing");
    NSData* data=[NSData dataWithBytes:response length:strlen(response)]; tf_free(response);
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}
static NSDictionary* success(char* response) {
    NSDictionary* object=decode(response);
    if(![object[@"ok"] boolValue]) throw std::runtime_error([object[@"error"] UTF8String]);
    return object;
}
static NSDictionary* item(TFEngine engine,NSString* identifier) {
    for(NSDictionary* row in success(tf_snapshot(engine))[@"items"]) if([row[@"id"] isEqual:identifier]) return row;
    return nil;
}
static fs::path fixture(fs::path const& root,std::string name) {
    auto path=root/name; {std::ofstream out(path); out<<name<<std::string(4096,'Q');}
    lt::file_storage files; files.add_file(name,fs::file_size(path));
    lt::create_torrent creator(files,16384); creator.set_priv(true); lt::set_piece_hashes(creator,root.string());
    auto bytes=lt::bencode(creator.generate());auto torrent=root/(name+".torrent");
    {std::ofstream out(torrent,std::ios::binary);out.write(bytes.data(),bytes.size());}
    return torrent;
}
int main(int argc,char** argv) { @autoreleasepool { try {
    if(argc!=2) throw std::runtime_error("fixture path required");
    fs::path root(argv[1]);check(!fs::exists(root),"fresh fixture directory"); fs::create_directories(root);
    auto a=fixture(root,"generated-a.bin"), b=fixture(root,"generated-b.bin"), c=fixture(root,"generated-c.bin");
    auto state=(root/"state").string(), drafts=(root/"drafts").string(), dest=(root/"downloads").string();
    // Deliberately blocked adapter: no real VPN, sockets, public tracker requests or media.
    auto start=[&](){return tf_create_with_workload(state.c_str(),drafts.c_str(),"",0,"","",1,54983,1024,128,1,1,0,0,0,0);};
    auto e=start();check(e!=nullptr,"blocked startup accepts workload limits");
    auto net=success(tf_snapshot(e))[@"network"];
    check([net[@"blocked"] boolValue] && ![net[@"dhtRunning"] boolValue],"DHT is not declared running on blocked route");
    auto first=success(tf_stage(e,a.c_str()))[@"id"];
    check(![decode(tf_command(e,[first UTF8String],"enqueue"))[@"ok"] boolValue],"queue command does not confirm draft");
    check(!fs::exists(dest),"draft queue command creates no payload destination");
    int priority[]={4};
    success(tf_commit(e,[first UTF8String],dest.c_str(),priority,1,2));
    auto second=success(tf_stage(e,b.c_str()))[@"id"];
    success(tf_commit(e,[second UTF8String],dest.c_str(),priority,1,2));
    auto manual=success(tf_stage(e,c.c_str()))[@"id"];
    success(tf_commit(e,[manual UTF8String],dest.c_str(),priority,1,0));
    auto f=item(e,first), s=item(e,second), m=item(e,manual);
    check([f[@"autoManaged"] boolValue] && [s[@"autoManaged"] boolValue],"explicit confirmed queue sets native managed flag");
    check(![m[@"autoManaged"] boolValue] && [m[@"phase"] isEqual:@"paused"],"manual pause remains outside queue");
    check([f[@"queuePosition"] intValue]<[s[@"queuePosition"] intValue],"queue begins in insertion order");
    success(tf_command(e,[second UTF8String],"queue-top"));
    f=item(e,first); s=item(e,second);
    check([s[@"queuePosition"] intValue]<[f[@"queuePosition"] intValue],"move to front changes native order");
    success(tf_save(e));tf_destroy(e);e=start();
    check(e!=nullptr,"restart retains blocked session");
    f=item(e,first);s=item(e,second);m=item(e,manual);
    check([s[@"autoManaged"] boolValue] && [f[@"autoManaged"] boolValue] && [s[@"queuePosition"] intValue]<[f[@"queuePosition"] intValue],"managed order and flags restored");
    check(![m[@"autoManaged"] boolValue] && [m[@"phase"] isEqual:@"paused"],"manual pause restored without enqueue");
    success(tf_command(e,[second UTF8String],"pause"));
    check(![item(e,second)[@"autoManaged"] boolValue],"explicit pause leaves native managed queue");
    success(tf_command(e,[first UTF8String],"resume"));
    check(![item(e,first)[@"autoManaged"] boolValue],"manual run leaves native managed queue");
    check([success(tf_snapshot(e))[@"network"][@"blocked"] boolValue],"queue and resume do not release route guard");
    check([item(e,first)[@"downloaded"] longLongValue]==0 && [item(e,second)[@"downloaded"] longLongValue]==0,"blocked queue requested no payload");
    success(tf_command(e,[first UTF8String],"enqueue"));
    success(tf_save(e));tf_destroy(e);
    fs::remove(fs::path(state)/"queue.order");
    e=start();check(e!=nullptr,"restart without optional queue ledger");
    f=item(e,first);
    check(![f[@"autoManaged"] boolValue] && [f[@"phase"] isEqual:@"paused"],"missing ledger recovers formerly queued transfer on manual pause");
    tf_destroy(e);
    // Native scheduler on private generated torrents, no tracker URLs or peers,
    // and DHT/LSD/UPnP/NAT-PMP disabled from construction onward.
    auto activeState=(root/"active-state").string(), activeDrafts=(root/"active-drafts").string();
    e=tf_create_with_workload(activeState.c_str(),activeDrafts.c_str(),"",0,"","",0,54983,1024,128,1,1,0,0,0,0);
    check(e!=nullptr,"native scheduler session starts with discovery disabled");
    first=success(tf_stage(e,a.c_str()))[@"id"];success(tf_commit(e,[first UTF8String],dest.c_str(),priority,1,2));
    second=success(tf_stage(e,b.c_str()))[@"id"];success(tf_commit(e,[second UTF8String],dest.c_str(),priority,1,2));
    auto waitPair=[&](NSString* running, NSString* paused) {
        for(int n=0;n<250;++n) {
            auto r=item(e,running),p=item(e,paused);
            if([r[@"phase"] isEqual:@"downloading"] && [p[@"phase"] isEqual:@"paused"])return true;
            std::this_thread::sleep_for(std::chrono::milliseconds(100));
        }
        return false;
    };
    check(waitPair(first,second),"one active managed download and second waiting at limit one");
    success(tf_command(e,[first UTF8String],"pause"));
    check(waitPair(second,first),"manual pause releases slot for next managed transfer");
    check(![success(tf_snapshot(e))[@"network"][@"dhtRunning"] boolValue],"DHT remains disabled in private fixture");
    tf_destroy(e);std::cout<<"PASS all "<<checks<<" queue integration checks\n";return 0;
} catch(std::exception const& error) {std::cerr<<"FAIL "<<error.what()<<std::endl;return 1;} } }
