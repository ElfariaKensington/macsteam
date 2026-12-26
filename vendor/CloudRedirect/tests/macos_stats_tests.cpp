#include "stats_store.h"
#include "stats_account_sync.h"
#include "cloud_storage.h"
#include "cloud_work_queue.h"
#include "json.h"
#include <fstream>
#include "stats_handlers.h"
#include "metadata_sync.h"
#include "protobuf.h"
#include <filesystem>
#include <algorithm>
#include <stdexcept>
#include <unistd.h>
#include <cstdio>
#define CHECK(x) do{if(!(x))throw std::runtime_error(#x);}while(0)
static void AccountChecks(const std::string& root) {
    auto provider = CreateCloudProvider("folder");
    CHECK(provider && provider->Init(root + "/remote"));
    CloudStorage::Init(root + "/client", std::move(provider));
    struct Cleanup { ~Cleanup() { CloudStorage::Shutdown(); } } cleanup;
    StatsAccountSync sync;
    StatsAccountSync::Snapshot out;
    const auto path = root + "/remote/4242/0/stats.json";
    std::filesystem::create_directories(std::filesystem::path(path).parent_path());
    CHECK(sync.Pull(4242, out) && out.empty());
    // Another device creates a file after the initial miss.
    std::ofstream(path) << R"({"888":{"other":7}})";
    CHECK(sync.Pull(4242, out) && out.count(888));
    const std::string truncated = R"({"888":{"other":)";
    std::ofstream(path) << truncated;
    CHECK(!sync.Pull(4242, out) && out.count(888));
    sync.Push(4242, {{620, R"({"slot":2})"}}, {620});
    CloudWorkQueue::DrainQueue();
    auto read = [&] {
        std::ifstream file(path);
        return std::string(std::istreambuf_iterator<char>(file), {});
    };
    CHECK(read() == truncated);
    CHECK(sync.Pull(2323, out) && out.empty());
    CHECK(!std::filesystem::exists(root + "/remote/2323/0/stats.json"));
    std::ofstream(path) << R"({"888":{"other":8}})";
    CHECK(sync.Pull(4242, out) && out.count(620) && out.count(888));
    CloudWorkQueue::DrainQueue();
    auto stored = Json::ParseStrict(read());
    CHECK(stored["888"]["other"].integer() == 8 && stored["620"]["slot"].integer() == 2);
}

int main(){
    char pattern[]="/tmp/cr-stats-tests-XXXXXX";auto* p=mkdtemp(pattern);if(!p)return 1;std::string root=p;
    try{
        int legacyReads=0;
        StatsStore::SetCloudProvider([](auto&){return true;},[](const auto&){},[&](uint32_t){++legacyReads;return std::string();},[&](uint32_t){++legacyReads;return std::string();});
        auto selected=[](uint32_t app){return app==620;};
        StatsStore::SetAccountIdProvider([](){return 4242u;});StatsStore::SetNamespacePredicate(selected);
        StatsHandlers::SetNamespacePredicate(selected);StatsStore::Init(root,root+"/steam/");StatsHandlers::Init();StatsStore::SeedApps({620},false);CHECK(legacyReads==0);CHECK(StatsStore::WaitForSeed(0));
        StatsStore::SetStat(620,7,42);StatsStore::SetAchievement(620,9,3,1700000000);
        StatsStore::FlushAll();
        StatsStore::AppStats data{};CHECK(StatsStore::LoadAppStats(620,data));
        CHECK(std::any_of(data.stats.begin(),data.stats.end(),[](auto s){return s.statId==7&&s.value==42;}));
        CHECK(std::any_of(data.achievements.begin(),data.achievements.end(),[](auto a){return a.statId==9&&(a.bits&(1u<<3));}));
        PB::Writer games,managed,other;managed.WriteFixed64(2,620);other.WriteFixed64(2,999999);
        games.WriteSubmessage(1,managed);games.WriteSubmessage(1,other);
        StatsHandlers::ObserveGamesPlayed(games.Data().data(),games.Size());
        CHECK(StatsStore::GetPlaytime(620).lastPlayedTime>0);
        auto apps=StatsStore::GetTrackedApps();CHECK(std::find(apps.begin(),apps.end(),999999)==apps.end());
        auto ended=StatsHandlers::ObserveGamesPlayed(nullptr,0);CHECK(ended.size()==1&&ended[0]==620);
        StatsHandlers::Shutdown();StatsStore::ResetForTesting();AccountChecks(root);std::filesystem::remove_all(root);
        puts("Native stats persistence, achievements and selected-game session handling passed");return 0;
    }catch(const std::exception&e){StatsHandlers::Shutdown();std::filesystem::remove_all(root);fprintf(stderr,"FAIL: %s\n",e.what());return 1;}
}
