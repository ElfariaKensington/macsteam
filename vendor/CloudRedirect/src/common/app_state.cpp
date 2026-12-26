#ifdef __APPLE__
#include "launch_preparation.h"
#endif
#include "app_state.h"
#include "cloud_storage.h"
#include "cloud_metadata_paths.h"
#include "coop_yield.h"
#include "file_util.h"
#include "json.h"
#include "local_storage.h"
#include "log.h"
#include "manifest_store.h"

#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <ctime>
#include <deque>
#include <future>
#include <memory>
#include <mutex>
#include <optional>
#include <thread>
#include <unordered_map>
#include <unordered_set>

using CloudIntercept::IsReservedBlobFilename;

namespace CloudStorage {

static ICloudProvider* g_stateProvider = nullptr;

// Serve-path cloud-state cache: backs FetchCloudStateForServe only.
// Live fetches and successful writes refresh it; RMW callers never read it.
namespace {

// Staleness ceiling. Covers a download burst (serve runs right after the
// GetChangelist that warmed the cache) while bounding cross-machine staleness.
constexpr int64_t kServeCacheMaxAgeMs = 3000;

struct ServeCacheEntry {
    uint64_t cn = 0;
    int64_t  fetchedAtMs = 0;
    bool     foreignSession = false; // active session in the fetched state
    StateFetchResult result;
};

// Leaked, never-destructed: a detached bounded-fetch worker can still touch these
// during static destruction at exit, so heap-backing them (no destructor) avoids a
// UAF on a destroyed mutex/map.
std::mutex& g_serveCacheMtx = *new std::mutex();
std::unordered_map<uint64_t, ServeCacheEntry>& g_serveCache =
    *new std::unordered_map<uint64_t, ServeCacheEntry>(); // key = (acct<<32)|app

// Session-only publishes keep the same CN. A late startup read must not
// replace the state published while its network request was in flight.
auto& g_publishRevision = *new std::unordered_map<uint64_t, uint64_t>();

// Own client id (NoteOwnClientId). Only foreign sessions disable the cache.
std::atomic<uint64_t> g_ownClientId{0};

inline uint64_t ServeCacheKey(uint32_t accountId, uint32_t appId) {
    return (static_cast<uint64_t>(accountId) << 32) | appId;
}

inline int64_t NowMs() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

} // namespace

// Pending publish barrier: session release + next BeginBatch wait on this
// so cloud state is durable before another machine can acquire.
namespace {
struct PendingPublishEntry {
    uint64_t generation = 0;
    std::shared_future<void> fut;
};
std::mutex& g_pendingPublishMtx = *new std::mutex();
std::unordered_map<uint64_t, PendingPublishEntry>& g_pendingPublish =
    *new std::unordered_map<uint64_t, PendingPublishEntry>();
uint64_t g_pendingPublishGen = 0;
} // namespace

void SetPendingPublish(uint32_t accountId, uint32_t appId,
                       std::shared_future<void> fut) {
    std::lock_guard<std::mutex> lk(g_pendingPublishMtx);
    PendingPublishEntry entry;
    entry.generation = ++g_pendingPublishGen;
    entry.fut = std::move(fut);
    g_pendingPublish[ServeCacheKey(accountId, appId)] = std::move(entry);
}

bool HasPendingPublish(uint32_t accountId, uint32_t appId) {
    std::lock_guard<std::mutex> lk(g_pendingPublishMtx);
    const auto it = g_pendingPublish.find(ServeCacheKey(accountId, appId));
    return it != g_pendingPublish.end() && it->second.fut.valid() &&
           it->second.fut.wait_for(std::chrono::seconds(0)) != std::future_status::ready;
}

void WaitForPendingPublish(uint32_t accountId, uint32_t appId) {
    const uint64_t key = ServeCacheKey(accountId, appId);
    // Wait on the exact barrier we observed; a newer CompleteBatch may have replaced it.
    while (true) {
        std::shared_future<void> fut;
        uint64_t gen = 0;
        {
            std::lock_guard<std::mutex> lk(g_pendingPublishMtx);
            auto it = g_pendingPublish.find(key);
            if (it == g_pendingPublish.end()) return;
            fut = it->second.fut;
            gen = it->second.generation;
        }
        if (fut.valid()) {
            // Runs on BMainLoop (BeginBatch handler); a hard fut.wait() here starved the
            // frame watchdog while a prior batch's publish held its barrier. Pump the job
            // coroutine instead, polling with wait_for(0). When no coroutine yield hook is
            // installed (macOS), bound the wait so slow cloud publishes cannot trigger
            // Steam's Unexpected Transport Error.
            const bool canYield = CoopYield::HasYieldHook();
            const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(4);
            bool ready = false;
            if (canYield) {
                CoopYield::PumpUntil([&]() {
                    ready = fut.wait_for(std::chrono::seconds(0)) == std::future_status::ready;
                    return ready;
                });
            } else {
                ready = fut.wait_until(deadline) == std::future_status::ready;
            }
            if (!ready) {
                LOG("[AppState] WaitForPendingPublish app %u: timed out waiting without yield hook", appId);
                return;
            }
        }
        {
            std::lock_guard<std::mutex> lk(g_pendingPublishMtx);
            auto it = g_pendingPublish.find(key);
            // Only erase our generation; a newer barrier means loop again.
            if (it == g_pendingPublish.end()) return;
            if (it->second.generation != gen) {
                continue;  // a newer barrier appeared; wait on it too
            }
            g_pendingPublish.erase(it);
            return;
        }
    }
}

// See g_ownClientId.
void NoteOwnClientId(uint64_t clientId) {
#ifdef __APPLE__
    LaunchPreparation::RememberClient(clientId);
#endif
    if (clientId != 0)
        g_ownClientId.store(clientId, std::memory_order_relaxed);
}

static uint64_t PublishRevision(uint64_t key) {
    std::lock_guard<std::mutex> lock(g_serveCacheMtx);
    auto it = g_publishRevision.find(key);
    return it == g_publishRevision.end() ? 0 : it->second;
}

// Return false when a local publication superseded the in-flight read.
static constexpr int64_t kConcurrentFetchWindowMs = 10000;
static bool RefreshServeCache(uint32_t accountId, uint32_t appId, const StateFetchResult& result,
                              std::optional<uint64_t> expected = {}, bool published = false) {
    std::lock_guard<std::mutex> lk(g_serveCacheMtx);
    uint64_t key = ServeCacheKey(accountId, appId);
    if (expected) {
        auto it = g_publishRevision.find(key);
        if (it != g_publishRevision.end() && it->second != *expected) return false;
    }
    if (result.status != StateFetchStatus::Ok) return true;
    if (published) {
        ++g_publishRevision[key];
        g_serveCache.erase(key);
    }
    auto existing = g_serveCache.find(key);
    if (existing != g_serveCache.end() &&
        existing->second.result.status == StateFetchStatus::Ok &&
        result.state.cn < existing->second.cn &&
        (NowMs() - existing->second.fetchedAtMs) < kConcurrentFetchWindowMs) {
        return true;  // older out-of-order completion -- keep the fresher higher-CN entry
    }
    ServeCacheEntry e;
    e.cn = result.state.cn;
    e.fetchedAtMs = NowMs();
    // Unknown own id (0) -> any session counts as foreign (conservative).
    uint64_t own = g_ownClientId.load(std::memory_order_relaxed);
    e.foreignSession = result.state.hasActiveSession() &&
                       result.state.session.clientId != own;
    e.result = result;
    g_serveCache[key] = std::move(e);
    return true;
}

bool CloudAppState::hasActiveSession() const {
    return session.clientId != 0 && !session.operation.empty();
}


static std::string ShaToHex(const std::vector<uint8_t>& sha) {
    std::string hex;
    hex.reserve(sha.size() * 2);
    for (uint8_t b : sha) {
        char buf[3];
        snprintf(buf, sizeof(buf), "%02x", b);
        hex += buf;
    }
    return hex;
}

static std::vector<uint8_t> HexToSha(const std::string& hex) {
    constexpr size_t kMaxShaHexLength = 40;
    if (hex.size() > kMaxShaHexLength) return {};
    std::vector<uint8_t> sha;
    sha.reserve(hex.size() / 2);
    for (size_t i = 0; i + 1 < hex.size(); i += 2) {
        unsigned int b;
        if (sscanf(hex.c_str() + i, "%02x", &b) == 1) {
            sha.push_back((uint8_t)b);
        }
    }
    return sha;
}

std::string SerializeState(const CloudAppState& state) {
    Json::Value root = Json::Object();
    root.objVal["v"] = Json::Number((double)state.version);
    root.objVal["cn"] = Json::Number((double)state.cn);
    root.objVal["build_id"] = Json::Number((double)state.appBuildId);

    // Quota (only emit when present so v1 readers see no unknown field)
    if (state.quota.fetchedAtUnix != 0 ||
        state.quota.quotaBytes != 0 ||
        state.quota.maxNumFiles != 0) {
        Json::Value q = Json::Object();
        q.objVal["bytes"] = Json::Number((double)state.quota.quotaBytes);
        q.objVal["files"] = Json::Number((double)state.quota.maxNumFiles);
        q.objVal["at"] = Json::Number((double)state.quota.fetchedAtUnix);
        q.objVal["build"] = Json::Number((double)state.quota.lastSeenBuildId);
        root.objVal["quota"] = std::move(q);
    }

    if (state.hasActiveSession()) {
        Json::Value sess = Json::Object();
        sess.objVal["client_id"] = Json::String(std::to_string(state.session.clientId));
        sess.objVal["machine"] = Json::String(state.session.machineName);
        sess.objVal["time"] = Json::Number((double)state.session.timeLastUpdated);
        sess.objVal["op"] = Json::String(state.session.operation);
        root.objVal["session"] = std::move(sess);
    }

    if (!state.machines.empty()) {
        Json::Value arr = Json::Array();
        for (const auto& m : state.machines)
            arr.arrVal.push_back(Json::String(m));
        root.objVal["machines"] = std::move(arr);
    }

    Json::Value files = Json::Object();
    for (const auto& [name, entry] : state.files) {
        if (IsReservedBlobFilename(name)) continue;
        Json::Value obj = Json::Object();
        obj.objVal["sha"] = Json::String(ShaToHex(entry.sha));
        obj.objVal["ts"] = Json::Number((double)entry.timestamp);
        obj.objVal["size"] = Json::Number((double)entry.size);
        if (entry.persistState != 0)
            obj.objVal["ps"] = Json::Number((double)entry.persistState);
        if (entry.platformsToSync != 0xFFFFFFFFu)
            obj.objVal["pt"] = Json::Number((double)entry.platformsToSync);
        if (entry.rootIndex != 0)
            obj.objVal["root"] = Json::Number((double)entry.rootIndex);
        if (entry.machineIndex != 0)
            obj.objVal["machine"] = Json::Number((double)entry.machineIndex);
        files.objVal[name] = std::move(obj);
    }
    root.objVal["files"] = std::move(files);

    return Json::Stringify(root);
}

bool DeserializeState(const std::string& json, CloudAppState& outState) {
    outState = {};
    if (json.empty()) return false;

    auto root = Json::ParseStrict(json);
    const auto& cn = root["cn"];
    if (root.type != Json::Type::Object || root["files"].type != Json::Type::Object ||
        cn.type != Json::Type::Number || cn.numVal < 0 || cn.numVal > 9007199254740991.0 ||
        std::trunc(cn.numVal) != cn.numVal) {
        LOG("[AppState] DeserializeState: invalid or incomplete cloud state");
        return false;
    }

    if (root.has("v")) outState.version = (uint32_t)root["v"].integer();
    if (root.has("cn")) outState.cn = (uint64_t)root["cn"].integer();
    if (root.has("build_id")) outState.appBuildId = (uint64_t)root["build_id"].integer();

    // Quota (absent in v1 state files; defaults to zero-initialized struct)
    if (root.has("quota") && root["quota"].type == Json::Type::Object) {
        auto& q = root["quota"];
        if (q.has("bytes")) outState.quota.quotaBytes = (uint64_t)q["bytes"].integer();
        if (q.has("files")) outState.quota.maxNumFiles = (uint32_t)q["files"].integer();
        if (q.has("at")) outState.quota.fetchedAtUnix = (uint64_t)q["at"].integer();
        if (q.has("build")) outState.quota.lastSeenBuildId = (uint64_t)q["build"].integer();
    }

    if (root.has("session") && root["session"].type == Json::Type::Object) {
        auto& sess = root["session"];
        if (sess.has("client_id")) {
            if (sess["client_id"].type == Json::Type::String)
                outState.session.clientId = strtoull(sess["client_id"].str().c_str(), nullptr, 10);
            else
                outState.session.clientId = (uint64_t)sess["client_id"].integer();
        }
        if (sess.has("machine")) outState.session.machineName = sess["machine"].str();
        if (sess.has("time")) outState.session.timeLastUpdated = (uint64_t)sess["time"].integer();
        if (sess.has("op")) outState.session.operation = sess["op"].str();
    }

    if (root.has("machines") && root["machines"].type == Json::Type::Array) {
        for (const auto& m : root["machines"].arrVal) {
            outState.machines.push_back(m.str());
        }
    }

    constexpr size_t MAX_FILES = 100000;
    if (root.has("files") && root["files"].type == Json::Type::Object) {
        for (const auto& [name, val] : root["files"].objVal) {
            if (outState.files.size() >= MAX_FILES) {
                LOG("[AppState] DeserializeState: entry limit reached (%zu), rejecting",
                    MAX_FILES);
                outState.files.clear();
                return false;
            }
            if (name.empty() || val.type != Json::Type::Object) return false;

            FileEntry fe;
            if (val.has("sha")) fe.sha = HexToSha(val["sha"].str());
            if (val.has("ts")) fe.timestamp = (uint64_t)val["ts"].integer();
            if (val.has("size")) fe.size = (uint64_t)val["size"].integer();
            if (val.has("ps")) fe.persistState = (uint32_t)val["ps"].integer();
            if (val.has("pt")) fe.platformsToSync = (uint32_t)val["pt"].integer();
            if (val.has("root")) fe.rootIndex = (uint32_t)val["root"].integer();
            if (val.has("machine")) fe.machineIndex = (uint32_t)val["machine"].integer();
            outState.files[name] = std::move(fe);
        }
    }

    return true;
}

static constexpr const char* kStateFilename = "state.cloudredirect";
static constexpr size_t MAX_STATE_SIZE = 16 * 1024 * 1024; // 16 MB

// allowLegacyMigration=false reads canonical state without migration side effects;
// used by PublishCloudState's CN-regression re-check to avoid recursive migration.
static StateFetchResult FetchCloudStateLive(uint32_t accountId, uint32_t appId,
                                            bool allowLegacyMigration = true) {
    InflightSyncScope guard;
    if (!guard) return { StateFetchStatus::FetchFailed, {} };
    if (!g_stateProvider || !g_stateProvider->IsAuthenticated())
        return { StateFetchStatus::FetchFailed, {} };

    std::string statePath = CloudMetadataPath(accountId, appId, kStateFilename);
    std::vector<uint8_t> data;
    if (g_stateProvider->Download(statePath, data)) {
        if (data.size() > MAX_STATE_SIZE) {
            LOG("[AppState] FetchCloudState app %u: state file too large (%zu bytes)",
                appId, data.size());
            return { StateFetchStatus::ParseFailed, {} };
        }
        std::string json(data.begin(), data.end());
        CloudAppState state;
        if (!DeserializeState(json, state)) {
            LOG("[AppState] FetchCloudState app %u: parse failed", appId);
            return { StateFetchStatus::ParseFailed, {} };
        }
        // cn>0 with empty files is valid (user deleted all saves).
        // AutoCloudImport repopulates from disk if local files exist.
        LOG("[AppState] FetchCloudState app %u: loaded state CN=%llu, %zu files",
            appId, state.cn, state.files.size());
        return { StateFetchStatus::Ok, std::move(state) };
    }

    auto existsStatus = g_stateProvider->CheckExists(statePath);
    if (existsStatus == ICloudProvider::ExistsStatus::Missing) {
        // No canonical state: nothing to migrate from when the caller forbids it
        // (e.g. PublishCloudState's regression re-check). Absent state means there
        // is no newer cloud CN to regress against, so report NotFound.
        if (!allowLegacyMigration) {
            return { StateFetchStatus::NotFound, {} };
        }
        auto legacyResult = FetchCloudManifest(accountId, appId);
        uint64_t legacyCN = 0;

        std::vector<uint8_t> cnData;
        std::string cnPath = CloudMetadataPath(accountId, appId,
            CloudIntercept::kCNFilename);
        if (g_stateProvider->Download(cnPath, cnData)) {
            std::string cnStr(cnData.begin(), cnData.end());
            try { legacyCN = std::stoull(cnStr); } catch (...) {}
        }

        if (legacyResult.status == ManifestFetchStatus::Ok || legacyCN > 0) {
            CloudAppState state;
            state.cn = legacyCN;
            if (legacyResult.status == ManifestFetchStatus::Ok) {
                for (const auto& [name, me] : legacyResult.manifest) {
                    FileEntry fe;
                    fe.sha = me.sha;
                    fe.timestamp = me.timestamp;
                    fe.size = me.size;
                    state.files[name] = std::move(fe);
                }
            }
            if (state.cn > 0 && state.files.empty() && g_stateProvider) {
                std::string blobPrefix = std::to_string(accountId) + "/" +
                                         std::to_string(appId) + "/blobs/";
                std::vector<ICloudProvider::FileInfo> remoteBlobs;
                bool complete = false;
                if (g_stateProvider->ListChecked(blobPrefix, remoteBlobs, &complete) && complete) {
                    for (const auto& fi : remoteBlobs) {
                        std::string filename = fi.path.substr(blobPrefix.size());
                        if (filename.empty() || CloudIntercept::IsReservedBlobFilename(filename))
                            continue;
                        // Strip CAS SHA leaf: "subdir/file.sav/a1b2c3..." -> "subdir/file.sav"
                        size_t lastSlash = filename.rfind('/');
                        if (lastSlash != std::string::npos && lastSlash + 1 < filename.size()) {
                            std::string leaf = filename.substr(lastSlash + 1);
                            if (leaf.size() == 40 &&
                                leaf.find_first_not_of("0123456789abcdef") == std::string::npos) {
                                filename = filename.substr(0, lastSlash);
                            }
                        }
                        if (filename.empty()) continue;
                        FileEntry fe;
                        fe.size = fi.size;
                        fe.timestamp = fi.modifiedTime;
                        // CAS dedup: if multiple SHAs exist for same file, keep largest (latest upload).
                        auto it = state.files.find(filename);
                        if (it != state.files.end() && it->second.timestamp >= fe.timestamp)
                            continue;
                        state.files[filename] = std::move(fe);
                    }
                }
                if (!state.files.empty()) {
                    LOG("[AppState] FetchCloudState app %u: migration repair from cloud (%zu files)",
                        appId, state.files.size());
                }
            }
            LOG("[AppState] FetchCloudState app %u: migrated from legacy (CN=%llu, %zu files)",
                appId, state.cn, state.files.size());

            if (PublishCloudState(accountId, appId, state)) {
                g_stateProvider->Remove(cnPath);
                std::string manifestPath = CloudMetadataPath(accountId, appId,
                    CloudIntercept::kManifestFilename);
                g_stateProvider->Remove(manifestPath);
                std::string legacyCnPath = CloudMetadataPath(accountId, appId,
                    CloudIntercept::kLegacyCNFilename);
                std::string legacyManifestPath = CloudMetadataPath(accountId, appId,
                    CloudIntercept::kLegacyManifestFilename);
                g_stateProvider->Remove(legacyCnPath);
                g_stateProvider->Remove(legacyManifestPath);
                LOG("[AppState] FetchCloudState app %u: legacy files cleaned up", appId);
            }

            return { StateFetchStatus::Ok, std::move(state) };
        }

        LOG("[AppState] FetchCloudState app %u: no state file and no legacy data", appId);
        return { StateFetchStatus::NotFound, {} };
    }

    LOG("[AppState] FetchCloudState app %u: download failed", appId);
    return { StateFetchStatus::FetchFailed, {} };
}

// Public always-fresh fetch. Performs the live read AND refreshes the serve
// cache so the serve path always sees CR's most recent observation.
StateFetchResult FetchCloudState(uint32_t accountId, uint32_t appId) {
    StateFetchResult result = FetchCloudStateLive(accountId, appId);
    RefreshServeCache(accountId, appId, result);
    return result;
}

// Bounded-fetch coordination with circuit-breaker to avoid summing timeouts past the 15s watchdog.
// Leaked, never-destructed (same reason as g_serveCache*): the detached worker
// re-locks g_boundedMtx on completion, possibly during static destruction.
static std::mutex& g_boundedMtx = *new std::mutex();
struct BoundedRead {
    std::promise<StateFetchResult> result;
    std::shared_future<StateFetchResult> ready = result.get_future().share();
    std::atomic<bool> countedTimeout{false};
    bool foreground = false; // guarded by g_boundedMtx
};
struct QueuedInventory {
    uint64_t key;
    int64_t expires;
};
static auto& g_boundedInflight = *new std::unordered_map<uint64_t, std::shared_ptr<BoundedRead>>();
static auto& g_queuedInventories = *new std::deque<QueuedInventory>();
static auto& g_readsDrained = *new std::condition_variable();
static bool g_acceptReads = false;
using WaitClock = std::chrono::steady_clock;
// Guarded by g_boundedMtx. A burst of evaluations shares one short wait,
// even if workers finish fast enough to free a slot between requests.
static WaitClock::time_point g_startupDeadline{};
static std::atomic<int64_t> g_providerSlowUntilMs{0};       // circuit-breaker deadline
static std::atomic<int> g_consecutiveTimeouts{0};           // reset on any successful fetch
static constexpr int kMaxBoundedWorkers = 4;
static constexpr int kCircuitCooldownMs = 8000;             // serve-local window once circuit opens
static constexpr int kCircuitTripThreshold = 2;             // consecutive timeouts before opening

// Standalone users also call these directly. Drain the local read workers
// before changing their provider or reusing the cache under another login.
void AppState_Init(ICloudProvider* provider) {
    std::unique_lock<std::mutex> lock(g_boundedMtx);
    g_acceptReads = false;
    g_startupDeadline = {};
    g_queuedInventories.clear();
    g_readsDrained.wait(lock, [] { return g_boundedInflight.empty(); });
    g_stateProvider = provider;
    g_ownClientId = 0;
    g_consecutiveTimeouts = 0;
    g_providerSlowUntilMs = 0;
    std::lock_guard<std::mutex> cacheLock(g_serveCacheMtx);
    g_serveCache.clear();
    g_publishRevision.clear();
    g_acceptReads = provider != nullptr;
}

void AppState_Shutdown() {
    AppState_Init(nullptr);
}

static std::optional<StateFetchResult> FreshServeState(uint32_t accountId, uint32_t appId) {
    std::lock_guard<std::mutex> lock(g_serveCacheMtx);
    const auto it = g_serveCache.find(ServeCacheKey(accountId, appId));
    if (it == g_serveCache.end()) return {};
    const auto age = NowMs() - it->second.fetchedAtMs;
    if (age < 0 || age >= kServeCacheMaxAgeMs || it->second.foreignSession) return {};
    return it->second.result;
}

static constexpr size_t kStartupSlots = 2;
static constexpr size_t kStartupBacklog = 32;

// A busy startup scan must neither spawn one thread per game nor quietly
// discard the rest of the library. Reuse the same two workers; foreground
// reads can promote a queued item or join its in-flight read at any time.
static void RunInventoryReads(uint64_t key, std::shared_ptr<BoundedRead> read, bool startup) {
    for (;;) {
        const auto account = static_cast<uint32_t>(key >> 32);
        const auto app = static_cast<uint32_t>(key);
        StateFetchResult result;
        try {
            // A speculative read must never migrate or delete legacy metadata.
            const auto revision = PublishRevision(key);
            result = FetchCloudStateLive(account, app, !startup);
            if (!RefreshServeCache(account, app, result, revision))
                result = FreshServeState(account, app).value_or(StateFetchResult{});
        } catch (...) {
            result = {StateFetchStatus::FetchFailed, {}};
        }
        std::lock_guard<std::mutex> lock(g_boundedMtx);
        if (startup && result.status == StateFetchStatus::NotFound) {
            if (read->foreground && g_acceptReads && !IsShuttingDown()) {
                // A real launch joined the canonical lookup. It also needs
                // the legacy check before absence can be authoritative.
                startup = false;
                continue;
            }
            result.status = StateFetchStatus::FetchFailed;
        }
        g_boundedInflight.erase(key);
        read->result.set_value(std::move(result));
        if (g_boundedInflight.empty()) g_readsDrained.notify_all();
        if (!g_acceptReads || IsShuttingDown() ||
            g_boundedInflight.size() >= kStartupSlots || NowMs() < g_providerSlowUntilMs)
            return;
        while (!g_queuedInventories.empty()) {
            const auto pending = g_queuedInventories.front();
            g_queuedInventories.pop_front();
            if (pending.expires < NowMs() || g_boundedInflight.count(pending.key)) continue;
            const auto acct = static_cast<uint32_t>(pending.key >> 32);
            const auto id = static_cast<uint32_t>(pending.key);
            if (HasPendingPublish(acct, id) || FreshServeState(acct, id)) continue;
            key = pending.key;
            read = std::make_shared<BoundedRead>();
            g_boundedInflight.emplace(key, read);
            startup = true;
            break;
        }
        if (!g_boundedInflight.count(key)) return;
    }
}

static StateFetchResult ReadBounded(uint32_t accountId, uint32_t appId,
                                    int deadlineMs, bool startup) {
    const uint64_t key = ServeCacheKey(accountId, appId);
    std::shared_ptr<BoundedRead> read;
    WaitClock::time_point deadline;
    {
        std::lock_guard<std::mutex> lock(g_boundedMtx);
        if (!g_acceptReads) return {StateFetchStatus::FetchFailed, {}};
        if (auto cached = FreshServeState(accountId, appId)) return std::move(*cached);
        if (startup) {
            const auto now = WaitClock::now();
            if (g_startupDeadline == WaitClock::time_point{} ||
                now - g_startupDeadline >= std::chrono::seconds(1))
                g_startupDeadline = now + std::chrono::milliseconds(deadlineMs);
            deadline = g_startupDeadline;
        }
        auto it = g_boundedInflight.find(key);
        if (it != g_boundedInflight.end()) {
            read = it->second;
            if (!startup) read->foreground = true;
        } else {
            if (NowMs() < g_providerSlowUntilMs.load(std::memory_order_relaxed))
                return {StateFetchStatus::Timeout, {}};
            std::erase_if(g_queuedInventories, [key](const auto& item) {
                return item.key == key || item.expires < NowMs();
            });
            if (startup && g_boundedInflight.size() >= kStartupSlots) {
                if (g_queuedInventories.size() < kStartupBacklog)
                    g_queuedInventories.push_back({key, NowMs() + 30000});
                return {StateFetchStatus::Timeout, {}};
            }
            if (g_boundedInflight.size() >= kMaxBoundedWorkers)
                return {StateFetchStatus::Timeout, {}};
            // Cover the whole lifetime, including time waiting to be scheduled
            // and the final cache update after FetchCloudStateLive returns.
            auto guard = std::make_shared<InflightSyncScope>();
            if (!*guard) return {StateFetchStatus::FetchFailed, {}};
            read = std::make_shared<BoundedRead>();
            g_boundedInflight.emplace(key, read);
            try {
                std::thread([key, read, startup, guard] {
                    RunInventoryReads(key, read, startup);
                }).detach();
            } catch (const std::system_error&) {
                g_boundedInflight.erase(key);
                return {StateFetchStatus::FetchFailed, {}};
            }
        }
    }
    auto& future = read->ready;
    // Yield the coroutine while waiting: a hard wait here starves upload tasks and
    // causes k_EResultTimeout (result 16). When no coroutine yield hook is installed
    // (macOS), cap the blocking wait to 1500ms so a rate-limited cloud provider
    // cannot freeze Steam's IPC thread past the UI transport timeout.
    const int effectiveDeadlineMs = (!CoopYield::HasYieldHook() && deadlineMs > 1500)
        ? 1500 : deadlineMs;
    if (!startup) deadline = WaitClock::now() + std::chrono::milliseconds(effectiveDeadlineMs);
    bool ready = false;
    if (startup && WaitClock::now() >= deadline) {
        ready = future.wait_for(std::chrono::milliseconds(0)) == std::future_status::ready;
    } else if (!CoopYield::HasYieldHook()) {
        ready = future.wait_until(deadline) == std::future_status::ready;
    } else {
        CoopYield::PumpUntil([&]() {
            ready = future.wait_for(std::chrono::milliseconds(0)) == std::future_status::ready;
            return ready || std::chrono::steady_clock::now() >= deadline;
        });
    }
    if (ready) {
        StateFetchResult r = future.get();
        if (auto cached = FreshServeState(accountId, appId);
            cached && r.status == StateFetchStatus::Ok && cached->state.cn > r.state.cn)
            r = std::move(*cached);
        if (r.status == StateFetchStatus::Ok || r.status == StateFetchStatus::NotFound)
            g_consecutiveTimeouts.store(0, std::memory_order_relaxed);
        return r;
    }
    // A short evaluation budget says nothing about provider health. Multiple
    // foreground callers waiting on one request also count as one failure.
    if (startup || read->countedTimeout.exchange(true))
        return {StateFetchStatus::Timeout, {}};
    // Trip circuit after kCircuitTripThreshold consecutive timeouts.
    const int cooldownMs = CoopYield::HasYieldHook() ? kCircuitCooldownMs : 30000;
    if (g_consecutiveTimeouts.fetch_add(1, std::memory_order_relaxed) + 1 >= kCircuitTripThreshold) {
        g_providerSlowUntilMs.store(NowMs() + cooldownMs, std::memory_order_relaxed);
        LOG("[AppState] FetchCloudStateBounded app %u: provider exceeded %dms (%d consecutive) "
            "-- circuit open %dms, background fetch continues",
            appId, effectiveDeadlineMs, kCircuitTripThreshold, cooldownMs);
    } else {
        LOG("[AppState] FetchCloudStateBounded app %u: provider exceeded %dms -- serving local "
            "this call, circuit NOT yet open, background fetch continues", appId, effectiveDeadlineMs);
    }
    return { StateFetchStatus::Timeout, {} };
}

StateFetchResult FetchCloudStateBounded(uint32_t accountId, uint32_t appId, int deadlineMs) {
    return ReadBounded(accountId, appId, deadlineMs, false);
}

StateFetchResult FetchStartupInventory(uint32_t accountId, uint32_t appId) {
    // Allow a fast folder read to finish within the shared budget. Cache
    // hits always return immediately, even after the budget is spent.
    return ReadBounded(accountId, appId, 4, true);
}

// Serve-path accessor: reuse a recent snapshot when provably safe, else live.
StateFetchResult FetchCloudStateForServe(uint32_t accountId, uint32_t appId) {
    {
        std::lock_guard<std::mutex> lk(g_serveCacheMtx);
        auto it = g_serveCache.find(ServeCacheKey(accountId, appId));
        if (it != g_serveCache.end()) {
            const ServeCacheEntry& e = it->second;
            int64_t ageMs = NowMs() - e.fetchedAtMs;
            // Reuse only when fresh and the snapshot had no foreign session;
            // otherwise go live (under contention another machine may publish a
            // newer state at any moment).
            if (ageMs >= 0 && ageMs < kServeCacheMaxAgeMs && !e.foreignSession) {
                LOG("[AppState] FetchCloudStateForServe app %u: cache hit (CN=%llu, age=%lldms)",
                    appId, (unsigned long long)e.cn, (long long)ageMs);
                return e.result;
            }
        }
    }
    // Miss / stale / contention -> live fetch on bg thread.
    // When no coroutine yield hook is installed (macOS), bound the wait so a rate-limited
    // cloud provider cannot stall Steam's IPC thread past the transport timeout.
    if (!CoopYield::HasYieldHook()) {
        return FetchCloudStateBounded(accountId, appId, 4000);
    }
    auto fetchFut = std::async(std::launch::async, [accountId, appId]() {
        return FetchCloudState(accountId, appId);
    });
    CoopYield::PumpUntil([&fetchFut]() {
        return fetchFut.wait_for(std::chrono::milliseconds(0)) ==
               std::future_status::ready;
    });
    return fetchFut.get();
}

// Caller must validate the live base and hold the per-app sync mutex for RMW.
static bool WriteCloudState(uint32_t accountId, uint32_t appId,
                            const CloudAppState& state, bool updateCN) {
    std::string json = SerializeState(state);
    std::string statePath = CloudMetadataPath(accountId, appId, kStateFilename);

    if (!g_stateProvider->Upload(statePath,
            reinterpret_cast<const uint8_t*>(json.data()), json.size())) {
        LOG("[AppState] PublishCloudState app %u: upload failed", appId);
        return false;
    }

    // Keep cn.cloudredirect in sync for lightweight CN probes.
    if (updateCN && state.cn > 0) {
        std::string cnStr = std::to_string(state.cn);
        std::string cnPath = CloudMetadataPath(accountId, appId,
            CloudIntercept::kCNFilename);
        g_stateProvider->Upload(cnPath,
            reinterpret_cast<const uint8_t*>(cnStr.data()), cnStr.size());
    }

    RefreshServeCache(accountId, appId, {StateFetchStatus::Ok, state}, {}, true);

    LOG("[AppState] PublishCloudState app %u: published CN=%llu, %zu files",
        appId, state.cn, state.files.size());
    return true;
}

bool PublishCloudState(uint32_t accountId, uint32_t appId,
                       const CloudAppState& state, bool lockOnly) {
    InflightSyncScope guard;
    if (!guard) return false;
    if (!g_stateProvider || !g_stateProvider->IsAuthenticated()) {
        LOG("[AppState] PublishCloudState app %u: provider unavailable", appId);
        return false;
    }

    // Heal or drop any manifest entry whose blob isn't durable on the provider, so
    // we never publish a state pointing at blobs that 404 elsewhere. lockOnly skips
    // it: a session-release publish reuses the manifest CompleteBatch just verified.
    CloudAppState verified = state;
    if (!lockOnly &&
        !VerifyAndHealManifestForPublish(accountId, appId, verified)) {
        LOG("[AppState] PublishCloudState app %u: cannot verify blobs, deferring publish", appId);
        return false;
    }

    // Refuse to move the changenumber backward, like the real server. Re-fetch the
    // cloud CN and reject a stale RMW (e.g. the session lock republish) that would
    // clobber a newer CN another machine published in the window. Equal CN is fine.
    {
        auto current = FetchCloudStateLive(accountId, appId,
                                           /*allowLegacyMigration=*/false);
        if (current.status == StateFetchStatus::Ok && current.state.cn > verified.cn) {
            LOG("[AppState] PublishCloudState app %u: REFUSED -- cloud CN=%llu is newer than "
                "publish CN=%llu (would regress changelist); leaving cloud state intact",
                appId, (unsigned long long)current.state.cn,
                (unsigned long long)verified.cn);
            return false;
        }
        // Fail-closed: an inconclusive re-fetch can't prove we won't regress a newer
        // cloud CN. NotFound is genuinely empty (fresh app) so publishing is safe;
        // Timeout/FetchFailed/ParseFailed are not -- refuse so the caller retries.
        if (current.status != StateFetchStatus::Ok &&
            current.status != StateFetchStatus::NotFound) {
            LOG("[AppState] PublishCloudState app %u: REFUSED -- cannot verify cloud CN "
                "(status=%d); deferring publish to avoid a blind regression",
                appId, static_cast<int>(current.status));
            return false;
        }
    }

    return WriteCloudState(accountId, appId, verified, !lockOnly);
}

SessionAcquireResult AcquireCloudSession(uint32_t accountId, uint32_t appId,
                                        const SessionLock& session, bool force, bool allowPrepared) {
#ifdef __APPLE__
    if (allowPrepared) {
        if (auto prepared = LaunchPreparation::Take(accountId, appId, session.clientId, force))
            return std::move(*prepared);
    }
#endif
    InflightSyncScope guard;
    if (!guard) return {};
    WaitForPendingPublish(accountId, appId);
    auto mutex = AcquireAppSyncMutex(accountId, appId);
    auto lock = CoopYield::LockCooperatively(*mutex);
    auto current = FetchCloudState(accountId, appId);
    if (current.status == StateFetchStatus::NotFound)
        return {SessionAcquireStatus::NotFound, {}};
    if (current.status != StateFetchStatus::Ok) return {};
    if (current.state.hasActiveSession() &&
        current.state.session.clientId != session.clientId && !force)
        return {SessionAcquireStatus::Conflict, std::move(current.state)};
    // The base was fetched inside the lock immediately above. A second fetch
    // cannot make this read/write atomic on providers without conditional writes;
    // it only adds a round trip. Preserve the entire freshly fetched manifest.
    current.state.session = session;
    if (!WriteCloudState(accountId, appId, current.state, false)) return {};
    return {SessionAcquireStatus::Acquired, std::move(current.state)};
}

void ReleaseCloudSession(uint32_t accountId, uint32_t appId, uint64_t clientId) {
    InflightSyncScope guard;
    if (!guard) return;
    // Wait for any deferred CompleteBatch publish to land before releasing the
    // session. This ensures the cloud state is durable (at the batch CN) before
    // another machine can acquire and fetch it.
    WaitForPendingPublish(accountId, appId);

    // Sync mutex: serialize state RMW to prevent interleaved publishes.
    auto syncMtx = AcquireAppSyncMutex(accountId, appId);
    std::lock_guard<std::mutex> syncLock(*syncMtx);

    auto result = FetchCloudState(accountId, appId);
    if (result.status != StateFetchStatus::Ok) return;

    auto& state = result.state;
    if (state.session.clientId == clientId || clientId == 0) {
        // Only release the lock; the file list and CN were already committed by the
        // upload batch. Don't rebuild the manifest from local blobs here -- that
        // advertises files before their blobs are durably uploaded.
        state.session = {};
        if (!WriteCloudState(accountId, appId, state, false)) {
            LOG("[AppState] ReleaseCloudSession app %u: publish failed (best-effort)", appId);
        }
        LOG("[AppState] ReleaseCloudSession app %u: session cleared (client=%llu)",
            appId, clientId);
    }
}

CloudAppState MigrateFromLegacy(uint64_t cn,
                                 const std::unordered_map<std::string, FileEntry>& legacyFiles) {
    CloudAppState state;
    state.cn = cn;
    state.files = legacyFiles;
    return state;
}

} // namespace CloudStorage
