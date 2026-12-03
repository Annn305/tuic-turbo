<div align="center">

# TUIC v2.1.0-turbo

**An Open-Source Modular Patchset & High-Efficiency Distribution of [`Itsusinn/tuic v2.1.0`](https://github.com/Itsusinn/tuic) for Lossy Cross-Ocean Links & Lightweight VPS**

[![Language](https://img.shields.io/badge/lang-English%20%7C%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-blue.svg)](README.zh-CN.md)
[![CI](https://github.com/Annn305/tuic-turbo/actions/workflows/ci.yml/badge.svg)](https://github.com/Annn305/tuic-turbo/actions/workflows/ci.yml)
[![Release](https://github.com/Annn305/tuic-turbo/actions/workflows/release.yml/badge.svg)](https://github.com/Annn305/tuic-turbo/actions/workflows/release.yml)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-orange.svg)](LICENSE)
[![Upstream Base](https://img.shields.io/badge/Upstream-Itsusinn%2Ftuic%20v2.1.0-informational.svg)](https://github.com/Itsusinn/tuic)

[English](README.md) · [简体中文](README.zh-CN.md) · [Architecture](docs/ARCHITECTURE.md) · [Tuning & Benchmarks](docs/TUNING_AND_BENCHMARKS.md) · [Client Compatibility](docs/CLIENT_COMPATIBILITY.md) · [Third-Party Notices](THIRD_PARTY_NOTICES.md)

</div>

> [!NOTE]
> **Upstream Respect & Community Notice**: `tuic-turbo` is **NOT** a hostile fork or replacement of upstream TUIC. It is an open, auditable **9-patch modular enhancement and build toolchain** built directly on top of pinned commits from [`Itsusinn/tuic v2.1.0`](https://github.com/Itsusinn/tuic) (continuing [`EAimTY`](https://github.com/EAimTY)'s original TUIC protocol), [`rust-proxy/wind`](https://github.com/rust-proxy/wind), and [`rust-proxy/quiche`](https://github.com/rust-proxy/quiche). Please report patch-specific issues here rather than bothering upstream maintainers; all generic fixes in this repository are freely available for upstream adoption.

---

## Pain Points Solved: Stock `tuic v2.1.0` vs `v2.1.0-turbo`

Upstream `Itsusinn/tuic v2.1.0` brought major architectural improvements (ECH, masquerading, 64-bit delivery accounting). However, deploying stock `v2.1.0` (`quiche` backend) on **non-premium cross-ocean routes (`~200 ms RTT`, `0.5%–3%` evening micro-loss, ECMP reordering)** and **budget VPS hardware (`1 vCPU / 512 MiB–1 GiB RAM`)** exposes four critical bottlenecks — all directly resolved in `v2.1.0-turbo`:

| Pain Point in Stock / Cross-Ocean TUIC | Root Cause | `v2.1.0-turbo` Solution | Verified Gain |
| :--- | :--- | :--- | :--- |
| **1. Throughput Collapse on Micro-Loss Routes** | Stock `v2.1.0` removed BBRv1 and routed `"bbr"` to `bbr2_gcongestion`, which triggers a **7-link ratchet collapse** (`1.5%` loss cap, `-30%` cut on 1 lost packet in Cruise, `2000 ms` probe lock, `1 MSS` ProbeUp) under `0.5%–3%` random loss. | Restores bug-fixed **BBRv1 (`bbr`)**, adds **`bbr_turbo`** (`ExtraAcked` + smooth `0.5×BDP` `ProbeRTT`), and unshackles **`bbr2_turbo`** (all 7 collapse links broken). | Recovers from **`10–55 Mbps` collapse** to **`275–310+ Mbps`**; **`+36.7%`** 100 MB single-stream (`164.85 Mbps`). |
| **2. Slow Cold-Start on High-BDP Paths** | Every fresh QUIC connection starts blind from a tiny `10`-packet `cwnd` (`~13.5 KiB`) and takes several RTTs (`>1 s`) to ramp across `~200 ms` ocean links. | Sweet-spot **`initial_window = 202500`** (`150` pkts) + **QUIC Careful Resume** (per-`(UUID, ClientSubnet)` BBR cache with RTT check & Safe Retreat). | **`+217.9%`** evening-peak `10 MB` cold burst (`15.05 → 47.84 Mbps`, peak `56.44 Mbps`) & **`+110.5%`** 4-stream aggregate. |
| **3. RSS Memory Bloat, OOM & `rc=56` Stalls** | A single `time_lost` packet blocks thousands of acked entries in `LegacyRecovery::sent_packets`; `4 KiB` `SendBuf` copies + `glibc` arena retention spike RSS to `115–180 MiB` and hit inflight limits (`rc=56`). | Splits `recent_lost` queue + lazy `shrink_to`, raises `max_outstanding_sent_packets = 100000`, `jemallocator` (`2s` dirty-page decay), and **`3:1`** asymmetric receive windows. | Peak RSS cut **`-24.9%` to `-50.7%`** (`86–89 MiB`, drops to **`~48 MiB`** 5s after idle); **`0`** `memory.high` events; **`0`** `rc=56` stalls. |
| **4. CPU Bottlenecks, Short-Flow Starvation & iOS Kicks** | Non-zero-copy `stream_send()` fragments heap buffers; equal-urgency scheduling starves `204`/DNS/TLS probes; Shadowrocket malformed uni-streams (`[0x05, 0xC1]`) trigger `CONNECTION_CLOSE` killing all flows. | **`stream_send_zc`** zero-copy driver + **SJF priority** (`urgency 16/127/200`) + **single-stream `STOP_SENDING` isolation** on authenticated connections + `early_window_update` (`1/3`). | CPU usage **`-41.2%`** (`16.87 → 9.92 ms/MB`); loaded `204` P50 **`-30.3%`** (`800 → 557 ms`); **zero** session kicks on iOS uploads. |

---

## Why TUIC (UDP/QUIC) Instead of TCP or Hysteria 2? Is It Better for Average Routes & Budget VPS?

### 1. Why UDP (QUIC) Instead of Traditional TCP?
- **Zero Cross-Stream Head-of-Line (HOL) Blocking**: In a TCP proxy tunnel, losing a single packet stalls *every* multiplexed request inside that TCP connection until retransmission arrives. QUIC multiplexes independent streams over UDP — one lost packet only delays that specific stream while web pages, DNS, and API calls keep flowing.
- **Userspace Congestion Control & Fast Innovation**: TCP congestion control depends on the VPS host kernel (many budget/LXC/older Debian kernels cannot run modern BBR variants or Careful Resume). QUIC puts the entire congestion and recovery engine in userspace, allowing `v2.1.0-turbo` to deploy `bbr_turbo`, `bbr2_turbo`, and Careful Resume regardless of kernel version.
- **Seamless Connection Migration & Native ECH**: Switching between Wi-Fi and cellular (`5G/LTE`) or surviving NAT rebinding keeps sessions alive (`disable_active_migration = false`), with TLS 1.3 + Encrypted ClientHello (ECH) built natively into the handshake.

### 2. Why `TUIC v2.1.0-turbo` vs Hysteria 2 (Brutal)?
Hysteria 2 and TUIC take fundamentally different engineering approaches — **they complement rather than universally replace each other**:

| Dimension | `TUIC v2.1.0-turbo` (QUIC + BBR / Careful Resume) | `Hysteria 2` (QUIC + Brutal Fixed-Rate) |
| :--- | :--- | :--- |
| **Congestion Philosophy** | **Standards-compliant BBR + Careful Resume**: probes true bottleneck bandwidth and retreats on real congestion; friendly to shared links and ISP shaping. | **Fixed-rate Brutal pacing**: overrides congestion control to force packets out at a user-specified Mbps ceiling regardless of packet loss. |
| **Throughput Profile** | **#1 Single-Stream (`175.57 Mbps`)** & high multi-stream (`276–310 Mbps`) without setting manual speed guesses. | **#1 Cold Burst (`72.64 Mbps`)** and strong under heavy congestion, but relies on manual `up/down` caps (too high wastes traffic & triggers ISP QoS). |
| **VPS Resource Efficiency** | **Extremely lean**: `88.57 MiB` peak RSS (`48.11 MiB` idle), **`10.91 ms/MB` CPU**, `0` `fq` drops — built for `1 vCPU / 512 MiB–1 GiB` VPS. | **Significantly heavier**: `165.89 MiB` RSS and **`16.76 ms/MB` CPU** (`+53.6%` higher CPU cost per MB in our anchor benchmark). |
| **Stealth & Features** | Native **ECH**, standard HTTP/3 ALPN (`h3`), TLS masquerading, low UDP anomaly footprint. | Salamander obfuscation + HTTP/3 masquerading, higher constant UDP burst signature under Brutal. |
| **Best Fit** | **Daily primary driver**: 4K/8K single-stream, AI/IDE long-lived sessions, low-spec VPS, and avoiding aggressive UDP QoS throttling. | **Peak-hour fallback**: severely congested links (`>5%–8%` sustained loss) where BBR yields too much bandwidth. |

### 3. Does `v2.1.0-turbo` Help "Less-Ideal Routes" & Budget VPS More?
**Yes — that is the exact target environment where `v2.1.0-turbo` shines**, with clear physical boundaries:
- **Premium routes (CN2 GIA / IPLC, ~0% loss)**: Stock TCP and stock TUIC already saturate links easily; gains here are modest (mostly lower CPU/memory and Careful Resume burst).
- **Non-optimized cross-ocean routes (`~200 ms RTT`, `0.5%–3%` micro-loss, ECMP reordering) & entry-level VPS (`1 vCPU / <=1 GiB RAM`)**: This is where stock `v2.1.0` suffers catastrophic BBRv2 collapse (`10–55 Mbps`), memory spikes, and `rc=56` disconnects. `v2.1.0-turbo` specifically targets micro-loss resilience, reordering tolerance (`enable_relaxed_loss_threshold`), historical warm-start (Careful Resume), and low memory/CPU overhead — extracting near-premium single-stream and concurrent performance from ordinary VPS lines.
- **Hard Boundary**: If an ISP enforces **hard UDP port blocking or severe UDP rate-limiting QoS** at the physical/firewall layer, *no* UDP protocol (neither TUIC nor Hysteria 2) can bypass physical drops — in that case, pair TUIC with a TCP-based protocol (e.g., AnyTLS / Reality) as fallback.

---

## Architecture & What's New in `v2.1.0-turbo`

```mermaid
flowchart LR
    Client["QUIC / TUIC Client<br/>(Mihomo / sing-box / Shadowrocket)"] -->|UDP + TLS 1.3 / ECH| Socket["UDP Socket<br/>(SO_RCVBUF/SNDBUF = 8 MiB)"]
    Socket --> Quiche["quiche / tokio-quiche<br/>• bbr (fixed) / bbr_turbo / bbr2_turbo<br/>• Careful Resume + Safe Retreat<br/>• recent_lost + lazy shrink_to<br/>• early_window_update (1/3)"]
    Quiche --> WindQuic["wind-quic (BridgeDriver)<br/>• Zero-Copy stream_send_zc<br/>• SJF Priority (16 / 127 / 200)<br/>• 3:1 Asymmetric Windows<br/>• QuicheRecv Drop STOP_SENDING"]
    WindQuic --> WindTuic["wind-tuic (Inbound)<br/>• Authenticated Malformed Stream Isolation<br/>• CarefulResumeCache (UUID + Subnet)"]
    WindTuic --> TuicServer["tuic-server v2.1.0-turbo<br/>• opt-level=3 + thin LTO + jemallocator<br/>• [backend.quiche.turbo] TOML Config"]
```

### Key Innovations Across the 9 Auditable Patches

| Repository | Patch | Engineering Change |
| :--- | :--- | :--- |
| **`quiche`** | [`0001-bbrv1-and-bbr-turbo.patch`](patches/quiche/0001-bbrv1-and-bbr-turbo.patch) | Restores BBRv1 (64-bit `delivered`), fixes `bbr_exit_recovery()` dead code & `bbr_init()` zero-pacing/sentinel bugs, adds `bbr_turbo` (`ExtraAcked`, smooth `0.5×BDP` `ProbeRTT`, `<3%` micro-loss tolerance) |
| **`quiche`** | [`0002-bbr2-turbo.patch`](patches/quiche/0002-bbr2-turbo.patch) | Breaks all 7 `bbr2_gcongestion` collapse links (`loss_threshold=0.08`, `beta=0.15`, `800 ms` base probe, `8 MSS` step, 4-slot bandwidth memory, fixed `is_in_recovery()` & dynamic `mss`) |
| **`quiche`** | [`0003-transport-memory-flowcontrol.patch`](patches/quiche/0003-transport-memory-flowcontrol.patch) | `LegacyRecovery::recent_lost` queue decoupling + lazy `shrink_to`, `early_window_update` (`1/3`), `enable_relaxed_loss_threshold` & `initial_packet_threshold` |
| **`quiche`** | [`0004-careful-resume.patch`](patches/quiche/0004-careful-resume.patch) | QUIC Careful Resume state machine, temporary `pacing_during_resume` override, RTT proximity & loss Safe Retreat guardrails |
| **`wind`** | [`0001-shadowrocket-uni-isolation-and-recv-cleanup.patch`](patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch) | Isolates malformed uni/bi streams on authenticated connections via single-stream `STOP_SENDING` (`0x100`) instead of `CONNECTION_CLOSE`; `QuicheRecv::Drop` quota reclamation |
| **`wind`** | [`0002-quiche-turbo-cc-zc-sjf-windows.patch`](patches/wind/0002-quiche-turbo-cc-zc-sjf-windows.patch) | `BridgeDriver::stream_send_zc` zero-copy, adaptive SJF tiers (`16 / 127 / 200`), 6 CC mappings, `3:1` asymmetric windows, `SO_RCVBUF`/`SO_SNDBUF`, `TurboTuning` |
| **`wind`** | [`0003-careful-resume-cache-and-driver.patch`](patches/wind/0003-careful-resume-cache-and-driver.patch) | Tenant-isolated `CarefulResumeCache` (`(Uuid, ClientSubnet)` — `/32` v4, `/64` v6, max `1024`), `BridgeDriver` snapshot capture & warm-start |
| **`tuic`** | [`0001-release-opt3-and-turbo-config.patch`](patches/tuic/0001-release-opt3-and-turbo-config.patch) | `[profile.release]` `opt-level = 3` + `lto = "thin"`, `512` bi/uni streams, `100000` inflight packets, exposes `[backend.quiche.turbo]` |
| **`tuic`** | [`0002-careful-resume-config.patch`](patches/tuic/0002-careful-resume-config.patch) | Exposes `[backend.quiche.turbo.careful_resume]` TOML configuration with `#[serde(deny_unknown_fields)]` |

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the complete code-level walkthrough.

---

## Key Benchmark Highlights

Collected between a **Cross-Ocean VPS (1 vCPU, 1 GiB RAM, Debian 12, Linux `fq` qdisc)** and **Residential Broadband (~300 Mbps down / ~50 Mbps up, RTT ~200 ms)** using interleaved anchor rounds:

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

- **`initial_window` Sweep**: Raising `initial_window` from `40500` (30 pkts) to **`202500`** (150 pkts @ 1350 B MSS) boosted `10 MB` burst by **+36.0%** (`32.14 → 43.70 Mbps`), `50 MB` single-stream by **+19.3%** (`140.84 → 168.09 Mbps`), and lowered cold `204` latency by **-11.6%**.
- **Careful Resume Evening-Peak Matrix**: Enabling `careful_resume` (`jump_ratio = 0.70`, `enable_pacing = false`, `pacing_during_resume = true`, `skip_drain_on_success = true`) improved evening-peak `10 MB` cold bursts by **+217.9%** (`15.05 → 47.84 Mbps`, first run `56.44 Mbps`), `50 MB` single-stream by **+91.1%** (`49.78 → 95.13 Mbps`), and `4×25 MB` aggregate by **+110.5%** (`86.85 → 182.83 Mbps`, peak `200.01 Mbps`) with `0` `fq` drops.

Full benchmark matrices and parameter presets are in [docs/TUNING_AND_BENCHMARKS.md](docs/TUNING_AND_BENCHMARKS.md).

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
   - Copy [`examples/config.turbo.toml`](examples/config.turbo.toml) or [`examples/config.minimal.toml`](examples/config.minimal.toml) to `/etc/tuic/config.toml` (`chmod 600`), and update your certificate paths, `[users]` UUID + password, and firewall rules.
   - Apply kernel UDP buffer & `fq` qdisc settings from [`examples/systemd/sysctl-quic.conf`](examples/systemd/sysctl-quic.conf).
   - Install [`examples/systemd/tuic-server.service`](examples/systemd/tuic-server.service) (includes `MALLOC_CONF` for `jemalloc` page return and `MemoryHigh`/`MemoryMax` guards):
     ```bash
     sudo systemctl daemon-reload
     sudo systemctl enable --now tuic-server
     sudo systemctl status tuic-server --no-pager
     ```

3. **Configure your client**:
   - **Mihomo / Clash Meta**: see [`examples/clients/mihomo.yaml`](examples/clients/mihomo.yaml).
   - **iOS Shadowrocket**: see [`examples/clients/shadowrocket.conf`](examples/clients/shadowrocket.conf) and [docs/CLIENT_COMPATIBILITY.md](docs/CLIENT_COMPATIBILITY.md) (enable `UDP 8080 REJECT` during speedtests).

### Option B: Build from Source

```bash
sudo apt-get update && sudo apt-get install -y --no-install-recommends \
  clang llvm libclang-dev cmake perl pkg-config git ca-certificates binutils python3

git clone https://github.com/Annn305/tuic-turbo.git
cd tuic-turbo
bash scripts/build.sh
```

`scripts/build.sh` clones the pinned upstream commits, applies all 9 patches via [`scripts/apply_patches.py`](scripts/apply_patches.py), runs unit tests across all three repositories, compiles `--release --features jemallocator`, and verifies GLIBC/symbol/SHA256 gates via [`scripts/verify_binary.sh`](scripts/verify_binary.sh).

### Option C: Google Colab Cloud Build

Open [`notebooks/build_tuic_server_colab.ipynb`](notebooks/build_tuic_server_colab.ipynb) in Google Colab to build and download verified binaries without a local Linux toolchain.

---

## Upstream Attribution, Community Etiquette & License

`TUIC v2.1.0-turbo` stands on the shoulders of the open-source proxy and QUIC communities:

- **[`EAimTY`](https://github.com/EAimTY)** — Original creator of the TUIC protocol and its foundational Rust architecture.
- **[`Itsusinn/tuic`](https://github.com/Itsusinn/tuic)** (`v2.1.0`, commit `d1f0ca83`, `GPL-3.0`) — Upstream `tuic-server` maintainer; `v2.1.0` introduced ECH, HTTP/3 masquerading, and core state-machine improvements.
- **[`rust-proxy/wind`](https://github.com/rust-proxy/wind)** (`5ca876ae`, `AGPL-3.0`) & **[`rust-proxy/quiche`](https://github.com/rust-proxy/quiche)** (`4a75e1e0`, `BSD-2-Clause`) — High-performance QUIC/TUIC bridge abstractions and `tokio-quiche` transport stack, building upon [`cloudflare/quiche`](https://github.com/cloudflare/quiche).
- **IETF & Research Foundations** — Google BBR / BBRv2 congestion control research and IETF [`draft-ietf-tsvwg-careful-resume`](https://datatracker.ietf.org/doc/draft-ietf-tsvwg-careful-resume/).

### Community Etiquette
1. **No Confusion with Upstream**: This project distributes modular `.patch` files and reproducible CI builds clearly branded as `tuic-turbo`. Always attribute upstream authors accurately.
2. **Issue Routing**: Do **not** report bugs or tuning behavior specific to `[backend.quiche.turbo]` or these patches to `Itsusinn/tuic` or `rust-proxy` — file them in [`Annn305/tuic-turbo`](https://github.com/Annn305/tuic-turbo/issues) unless reproduced cleanly on unpatched upstream commits.
3. **Full Copyleft Compliance**: Distributed under the **GNU Affero General Public License v3.0 (AGPL-3.0)** ([`LICENSE`](LICENSE)) in compliance with `rust-proxy/wind` (`AGPL-3.0`) and `Itsusinn/tuic` (`GPL-3.0`). See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for corresponding source instructions.
