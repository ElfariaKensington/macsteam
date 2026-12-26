#include "launch_preparation.h"
#include "cloud_intercept.h"
#include "file_util.h"
#include "json.h"
#include "log.h"
#include <atomic>
#include <charconv>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <string_view>
#include <thread>
#include <sys/stat.h>
#include <unordered_set>
#include <unistd.h>
namespace LaunchPreparation {
namespace {
struct Entry {
    uint32_t app = 0;
    uint64_t client = 0, action = 0;
    bool claimed = false, canceled = false;
    std::condition_variable changed;
    std::promise<CloudStorage::SessionAcquireResult> result;
    std::shared_future<CloudStorage::SessionAcquireResult> ready = result.get_future().share();
    std::promise<void> finished;
    std::shared_future<void> done = finished.get_future().share();
};
std::mutex mutex;
std::atomic<bool> stopping{true};
std::atomic<uint64_t> ownClient{0};
uint32_t account = 0;
std::string clientPath;

// Steam labels background library checks "eval". Never infer that a call is
// speculative just because it arrived soon after boot. Look at new records
// only, and consume each indication once. Any ambiguity uses the live path.
using Clock = std::chrono::steady_clock;
struct StartupLog {
    std::string path;
    Clock::time_point until;
    ino_t inode = 0;
    off_t offset = 0;
    std::string partial;
    std::unordered_set<uint32_t> evaluating, launching, answeredDuringPartial;

    void DiscardPending() {
        evaluating.clear();
        partial.clear();
        answeredDuringPartial.clear();
    }

    void Reset(const std::string& steam) {
        *this = {};
        path = steam + "/logs/cloud_log.txt";
        until = Clock::now() + std::chrono::seconds(30);
        struct stat st{};
        if (stat(path.c_str(), &st) == 0) {
            inode = st.st_ino;
            offset = st.st_size;
        }
    }

    bool Consume(uint32_t app) {
        if (Clock::now() >= until || launching.count(app)) return false;
        struct stat st{};
        if (stat(path.c_str(), &st) != 0) {
            DiscardPending();
            return false;
        }
        if (st.st_ino != inode || st.st_size < offset) {
            inode = st.st_ino;
            offset = 0;
            DiscardPending();
        }
        constexpr off_t maxBytes = 64 * 1024;
        if (st.st_size - offset > maxBytes) {
            offset = st.st_size;
            DiscardPending();
            return false;
        }
        if (st.st_size > offset) {
            std::ifstream file(path, std::ios::binary);
            std::string bytes(static_cast<size_t>(st.st_size - offset), '\0');
            if (!file.seekg(offset).read(bytes.data(), bytes.size())) {
                offset = st.st_size;
                DiscardPending();
                return false;
            }
            offset = st.st_size;
            partial += bytes;
            size_t start = 0, end;
            while ((end = partial.find('\n', start)) != std::string::npos) {
                const bool first = start == 0;
                std::string_view line(partial.data() + start, end - start);
                start = end + 1;
                constexpr std::string_view prefix = "[AppID ";
                const auto pos = line.find(prefix);
                if (pos == std::string_view::npos) continue;
                uint32_t id = 0;
                const auto parsed = std::from_chars(line.data() + pos + prefix.size(),
                                                    line.data() + line.size(), id);
                if (parsed.ec != std::errc()) continue;
                const auto suffix = line.substr(parsed.ptr - line.data());
                if ((suffix == "] Starting sync (eval,)" || suffix == "] Starting sync (eval,)\r") &&
                    !(first && answeredDuringPartial.count(id)))
                    evaluating.insert(id);
                else if (suffix.starts_with("] Starting sync ("))
                    evaluating.erase(id);
            }
            if (start != 0) answeredDuringPartial.clear();
            partial.erase(0, start);
            if (partial.size() > maxBytes) { DiscardPending(); return false; }
        }
        // A full query already consumes the marker even if an unfinished
        // line makes us fall back. Its completion must not defer a later launch.
        const bool matched = evaluating.erase(app) != 0;
        if (partial.empty()) return matched;
        answeredDuringPartial.insert(app);
        return false;
    }
};
StartupLog startup;
std::map<uint32_t, std::shared_ptr<Entry>> entries;
std::thread watcher;
std::vector<std::pair<std::shared_future<void>, std::thread>> workers;

void Prepare(uint32_t app, uint64_t action) {
    const auto client = ownClient.load();
    LOG("[LaunchPrep] early launch app=%u (known-client=%d, selected=%d)", app, client != 0, CloudIntercept::IsNamespaceApp(app));
    if (!CloudIntercept::IsNamespaceApp(app)) return;
    std::lock_guard<std::mutex> lock(mutex);
    if (stopping) return;
    if (Clock::now() < startup.until) startup.launching.insert(app);
    if (!client) return;
    std::shared_ptr<Entry> previous;
    if (auto it = entries.find(app); it != entries.end()) {
        if (it->second->action == action) return;
        previous = it->second;
        previous->canceled = true;
        previous->changed.notify_all();
    }
    auto entry = std::make_shared<Entry>(); entry->app = app; entry->client = client; entry->action = action;
    entries[app] = entry;
    workers.emplace_back(entry->done, std::thread([entry, previous] {
        if (previous) previous->done.wait();
        auto started = std::chrono::steady_clock::now();
        CloudStorage::SessionAcquireResult result;
        bool run;
        { std::lock_guard<std::mutex> lock(mutex); run = !stopping && !entry->canceled; }
        if (run) try {
            char host[256] = {};
            gethostname(host, sizeof(host) - 1);
            CloudStorage::SessionLock session{entry->client, host,
                static_cast<uint64_t>(time(nullptr)), "active"};
            result = CloudStorage::AcquireCloudSession(account, entry->app, session,
                                                       false, /*allowPrepared=*/false);
        } catch (...) {}
        const bool acquired = result.status == CloudStorage::SessionAcquireStatus::Acquired;
        entry->result.set_value(std::move(result));
        LOG("[LaunchPrep] app=%u prepared in %lldms (acquired=%d)", entry->app,
            (long long)std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::steady_clock::now() - started).count(), acquired);
        bool release = false;
        {
            std::unique_lock<std::mutex> lock(mutex);
            entry->changed.wait_for(lock, std::chrono::seconds(90), [&] {
                return entry->claimed || entry->canceled || stopping;
            });
            release = acquired && !entry->claimed;
            if (!entry->claimed) entry->canceled = true;
        }
        // Canceled/failed launches must never leave a remote game-running lock.
        if (release) {
            try { CloudStorage::ReleaseCloudSession(account, entry->app, entry->client); }
            catch (...) {}
        }
        {
            std::lock_guard<std::mutex> lock(mutex);
            auto it = entries.find(entry->app);
            if (it != entries.end() && it->second == entry) entries.erase(it);
        }
        entry->finished.set_value();
    }));
}

std::shared_ptr<Entry> Find(uint32_t requestedAccount, uint32_t app) {
    if (requestedAccount != account || stopping) return {};
    std::lock_guard<std::mutex> lock(mutex);
    const auto it = entries.find(app);
    return it == entries.end() ? nullptr : it->second;
}
}

bool ConsumeStartupEvaluation(uint32_t requestedAccount, uint32_t app) {
    if (stopping || requestedAccount != account) return false;
    std::lock_guard<std::mutex> lock(mutex);
    return !stopping && !entries.count(app) && startup.Consume(app);
}

void RememberClient(uint64_t client) {
    if (!client || stopping || ownClient.exchange(client) == client) return;
    auto value = Json::Object();
    value.objVal["account"] = Json::Number(account);
    // Client IDs can exceed JSON's exact floating-point integer range.
    value.objVal["client"] = Json::String(std::to_string(client));
    FileUtil::AtomicWriteText(clientPath, Json::Stringify(value));
}

std::optional<CloudStorage::StateFetchResult> State(uint32_t requestedAccount, uint32_t app) {
    auto entry = Find(requestedAccount, app);
    if (!entry) return {};
    bool canceled;
    {
        std::lock_guard<std::mutex> lock(mutex);
        canceled = entry->canceled;
    }
    if (canceled) { entry->done.wait(); return {}; }
    const auto result = entry->ready.get();
    if (result.status != CloudStorage::SessionAcquireStatus::Acquired) return {};
    LOG("[LaunchPrep] app=%u using reserved cloud state for launch sync", app);
    return CloudStorage::StateFetchResult{CloudStorage::StateFetchStatus::Ok, result.state};
}

std::optional<CloudStorage::SessionAcquireResult> Take(uint32_t requestedAccount, uint32_t app,
                                                      uint64_t client, bool force) {
    auto entry = Find(requestedAccount, app);
    if (!entry) return {};
    bool cancel;
    {
        std::lock_guard<std::mutex> lock(mutex);
        cancel = entry->canceled || entry->client != client;
        if (cancel) entry->canceled = true;
        else { entry->claimed = true; entries.erase(app); }
        entry->changed.notify_all();
    }
    if (cancel) { entry->done.wait(); return {}; }
    auto result = entry->ready.get();
    if (force && result.status != CloudStorage::SessionAcquireStatus::Acquired) return {};
    LOG("[LaunchPrep] app=%u consumed prepared session", app);
    return result;
}

void Start(const std::string& root, const std::string& steam, uint32_t currentAccount) {
    if (!stopping.exchange(false)) return;
    account = currentAccount;
    startup.Reset(steam);
    clientPath = root + "/launch-client.json";
    std::ifstream saved(clientPath);
    std::string json((std::istreambuf_iterator<char>(saved)), {});
    const auto value = Json::Parse(json);
    if (value["account"].integer() == currentAccount) {
        try { ownClient = std::stoull(value["client"].str()); } catch (...) {}
    }
    if (auto client = ownClient.load()) CloudStorage::NoteOwnClientId(client);
    watcher = std::thread([steam] {
        const std::string path = steam + "/logs/console_log.txt";
        std::error_code initialError;
        uint64_t offset = std::filesystem::file_size(path, initialError);
        if (initialError) offset = 0;
        std::string pending;
        std::map<uint32_t, uint64_t> seenActions;
        while (!stopping) {
            std::error_code ec;
            const auto size = std::filesystem::file_size(path, ec);
            if (!ec && size < offset) { offset = 0; pending.clear(); }
            if (!ec && size > offset) {
                std::ifstream log(path);
                log.seekg(offset);
                std::string chunk((std::istreambuf_iterator<char>(log)), {});
                offset += chunk.size();
                pending += chunk;
            }
            size_t newline;
            while ((newline = pending.find('\n')) != std::string::npos) {
                std::string line = pending.substr(0, newline);
                pending.erase(0, newline + 1);
                const auto start = line.find("GameAction [AppID ");
                if (start == std::string::npos) continue;
                uint32_t app = 0;
                const auto id = start + strlen("GameAction [AppID ");
                if (std::from_chars(line.data() + id, line.data() + line.size(), app).ec != std::errc()) continue;
                const auto actionPosition = line.find(", ActionID ", id);
                if (actionPosition == std::string::npos) continue;
                uint64_t action = 0;
                if (std::from_chars(line.data() + actionPosition + strlen(", ActionID "),
                    line.data() + line.size(), action).ec != std::errc()) continue;
                const bool early = line.find("LaunchApp changed task to UpdatingAppTicket") != std::string::npos ||
                    line.find("LaunchApp changed task to UpdatingAppInfo") != std::string::npos ||
                    line.find("LaunchApp changed task to ShowLaunchOption") != std::string::npos ||
                    line.find("LaunchApp changed task to ProcessingInstallScript") != std::string::npos ||
                    line.find("LaunchApp changed task to SynchronizingCloud") != std::string::npos;
                if (early) {
                    // Cached tickets skip UpdatingAppTicket entirely. Observe the
                    // first available stage, exactly once per launch action.
                    auto seen = seenActions.find(app);
                    if (seen == seenActions.end() || seen->second != action) {
                        seenActions[app] = action;
                        Prepare(app, action);
                    }
                } else if (line.find("LaunchApp") != std::string::npos &&
                         (line.find("Failed") != std::string::npos || line.find("Cancelled") != std::string::npos || line.find("Canceled") != std::string::npos)) {
                    if (auto entry = Find(account, app)) {
                        std::lock_guard<std::mutex> lock(mutex);
                        if (entry->action == action) {
                            entry->canceled = true; entry->changed.notify_all();
                        }
                    }
                }
            }
            for (auto it = workers.begin(); it != workers.end();) {
                if (it->first.wait_for(std::chrono::seconds(0)) == std::future_status::ready) {
                    if (it->second.joinable()) it->second.join();
                    it = workers.erase(it);
                } else ++it;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(100));
        }
    });
}
void Shutdown() {
    stopping = true;
    if (watcher.joinable()) watcher.join();
    {
        std::lock_guard<std::mutex> lock(mutex);
        for (auto& [app, entry] : entries) entry->changed.notify_all();
    }
    for (auto& worker : workers) if (worker.second.joinable()) worker.second.join();
    std::lock_guard<std::mutex> lock(mutex);
    workers.clear(); entries.clear(); ownClient = 0;
    startup = {};
}
}
