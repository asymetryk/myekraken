# MyeKraken Dependency & Supply-Chain Security Audit (`rust-wgpu`)

**Audit Date:** 2026-12-10  
**Branch:** `rust-wgpu`  
**Audit Status:** **PASS** — **0 active CVEs / security vulnerabilities**, **100% exact-pinned direct dependencies**, **100% `crates.io` SHA-256 checksum-verified lockfile**, and **`--locked` enforced across builds and tests**.

---

## Executive Summary

A full dependency and supply-chain security audit was performed across all four MyeKraken Rust crates (`myekraken-core`, `myekraken-audio`, `myekraken-render`, `myekraken-app`) and every transitive dependency resolved in `Cargo.lock` for macOS, Windows, and Linux.

- **Zero known security vulnerabilities (0 CVEs):** Scanning all **435** locked external crates against the live OSV.dev advisory database (indexing the RustSec Advisory Database, GitHub Security Advisories, and NVD CVEs) returned **0 vulnerabilities**.
- **Five informational "unmaintained" notices (no CVEs):** Five transitive upstream crates are marked unmaintained by RustSec (`paste`, `ttf-parser`, and three Linux-only D-Bus/portal crates under `rfd`). None carry security vulnerabilities, and all five are tracked with explicit rationales in `deny.toml` so any newly published CVE or unmaintained dependency fails CI automatically.
- **Hardened against supply-chain drift:** All **15** direct dependencies in `Cargo.toml` are now exact-pinned (`=x.y.z`), unused dependencies and audio parser features were pruned, `--locked` is enforced in all standard build/test scripts, and automated checks (`Scripts/audit-crates.py`, `deny.toml`, `make audit`, and `.github/workflows/security-audit.yml`) guard future commits and run weekly in CI.

---

## 1. Supply-Chain Hardening Changes Applied

| Control | Before Audit | After Hardening |
|---|---|---|
| Direct version pinning (`Cargo.toml`) | Semver caret ranges (`"1.22"`, `"0.31"`, `"24.0"`) | Exact pinned (`"=1.25.2"`, `"=0.31.1"`, `"=24.0.5"`, etc.) across all 15 direct crates |
| Lockfile enforcement in builds & tests | `cargo build` / `cargo test` without `--locked` | `--locked` enforced in `Makefile`, `Scripts/bundle-macos-rust.sh`, and `README.md` |
| Unused Windows direct dependency | `windows = "0.58"` declared in `myekraken-audio` (unused) | Removed until native WASAPI loopback is implemented |
| Audio decoder feature surface (`symphonia`) | `all-codecs` + `all-formats` (included unused `mkv`, `caf`, `adpcm`) | `default-features = false` with explicit 7-format list (`aac`, `aiff`, `alac`, `flac`, `isomp4`, `mp3`, `ogg`, `pcm`, `vorbis`, `wav`) |
| Policy & registry enforcement | None | Added `deny.toml` (`crates.io` only, denies git/custom registries, wildcards, yanked crates, and non-approved licenses) |
| Local & CI auditing | Manual | Added `Scripts/audit-crates.py`, `make audit`, and `.github/workflows/security-audit.yml` (push, PR, and weekly Monday 09:00 UTC) |

---

## 2. Post-Hardening Inventory & Attack Surface

### Direct External Dependencies (15 Exact-Pinned Crates, 0 Dev-Only)
| Crate | Pinned Version | Workspace Consumer(s) | Purpose |
|---|---|---|---|
| `bytemuck` | `=1.25.2` | `core`, `render` | Zero-copy `Pod`/`Zeroable` GPU ABI structs |
| `cpal` | `=0.15.3` | `audio` | Cross-platform audio input/output streams |
| `directories` | `=6.0.0` | `core`, `audio` | OS-standard local data directory paths |
| `eframe` | `=0.31.1` | `app` | Cross-platform `egui` + `wgpu` desktop shell |
| `half` | `=2.7.1` | `render` | `f16` conversion for `Rgba16Float` GPU test readback |
| `pollster` | `=0.4.0` | `render` | Minimal synchronous Future runner for `wgpu` init |
| `realfft` | `=3.5.1` | `core` | Pure-Rust 2048-point real FFT spectrum analysis |
| `rfd` | `=0.15.4` | `app` | Native OS file picker dialog |
| `serde` | `=1.0.230` | `core`, `audio` | Preset and saved-file serialization |
| `serde_json` | `=1.0.157` | `core`, `audio` | JSON preset and saved-file persistence |
| `symphonia` | `=0.5.5` | `audio` | Pure-Rust decoding for WAV/MP3/FLAC/M4A/AAC/OGG/AIFF |
| `tempfile` | `=3.27.0` | `core`, `audio` | Atomic temp-file-and-rename persistence |
| `thiserror` | `=2.0.21` | `core`, `audio` | Structured error types |
| `uuid` | `=1.29.3` | `core`, `audio` | Deterministic built-in and user preset/file IDs |
| `wgpu` | `=24.0.5` | `render`, `app` | Portable Metal / D3D12 / Vulkan GPU compute pipeline |

### Compiled Transitive Footprint (Per Target)
| Target Platform | Compiled External Crates | Unique Names | `build.rs` Scripts | Proc-Macros |
|---|---|---|---|---|
| **macOS** (`aarch64-apple-darwin`) | 235 *(was 238)* | 224 | 35 | 16 |
| **Windows** (`x86_64-pc-windows-msvc`) | 216 *(was 219)* | 202 | 32 | 16 |
| **Linux** (`x86_64-unknown-linux-gnu`) | 279 *(was 282)* | 268 | 38 | 22 |
| **All platforms (`Cargo.lock`)** | 435 *(was 438)* | 396 | — | — |

---

## 3. Verification Findings

### Lockfile & Source Integrity
- **External crates checked:** 435 / 435
- **Non-`crates.io` / git / URL dependencies:** 0
- **Missing or invalid SHA-256 checksums:** 0
- **Unpinned direct workspace dependencies:** 0

### Vulnerability & Advisory Findings (OSV.dev / RustSec / GHSA / NVD)
- **Active Security Vulnerabilities (CVEs / GHSAs / Soundness):** **0**
- **Informational Unmaintained Notices (5 transitive crates, 0 CVEs):**
  1. `paste 1.0.15` (`RUSTSEC-2024-0436`) — macOS-only via `wgpu-hal 24.0.4 → metal 0.31.0`. Will clear automatically upon future `wgpu` major upgrade (migrating from `metal` to `objc2-metal`).
  2. `ttf-parser 0.25.1` (`RUSTSEC-2026-0192`) — all platforms via `eframe 0.31.1 → epaint → ab_glyph`. Will clear upon future `eframe`/`egui` upgrade.
  3. `zvariant 5.15.1` (`RUSTSEC-2026-0370`), `zbus_names 4.3.5` (`RUSTSEC-2026-0371`), `zvariant_derive 5.15.1` (`RUSTSEC-2026-0372`) — Linux-only via `rfd 0.15.4 → ashpd → zbus` (XDG Desktop Portal file picker). Will clear upon future `rfd`/`ashpd` upgrade.

### License Compliance
- All **435 / 435** external crates declare valid permissive/OSI SPDX expressions (`MIT`, `Apache-2.0`, `BSD-2-Clause`, `BSD-3-Clause`, `ISC`, `Zlib`, `0BSD`, `Unlicense`, `CC0-1.0`, `BSL-1.0`, `MPL-2.0`, `Unicode-3.0`, `OFL-1.1`, `Ubuntu-font-1.0`).
- **0** copyleft (GPL/AGPL) or unlicensed dependencies.

### Functional Verification After Hardening
- `make audit`: **PASSED** (0 vulnerabilities, 435 crates verified)
- `make test` (`cargo test --workspace --locked`): **14 / 14 test suites PASSED**, zero warnings
- `make build` (`cargo build --release --locked -p myekraken-app` + macOS signing): **PASSED** (`build/MyeKraken.app`)

---

## 4. Ongoing Supply-Chain Maintenance

1. Run `make audit` before committing any dependency update (install optional `cargo-audit` and `cargo-deny` with `cargo install cargo-audit --locked` and `cargo install cargo-deny --locked` for full local RustSec + license/ban enforcement matching CI).
2. Always review `git diff Cargo.lock` when intentionally bumping any pinned version in `Cargo.toml` — paying special attention to newly added `build.rs` or `proc-macro` crates.
3. Keep `--locked` on all CI, release, and developer build commands so `Cargo.lock` SHA-256 verification is never bypassed.
