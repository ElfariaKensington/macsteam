// Explicit optional test against an installed Steam: every per-build constant must hold for the
// steamclient.dylib that is installed. Run it after a Steam update (it needs no other state).
//   - the build is recognised by its LC_UUID,
//   - the protobuf helpers resolve and round-trip,
//   - every native KV entry passes its byte check and the KV functions work,
//   - the stats, live-playtime and manifest-pinning entry points resolve uniquely,
//   - the cloud transport / remote-storage vtable slots we replace point at code.
#include "native_profile.h"
#include "native_kv.h"
#include "live_playtime.h"
#include <cstdio>
#include <cstdlib>
#include <unistd.h>
#include <dlfcn.h>
#include <cstdint>
static int failures=0;
static void Check(bool ok,const char* what){printf("  %s %s\n",ok?"ok  ":"FAIL",what);if(!ok)++failures;}
int main(){
    // STEAMCLIENT_PATH=<dylib> validates another steamclient.dylib (e.g. an older build) instead.
    if(const char* other=getenv("STEAMCLIENT_PATH"))if(!dlopen(other,RTLD_NOW|RTLD_LOCAL)){printf("FAIL: %s\n",dlerror());return 1;}
    MacProfile::Profile p;std::string error;
    if(!MacProfile::Resolve(p,error,true)){printf("FAIL: %s\n",error.c_str());return 1;}
    printf("Steam client build %s recognised\n",p.build->steamBuild);
    Check(MacProfile::TestProtobuf(p,error),"protobuf round trip");
    SteamKvInjector::ResolvedKvAddrs kv;
    bool kvOk=MacProfile::ResolveKv(p,kv,error);Check(kvOk,"native KV entries validate");
    if(kvOk){error.clear();Check(MacProfile::TestKv(kv,error,true),"native KV values and tree lookups work");}
    if(!error.empty())printf("       %s\n",error.c_str());
    uintptr_t cgAppInfo=0,cgSection=0;
    bool cgOk=MacProfile::DeriveAppInfoAndSection(p,p.slide+p.build->readConfigU64.rva,cgAppInfo,cgSection)
        &&(cgAppInfo-p.slide)==p.build->getAppInfo.rva&&(cgSection-p.slide)==p.build->getSection.rva;
    Check(cgOk,"readConfigU64 call-graph fallback matches getAppInfo and getSection");
    Check(p.UniquePattern(p.build->send)!=nullptr,"BAsyncSend (stats) resolves uniquely");
    Check(p.UniquePattern(p.build->writer)!=nullptr,"last-played writer resolves uniquely");
    Check(p.UniquePattern(p.build->manifest)!=nullptr,"depot dependency builder resolves uniquely");
    Check(LivePlaytime::Resolve(0,0,nullptr),"live playtime entries and response layout");
    Check(p.transport&&p.Executable(p.transport[5])&&p.Executable(p.transport[7])&&p.Executable(p.transport[8]),"transport slots 5, 7, 8 are code");
    Check(p.remoteStorage&&p.Executable(p.remoteStorage[24]),"remote storage slot 24 is code");
    if(getenv("DUMP_SLOTS")&&p.transport&&p.remoteStorage){
        auto dump=[&](const char* n,void* f){auto* w=(const uint32_t*)f;printf("SLOT %s rva=%lx:",n,(unsigned long)((uintptr_t)f-p.slide));for(int i=0;i<14;i++)printf(" %08x",w[i]);printf("\n");};
        dump("t5",p.transport[5]);dump("t7",p.transport[7]);dump("t8",p.transport[8]);dump("rs24",p.remoteStorage[24]);
    }
    printf("%s\n",failures?"Steam build validation: FAIL":"Steam build validation: PASS");fflush(stdout);_Exit(failures?1:0);
}
