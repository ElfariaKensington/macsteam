#pragma once

#include "autocloud_util.h"
#include <memory>

namespace AppInfoCache {

// Retain only the fields needed by AutoCloud, never the whole Steam cache.
struct Record {
    std::string name;
    std::vector<AutoCloudUtil::AppInfoKVNode> ufs;
};

std::shared_ptr<const Record> Load(const std::string& steamPath, uint32_t appId);

} // namespace AppInfoCache
