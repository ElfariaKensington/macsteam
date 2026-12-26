#include "app_state.h"
#include "cloud_intercept.h"
#include "cloud_storage.h"
#include "launch_preparation.h"
#include "json.h"
#include "local_metadata_store.h"
#include "local_storage.h"
#include "pending_ops_journal.h"
#include "rpc_handlers.h"
#include <atomic>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <future>
#include <iostream>
#include <stdexcept>
#include <thread>
#include <unistd.h>

using namespace CloudStorage;
using namespace std::chrono_literals;
namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;
constexpr uint32_t account = 45678;
#define CHECK(expr) do { if (!(expr)) throw std::runtime_error(#expr); } while (false)

class Provider final : public ICloudProvider {
public:
    std::atomic<int> reads{0}, writes{0}, busy{0}, peak{0}, legacy{0};
    std::promise<void> release;
    std::shared_future<void> gate = release.get_future().share();
    std::atomic<uint64_t> version{45};
    const char* Name() const override { return "startup fixture"; }
    bool Init(const std::string&) override { return true; }
    void Shutdown() override {}
    bool IsAuthenticated() const override { return true; }
    bool Upload(const std::string&, const uint8_t*, size_t) override { ++writes; return false; }
    bool Remove(const std::string&) override { ++writes; return false; }
    ExistsStatus CheckExists(const std::string&) override { return ExistsStatus::Missing; }
    std::vector<FileInfo> List(const std::string&) override { return {}; }
    bool Download(const std::string& path, std::vector<uint8_t>& data) override {
        if (!path.ends_with("/state.cloudredirect")) { ++legacy; return false; }
        ++reads;
        int active = ++busy, high = peak;
        while (active > high && !peak.compare_exchange_weak(high, active)) {}
        if (path.find("/400") != std::string::npos && path.find("/4007/") == std::string::npos)
            gate.wait_for(2s);
        --busy;
        if (path.find("/5010/") != std::string::npos) return false;
        CloudAppState state;
        state.cn = version;
        if (path.find("/4001/") != std::string::npos || path.find("/5030/") != std::string::npos) {
            auto& file = state.files["checkpoint.sav"];
            file.sha.assign(20, 3);
            file.timestamp = 1700000000;
            file.size = 64;
        }
        if (path.find("/5020/") != std::string::npos)
            state.session = {5, "Other device", 1700000000, "active"};
        auto json = SerializeState(state);
        data.assign(json.begin(), json.end());
        return true;
    }
};

struct Reply {
    uint64_t cn;
    bool delta, hasFiles;
};
Reply Query(uint32_t app, uint64_t cn = 17) {
    auto response = CloudIntercept::HandleGetChangelist(app, {{2, PB::Varint, cn}});
    CHECK(response.eresult == CloudIntercept::kEResultOK);
    auto& bytes = response.body.Data();
    auto fields = PB::Parse(bytes.data(), bytes.size());
    auto* version = PB::FindField(fields, 1);
    auto* delta = PB::FindField(fields, 3);
    CHECK(version && delta);
    return {version->varintVal, delta->varintVal != 0, PB::FindField(fields, 2) != nullptr};
}

template<class F> bool Until(F condition) {
    auto limit = Clock::now() + 1s;
    while (!condition() && Clock::now() < limit) std::this_thread::sleep_for(2ms);
    return condition();
}

static void Startup(const std::string& root, Provider& p) {
    const auto steam = root + "/steam";
    const auto log = steam + "/logs/cloud_log.txt";
    auto sync = [&](uint32_t id, const std::string& mode = "eval") {
        std::ofstream(log, std::ios::app) << "[AppID " << id << "] Starting sync (" << mode << ",)\n";
    };
    sync(4001); // pre-existing records must not classify the new session
    LaunchPreparation::Start(root, steam, account);
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account, 4001));
    sync(5011);
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account + 1, 5011));
    CHECK(LaunchPreparation::ConsumeStartupEvaluation(account, 5011));
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account, 5011));
    sync(5012);
    sync(5012, "AC Launch,down");
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account, 5012));
    sync(5013, "up,AC Exit");
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account, 5013));
    std::ofstream(log, std::ios::app) << "[AppID 5014] Starting sync (ev";
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account, 5013));
    std::ofstream(log, std::ios::app) << "al,)\r\n";
    CHECK(LaunchPreparation::ConsumeStartupEvaluation(account, 5014));
    // A complete evaluation accompanied by a partial unrelated line falls
    // back to a full query. It must not classify the next real query.
    sync(5016);
    std::ofstream(log, std::ios::app) << "incomplete";
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account, 5016));
    std::ofstream(log, std::ios::app) << " note\n";
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account, 5016));
    // A partial marker for the game that already took the full path is stale.
    std::ofstream(log, std::ios::app) << "[AppID 5017] Starting sync (ev";
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account, 5017));
    std::ofstream(log, std::ios::app) << "al,)\n";
    sync(5018);
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account, 5017));
    CHECK(LaunchPreparation::ConsumeStartupEvaluation(account, 5018));
    sync(5017);
    CHECK(LaunchPreparation::ConsumeStartupEvaluation(account, 5017));
    fs::rename(log, log + ".old");
    sync(5015);
    CHECK(LaunchPreparation::ConsumeStartupEvaluation(account, 5015));
    std::ofstream(log, std::ios::trunc) << std::string(70000, 'x') << "\n";
    CHECK(!LaunchPreparation::ConsumeStartupEvaluation(account, 5015));

    const auto start = Clock::now();
    for (uint32_t id = 4001; id <= 4007; ++id) {
        CloudIntercept::RegisterNamespaceApp(id);
        sync(id);
        const auto r = Query(id, id == 4001 ? 45 : 17);
        CHECK(r.cn == (id == 4001 ? 45 : 17) && r.delta && !r.hasFiles);
    }
    CHECK(Clock::now() - start < 500ms);
    CHECK(Until([&] { return p.reads == 2; }));
    CHECK(p.peak == 2);
    // Once the shared grace period expires, even repeated queries for a
    // blocked app must only poll. A per-call wait would add up to 1 second.
    const auto repeated = Clock::now();
    for (int n = 0; n < 256; ++n)
        CHECK(FetchStartupInventory(account, 4001).status == StateFetchStatus::Timeout);
    CHECK(Clock::now() - repeated < 500ms && p.reads == 2);
    // A queued item promoted to a launch runs while both warmers are blocked.
    sync(4007, "down");
    CHECK(Query(4007).cn == 45 && p.reads == 3 && p.peak == 3);
    auto joined = std::async(std::launch::async, [] { return Query(4001, 45); });
    CHECK(joined.wait_for(40ms) == std::future_status::timeout);
    CHECK(p.reads == 3);
    // Two workers are blocked, and four of the original apps are still
    // queued. A large library must not spawn extra workers or grow the
    // backlog beyond 32. A launch outside that backlog can still proceed.
    for (uint32_t id = 6000; id < 7000; ++id)
        CHECK(FetchStartupInventory(account, id).status == StateFetchStatus::Timeout);
    CHECK(p.reads == 3);
    CHECK(FetchCloudStateBounded(account, 6999, 500).state.cn == 45);
    CHECK(p.reads == 4 && p.peak == 3);
    constexpr int totalReads = 2 + 32 + 2; // two workers, queue, two launches
    p.release.set_value();
    CHECK(joined.get().hasFiles); // the placeholder did not suppress the real manifest
    CHECK(Until([&] { return p.reads == totalReads && p.busy == 0; }));
    CHECK(Query(4004).cn == 45 && p.reads == totalReads);

    std::promise<void> publish;
    SetPendingPublish(account, 5001, publish.get_future().share());
    sync(5001);
    auto deferred = Query(5001);
    CHECK(deferred.cn == 17 && deferred.delta && p.reads == totalReads);
    auto live = std::async(std::launch::async, [] { return Query(5001); });
    CHECK(live.wait_for(40ms) == std::future_status::timeout);
    p.version = 64;
    publish.set_value();
    CHECK(live.get().cn == 64);
    sync(5010);
    auto missing = Query(5010, 0);
    CHECK(missing.cn == 0 && missing.delta && p.legacy == 0);
    CHECK(FetchCloudStateBounded(account, 5020, 500).state.cn == 64);
    p.version = 65;
    CHECK(FetchCloudStateBounded(account, 5020, 500).state.cn == 65);
    // A root-token cache hit used to trigger an unbounded cloud lookup
    // for missing per-file mappings, even on a ready startup snapshot.
    LocalMetadataStore::InitApp(account, 5030);
    CHECK(LocalMetadataStore::SaveRootTokens(account, 5030, {"%GameInstall%"}));
    CHECK(FetchCloudStateBounded(account, 5030, 500).state.cn == 65);
    sync(5030);
    CHECK(Query(5030).hasFiles && p.legacy == 0);
    CHECK(p.writes == 0);
}

static void IncompleteStateChecks() {
    CloudAppState state;
    for (const auto* invalid : {"", "{", "{}", R"({"cn":1,"files":{})", R"({"cn":1})",
            R"({"cn":2,"files":{"save":null}})", R"({"cn":-1,"files":{}})",
            R"({"cn":1.1,"files":{}})", R"({"cn":2,"files":[]})",
            R"({"cn":1,"cn":2,"files":{}})", R"({"cn":0,"files":{}} extra)"})
        CHECK(!DeserializeState(invalid, state));
    CHECK(DeserializeState(R"({"v":1,"cn":0,"files":{}})", state));
    CHECK(DeserializeState(SerializeState(state), state));
    for (const auto* bad : {R"({"a":tru})", R"({"a":nill})", R"({"a":[1,]})",
             R"({"a":1e})", R"({"a":1e999})", R"({"a":02})", R"({"a":1,})",
             R"({"a":"\uDEAD"})", R"({"a":"\q"})", R"({"a" 1})"})
        CHECK(Json::ParseStrict(bad).isNull());
    CHECK(Json::ParseStrict(R"({"a":[false,true,null,0,-1.2e+3,"a\u00E9"]})")["a"].size() == 6);
}

int main() {
    auto root = (fs::temp_directory_path() / "cr-startup-XXXXXX").string();
    if (!mkdtemp(root.data())) return 2;
    struct Cleanup {
        fs::path root;
        ~Cleanup() {
            LaunchPreparation::Shutdown();
            CloudStorage::Shutdown();
            std::error_code ec;
            fs::remove_all(root, ec);
        }
    } cleanup{root};
    try {
        const auto steam = root + "/steam";
        fs::create_directories(steam + "/logs");
        setenv("CLOUDREDIRECT_STEAM_HOME", steam.c_str(), 1);
        CloudIntercept::SetAccountId(account);
        auto owned = std::make_unique<Provider>();
        auto& provider = *owned;
        CloudStorage::Init(root, std::move(owned));
        LocalStorage::Init(root);
        LocalMetadataStore::Init(root);
        PendingOpsJournal::Init(root);
        IncompleteStateChecks();
        Startup(root, provider);
        std::cout << "Startup budgets, priority, coalescing, barriers and delta safety passed\n";
    } catch (const std::exception& e) {
        std::cerr << "FAIL " << e.what() << '\n';
        return 1;
    }
}
