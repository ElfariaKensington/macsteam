// Seven startup inventory evaluations against a delayed, in-memory provider.
// This measures the RPC path. It is not a wall-clock Steam startup benchmark.
#include "app_state.h"
#include "launch_preparation.h"
#include "cloud_intercept.h"
#include <filesystem>
#include <fstream>
#include "cloud_storage.h"
#include "cloud_provider_base.h"

#include <atomic>
#include <cstdlib>
#include <unistd.h>
#include <chrono>
#include <cstdio>
#include <stdexcept>
#include <thread>
#define CHECK(x) do { if (!(x)) throw std::runtime_error(#x); } while (0)
using namespace CloudStorage;

class MemoryProvider : public ICloudProvider {
public:
    CloudAppState state;
    std::atomic<int> reads{0}, writes{0}, cnWrites{0};
    int readDelayMs = 0;
    bool failRead = false, failWrite = false, malformed = false;
    const char* Name() const override { return "test"; }
    bool Init(const std::string&) override { return true; }
    void Shutdown() override {}
    bool IsAuthenticated() const override { return true; }
    bool Upload(const std::string& path, const uint8_t* data, size_t size) override {
        ++writes;
        if (path.find("/cn.cloudredirect") != std::string::npos) ++cnWrites;
        if (failWrite) return false;
        return DeserializeState(std::string(reinterpret_cast<const char*>(data), size), state);
    }
    bool Download(const std::string&, std::vector<uint8_t>& data) override {
        ++reads;
        if (readDelayMs) std::this_thread::sleep_for(std::chrono::milliseconds(readDelayMs));
        if (failRead) return false;
        auto json = malformed ? std::string("broken") : SerializeState(state);
        data.assign(json.begin(), json.end());
        return true;
    }
    ExistsStatus CheckExists(const std::string&) override { return ExistsStatus::Error; }
    bool Remove(const std::string&) override { return false; }
    std::vector<FileInfo> List(const std::string&) override { return {}; }
    void ResetCounts() { reads = writes = cnWrites = 0; }
};

#include "rpc_handlers.h"
#include "local_metadata_store.h"
#include "local_storage.h"
#include "pending_ops_journal.h"
#include <iostream>
int main(int argc, char **argv) {
    auto dir = (std::filesystem::temp_directory_path() / "trial-XXXXXX").string();
    CHECK(mkdtemp(dir.data()));
    setenv("CLOUDREDIRECT_CONFIG_HOME", dir.c_str(), 1);
    std::string storage = dir+"/storage", steam = dir+"/steam";
    setenv("CLOUDREDIRECT_STEAM_HOME",steam.c_str(),1);
    std::filesystem::create_directories(storage);
    std::filesystem::create_directories(steam+"/steamapps");
    std::filesystem::create_directories(steam+"/logs");
    std::ofstream(steam+"/logs/console_log.txt");
    auto p=std::make_unique<MemoryProvider>();
    auto *provider=p.get();
    const int delay = argc > 1 ? std::atoi(argv[1]) : 1800;
    CHECK(delay >= 0 && delay <= 10000);
    provider->state.cn=45;
    provider->readDelayMs=delay;
    CloudIntercept::SetAccountId(45678);
    for (int app = 4001; app<=4007; ++app) {
        std::ofstream(steam+"/steamapps/appmanifest_"+std::to_string(app)+".acf")<<"\"installdir\" \"Sample\"\n";
        CloudIntercept::RegisterNamespaceApp(app);
    }
    CloudStorage::Init(dir,std::move(p));
    LocalStorage::Init(storage);
    LocalMetadataStore::Init(storage);
    PendingOpsJournal::Init(storage);
    LaunchPreparation::Start(storage,steam,45678);
    auto now=[]{return std::chrono::steady_clock::now();};
    auto us=[&](auto t){return std::chrono::duration_cast<std::chrono::microseconds>(now()-t).count();};
    auto one=[](int app) {
        auto msg = CloudIntercept::HandleGetChangelist(app, {{2,PB::Varint,17}});
        auto bytes=msg.body.Data();
        auto fields=PB::Parse(bytes.data(),bytes.size());
        CHECK(PB::FindField(fields,1)&&PB::FindField(fields,3));
        auto cn=PB::FindField(fields,1)->varintVal, delta=PB::FindField(fields,3)->varintVal;
        CHECK((delta==1 && cn>=17) || cn==45);
        return cn;
    };
    auto t=now();
    std::cout<<"provider_delay_ms="<<delay<<" rpc_us=";
    for(int app=4001;app<=4007; ++app) {
        std::ofstream(steam+"/logs/cloud_log.txt",std::ios::app)<<"[AppID "<<app<<"] Starting sync (eval,)\n";
        auto r=now(); one(app); std::cout<<us(r)<<" ";
    }
    std::cout<<"total_us="<<us(t)<<" reads_at_reply="<<provider->reads<<std::endl;
    std::this_thread::sleep_for(std::chrono::milliseconds(delay+100));
    auto again=now();auto cn=one(4001);
    std::cout<<"repeat_CN="<<cn<<" repeat_us="<<us(again)<<" reads_at_repeat="<<provider->reads<<" writes="<<provider->writes<<std::endl;
    auto limit=now()+std::chrono::milliseconds(delay*4+400);
    while(provider->reads<7 && now()<limit && argc>2)
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    std::cout<<"reads_before_stop="<<provider->reads<<std::endl;
    CHECK(cn == 45 && provider->writes == 0);
    if (argc > 2) CHECK(provider->reads >= 7);
    LaunchPreparation::Shutdown();
    CloudStorage::Shutdown();
    std::filesystem::remove_all(dir);
}
