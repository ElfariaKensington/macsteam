#!/usr/bin/env python3
"""Fetch Valve's pristine Steam macOS client files for the compatibility tests.

    steam_bundle.py sp-js          # prints the path of the pristine steamui/sp.js
    steam_bundle.py steamui        # prints a folder holding pristine steamui/sp.js and css/sp.css
    steam_bundle.py steamclient    # prints the path of the arm64 steamclient.dylib
    steam_bundle.py build          # prints the live client build number

Files come from Valve's CDN (the live steam_client_osx manifest) and are cached under
$MACSTEAM_STEAM_CACHE (default ~/.cache/macsteam-steam/<build>/). Standard library only.
"""
import gzip, io, lzma, os, re, struct, sys, urllib.request, zipfile

CDN = "https://client-update.fastly.steamstatic.com"
CACHE = os.environ.get("MACSTEAM_STEAM_CACHE") or os.path.expanduser("~/.cache/macsteam-steam")


def _get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "macsteam-compat-tests"})
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=180) as r:
                return r.read()
        except Exception:
            if attempt == 2:
                raise


def _vz(d):
    if d[:3] != b"VZa":
        raise ValueError("not a VZ file")
    p = d[7:12]
    size = struct.unpack("<I", d[-6:-2])[0]
    f = {"id": lzma.FILTER_LZMA1, "dict_size": struct.unpack("<I", p[1:5])[0],
         "lc": p[0] % 9, "lp": (p[0] // 9) % 5, "pb": p[0] // 45}
    return lzma.LZMADecompressor(format=lzma.FORMAT_RAW, filters=[f]).decompress(d[12:-10], max_length=size)


def manifest():
    text = _get(CDN + "/steam_client_osx")
    if text[:2] == b"\x1f\x8b":
        text = gzip.decompress(text)
    return text.decode()


def build(text=None):
    return re.search(r'"version"\s+"(\d+)"', text or manifest()).group(1)


def _package(text, name):
    block = re.search(r'"%s"\s*\{(.*?)\}' % re.escape(name), text, re.S)
    if not block:
        raise RuntimeError("manifest has no package " + name)
    return re.search(r'"zipvz"\s+"([^"]+)"', block.group(1)).group(1)


def _cached(name, make):
    text = manifest()
    folder = os.path.join(CACHE, build(text))
    path = os.path.join(folder, name)
    if not os.path.exists(path):
        os.makedirs(folder, exist_ok=True)
        data = make(text)
        tmp = path + ".part"
        with open(tmp, "wb") as f:
            f.write(data)
        os.replace(tmp, path)
    return path


def _find_main_steamui_pair(z):
    names = {e.replace("\\", "/"): e for e in z.namelist()}
    if "steamui/sp.js" in names and "steamui/css/sp.css" in names:
        return ("sp.js", names["steamui/sp.js"]), ("css/sp.css", names["steamui/css/sp.css"])
    for norm, orig in names.items():
        if norm.startswith("steamui/chunk~") and norm.endswith(".js"):
            data = z.read(orig)
            if b"ShowCloudIssueDialog(" in data:
                stem = norm[len("steamui/"):-3]
                css_norm = "steamui/css/" + stem + ".css"
                if css_norm not in names:
                    raise RuntimeError("%s not in package" % css_norm)
                return (stem + ".js", orig), ("css/" + stem + ".css", names[css_norm])
    raise RuntimeError("steamui/sp.js (or main steamui chunk) not in package")


def sp_js():
    def make(text):
        z = zipfile.ZipFile(io.BytesIO(_vz(_get(CDN + "/" + _package(text, "steamui_websrc_all")))))
        (_, js_entry), _ = _find_main_steamui_pair(z)
        return z.read(js_entry)
    return _cached("sp.js", make)


def steamui():
    """A folder laid out like Steam's steamui/ with the files the UI patches read."""
    text = manifest()
    folder = os.path.join(CACHE, build(text), "steamui")
    has_legacy = os.path.exists(os.path.join(folder, "sp.js")) and os.path.exists(os.path.join(folder, "css/sp.css"))
    has_chunk = any(
        os.path.exists(os.path.join(folder, "css", f[:-3] + ".css"))
        for f in (os.listdir(folder) if os.path.isdir(folder) else [])
        if f.startswith("chunk~") and f.endswith(".js")
    )
    if not (has_legacy or has_chunk):
        z = zipfile.ZipFile(io.BytesIO(_vz(_get(CDN + "/" + _package(text, "steamui_websrc_all")))))
        for rel, entry in _find_main_steamui_pair(z):
            path = os.path.join(folder, rel)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path + ".part", "wb") as f:
                f.write(z.read(entry))
            os.replace(path + ".part", path)
    return folder


def steamclient():
    def make(text):
        z = zipfile.ZipFile(io.BytesIO(_vz(_get(CDN + "/" + _package(text, "bins_client_osx")))))
        d = z.read("steamclient.dylib")
        if struct.unpack(">I", d[:4])[0] == 0xCAFEBABE:
            for i in range(struct.unpack(">I", d[4:8])[0]):
                cpu, _, off, size, _ = struct.unpack(">iiIII", d[8 + 20 * i:28 + 20 * i])
                if cpu == 0x0100000C:
                    return d[off:off + size]
            raise RuntimeError("no arm64 slice")
        return d
    return _cached("steamclient.arm64.dylib", make)


if __name__ == "__main__":
    what = sys.argv[1] if len(sys.argv) > 1 else ""
    if what == "sp-js":
        print(sp_js())
    elif what == "steamui":
        print(steamui())
    elif what == "steamclient":
        print(steamclient())
    elif what == "build":
        print(build())
    else:
        sys.exit(__doc__)
