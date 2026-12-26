#include "appinfo_cache.h"
#include "autocloud_scan.h"
#include <filesystem>
#include <fstream>
#include <future>
#include <iostream>
#include <stdexcept>
#include <unistd.h>

#define CHECK(expr) do { if (!(expr)) throw std::runtime_error(#expr); } while (false)
namespace fs = std::filesystem;
using Bytes = std::vector<uint8_t>;

static void Put(Bytes& b, uint32_t n) {
    for (int shift = 0; shift < 32; shift += 8) b.push_back(static_cast<uint8_t>(n >> shift));
}
static void Text(Bytes& b, const std::string& s) {
    b.insert(b.end(), s.begin(), s.end());
    b.push_back(0);
}

static Bytes Fixture(bool shard, uint32_t id, const std::string& name, bool end = true) {
    std::vector<std::string> keys = {"appinfo", "common", "name", "ufs", "savefiles", "0",
        "root", "path", "pattern", "recursive", "rootoverrides", "os", "useinstead"};
    Bytes labels, data(shard ? 20 : 60);
    for (const auto& key : keys) Text(labels, key);
    auto field = [&](uint8_t type, uint32_t key) { data.push_back(type); Put(data, key); };
    auto string = [&](uint32_t key, const std::string& text) { field(1, key); Text(data, text); };
    field(0, 0); field(0, 1); string(2, name); data.push_back(8);
    field(0, 3); field(0, 4); field(0, 5);
    string(6, "GameInstall"); string(7, "saves"); string(8, "*.sav");
    field(2, 9); Put(data, 1);
    data.insert(data.end(), {8, 8});
    field(0, 10); field(0, 5); string(6, "GameInstall");
    string(11, "Windows"); string(12, "WinSavedGames");
    data.insert(data.end(), {8, 8, 8, 8});
    if (end) data.push_back(8);
    Bytes bytes;
    Put(bytes, shard ? 0x0756442a : 0x07564429); Put(bytes, 1);
    if (shard) {
        // App 620 deliberately lives in shard 7. IDs do not map by low byte.
        Put(bytes, 7); Put(bytes, 256); Put(bytes, 1); Put(bytes, 80);
        Put(bytes, keys.size()); Put(bytes, labels.size()); Put(bytes, data.size());
        Put(bytes, 0); Put(bytes, 0);
        Put(bytes, id); Put(bytes, 0); Put(bytes, data.size()); Put(bytes, 64);
        bytes.resize(44 + 80);
        bytes.insert(bytes.end(), labels.begin(), labels.end());
        bytes.insert(bytes.end(), data.begin(), data.end());
    } else {
        Put(bytes, 16 + 8 + data.size() + 4); Put(bytes, 0);
        Put(bytes, id); Put(bytes, data.size());
        bytes.insert(bytes.end(), data.begin(), data.end());
        Put(bytes, 0); Put(bytes, keys.size());
        bytes.insert(bytes.end(), labels.begin(), labels.end());
    }
    return bytes;
}

static void Save(const fs::path& path, const Bytes& b) {
    std::ofstream out(path, std::ios::binary);
    CHECK(out.write(reinterpret_cast<const char*>(b.data()), b.size()).good());
}

static void Verify(const std::string& root, const std::string& name) {
    CHECK(AutoCloudScan::GetAppName(root, 620) == name);
    auto rules = AutoCloudScan::GetRules(root, 620);
    CHECK(rules.size() == 1 && rules[0].recursive && rules[0].pattern == "*.sav");
    CHECK(rules[0].cloudRoot == "GameInstall" && rules[0].path == "saves");
    auto overrides = AutoCloudScan::GetRootOverrides(root, 620);
    CHECK(overrides.size() == 1 && overrides[0].useInstead == "WinSavedGames");
    CHECK(!AppInfoCache::Load(root, 999));
}
int main() {
    auto temp = (fs::temp_directory_path() / "cr-appinfo-XXXXXX").string();
    if (!mkdtemp(temp.data())) return 2;
    struct Cleanup {
        fs::path path;
        ~Cleanup() { std::error_code ec; fs::remove_all(path, ec); }
    } cleanup{temp};
    try {
        auto cache = fs::path(temp) / "appcache";
        fs::create_directories(cache);
        Save(cache / "appinfo.vdf", Fixture(false, 620, "Legacy"));
        Verify(temp, "Legacy");
        auto shard = cache / "appinfo" / "appinfo_07.vdf";
        fs::create_directory(shard.parent_path());
        Save(shard, Fixture(true, 620, "Shard"));
        Verify(temp, "Shard");
        auto apps = fs::path(temp) / "steamapps";
        auto saves = apps / "common" / "Sample" / "saves";
        fs::create_directories(saves);
        std::ofstream(apps / "appmanifest_620.acf") << R"("installdir" "Sample")";
        std::ofstream(saves / "slot.sav") << "synthetic";
        auto roots = AutoCloudScan::GetRuleRoots(temp, 4242, 620);
        CHECK(roots.hasRules && roots.ruleRootTokens.count("%GameInstall%") && roots.files.empty());
        auto files = AutoCloudScan::GetFileList(temp, 4242, 620);
        CHECK(files.complete && files.files.size() == 1 && files.files[0].size == 9);
        auto old = fs::last_write_time(shard);
        Save(shard, Fixture(true, 620, "Fresh"));
        fs::last_write_time(shard, old + std::chrono::seconds(1));
        Verify(temp, "Fresh");
        std::vector<std::future<void>> readers;
        for (int i = 0; i < 8; ++i)
            readers.push_back(std::async(std::launch::async, [&] { Verify(temp, "Fresh"); }));
        for (auto& reader : readers) reader.get();
        Save(shard, Fixture(true, 620, "Truncated", false));
        CHECK(!AppInfoCache::Load(temp, 620));
        Save(shard, Fixture(true, 620, "Recovered"));
        Verify(temp, "Recovered");
        for (size_t offset : {0, 16, 20, 24, 28, 32, 48, 52, 56, 124}) {
            auto root = fs::path(temp) / std::to_string(offset);
            auto path = root / "appcache" / "appinfo" / shard.filename();
            fs::create_directories(path.parent_path());
            auto bad = Fixture(true, 620, "Invalid");
            if (offset == 124) bad[offset] = 0; // extra unindexed string
            else std::fill_n(bad.begin() + offset, 4, 0xff);
            Save(path, bad);
            CHECK(!AppInfoCache::Load(root.string(), 620));
        }
        fs::remove(shard);
        fs::remove(shard.parent_path());
        Verify(temp, "Legacy");
        std::cout << "Legacy and sharded appinfo, rules, overrides, invalidation and malformed records passed\n";
    } catch (const std::exception& e) {
        std::cerr << "FAIL " << e.what() << '\n';
        return 1;
    }
}
