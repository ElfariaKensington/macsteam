// Read-only compatibility decisions, independent of the user's Steam setup.
#include "core/steam_build.h"
#include <assert.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

static void write_text(const char *path, const char *text) {
    FILE *fp = fopen(path, "w");
    assert(fp && fputs(text, fp) >= 0 && !fclose(fp));
}

int main(void) {
    char profile[PATH_MAX];
    assert(realpath("signatures/macos.arm64/1797911173.json", profile));
    char root[] = "out/tests/build-test.XXXXXX";
    assert(mkdtemp(root));
    assert(chdir(root) == 0 && mkdir("package", 0700) == 0);
    assert(setenv("HOME", ".", 1) == 0 && unsetenv("MACSTEAM_SIG") == 0);
    const char *plain = "package/steam_client_osx.manifest";
    const char *signed1 = "package/steam_client_signed_osx.manifest";
    const char *signed2 = "package/steam_client_signed-2_osx.manifest";
    const char *client = "./steamclient.dylib";
    assert(!sx_steam_build(client));
    write_text(plain, "\"version\" \"42\"\n");
    assert(sx_steam_build(client) == 42);
    write_text(signed1, "\"version\" \"100\"\n");
    assert(sx_steam_build(client) == 100);
    write_text(signed2, "\"osx\"\r\n{\r\n\t\"version\"\t\t\"1797911173\"\r\n}\r\n");
    uint64_t build = sx_steam_build(client);
    assert(build == 1797911173);
    write_text(signed2, "\"version\" \"18446744073709551616\"\n");
    assert(!sx_steam_build(client));
    write_text(signed2, "\"version\" \"42junk\"\n");
    assert(!sx_steam_build(client));

    sx_sigdb_t db = {0};
    assert(!mkdir("Library", 0700));
    assert(!mkdir("Library/Application Support", 0700));
    assert(!mkdir("Library/Application Support/macsteam", 0700));
    assert(!mkdir("Library/Application Support/macsteam/signatures", 0700));
    assert(!mkdir("Library/Application Support/macsteam/signatures/macos.arm64", 0700));
    const char *installed = "Library/Application Support/macsteam/signatures/macos.arm64/1797911173.json";
    assert(!symlink(profile, installed));
    assert(sx_steam_profile(build, &db) == 0 && db.steam_build == build);
    sx_sigdb_free(&db);
    assert(sx_steam_profile(build + 1, &db) != 0);
    assert(sx_steam_profile(0, &db) != 0);
    assert(!setenv("MACSTEAM_SIG", profile, 1));
    assert(sx_steam_profile(build + 1, &db) != 0 && !db.signatures);
    assert(!setenv("MACSTEAM_SIG", "bad.json", 1));
    write_text("bad.json", "{\"arch\":\"arm64\",\"platform\":\"macos\",\"steam_build\":\"1797911173junk\",\"signatures\":[{}]}");
    assert(sx_steam_profile(build, &db) != 0);
    write_text("bad.json", "{\"arch\":\"arm64\",\"platform\":\"macos\",\"steam_build\":\"1797911173\",\"signatures\":[]}");
    assert(sx_steam_profile(build, &db) != 0);
    write_text("bad.json", "{\"arch\":\"x86_64\",\"platform\":\"macos\",\"steam_build\":\"1797911173\",\"signatures\":[{}]}");
    assert(sx_steam_profile(build, &db) != 0);
    assert(!unlink(installed) && !unlink("bad.json"));
    assert(!rmdir("Library/Application Support/macsteam/signatures/macos.arm64"));
    assert(!rmdir("Library/Application Support/macsteam/signatures"));
    assert(!rmdir("Library/Application Support/macsteam"));
    assert(!rmdir("Library/Application Support"));
    assert(!rmdir("Library"));
    assert(!unlink(plain) && !unlink(signed1) && !unlink(signed2));
    assert(!rmdir("package"));
    assert(!chdir("../../..") && !rmdir(root));
    puts("Steam build and signature profile checks passed");
}
