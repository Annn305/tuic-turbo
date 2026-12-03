<div align="center">

# TUIC v2.1.0-turbo

**High-Throughput, Low-Memory, Loss-Resilient `tuic-server` Distribution for Cross-Ocean Links**

[![Language](https://img.shields.io/badge/lang-English%20%7C%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-blue.svg)](README.zh-CN.md)
[![CI](https://github.com/Annn305/tuic-turbo/actions/workflows/ci.yml/badge.svg)](https://github.com/Annn305/tuic-turbo/actions/workflows/ci.yml)
[![Release](https://github.com/Annn305/tuic-turbo/actions/workflows/release.yml/badge.svg)](https://github.com/Annn305/tuic-turbo/actions/workflows/release.yml)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-orange.svg)](LICENSE)
[![Upstream Base](https://img.shields.io/badge/Upstream-tuic%20v2.1.0-informational.svg)](https://github.com/Annn305/tuic-turbo)
[![Rust](https://img.shields.io/badge/Built%20with-Rust%20%2B%20quiche-black.svg)](#build-from-source)

[English](README.md) · [简体中文](README.zh-CN.md) · [Architecture](docs/ARCHITECTURE.md) · [Tuning & Benchmarks](docs/TUNING_AND_BENCHMARKS.md) · [Client Compatibility](docs/CLIENT_COMPATIBILITY.md)

</div>

---

## Why `TUIC v2.1.0-turbo`?

While upstream [`Itsusinn/tuic v2.1.0`](https://github.com/Itsusinn/tuic) absorbed important stability improvements, running stock `v2.1.0` (`quiche` backend) on real cross-ocean links (`~200 ms RTT`, `0.5%–3%` random micro-loss, `1 vCPU / 1 GiB RAM` VPS) exposes four severe bottlenecks:

1. **BBRv1 Removed & Stock BBRv2 Ratchet Collapse**: Upstream removed BBRv1 from its `quiche` fork and routed `bbr` to `bbr2_gcongestion`. On cross-ocean paths with `0.5%–3%` random evening micro-loss, stock `bbr2_gcongestion` enters a 7-stage ratchet collapse (`1.5%` loss ceiling, `30%` cuts on a single lost packet in Cruise, `2000 ms` ProbeDown lock, `1 MSS` ProbeUp growth, 2-slot bandwidth memory) — crashing 4-stream throughput from `~277 Mbps` down to `10–55 Mbps`.
2. **Memory Bloat & `rc=56` Stalls**: A single `time_lost` packet at the head of `LegacyRecovery::sent_packets` blocks thousands of already-acked `Sent` entries from draining, inflating RSS (`115–150+ MiB`) and exhausting `sent_packets` limits. Combined with `4 KiB` heap-copy slicing in `SendBuf` and unreturned `glibc` malloc arenas, small VPS instances hit cgroup memory limits rapidly.
3. **Head-of-Line Bufferbloat & High CPU**: Default equal-urgency QUIC stream scheduling starves short interactive flows (`204` probes, DNS, TLS handshakes, SSH) behind bulk downloads, while non-zero-copy `stream_send()` burns `1 vCPU` cycles copying and fragmenting buffers.
4. **iOS Shadowrocket Session Kicks**: During high-concurrency uploads, Shadowrocket can emit malformed unidirectional streams (`[0x05, 0xC1]` / unknown command `193`) or hit `ERR_STREAM_DATA_BLOCKED`. Stock servers tear down the entire QUIC connection on a single malformed stream, killing all active proxy flows.

`TUIC v2.1.0-turbo` solves all four problems via **9 clean, auditable `.patch` files** layered cleanly over pinned upstream commits (`tuic v2.1.0` + `wind` + `quiche`), compiled with `opt-level = 3`, `lto = "thin"`, and `jemallocator`.

---

## Feature Highlights

- **Restored & Enhanced Congestion Control**:
  - **`bbr`**: Restores BBRv1 with 64-bit `delivered` counters and fixes two upstream bugs (`bbr_exit_recovery()` dead code and `bbr_init()` zero initial pacing rate + `Duration::MAX` `rtprop` sentinel).
  - **`bbr_turbo`**: Adds Linux-style `ExtraAcked` ACK aggregation compensation (capped at `0.5 × BDP`), smooth `0.5 × BDP` `ProbeRTT` (eliminating periodic `400–600 ms` stalls), `<3%` micro-loss fast path, decoupled Startup gains (`2.885 / 2.25`), and 6-phase `ProbeBW`.
  - **`bbr2_turbo`**: Breaks all 7 collapse links in `bbr2_gcongestion` (`loss_threshold = 0.08`, `beta = 0.15`, micro-loss exemption in `adapt_lower_bounds`, `800 ms` base probe interval, Reno coexistence disabled, `8 MSS` initial `ProbeUp` slope, `1.0 × BDP` `inflight_hi` floor, 4-cycle `MaxBandwidthFilter`, and fixed `is_in_recovery()`).
- **QUIC Careful Resume (`[backend.quiche.turbo.careful_resume]`)**:
  - Per-`(User UUID, ClientSubnet)` bounded historical BBR cache (`/32` IPv4, `/64` IPv6, max `1024` entries, zero cross-user sharing).
  - Warm-starts new connections (`jump_ratio` up to `0.70`, capped by `max_jump_bytes`) with an RTT proximity check, temporary `pacing_during_resume`, and a `safe_retreat_rounds` guardrail that retreats immediately on loss or RTT spike — boosting evening-peak `10 MB` cold bursts by **+217.9%**.
- **Zero-Copy Driver + SJF Stream Priority**:
  - `BridgeDriver` uses `quiche::Connection::stream_send_zc` for zero-copy `Bytes` handoff (`zero_copy_stream_send = true`).
  - Adaptive **Shortest-Job-First (SJF)** stream priority (`< 64 KiB` at `urgency = 16` non-incremental, `< 1 MiB` at `127`, `>= 1 MiB` at `200`) + driver-level tier ordering cuts loaded `204` P50 latency by **-30.3%**.
- **Memory & `rc=56` Root Fix**:
  - `LegacyRecovery::recent_lost` decouples spurious-loss tracking from `sent_packets`, eliminating head-of-line queue stalls alongside lazy `shrink_to` and default `max_outstanding_sent_packets = 100000`.
  - Asymmetric `3:1` receive window defaults (`6 MiB / 12 MiB` conn, `2 MiB / 4 MiB` stream) and `jemallocator` keep 4-stream peak RSS around `86–91 MiB` and drop idle RSS back under `49 MiB`.
- **Authenticated Malformed Stream Isolation**:
  - Already-authenticated connections isolate malformed uni/bi streams via single-stream `STOP_SENDING` (`0x100`) and rate-limited warnings (`ignoring malformed stream on authenticated TUIC connection`), keeping healthy proxy streams alive while retaining strict teardown for unauthenticated probes.
  - `QuicheRecv::Drop` sends `STOP_SENDING` and cleans up `BridgeDriver::streams`, paired with `512` concurrent bi/uni stream limits.

---

## Architecture Overview

```mermaid
flowchart LR
    Client["QUIC / TUIC Client<br/>(Mihomo / sing-box / Shadowrocket)"] -->|UDP + TLS / ECH| Socket["UDP Socket<br/>(SO_RCVBUF/SNDBUF = 8 MiB)"]
    Socket --> Quiche["quiche / tokio-quiche<br/>• bbr / bbr_turbo / bbr2_turbo<br/>• Careful Resume Guardrails<br/>• recent_lost + shrink_to<br/>• early_window_update (1/3)"]
    Quiche --> WindQuic["wind-quic (BridgeDriver)<br/>• Zero-Copy stream_send_zc<br/>• SJF Priority (16 / 127 / 200)<br/>• 3:1 Receive Windows<br/>• QuicheRecv Drop STOP_SENDING"]
    WindQuic --> WindTuic["wind-tuic (Inbound)<br/>• Authenticated Malformed Stream Isolation<br/>• CarefulResumeCache (UUID + Subnet)"]
    WindTuic --> TuicServer["tuic-server v2.1.0-turbo<br/>• opt-level=3 + thin LTO + jemallocator<br/>• [backend.quiche.turbo] TOML Config"]
```

### 9-Patch Modular Series

| Repository | Patch | Summary |
| :--- | :--- | :--- |
| **`quiche`** | [`0001-bbrv1-and-bbr-turbo.patch`](patches/quiche/0001-bbrv1-and-bbr-turbo.patch) | Restore BBRv1 (64-bit `delivered`), fix `bbr_exit_recovery` & `bbr_init` bugs, add `bbr_turbo` & `Bbr1TurboParams` |
| **`quiche`** | [`0002-bbr2-turbo.patch`](patches/quiche/0002-bbr2-turbo.patch) | Add `bbr2_turbo` anti-collapse parameters, 4-slot `MaxBandwidthFilter`, fixed `is_in_recovery()` & `mss` |
| **`quiche`** | [`0003-transport-memory-flowcontrol.patch`](patches/quiche/0003-transport-memory-flowcontrol.patch) | `LegacyRecovery::recent_lost` + lazy `shrink_to`, `early_window_update`, `initial_packet_threshold` |
| **`quiche`** | [`0004-careful-resume.patch`](patches/quiche/0004-careful-resume.patch) | QUIC Careful Resume state machine, temporary pacing override, RTT/loss Safe Retreat guardrails |
| **`wind`** | [`0001-shadowrocket-uni-isolation-and-recv-cleanup.patch`](patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch) | Single-stream `STOP_SENDING` isolation on authenticated connections, `QuicheRecv::Drop` & driver cleanup |
| **`wind`** | [`0002-quiche-turbo-cc-zc-sjf-windows.patch`](patches/wind/0002-quiche-turbo-cc-zc-sjf-windows.patch) | `stream_send_zc`, SJF priority tiers, 6 CC mappings, 3:1 windows, `SO_RCVBUF`/`SO_SNDBUF`, `TurboTuning` |
| **`wind`** | [`0003-careful-resume-cache-and-driver.patch`](patches/wind/0003-careful-resume-cache-and-driver.patch) | `CarefulResumeCache` (`(Uuid, ClientSubnet)`), `BridgeDriver` snapshot & warm-start integration |
| **`tuic`** | [`0001-release-opt3-and-turbo-config.patch`](patches/tuic/0001-release-opt3-and-turbo-config.patch) | `opt-level = 3`, `lto = "thin"`, `512` streams, `100000` inflight packets, `[backend.quiche.turbo]` |
| **`tuic`** | [`0002-careful-resume-config.patch`](patches/tuic/0002-careful-resume-config.patch) | Expose `[backend.quiche.turbo.careful_resume]` TOML settings with strict `deny_unknown_fields` |

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full code-level walkthrough.

---

## Key Benchmark Highlights

All tests were conducted on a **Cross-Ocean VPS (1 vCPU, 1 GiB RAM, Debian 12)** with Linux `fq` qdisc from **Residential Broadband (~300 Mbps down / ~50 Mbps up, RTT ~200 ms)** using interleaved A/B anchor rounds.

### 1. Generational Leap vs Baseline TUIC (5-Round Interleaved A/B)

| Metric | Baseline TUIC (Clean `quiche` v2) | `v2.1.0-turbo` (`bbr`) | `v2.1.0-turbo` (`bbr2_turbo`) |
| :--- | ---: | ---: | ---: |
| **100 MB Single-Stream** | 120.63 Mbps | **164.85 Mbps (+36.7%)** | 141.65 Mbps (+17.4%) |
| **4-Stream Aggregate (15s)** | 265.58 Mbps | **310.38 Mbps (+16.9%)** | **307.98 Mbps (+16.0%)** |
| **Loaded `204` P50 (SJF)** | 800.4 ms | **557.5 ms (-30.3%)** | 742.8 ms (-7.2%) |
| **VPS Peak RSS** | 114.99 MiB | **86.36 MiB (-24.9%)** | 105.34 MiB (-8.4%) |
| **VPS CPU Efficiency** | 16.87 ms/MB | **9.92 ms/MB (-41.2%)** | **9.63 ms/MB (-42.9%)** |
| **`memory.high` Events** | 2.5 avg (up to 5) | **0** | **0** |

### 2. Cross-Protocol Comparison (4-Round Anchor Benchmark)

| Metric | `TUIC-Go (sing-box)` | `TUIC v2.1.0-turbo (bbr)` | `Hysteria 2 (250/50 Mbps cap)` |
| :--- | ---: | ---: | ---: |
| **10 MB Cold Burst** | 24.90 Mbps | **37.63 Mbps (+51.1% vs TUIC-Go)** | **72.64 Mbps** |
| **100 MB Single-Stream** | 145.86 Mbps | **175.57 Mbps (#1 Overall)** | 140.47 Mbps |
| **4-Stream Aggregate** | **300.20 Mbps** | 275.90 Mbps (0 errors) | 236.25 Mbps (capped at 250M) |
| **10 MB Upload** | 23.55 Mbps | **28.36 Mbps (+20.4% vs TUIC-Go)** | **32.00 Mbps** |
| **VPS Peak / 5s-Idle RSS** | 179.49 / 159.54 MiB | **88.57 / 48.11 MiB (-50.7%)** | 165.89 / 153.52 MiB |
| **VPS CPU Efficiency** | 13.75 ms/MB | **10.91 ms/MB (-20.6%)** | 16.76 ms/MB |

### 3. Evening-Peak Careful Resume & `initial_window` Tuning

- **`initial_window` Sweep**: Raising `[backend.quiche.congestion_control]` `initial_window` from `40500` (30 packets) to **`202500`** (150 packets at 1350 B MSS) improved `10 MB` burst by **+36.0%** (`32.14 → 43.70 Mbps`), `50 MB` single-stream by **+19.3%** (`140.84 → 168.09 Mbps`), and cut cold `204` latency by **-11.6%**, whereas `337500` (250 packets) regressed on `50 MB` (`-9.2%`).
- **Careful Resume Evening-Peak Matrix**: Enabling `careful_resume` with **`jump_ratio = 0.70`**, **`enable_pacing = false`**, **`pacing_during_resume = true`**, and **`skip_drain_on_success = true`** boosted evening-peak `10 MB` cold bursts from `15.05 → 47.84 Mbps` (**+217.9%**, first run `56.44 Mbps`), `50 MB` single-stream from `49.78 → 95.13 Mbps` (**+91.1%**), and `4×25 MB` aggregate from `86.85 → 182.83 Mbps` (**+110.5%**, peak `200.01 Mbps`) with `0` `fq` drops. Note that enabling global `enable_pacing = true` collapsed throughput to `2.23–4.81 Mbps`.

Full tables and tuning presets are available in [docs/TUNING_AND_BENCHMARKS.md](docs/TUNING_AND_BENCHMARKS.md).

---

## Release Binary Selection Guide

| Artifact | Target CPU / ISA | Recommended Use Case |
| :--- | :--- | :--- |
| **`tuic-server-linux-x86_64`** | Generic `x86-64` (SSE2) | Maximum compatibility across any x86_64 cloud VM or unknown hypervisor CPU flags |
| **`tuic-server-linux-x86_64-v3`** | `x86-64-v3` (AVX2, FMA, BMI2) | Modern Intel (Haswell+) and AMD (Excavator+/EPYC) VMs for best crypto/SIMD throughput |
| **`tuic-server-linux-x86_64-ivybridge`** | Intel Ivy Bridge+ (SSE4.2, AVX, AES-NI; **no AVX2/FMA**) | Legacy Ivy Bridge-era VMs where `-v3` would crash with `SIGILL` |
| **`tuic-server-linux-aarch64`** | ARM64 (`aarch64`) | Oracle Ampere, AWS Graviton, Raspberry Pi 4/5, and ARM64 VPS instances |

> [!TIP]
> Check your VPS CPU flags with `lscpu | grep -E "Flags|Architecture"`. If `avx2` is missing but `avx` and `aes` are present, choose `linux-x86_64-ivybridge`; otherwise choose `linux-x86_64-v3` (or `linux-x86_64` when unsure).

---

## Quick Start

### Option A: Prebuilt Release Binary (Recommended)

1. **Download and verify the binary** (example for `linux-x86_64-v3`):
   ```bash
   mkdir -p /tmp/tuic-release && cd /tmp/tuic-release
   # Download tuic-server-linux-x86_64-v3.tar.gz and SHA256SUMS.txt from GitHub Releases
   sha256sum -c SHA256SUMS.txt --ignore-missing
   tar -xzf tuic-server-linux-x86_64-v3.tar.gz
   sudo install -m 755 tuic-server /usr/local/bin/tuic-server
   sudo mkdir -p /etc/tuic
   tuic-server --version
   ```

2. **Install configuration & system tuning**:
   - Copy [`examples/config.turbo.toml`](examples/config.turbo.toml) (full cross-ocean tuning) or [`examples/config.minimal.toml`](examples/config.minimal.toml) to `/etc/tuic/config.toml` (`chmod 600`), and update your certificate paths, `[users]` UUID + password, and firewall rules.
   - Apply kernel UDP buffer & `fq` qdisc settings from [`examples/systemd/sysctl-quic.conf`](examples/systemd/sysctl-quic.conf).
   - Install [`examples/systemd/tuic-server.service`](examples/systemd/tuic-server.service) (includes `MALLOC_CONF` for `jemalloc` page return and `MemoryHigh`/`MemoryMax` guards):
     ```bash
     sudo systemctl daemon-reload
     sudo systemctl enable --now tuic-server
     sudo systemctl status tuic-server --no-pager
     ```

3. **Configure your client**:
   - **Mihomo / Clash Meta**: see [`examples/clients/mihomo.yaml`](examples/clients/mihomo.yaml).
   - **iOS Shadowrocket**: see [`examples/clients/shadowrocket.conf`](examples/clients/shadowrocket.conf) and [docs/CLIENT_COMPATIBILITY.md](docs/CLIENT_COMPATIBILITY.md) (strongly recommended to enable the `UDP 8080 REJECT` rule during speedtests).

### Option B: Build from Source

**Prerequisites (Ubuntu 22.04+ / Debian 12+)**:
```bash
sudo apt-get update && sudo apt-get install -y --no-install-recommends \
  clang llvm libclang-dev cmake perl pkg-config git ca-certificates binutils python3
```

**Automated build & verification**:
```bash
git clone https://github.com/Annn305/tuic-turbo.git
cd tuic-turbo
bash scripts/build.sh
```

`scripts/build.sh` orchestrates pinned checkouts (`tuic`, `wind`, `quiche`), applies all 9 patches via [`scripts/apply_patches.py`](scripts/apply_patches.py), runs unit tests across all three repositories, builds `--release --features jemallocator`, and enforces GLIBC/symbol/SHA256 gates via [`scripts/verify_binary.sh`](scripts/verify_binary.sh).

### Option C: Google Colab Cloud Build

Open [`notebooks/build_tuic_server_colab.ipynb`](notebooks/build_tuic_server_colab.ipynb) in Google Colab to build and download verified binaries without a local Linux toolchain.

---

## Documentation

- **[Architecture & Patch Deep-Dive](docs/ARCHITECTURE.md)** — Detailed engineering breakdown of all 9 patches (`bbr_turbo`, `bbr2_turbo`, `recent_lost`, `stream_send_zc`, SJF scheduling, Careful Resume, and malformed stream isolation).
- **[Tuning & Benchmarks](docs/TUNING_AND_BENCHMARKS.md)** — Complete benchmark tables, `initial_window` and Careful Resume matrices, full TOML reference, and presets by network condition.
- **[Client Compatibility Guide](docs/CLIENT_COMPATIBILITY.md)** — Root-cause analysis and dual-end mitigations for iOS Shadowrocket (`unknown command 193`, `ERR_STREAM_DATA_BLOCKED`, memory pressure) plus Mihomo / `sing-box` settings.
- **[Third-Party Notices](THIRD_PARTY_NOTICES.md)** — Upstream attribution and license notices for `Itsusinn/tuic`, `rust-proxy/wind`, and `rust-proxy/quiche`.

---

## License

`TUIC v2.1.0-turbo` is licensed under the **GNU Affero General Public License v3.0 (AGPL-3.0)** — see [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
