#include "appinfo_cache.h"
#include "file_util.h"

#include <fstream>
#include <map>
#include <mutex>
#include <optional>

namespace AppInfoCache {
namespace {
namespace fs = std::filesystem;
using namespace AutoCloudUtil;
using Clock = std::chrono::steady_clock;
using Bytes = std::vector<uint8_t>;

struct Stamp {
    fs::file_time_type time;
    uintmax_t size;
    bool operator==(const Stamp&) const = default;
};

std::optional<Stamp> Stat(const fs::path& path) {
    std::error_code ec;
    auto time = fs::last_write_time(path, ec);
    if (ec) return {};
    auto size = fs::file_size(path, ec);
    if (ec || size < 16 || size > kMaxAppInfoBytes) return {};
    return Stamp{time, size};
}

bool Read(std::ifstream& file, size_t start, size_t length, Bytes& bytes) {
    bytes.resize(length);
    return file.seekg(start).read(reinterpret_cast<char*>(bytes.data()), length).good();
}

struct Entry {
    size_t start, length;
    std::shared_ptr<Record> parsed;
};

struct Source {
    fs::path path;
    Stamp stamp;
    size_t table = 0, tableSize = 0;
    uint32_t stringCount = 0;
    std::vector<std::string> strings;
    std::unordered_map<uint32_t, Entry> entries;

    bool IndexShard(std::ifstream& file, const Bytes& header) {
        size_t pos = 8;
        uint32_t shard, shards, count, indexSize, stringsSize, dataSize;
        if (!ReadU32(header, pos, shard) || !ReadU32(header, pos, shards) ||
            !ReadU32(header, pos, count) || !ReadU32(header, pos, indexSize) ||
            !ReadU32(header, pos, stringCount) || !ReadU32(header, pos, stringsSize) ||
            !ReadU32(header, pos, dataSize)) return false;
        if (shard >= shards || count > indexSize / 16 || count > 1000000 ||
            indexSize > 64 * 1024 * 1024 || 44ULL + indexSize + stringsSize + dataSize != stamp.size)
            return false;
        table = 44 + indexSize;
        tableSize = stringsSize;
        const size_t data = table + tableSize;
        Bytes index;
        if (!Read(file, 44, indexSize, index)) return false;
        pos = 0;
        for (uint32_t i = 0; i < count; ++i) {
            uint32_t app, offset, size, extra;
            if (!ReadU32(index, pos, app) || !ReadU32(index, pos, offset) ||
                !ReadU32(index, pos, size) || !ReadU32(index, pos, extra) ||
                extra > index.size() - pos || offset > dataSize || size < 20 ||
                size > dataSize - offset) return false;
            pos += extra;
            if (!entries.emplace(app, Entry{data + offset + 20, size - 20, {}}).second)
                return false;
        }
        return pos == indexSize;
    }

    bool IndexLegacy(std::ifstream& file, const Bytes& header) {
        size_t pos = 8;
        uint32_t low, high;
        if (!ReadU32(header, pos, low) || !ReadU32(header, pos, high) ||
            high != 0 || low < 16 || low > stamp.size - 4) return false;
        table = low + 4;
        tableSize = stamp.size - table;
        Bytes bytes;
        pos = 0;
        if (!Read(file, low, 4, bytes) || !ReadU32(bytes, pos, stringCount)) return false;
        for (size_t off = 16; off + 8 <= low;) {
            if (!Read(file, off, 8, bytes)) return false;
            uint32_t app, size;
            pos = 0;
            if (!ReadU32(bytes, pos, app) || !app) break;
            off += 8;
            if (!ReadU32(bytes, pos, size) || size > low - off || size < 60) return false;
            if (entries.size() >= 1000000 ||
                !entries.emplace(app, Entry{off + 60, size - 60, {}}).second) return false;
            off += size;
        }
        return true;
    }

    bool Index(bool sharded) {
        std::ifstream file(path, std::ios::binary);
        Bytes header;
        uint32_t magic;
        size_t pos = 0;
        if (!Read(file, 0, sharded ? 44 : 16, header) || !ReadU32(header, pos, magic)) return false;
        if (sharded) {
            if (magic != 0x0756442a || !IndexShard(file, header)) return false;
        } else if (magic != 0x07564429 || !IndexLegacy(file, header)) return false;
        return stringCount <= tableSize && stringCount <= kMaxAppInfoStrings &&
               tableSize <= 64 * 1024 * 1024;
    }

    std::shared_ptr<const Record> Parse(uint32_t app) {
        auto& entry = entries.at(app);
        if (entry.parsed) return entry.parsed;
        if (entry.length > 16 * 1024 * 1024 || !entry.length) return {};
        std::ifstream file(path, std::ios::binary);
        Bytes bytes;
        if (strings.empty()) {
            if (!Read(file, table, tableSize, bytes)) return {};
            std::vector<std::string> labels;
            labels.reserve(stringCount);
            size_t pos = 0;
            for (uint32_t i = 0; i < stringCount; ++i) {
                if (pos >= bytes.size()) return {};
                auto name = ReadCStringFromBytes(bytes, pos);
                if (bytes[pos - 1] != 0 || name.size() > 4096) return {};
                labels.push_back(std::move(name));
            }
            if (pos != bytes.size()) return {};
            strings = std::move(labels);
        }
        if (!Read(file, entry.start, entry.length, bytes)) return {};
        size_t pos = 0;
        bool valid = true;
        auto tree = ParseAppInfoKV(bytes, pos, strings, 0, &valid);
        if (!valid || pos != bytes.size()) return {};
        const auto* root = FindChild(tree, "appinfo");
        const auto& fields = root ? root->children : tree;
        auto result = std::make_shared<Record>();
        if (auto* common = FindChild(fields, "common"))
            if (auto* name = FindChild(common->children, "name"); name && name->hasString)
                result->name = name->stringValue;
        if (auto* ufs = FindChild(fields, "ufs")) result->ufs = ufs->children;
        entry.parsed = result;
        return result;
    }
};

struct Catalog {
    fs::path root;
    std::map<fs::path, Source> sources;
    std::unordered_map<uint32_t, Source*> apps;
    fs::file_time_type directoryStamp{};
    Clock::time_point scanned{};

    void Refresh(const fs::path& path, bool sharded, std::optional<Stamp> stamp) {
        auto it = sources.find(path);
        if (it != sources.end()) {
            if (stamp == it->second.stamp) return;
            for (const auto& item : it->second.entries) apps.erase(item.first);
            sources.erase(it);
        }
        if (!stamp) return;
        Source source;
        source.path = path;
        source.stamp = *stamp;
        if (!source.Index(sharded)) return;
        auto& saved = sources.emplace(path, std::move(source)).first->second;
        for (const auto& item : saved.entries) apps[item.first] = &saved;
    }

    void Scan(const fs::path& directory, fs::file_time_type modified) {
        std::error_code ec;
        bool sharded = false;
        for (fs::directory_iterator i(directory, ec), end; !ec && i != end; i.increment(ec)) {
            const auto name = FileUtil::PathToUtf8(i->path().filename());
            if (name.size() != 14 || !name.starts_with("appinfo_") || !name.ends_with(".vdf") ||
                name.find_first_not_of("0123456789abcdefABCDEF", 8) != 10) continue;
            if (!sharded && sources.count(root / "appinfo.vdf")) {
                apps.clear();
                sources.clear();
            }
            sharded = true;
            Refresh(i->path(), true, Stat(i->path()));
        }
        if (!sharded) {
            if (!sources.count(root / "appinfo.vdf")) {
                apps.clear();
                sources.clear();
            }
            auto legacy = root / "appinfo.vdf";
            Refresh(legacy, false, Stat(legacy));
        }
        directoryStamp = modified;
        scanned = Clock::now();
    }

    std::shared_ptr<const Record> Get(const fs::path& cache, uint32_t app) {
        if (cache != root) { *this = {}; root = cache; }
        const auto directory = root / "appinfo";
        std::error_code ec;
        const auto modified = fs::last_write_time(directory, ec);
        if (modified != directoryStamp ||
            (!apps.count(app) && Clock::now() - scanned > std::chrono::seconds(1)))
            Scan(directory, modified);
        auto found = apps.find(app);
        if (found == apps.end()) return {};
        auto& source = *found->second;
        const auto stamp = Stat(source.path);
        if (stamp != source.stamp) {
            const auto path = source.path;
            Refresh(path, path.parent_path() == directory, stamp);
            found = apps.find(app);
            if (found == apps.end()) return {};
        }
        return found->second->Parse(app);
    }
};
} // namespace

std::shared_ptr<const Record> Load(const std::string& steamPath, uint32_t appId) {
    if (steamPath.empty() || !appId) return {};
    static std::mutex mutex;
    static Catalog catalog;
    std::lock_guard<std::mutex> lock(mutex);
    try {
        return catalog.Get(FileUtil::Utf8ToPath(steamPath) / "appcache", appId);
    } catch (const std::exception&) {
        return {};
    }
}

} // namespace AppInfoCache
