"""Package only LuaTools' public client configuration, never a user session."""
import base64
import json
import os
from pathlib import Path
import sys

local = Path(__file__).with_name(".luatools-anon-key")
output = Path(sys.argv[1]) / "LuaToolsClient.txt"
key = os.environ.get("LUATOOLS_ANON_KEY", "").strip()
if not key and local.is_file():
    key = local.read_text().strip()

if not key:
    output.unlink(missing_ok=True)
    message = "LuaTools sign-in unavailable. Set LUATOOLS_ANON_KEY when packaging."
    if os.environ.get("REQUIRE_LUATOOLS") == "1":
        sys.exit("error: " + message)
    print("warning: " + message, file=sys.stderr)
    sys.exit(0)

try:
    _, payload, _ = key.split(".")
    claims = json.loads(base64.urlsafe_b64decode(payload + "==="))
    if claims.get("role") != "anon" or claims.get("iss") != "supabase" or "sub" in claims:
        raise ValueError()
except (ValueError, AttributeError):
    sys.exit("error: Expected a public LuaTools anonymous client key.")

output.write_text(key)
