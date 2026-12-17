// Adapted from ElfariaKensington/SomeAppOnlineFix (AGPL-3.0).
#include "../../onlinefix.h"
#include "../../ipc.h"
#include <string.h>

// IClientUtils::GetAppID's IPC function id differs between Steam builds (0x09607ec4 in the
// 17919xxxxx/17926xxxxx builds, 0x09607ec2 in 1794536281, 0x09607ec0 in 1797451042).
// of_identity only rewrites a reported 480, so accepting these ids cannot touch unrelated replies.
bool of_is_get_appid(uint32_t method) {
    return method == 0x09607ec4 || method == 0x09607ec2 || method == 0x09607ec0;
}

uint32_t of_identity(OFSession session, uint32_t reported) {
    bool restore = session.keep_id || (session.patches.startup_id && !session.networking);
    return session.game && reported == 480 && restore ? session.game : reported;
}

static OFDispatch utils_original;

static uint64_t utils_hook(void *object, void *request, void *reply, void *context) {
    IPCBuffer *in = request, *out = reply;
    OFSession before = of_session();
    uint32_t method = 0;
    int start = -1;
    if (of_ready && before.game && readable(in, 4) && out &&
        !out->error && !(out->mode & 1) && out->written >= 0 && out->written <= out->capacity) {
        memcpy(&method, in->bytes + in->cursor, 4);
        start = out->written;
    }
    uint64_t result = utils_original(object, request, reply, context);
    if (!of_is_get_appid(method) || start < 0 || !readable(out, 0) ||
        out->written < start || out->written - start < 5 || out->bytes[start] != 0x0b)
        return result;
    OFSession after = of_session();
    if (before.generation == after.generation) {
        uint32_t id;
        memcpy(&id, out->bytes + start + 1, 4);
        id = of_identity(after, id);
        memcpy(out->bytes + start + 1, &id, 4);
        // Arm after answering: this reply still belongs to the startup window.
        of_identity_queried(method);
    }
    return result;
}

OFHook of_identity_hook = {"IClientUtils::__ipc_server_dispatch", (void *)utils_hook, (void **)&utils_original};
