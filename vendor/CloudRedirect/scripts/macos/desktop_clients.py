"""Build native and Config registrations from the same pinned public desktop clients."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys


REVISION = "00969da863c8d7b2e2821ebc2c6cb231bbe56ef2"
PROVIDERS = (
    ("gdrive", "GoogleDrive", "google_drive.cpp", "7c4f19d313494038b731737e9a8d4d2a496a908d00c3d938141abb0cdbc5152f"),
    ("onedrive", "OneDrive", "onedrive.cpp", "198d7e2797015eb8ceefb22b4a4315d7f68795fa12c90fd710fc91eb6c4f1cfe"),
)


def registration(filename, expected_digest):
    relative = "src/providers/" + filename
    checkout = os.environ.get("CLOUDREDIRECT_UPSTREAM_SOURCE")
    if checkout:
        data = (Path(checkout) / relative).read_bytes()
    else:
        url = f"https://raw.githubusercontent.com/crghofficial/cloudredirect/{REVISION}/{relative}"
        data = subprocess.check_output([
            "/usr/bin/curl", "--disable", "--fail", "--silent", "--show-error",
            "--proto", "=https", "--max-time", "30", "--retry", "2", url,
        ])
    if hashlib.sha256(data).hexdigest() != expected_digest:
        raise SystemExit(f"Unexpected upstream source for {filename}. Check the pinned revision.")
    fields = dict(re.findall(r'static constexpr const char\* CLIENT_(ID|SECRET)\s*=\s*"([^"]+)";', data.decode()))
    if set(fields) != {"ID", "SECRET"}:
        raise SystemExit(f"Missing desktop registration in {filename}.")
    return {"client": fields["ID"], "secret": fields["SECRET"]}


def generate(out):
    clients = {}
    lines = ["#pragma once", "namespace CloudClients {"]
    for key, symbol, filename, digest in PROVIDERS:
        record = registration(filename, digest)
        clients[key] = record
        for field, suffix in (("client", "ID"), ("secret", "Secret")):
            value = json.dumps(record[field])
            lines.append(f"inline constexpr char {symbol}{suffix}[] = {value};")
    lines.append("}")
    out.mkdir(parents=True, exist_ok=True)
    (out / "CloudClients.plist").write_bytes(plistlib.dumps(clients, fmt=plistlib.FMT_BINARY))
    (out / "CloudClients.h").write_text("\n".join(lines) + "\n")


if __name__ == "__main__":
    generate(Path(sys.argv[1]))
