# Tuning & Benchmarks (`TUIC v2.1.0-turbo`)

[← English Home](../README.en.md) · [简体中文主页](../README.md) · [中文调优与压测](TUNING_AND_BENCHMARKS.zh-CN.md) · [Architecture](ARCHITECTURE.md) · [Client Compatibility](CLIENT_COMPATIBILITY.md)

---

## 1. Benchmark Environment & Methodology

All benchmarks below were collected under isolated, repeatable conditions:

- **Server Host**: Cross-Ocean VPS (1 vCPU, 1 GiB RAM, Debian 12), Linux kernel `sch_fq` (`limit 30000 flow_limit 8000 initial_quantum 60560`), `rmem_max` / `wmem_max = 32 MiB`, `jemallocator` enabled.
- **Client Link**: Residential Broadband (~300 Mbps downlink / ~50 Mbps uplink, RTT ~200 ms, IPv6 dual-stack), with an isolated client instance restarted cleanly per round.
- **Interleaved Anchor Design**: Baseline nodes ran both Round 1 (start) and the final round (end) in every test matrix to normalize cross-ocean time-of-day variance.
- **Per-Round Sequence**: Cold `generate_204` → 10× idle warm `generate_204` → 10 MB / 100 MB single-stream download → 4-stream concurrent 15s download with 10× concurrent `generate_204` probes (loaded latency) → 10 MB upload → 5-second idle RSS sampling & cgroup/qdisc counters.

---

## 2. 5-Round Interleaved A/B Benchmark (`Baseline TUIC` vs `v2.1.0-turbo`)

Comparing **Baseline TUIC (Clean `quiche` v2)** against `v2.1.0-turbo` across `bbr`, `bbr_turbo`, and `bbr2_turbo` (all sharing identical TLS/ECH config and `initial_window = 40500` baseline cwnd during this pass):

| Round | Build & Controller | Cold `204` (ms) | Idle 10× `204` P50 / Avg / Max (ms) | 100 MB Single (Mbps) | 4-Stream Agg (Mbps / Time / Err) | Loaded 10× `204` P50 / Avg (ms) | Peak / 5s-Idle RSS (MiB) | `memory.high` Events | CPU (`ms/MB`) | `fq` Drop / Requeue Delta | Warnings / Errors |
| :--- | :--- | ---: | :--- | ---: | :--- | :--- | :--- | ---: | ---: | :--- | ---: |
| **Run 1** | Baseline TUIC (`bbr`) [Anchor 1] | 731.3 | 239.0 / 233.3 / 241.9 (`10/10`) | 121.44 | 274.82 (`12.21s`, `0`) | 728.9 / 878.9 (`10/10`) | 108.43 / 52.60 | 5 | 17.40 | `0` / +38,251 | 0 |
| **Run 2** | **`v2.1.0-turbo` (`bbr`)** | **668.5** | **202.8** / 206.0 / 228.7 (`10/10`) | **164.85** | **310.38** (`10.81s`, `0`) | **557.5 / 633.7** (`10/10`) | **86.36** / 58.29 | **0** | 9.92 | `0` / +34,422 | 0 |
| **Run 3** | `v2.1.0-turbo` (`bbr_turbo`) | 740.9 | 213.2 / 217.9 / 244.5 (`10/10`) | 135.07 | 274.34 (`12.23s`, `0`) | 862.7 / 908.5 (`10/10`) | 101.72 / 60.60 | **0** | 10.31 | `0` / +51,270 | 0 |
| **Run 4** | `v2.1.0-turbo` (`bbr2_turbo`) | 1069.6 | 205.7 / 268.4 / 563.1 (`10/10`) | 141.65 | **307.98** (`10.89s`, `0`) | 742.8 / 765.2 (`10/10`) | 105.34 / 57.54 | **0** | **9.63** | `0` / +59,273 | 0 |
| **Run 5** | Baseline TUIC (`bbr`) [Anchor 2] | 1160.5 | 222.2 / 230.9 / 302.4 (`10/10`) | 119.81 | 256.34 (`13.09s`, `0`) | 871.9 / 925.9 (`10/10`) | 121.54 / 75.72 | 0 | 16.34 | `0` / +35,645 | 0 |

### Delta vs Baseline Mean (Run 1 & Run 5)

| Metric | Baseline Mean | `v2.1.0-turbo` (`bbr`) | `v2.1.0-turbo` (`bbr_turbo`) | `v2.1.0-turbo` (`bbr2_turbo`) |
| :--- | ---: | ---: | ---: | ---: |
| **100 MB Single-Stream** | 120.63 Mbps | **164.85 Mbps (+36.7%)** | 135.07 Mbps (+12.0%) | 141.65 Mbps (+17.4%) |
| **4-Stream Aggregate** | 265.58 Mbps | **310.38 Mbps (+16.9%)** | 274.34 Mbps (+3.3%) | **307.98 Mbps (+16.0%)** |
| **Loaded `204` P50** | 800.4 ms | **557.5 ms (-30.3%)** | 862.7 ms (+7.8%) | 742.8 ms (-7.2%) |
| **VPS Peak RSS** | 114.99 MiB | **86.36 MiB (-24.9%)** | 101.72 MiB (-11.5%) | 105.34 MiB (-8.4%) |
| **VPS CPU Efficiency** | 16.87 ms/MB | **9.92 ms/MB (-41.2%)** | **10.31 ms/MB (-38.9%)** | **9.63 ms/MB (-42.9%)** |
| **`memory.high` Events** | 2.5 avg | **0** | **0** | **0** |

> [!NOTE]
> **Why `bbr` beat `bbr_turbo` on a 300 Mbps capped link**: Aggressive `ExtraAcked` compensation in `bbr_turbo` inflated cwnd into the ~300 Mbps residential bottleneck, generating more `fq` requeues (`+51,270` vs `+34,422`) and higher loaded latency (`862.7 ms`). **`bbr`** is the recommended default; **`bbr2_turbo`** is the top fallback for high-loss evening periods (`307.98 Mbps`, lowest CPU at `9.63 ms/MB`).

---

## 3. Cross-Protocol Comparison (`TUIC v2.1.0-turbo` vs `TUIC-Go` vs `Hysteria 2`)

4-round interleaved benchmark (`Run 1` & `Run 4` = `TUIC-Go (sing-box)` anchors; `TUIC v2.1.0-turbo (bbr)` configured with `MALLOC_CONF="background_thread:true"`):

| Metric | `TUIC-Go (sing-box)` Mean | `TUIC v2.1.0-turbo (bbr)` | `Hysteria 2 (250/50 Mbps cap)` | Winner |
| :--- | ---: | ---: | ---: | :--- |
| **10 MB Cold Burst** | 24.90 Mbps | **37.63 Mbps (+51.1%)** | **72.64 Mbps (+191.7%)** | **Hysteria 2** (`turbo` wins TUIC) |
| **100 MB Single-Stream** | 145.86 Mbps | **175.57 Mbps (+20.4%)** | 140.47 Mbps (-3.7%) | **`TUIC v2.1.0-turbo (bbr)`** |
| **4-Stream Aggregate (15s)** | **300.20 Mbps** | 275.90 Mbps (0 errors) | 236.25 Mbps (capped at 250M) | **`TUIC-Go`** (`turbo` close 2nd) |
| **Loaded `204` P50** | 275.0 / 856.7 ms (`1/10`*) | 659.7 ms (`10/10`) | **230.8 ms (`10/10`)** | **Hysteria 2** (250M headroom) |
| **10 MB Upload** | 23.55 Mbps | **28.36 Mbps (+20.4%)** | **32.00 Mbps (+35.9%)** | **Hysteria 2** (`turbo` wins TUIC) |
| **VPS Peak RSS** | 179.49 MiB | **88.57 MiB (-50.7%)** | 165.89 MiB | **`TUIC v2.1.0-turbo (bbr)`** |
| **VPS 5s-Idle RSS** | 159.54 MiB | **48.11 MiB** | 153.52 MiB | **`TUIC v2.1.0-turbo (bbr)`** |
| **`memory.high` Events** | +63.5 avg (+45 / +82) | **0** | **0** | **`v2.1.0-turbo` & Hysteria 2** |
| **VPS CPU Efficiency** | 13.75 ms/MB | **10.91 ms/MB (-20.6%)** | 16.76 ms/MB (+21.9%) | **`TUIC v2.1.0-turbo (bbr)`** |

*\*Note: In this test pass, the `TUIC-Go` anchor returned non-204 status codes on plain HTTP `generate_204` probes (`1/10` in Run 1, `0/10` in Run 4) while HTTPS transfers succeeded 100%; both `TUIC v2.1.0-turbo` and `Hysteria 2` achieved `10/10` HTTP `204`.*

---

## 4. `initial_window` Step Tuning

In `[backend.quiche.congestion_control]`, the only valid key is **`initial_window`** in **bytes** (not a packet-count key; `wind-quic` converts `bytes / max_send_udp_payload_size` clamped to `1..=20000`). With the default `1350 B` payload size, 3-round means per tier show:

| Tier | `initial_window` (Bytes / Pkts) | Cold `204` (ms) | Warm `204` P50 / P95 (ms) | 10 MB Single (Mbps) | 50 MB Single (Mbps) | 4×25 MB Agg (Mbps) | 10 MB Upload (Mbps) | Errors | Peak RSS (MiB) | `fq` Drop / Req Delta | Log Warnings |
| :--- | :--- | ---: | :--- | ---: | ---: | ---: | ---: | ---: | ---: | :--- | ---: |
| **Tier A (Baseline)** | `40500` (`30` pkts) | 765.67 | 235.0 / 642.9 | 32.14 | 140.84 | 225.35 | 27.71 | 0 | 59.42 | `0` / +35,740 | 0 |
| **Tier B (Optimal)** | **`202500` (`150` pkts)** | **676.47 (-11.6%)** | **218.93 (-6.9%) / 379.0** | **43.70 (+36.0%)** | **168.09 (+19.3%)** | **241.61 (+7.2%)** | 29.04 (+4.8%) | **0** | 72.36 | `0` / +35,978 | **0** |
| **Tier C** | `337500` (`250` pkts) | 679.93 | 223.1 / 392.8 | 39.89 (+24.1%) | 127.88 (-9.2%) | 216.55 (-3.9%) | **29.29 (+5.7%)** | 0 | 76.95 | `0` / +37,615 | 0 |

**Takeaway**: **`initial_window = 202500`** (150 packets) is the clear sweet spot (`+36.0%` on 10 MB bursts, `+19.3%` on 50 MB single-stream, zero `fq` drops). Overshooting to `337500` (250 packets) causes first-round queue overshoot that degrades sustained `50 MB` (`-9.2%`) and `4×25 MB` (`-3.9%`) throughput.

---

## 5. Careful Resume Evening-Peak Matrix & Pacing Analysis

Tested during evening peak hours with `initial_window = 202500` and `max_idle_time = "50s"`. For tiers with `careful_resume.enabled = true`, a 2 MB warm-up transfer was followed by full client connection-pool flush before measuring cold-start bursts:

| Tier / Baseline | `204` TLS / Total (ms) | 10 MB Burst Mean (1st Run) | 50 MB Single (Mbps) | 4×25 MB Agg (Mbps) | 10 MB Upload (Mbps) | VPS CPU Delta | Peak RSS (MiB) | `fq` Drop / Req Delta |
| :--- | ---: | :--- | ---: | ---: | ---: | ---: | ---: | :--- |
| **`TUIC-Go (sing-box)` Reference** | 335.2 / 568.5 | 20.79 Mbps (15.51) | 52.99 | 116.22 | **40.17** | — | — | `0` / +10,312 |
| **Tier 1 (`CR=off, pacing=off`)** | 426.8 / 827.0 | 15.05 Mbps (11.71) | 49.78 | 86.85 | 29.50 | +6s | 65.1 | `0` / +11,523 |
| **Tier 2 (`CR 50%, pacing=off`)** | 270.3 / **535.7** | 15.57 Mbps (11.82) | 39.89 | 82.04 | 29.79 | +6s | 66.3 | `0` / +9,442 |
| **Tier 3 (`CR 70%, pacing=off`)** | **219.9** / 574.1 | **47.84 Mbps (56.44)** | **95.13** | **182.83** | 38.21 | **+5s** | 90.5 | `0` / +23,426 |
| **Tier 4 (`CR 70%, pacing=on`)** | 498.4 / 882.3 | 4.81 Mbps (7.66) | 2.38 | 2.23 | 23.25 | +12s | 40.8 | `0` / 0 |

### Key Conclusions

1. **Tier 3 (`jump_ratio = 0.70`, `enable_pacing = false`, `pacing_during_resume = true`, `skip_drain_on_success = true`)** delivered **+217.9%** on `10 MB` cold bursts (first run `56.44 Mbps`), **+91.1%** on `50 MB` single-stream, and **+110.5%** on `4×25 MB` concurrent downloads (peaking at **`200.01 Mbps`**), overtaking `TUIC-Go` across every download metric with lower CPU delta (`+5s`) and zero `fq` drops.
2. **Global `enable_pacing = true` is Harmful Here**: Tier 4 proved that enabling `enable_pacing = true` globally in `quiche` + `tokio-quiche` triggers severe timer-parking starvation (`2.23–4.81 Mbps`). Always keep `enable_pacing = false` and rely on `pacing_during_resume = true` (temporary pacing only during the 2-round Careful Resume burst) + Linux `sch_fq`.
3. **Production Sample Filtering**: Setting `min_sample_bytes = 10485760` (`10 MiB`) and `ttl_secs = 7200` (2 hours) prevents short probes from overwriting cached `btlbw` estimates with noisy low-rate samples.

---

## 6. Complete Configuration Reference & Presets

### Exact Code Defaults (`tuic/0001`, `tuic/0002`, `wind/0002`, `wind/0003`)

| Section | Key | Default | Notes |
| :--- | :--- | :--- | :--- |
| `[backend.quiche]` | `max_outstanding_sent_packets` | `100000` | Prevents `rc=56` stalls on high-BDP bursts |
| `[backend.quiche]` | `max_idle_time` | `"30s"` | Recommend `"50s"` when using Careful Resume |
| `[backend.quiche]` | `max_concurrent_bi_streams` | `512` | Raised from upstream `100` |
| `[backend.quiche]` | `max_concurrent_uni_streams` | `512` | Raised from upstream `100` (Shadowrocket burst headroom) |
| `[backend.quiche]` | `receive_window` | `6291456` (6 MiB) | Fallback if `init_conn_receive_window` is unset |
| `[backend.quiche]` | `init_conn_receive_window` | `None` (6 MiB) | Falls back to `receive_window` |
| `[backend.quiche]` | `max_conn_receive_window` | `None` (12 MiB) | Auto-tuning ceiling |
| `[backend.quiche]` | `init_stream_receive_window` | `None` (2 MiB) | `3:1` fallback (`max(conn_init / 3, 1 MiB)`) |
| `[backend.quiche]` | `max_stream_receive_window` | `None` (4 MiB) | Auto-tuning ceiling |
| `[backend.quiche]` | `max_recv_udp_payload_size` / `max_send_udp_payload_size` | `None` (`1350`) | Safe under PPPoE (`1492`) and IPv6 |
| `[backend.quiche.congestion_control]` | `controller` | `"cubic"` | Supports `bbr`, `bbr_turbo`, `bbr2`, `bbr2_turbo`, `bbr3`, `cubic`, `newreno` |
| `[backend.quiche.congestion_control]` | `initial_window` | `None` (`10` pkts) | **Bytes** (use `202500` for 150 pkts @ 1350 B) |
| `[backend.quiche.turbo]` | `enable_relaxed_loss_threshold` | `true` | Mitigates ECMP packet reordering |
| `[backend.quiche.turbo]` | `initial_packet_threshold` | `None` (`3`) | Can raise to `5` on reorder-heavy paths |
| `[backend.quiche.turbo]` | `max_ack_delay_ms` | `10` | Faster PTO / tail-loss detection vs `25 ms` |
| `[backend.quiche.turbo]` | `disable_active_migration` / `active_connection_id_limit` | `false` / `4` | Allows NAT rebinding & IPv6 prefix rotation |
| `[backend.quiche.turbo]` | `dgram_max_queue_len` | `2048` | Bounded UDP datagram queue (vs `65536`) |
| `[backend.quiche.turbo]` | `early_window_update` | `true` | Sends `MAX_*_DATA` at 1/3 consumed |
| `[backend.quiche.turbo]` | `stream_priority_sjf` / `sjf_boost_bytes` / `sjf_elephant_bytes` | `true` / `65536` / `1048576` | Short-flow preemption (`urgency 16 -> 127 -> 200`) |
| `[backend.quiche.turbo]` | `zero_copy_stream_send` | `true` | Enables `stream_send_zc` |
| `[backend.quiche.turbo]` | `max_cwnd_bytes` / `bandwidth_ceiling_mbps` | `0` / `0` | `0` = unlimited (`16777216` optional 16 MiB cap) |
| `[backend.quiche.turbo]` | `enable_pacing` | `false` | **Keep `false`** when using Linux `sch_fq` |
| `[backend.quiche.turbo]` | `socket_recv_buffer_size` / `socket_send_buffer_size` | `8388608` / `8388608` | Requires `net.core.rmem_max` / `wmem_max >= 8388608` |
| `[backend.quiche.turbo.careful_resume]` | `enabled` | `false` | Master switch |
| `[backend.quiche.turbo.careful_resume]` | `jump_ratio` / `max_jump_bytes` | `0.50` / `4194304` | `0.70` / `4194304` recommended in peak preset |
| `[backend.quiche.turbo.careful_resume]` | `ttl_secs` / `min_sample_bytes` | `1800` / `524288` | `7200` / `10485760` recommended for clean samples |
| `[backend.quiche.turbo.careful_resume]` | `pacing_during_resume` / `skip_drain_on_success` | `true` / `true` | Temporary burst pacing + fast transition to `ProbeBW` |
| `[backend.quiche.turbo.careful_resume]` | `rtt_match_max_ratio` / `retreat_on_loss` / `retreat_rtt_ratio` / `retreat_factor` / `safe_retreat_rounds` | `1.50` / `true` / `1.60` / `0.50` / `2` | Safe Retreat guardrails |

*(All `turbo`, `bbr1`, `bbr2`, and `careful_resume` structs enforce `#[serde(deny_unknown_fields)]` — unknown keys will fail config parsing at startup.)*

### Recommended Presets by Scenario

#### Preset A: General Cross-Ocean VPS (Best All-Around)
Use [`examples/config.turbo.toml`](../examples/config.turbo.toml):
- `controller = "bbr"`, `initial_window = 202500`
- `[backend.quiche.turbo]` defaults (`early_window_update = true`, `stream_priority_sjf = true`, `zero_copy_stream_send = true`, `enable_pacing = false`)
- Receive windows: `init_conn_receive_window = 16777216`, `max_conn_receive_window = 25165824`, `init_stream_receive_window = 8388608`, `max_stream_receive_window = 16777216` when serving iOS Shadowrocket clients (or keep `6M/12M` + `2M/4M` for strict RAM budgets).

#### Preset B: High-Loss Evening Peak + Cold-Burst Acceleration
- Add to Preset A:
  ```toml
  [backend.quiche]
  max_idle_time = "50s"

  [backend.quiche.turbo.careful_resume]
  enabled = true
  jump_ratio = 0.70
  max_jump_bytes = 4194304
  ttl_secs = 7200
  min_sample_bytes = 10485760
  pacing_during_resume = true
  skip_drain_on_success = true
  ```
- If evening packet loss causes jitter under `bbr`, switch `controller = "bbr2_turbo"` (uses the built-in `TURBO_PARAMS` defaults: `loss_threshold = 0.08`, `beta = 0.15`, `800 ms` probe base, 4-slot filter).

#### Preset C: Constrained RAM VPS (512 MiB – 1 GiB RAM)
- Leave receive windows at the `3:1` defaults (`6 MiB / 12 MiB` conn, `2 MiB / 4 MiB` stream) or omit them in [`examples/config.minimal.toml`](../examples/config.minimal.toml).
- Set `max_cwnd_bytes = 16777216` (16 MiB cap).
- In [`examples/systemd/tuic-server.service`](../examples/systemd/tuic-server.service), keep:
  ```ini
  Environment="MALLOC_CONF=narenas:2,dirty_decay_ms:2000,muzzy_decay_ms:2000,background_thread:true"
  MemoryHigh=160M
  MemoryMax=224M
  ```
- Apply [`examples/systemd/sysctl-quic.conf`](../examples/systemd/sysctl-quic.conf) (`net.core.default_qdisc = fq`, `rmem_max = 8388608`, `wmem_max = 8388608`; raise up to `33554432` on higher-RAM hosts).
