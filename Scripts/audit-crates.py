#!/usr/bin/env python3
"""
MyeKraken dependency & supply-chain audit script.

Verifies:
1. Exact direct dependency version pinning (`=x.y.z`) in workspace Cargo.toml.
2. Cargo.lock integrity: all external crates originate from crates.io with valid SHA-256 checksums.
3. Live OSV.dev / RustSec / GHSA / NVD vulnerability scan for every locked crate.
   Fails (exit 1) if any security vulnerability (CVE / GHSA / non-unmaintained advisory) is found.
"""

from __future__ import annotations

import json
import pathlib
import sys
import tomllib
import urllib.error
import urllib.request

CRATES_IO_SOURCE = "registry+https://github.com/rust-lang/crates.io-index"
OSV_BATCH_URL = "https://api.osv.dev/v1/querybatch"
OSV_VULN_URL = "https://api.osv.dev/v1/vulns/{}"


def check_exact_pinning(root: pathlib.Path) -> list[str]:
    errors: list[str] = []
    with (root / "Cargo.toml").open("rb") as f:
        ws = tomllib.load(f)
    for name, spec in ws.get("workspace", {}).get("dependencies", {}).items():
        ver = spec if isinstance(spec, str) else spec.get("version", "")
        if not ver.startswith("="):
            errors.append(f"Workspace dependency '{name}' is not exact-pinned (got '{ver}').")
    return errors


def check_lockfile(root: pathlib.Path) -> tuple[list[dict], list[str]]:
    errors: list[str] = []
    with (root / "Cargo.lock").open("rb") as f:
        lock = tomllib.load(f)
    ext = [p for p in lock.get("package", []) if "source" in p]
    for p in ext:
        if p["source"] != CRATES_IO_SOURCE:
            errors.append(f"Non-crates.io source: {p['name']} {p['version']} ({p['source']})")
        ck = p.get("checksum", "")
        if len(ck) != 64 or any(c not in "0123456789abcdef" for c in ck):
            errors.append(f"Missing or invalid SHA-256 checksum: {p['name']} {p['version']}")
    return ext, errors


def query_osv(ext: list[dict]) -> tuple[list[dict], list[dict]]:
    queries = [
        {"package": {"name": p["name"], "ecosystem": "crates.io"}, "version": p["version"]}
        for p in ext
    ]
    hits: list[tuple[dict, str]] = []
    for i in range(0, len(queries), 100):
        payload = json.dumps({"queries": queries[i : i + 100]}).encode()
        req = urllib.request.Request(
            OSV_BATCH_URL,
            data=payload,
            headers={"Content-Type": "application/json", "User-Agent": "myekraken-audit/1.0"},
        )
        with urllib.request.urlopen(req, timeout=30) as resp:
            data = json.loads(resp.read().decode())
        for pkg, res in zip(ext[i : i + 100], data.get("results", [])):
            for v in res.get("vulns", []):
                hits.append((pkg, v["id"]))

    security_vulns: list[dict] = []
    informational: list[dict] = []
    for pkg, vid in hits:
        req = urllib.request.Request(
            OSV_VULN_URL.format(vid),
            headers={"User-Agent": "myekraken-audit/1.0"},
        )
        with urllib.request.urlopen(req, timeout=20) as resp:
            detail = json.loads(resp.read().decode())
        aliases = detail.get("aliases", [])
        summary = detail.get("summary", "(no summary)")
        inf_kind = detail.get("database_specific", {}).get("informational")
        is_unmaintained_only = (
            (inf_kind in ("unmaintained", "notice") or "unmaintained" in summary.lower() or "no longer maintained" in summary.lower())
            and not any(a.startswith(("CVE-", "GHSA-")) for a in aliases)
        )
        record = {
            "name": pkg["name"],
            "version": pkg["version"],
            "id": vid,
            "aliases": aliases,
            "summary": summary,
            "informational": inf_kind,
        }
        if is_unmaintained_only:
            informational.append(record)
        else:
            security_vulns.append(record)
    return security_vulns, informational


def main() -> int:
    root = pathlib.Path(__file__).resolve().parent.parent
    pin_errors = check_exact_pinning(root)
    ext, lock_errors = check_lockfile(root)

    print(f"MyeKraken Crate Audit: {len(ext)} external locked crates checked.")
    for err in pin_errors + lock_errors:
        print(f"ERROR: {err}", file=sys.stderr)

    try:
        vulns, info = query_osv(ext)
    except urllib.error.URLError as exc:
        print(f"ERROR: Failed to reach OSV.dev advisory API: {exc}", file=sys.stderr)
        return 1

    print(f"Security vulnerabilities (CVE/GHSA/RustSec): {len(vulns)}")
    for v in vulns:
        print(
            f"  VULNERABILITY: {v['name']} {v['version']} — {v['id']} "
            f"(aliases={v['aliases']}): {v['summary']}",
            file=sys.stderr,
        )

    print(f"Informational / unmaintained notices: {len(info)}")
    for item in info:
        print(f"  NOTE: {item['name']} {item['version']} — {item['id']}: {item['summary']}")

    if pin_errors or lock_errors or vulns:
        return 1
    print("Audit PASSED: 0 vulnerabilities, 100% crates.io SHA-256 locked and exact-pinned.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
