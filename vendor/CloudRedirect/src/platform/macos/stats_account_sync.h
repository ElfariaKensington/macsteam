#pragma once
#include <cstdint>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>

// The account blob includes games from other devices. Failed reads leave
// local changes pending until the next successful refresh for that account.
class StatsAccountSync {
public:
    using Snapshot = std::unordered_map<uint32_t, std::string>;
    bool Pull(uint32_t account, Snapshot& out);
    void Push(uint32_t account, const Snapshot& updates, const std::unordered_set<uint32_t>& resets);
private:
    struct Pending {
        Snapshot updates;
        std::unordered_set<uint32_t> resets;
    };
    std::mutex mutex;
    std::unordered_map<uint32_t, Pending> pending;
    bool Refresh(uint32_t account, Snapshot* out);
};
