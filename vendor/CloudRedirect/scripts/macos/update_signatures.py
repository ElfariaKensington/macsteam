#!/usr/bin/env python3
"""Check or auto-update ARM64 steamclient.dylib signatures in native_signatures.h.

Modes:
  --check            Verify all 14 functions in native_signatures.h match uniquely
                     against the target steamclient.dylib (regression check).
  --update           If any function misses in native_signatures.h, derive its RVA
                     via structural fallbacks, generate the shortest unique ARM64
                     signature, and update native_signatures.h in place.
  --fetch-latest DIR Download the latest macOS Steam client bins from Valve's CDN
                     into DIR and use the extracted steamclient.dylib as target.
  --dylib PATH       Path to a thin or universal steamclient.dylib (defaults to
                     STEAMCLIENT_PATH or the installed macOS Steam client).
"""

import argparse
import io
import os
import re
import struct
import sys
import urllib.request
import zipfile
from collections import Counter
from pathlib import Path

MANIFEST_URL = "https://client-update.fastly.steamstatic.com/steam_client_osx"
CDN_BASE = "https://client-update.fastly.steamstatic.com/"
DEFAULT_HEADER = Path(__file__).resolve().parents[2] / "src/platform/macos/native_signatures.h"
DEFAULT_DYLIB = Path.home() / "Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib"
MAX_CANDIDATES = 8


def fetch_latest_steamclient(dest_dir: Path) -> tuple[Path, str]:
    dest_dir.mkdir(parents=True, exist_ok=True)
    req = urllib.request.Request(MANIFEST_URL, headers={"User-Agent": "CloudRedirect-CI/1.0"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        manifest = resp.read().decode("utf-8", "replace")

    ver_m = re.search(r'"version"\s+"(\d+)"', manifest)
    version = ver_m.group(1) if ver_m else "unknown"

    # Extract steamclient.dylib and runtime dependencies from bins_client_osx / bins_osx.
    zips = []
    for key in ("bins_client_osx", "bins_osx"):
        m = re.search(r'"' + key + r'"\s*\{[^}]*"file"\s+"([^"]+)"', manifest, re.DOTALL)
        if m:
            zips.append(m.group(1))
    if not zips:
        raise RuntimeError("Could not find bins_client_osx or bins_osx in steam_client_osx manifest")

    dylib_path = None
    for zname in zips:
        url = CDN_BASE + zname
        print(f"[fetch] Downloading {url} (Steam build {version})...")
        zreq = urllib.request.Request(url, headers={"User-Agent": "CloudRedirect-CI/1.0"})
        with urllib.request.urlopen(zreq, timeout=120) as resp:
            zbytes = resp.read()
        with zipfile.ZipFile(io.BytesIO(zbytes)) as zf:
            for info in zf.infolist():
                if info.is_dir():
                    continue
                base = os.path.basename(info.filename)
                if base.endswith(".dylib"):
                    out_file = dest_dir / base
                    out_file.write_bytes(zf.read(info))
                    out_file.chmod(0o755)
                    if base == "steamclient.dylib":
                        dylib_path = out_file
        if dylib_path and dylib_path.exists():
            break

    if not dylib_path or not dylib_path.exists():
        raise RuntimeError("steamclient.dylib not found in downloaded Steam client archives")
    return dylib_path, version


class Arm64Macho:
    def __init__(self, path: Path):
        raw = path.read_bytes()
        magic = struct.unpack_from("<I", raw, 0)[0]
        if magic in (0xCAFEBABE, 0xBEBAFECA):
            nfat = struct.unpack_from(">I", raw, 4)[0]
            sliced = None
            for i in range(nfat):
                cputype, _, off, sz, _ = struct.unpack_from(">IIIII", raw, 8 + i * 20)
                if cputype == 0x0100000C:  # CPU_TYPE_ARM64
                    sliced = raw[off:off + sz]
                    break
            if sliced is None:
                raise RuntimeError(f"No ARM64 slice in universal Mach-O: {path}")
            raw = sliced

        magic = struct.unpack_from("<I", raw, 0)[0]
        if magic != 0xFEEDFACF:
            raise RuntimeError(f"Not a 64-bit Mach-O binary: {path}")

        self.data = raw
        ncmds = struct.unpack_from("<I", raw, 16)[0]
        off = 32
        self.uuid = None
        self.segs = []
        for _ in range(ncmds):
            cmd, cmdsize = struct.unpack_from("<II", raw, off)
            if cmd == 0x1B:  # LC_UUID
                u = raw[off + 8:off + 24]
                self.uuid = (
                    f"{u[0:4].hex()}-{u[4:6].hex()}-{u[6:8].hex()}-"
                    f"{u[8:10].hex()}-{u[10:16].hex()}"
                )
            elif cmd == 0x19:  # LC_SEGMENT_64
                name = raw[off + 8:off + 24].split(b"\0", 1)[0].decode("ascii", "replace")
                vmaddr, vmsize, fileoff, filesize, _, initprot = struct.unpack_from("<QQQQII", raw, off + 24)
                self.segs.append((name, vmaddr, vmsize, fileoff, filesize, initprot))
            off += cmdsize
        self.text = [s for s in self.segs if s[5] & 4]

    def rva_to_off(self, rva: int):
        for _, va, vs, fo, fs, _ in self.segs:
            if va <= rva < va + min(vs, fs):
                return fo + (rva - va)
        return None

    def is_executable(self, rva: int) -> bool:
        return any(va <= rva < va + min(vs, fs) for _, va, vs, _, fs, _ in self.text)

    def read_words(self, rva: int, n: int) -> list[int]:
        fo = self.rva_to_off(rva)
        if fo is None or fo + 4 * n > len(self.data):
            return []
        return list(struct.unpack_from(f"<{n}I", self.data, fo))

    def find_hex_pattern(self, hex_sig: str, limit: int = 3) -> list[int]:
        toks = hex_sig.split()
        pat = b"".join(b"." if t == "??" else re.escape(bytes([int(t, 16)])) for t in toks)
        rx = re.compile(pat, re.DOTALL)
        hits = []
        for _, va, _, fo, fs, _ in self.text:
            seg = self.data[fo:fo + fs]
            pos = 0
            while True:
                m = rx.search(seg, pos)
                if not m:
                    break
                if m.start() % 4 == 0:
                    hits.append(va + m.start())
                    if len(hits) >= limit:
                        return hits
                pos = m.start() + 1
        return hits

    def find_word_sig(self, sig: list[tuple[int, int]], limit: int = 3) -> list[int]:
        hits = []
        n = len(sig)
        v0, m0 = sig[0]
        for _, va, _, fo, fs, _ in self.text:
            words = struct.unpack_from(f"<{fs // 4}I", self.data, fo)
            for i in range(len(words) - n + 1):
                if (words[i] & m0) != v0:
                    continue
                ok = True
                for j in range(1, n):
                    vj, mj = sig[j]
                    if (words[i + j] & mj) != vj:
                        ok = False
                        break
                if ok:
                    hits.append(va + i * 4)
                    if len(hits) >= limit:
                        return hits
        return hits


def masked_word(w: int) -> tuple[int, int]:
    if (w & 0x9F000000) in (0x90000000, 0x10000000):  # ADRP / ADR
        return w & 0x9F00001F, 0x9F00001F
    if (w & 0x7C000000) == 0x14000000:                # B / BL
        return w & 0xFC000000, 0xFC000000
    if (w & 0xFF000010) == 0x54000000:                # B.cond
        return w & 0xFF00001F, 0xFF00001F
    if (w & 0x7E000000) == 0x34000000:                # CBZ / CBNZ
        return w & 0xFF00001F, 0xFF00001F
    if (w & 0x7E000000) == 0x36000000:                # TBZ / TBNZ
        return w & 0xFFF8001F, 0xFFF8001F
    if (w & 0x3B000000) == 0x18000000:                # LDR literal
        return w & 0xFF00001F, 0xFF00001F
    return w, 0xFFFFFFFF


def byte_round(v: int, m: int) -> tuple[int, int]:
    mm = 0
    for i in range(4):
        if ((m >> (8 * i)) & 0xFF) == 0xFF:
            mm |= 0xFF << (8 * i)
    return v & mm, mm


def make_word_sig(words: list[int], n: int) -> list[tuple[int, int]]:
    out = []
    adrp_regs = set()
    for w in words[:n]:
        v, m = masked_word(w)
        if (w & 0x9F000000) == 0x90000000:
            adrp_regs.add(w & 31)
        else:
            rn = (w >> 5) & 31
            if rn in adrp_regs and ((w & 0xFF800000) == 0x91000000 or (w & 0x3B000000) == 0x39000000):
                m &= ~(0xFFF << 10)
                v &= m
        out.append(byte_round(v, m))
    return out


def sig_to_hex(sig: list[tuple[int, int]]) -> str:
    toks = []
    for v, m in sig:
        for i in range(4):
            mb = (m >> (8 * i)) & 0xFF
            toks.append("??" if mb != 0xFF else f"{(v >> (8 * i)) & 0xFF:02X}")
    return " ".join(toks)


def shortest_unique_sig(macho: Arm64Macho, rva: int, lo: int = 10, hi: int = 48) -> str | None:
    words = macho.read_words(rva, hi)
    if len(words) < lo:
        return None
    for n in range(lo, hi + 1):
        sig = make_word_sig(words, n)
        if macho.find_word_sig(sig, limit=2) == [rva]:
            return sig_to_hex(sig)
    return None


def derive_from_read_config_u64(macho: Arm64Macho, rva: int) -> tuple[int | None, int | None]:
    words = macho.read_words(rva, 16)
    targets = []
    for i, insn in enumerate(words):
        if (insn & 0xFC000000) != 0x94000000:
            continue
        imm = insn & 0x3FFFFFF
        if imm & 0x2000000:
            imm -= 0x4000000
        target = rva + i * 4 + imm * 4
        if not macho.is_executable(target):
            return None, None
        targets.append(target)
        if len(targets) == 2:
            break
    if len(targets) < 2 or targets[0] == targets[1]:
        return None, None
    return targets[0], targets[1]


def verify_derive_engine(macho: Arm64Macho, get_app_info: int) -> tuple[bool, str]:
    votes = Counter()
    for _, va, _, fo, fs, _ in macho.text:
        for off in range(4 * 39, fs - 4, 4):
            a = va + off
            bl = struct.unpack_from("<I", macho.data, fo + off)[0]
            if (bl & 0xFC000000) != 0x94000000:
                continue
            imm = bl & 0x3FFFFFF
            if imm & 0x2000000:
                imm -= 0x4000000
            if a + imm * 4 != get_app_info:
                continue
            w = struct.unpack_from("<40I", macho.data, fo + off - 4 * 39)
            add_idx = -1
            for i in range(38, 27, -1):
                if (w[i] & 0xFFE0FC1F) == 0x8B000000:
                    add_idx = i
                    xN = (w[i] >> 5) & 31
                    xM = (w[i] >> 16) & 31
                    break
            if add_idx < 0:
                continue
            off_val = -1
            for i in range(add_idx - 1, max(-1, add_idx - 9), -1):
                if (w[i] & 0xFFE0001F) == (0x52800000 | xM):
                    off_val = (w[i] >> 5) & 0xFFFF
                    break
            if off_val < 0:
                continue
            for j in range(add_idx - 1, 1, -1):
                ld = w[j]
                if (ld & 0xFFC00000) != 0xF9400000 or (ld & 0x1F) != xN or ((ld >> 10) & 0xFFF) != 0:
                    continue
                rr = (ld >> 5) & 31
                add = w[j - 1]
                adrp = w[j - 2]
                if (add & 0xFFC00000) != 0x91000000 or ((add >> 5) & 31) != rr or (add & 0x1F) != rr:
                    break
                if (adrp & 0x9F00001F) != (0x90000000 | rr):
                    break
                page = (((adrp >> 5) & 0x7FFFF) << 2) | ((adrp >> 29) & 3)
                if page & 0x100000:
                    page -= 0x200000
                pc = a - 4 * 39 + 4 * (j - 2)
                g = ((pc & ~0xFFF) + (page << 12)) + ((add >> 10) & 0xFFF)
                votes[(g, off_val)] += 1
                break
    total = sum(votes.values())
    if not votes:
        return False, "no getAppInfo engine call sites found"
    (best_g, best_off), best_cnt = votes.most_common(1)[0]
    if total < 8 or best_cnt * 10 < total * 9:
        return False, f"engine votes not unanimous ({best_cnt}/{total})"
    if best_off > 0x10000 or best_off % 8:
        return False, f"implausible cache offset 0x{best_off:x}"
    return True, f"global=0x{best_g:x} offset=0x{best_off:x} ({best_cnt}/{total} votes)"


def parse_header(header_path: Path) -> list[tuple[str, list[str]]]:
    txt = header_path.read_text(encoding="utf-8")
    entries = []
    for m in re.finditer(r'\{"(\w+)",\s*\{([^}]+)\}\}', txt):
        name = m.group(1)
        cands = re.findall(r'"([^"]+)"', m.group(2))
        entries.append((name, cands))
    if not entries:
        raise RuntimeError(f"Failed to parse signatures from {header_path}")
    return entries


def write_header(header_path: Path, entries: list[tuple[str, list[str]]]):
    lines = [
        "// Generated by scripts/macos/steam_signatures.py / scripts/macos/update_signatures.py.",
        "// Candidates per function: reference build, followed by newer Steam builds.",
        "// The runtime requires every candidate that matches uniquely to point at the same address.",
        "#pragma once",
        "namespace MacProfile {",
        f"struct SigSet {{ const char* name; const char* candidates[{MAX_CANDIDATES}]; }};",
        "static const SigSet kSignatures[] = {",
    ]
    for name, cands in entries:
        uniq = []
        for c in cands:
            if c not in uniq:
                uniq.append(c)
        if len(uniq) > MAX_CANDIDATES:
            uniq = uniq[-MAX_CANDIDATES:]
        padded = [f'"{c}"' for c in uniq] + ["nullptr"] * (MAX_CANDIDATES - len(uniq))
        body = ",\n        ".join(padded)
        lines.append(f'    {{"{name}", {{\n        {body}}}}},')
    lines += ["};", "}", ""]
    header_path.write_text("\n".join(lines), encoding="utf-8")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--header", type=Path, default=DEFAULT_HEADER)
    ap.add_argument("--dylib", type=Path, default=None)
    ap.add_argument("--fetch-latest", type=Path, default=None)
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--update", action="store_true")
    args = ap.parse_args()

    if not args.check and not args.update:
        args.check = True

    if args.fetch_latest:
        dylib_path, ver = fetch_latest_steamclient(args.fetch_latest)
        print(f"[fetch] Extracted {dylib_path} (Steam build {ver})")
    elif args.dylib:
        dylib_path = args.dylib
    elif os.environ.get("STEAMCLIENT_PATH"):
        dylib_path = Path(os.environ["STEAMCLIENT_PATH"])
    else:
        dylib_path = DEFAULT_DYLIB

    if not dylib_path.exists():
        print(f"SKIP: steamclient.dylib not found at {dylib_path}")
        return 0 if os.environ.get("ALLOW_MISSING_STEAM") else 1

    macho = Arm64Macho(dylib_path)
    print(f"[sig] Target steamclient.dylib UUID={macho.uuid} ({dylib_path})")

    entries = parse_header(args.header)
    resolved: dict[str, int] = {}
    missing: list[str] = []
    disagreements: list[str] = []

    for name, cands in entries:
        uniq_hits = set()
        for c in cands:
            hits = macho.find_hex_pattern(c, limit=2)
            if len(hits) == 1:
                uniq_hits.add(hits[0])
        if len(uniq_hits) == 1:
            resolved[name] = next(iter(uniq_hits))
            print(f"  ok   {name:15s} -> 0x{resolved[name]:x}")
        elif len(uniq_hits) > 1:
            disagreements.append(name)
            print(f"  FAIL {name:15s} -> candidates disagree: {[hex(x) for x in sorted(uniq_hits)]}")
        else:
            missing.append(name)
            print(f"  MISS {name:15s}")

    if disagreements:
        print(f"ERROR: signature disagreements for {disagreements}")
        return 1

    updated = False
    if missing and args.update:
        # Structural fallback: derive getAppInfo and getSection from readConfigU64.
        derived_map: dict[str, int] = {}
        if "readConfigU64" in resolved:
            ai, sec = derive_from_read_config_u64(macho, resolved["readConfigU64"])
            if ai:
                derived_map["getAppInfo"] = ai
            if sec:
                derived_map["getSection"] = sec

        new_entries = []
        still_missing = []
        for name, cands in entries:
            if name in missing and name in derived_map:
                rva = derived_map[name]
                new_sig = shortest_unique_sig(macho, rva)
                if new_sig:
                    print(f"  AUTO {name:15s} -> 0x{rva:x} (generated unique signature)")
                    cands = cands + [new_sig]
                    resolved[name] = rva
                    updated = True
                else:
                    print(f"  FAIL {name:15s} -> 0x{rva:x} (could not find unique signature)")
                    still_missing.append(name)
            elif name in missing:
                still_missing.append(name)
            new_entries.append((name, cands))
        entries = new_entries
        missing = still_missing

    if missing:
        print(f"FAIL: missing unique signatures for: {', '.join(missing)}")
        return 1

    ok_eng, eng_msg = verify_derive_engine(macho, resolved["getAppInfo"])
    print(f"  {'ok  ' if ok_eng else 'FAIL'} DeriveEngine    -> {eng_msg}")
    if not ok_eng:
        return 1

    if updated and args.update:
        write_header(args.header, entries)
        print(f"[sig] Updated {args.header}")

    print("Signature regression check: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
