#pragma once
#include "stats_hooks.h"
#include <string>
namespace MacProfile { struct Profile; }
namespace NativeStats {
bool Initialize(const std::string& root,StatsHooks::SerializeFn serialize,StatsHooks::ParseFn parse,
                const MacProfile::Profile* resolved);
void Shutdown();
}
