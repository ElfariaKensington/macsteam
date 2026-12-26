#include "stats_account_sync.h"
#include "cloud_metadata_paths.h"
#include "cloud_storage.h"
#include "json.h"
#include "log.h"
#include "stats_store.h"
#include <charconv>

bool StatsAccountSync::Pull(uint32_t account, Snapshot& out) {
    if (!account) return false;
    std::lock_guard<std::mutex> lock(mutex);
    return Refresh(account, &out);
}

void StatsAccountSync::Push(uint32_t account, const Snapshot& updates,
                            const std::unordered_set<uint32_t>& resets) {
    if (!account || updates.empty()) return;
    std::lock_guard<std::mutex> lock(mutex);
    auto& item = pending[account];
    item.resets.insert(resets.begin(), resets.end());
    for (const auto& [app, text] : updates) {
        if (!app) continue;
        auto old = item.updates.find(app);
        if (old == item.updates.end() || resets.count(app)) item.updates[app] = text;
        else old->second = StatsStore::MergeAppStatsJson(old->second, text);
    }
    if (!Refresh(account, nullptr))
        LOG("[Stats] Account read unavailable, retaining local updates for the next refresh");
}

bool StatsAccountSync::Refresh(uint32_t account, Snapshot* out) {
    CloudStorage::InflightSyncScope guard;
    if (!guard || !CloudStorage::IsCloudActive()) return false;
    std::vector<uint8_t> data;
    constexpr auto scope = CloudIntercept::kAccountScopeAppId;
    auto status = CloudStorage::FetchCloudMetadataStatus(account, scope, "stats.json", data);
    if (status == CloudStorage::MetadataFetch::Error) return false;
    Json::Value root = Json::Object();
    if (status == CloudStorage::MetadataFetch::Ok) {
        if (data.empty()) return false;
        root = Json::ParseStrict(std::string(data.begin(), data.end()));
        if (root.type != Json::Type::Object) return false;
    }
    auto it = pending.find(account);
    if (it != pending.end()) {
        bool changed = false;
        for (const auto& [app, text] : it->second.updates) {
            const auto key = std::to_string(app);
            const auto& prior = root[key];
            if (root.has(key) && prior.type != Json::Type::Object) return false;
            const std::string merged = it->second.resets.count(app) ? text :
                StatsStore::MergeAppStatsJson(root.has(key) ? Json::Stringify(prior) : "", text);
            auto value = Json::ParseStrict(merged);
            if (value.type != Json::Type::Object) return false;
            if (!Json::DeepEqual(prior, value)) {
                root.objVal[key] = std::move(value);
                changed = true;
            }
        }
        if (changed)
            CloudStorage::UploadCloudMetadataTextAsync(account, scope, "stats.json", Json::Stringify(root));
        pending.erase(it);
    }
    if (out) {
        out->clear();
        for (const auto& [key, entry] : root.objVal) {
            uint32_t app = 0;
            auto [end, error] = std::from_chars(key.data(), key.data() + key.size(), app);
            if (error == std::errc() && end == key.data() + key.size() && app)
                out->emplace(app, Json::Stringify(entry));
        }
    }
    return true;
}
