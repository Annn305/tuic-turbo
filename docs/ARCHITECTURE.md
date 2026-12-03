# Architecture & Patch Deep-Dive (`TUIC v2.1.0-turbo`)

[← English Home](../README.en.md) · [简体中文主页](../README.md) · [中文架构文档](ARCHITECTURE.zh-CN.md) · [Tuning & Benchmarks](TUNING_AND_BENCHMARKS.md) · [Client Compatibility](CLIENT_COMPATIBILITY.md)

This document details the engineering architecture across the **9 modular patches** in `TUIC v2.1.0-turbo` spanning `quiche`, `wind`, and `tuic`.

---

## 1. Pinned Upstream Baseline & Build Profile

| Repository | Pinned Commit | Role |
| :--- | :--- | :--- |
| `Itsusinn/tuic` | `d1f0ca833dd77f2036063d6761870773a79f3b4c` (`v2.1.0`) | `tuic-server` daemon, TOML config, ECH & masquerade |
| `rust-proxy/wind` | `5ca876ae0e96ba2efc3cc2fe7b0d7d7daafb0966` | `wind-tuic` protocol framing, `wind-quic` bridge driver, `wind-core` traits |
| `rust-proxy/quiche` | `4a75e1e0781812cec88aa4d0dd300d2b13546448` | `quiche` recovery/CC/flow-control engine and `tokio-quiche` I/O worker |

In [`patches/tuic/0001-release-opt3-and-turbo-config.patch`](../patches/tuic/0001-release-opt3-and-turbo-config.patch):
- `[profile.release]` in `Cargo.toml` sets **`opt-level = 3`**, **`lto = "thin"`**, `strip = true`, and `codegen-units = 1` (replacing upstream `opt-level = "z"`) for higher hot-path throughput and faster LTO builds.
- Release builds enable `--features jemallocator` paired with `MALLOC_CONF` (`dirty_decay_ms:2000,muzzy_decay_ms:2000`) so temporary burst buffers return physical pages to the OS within 2 seconds rather than lingering in `glibc` malloc arenas.

---

## 2. Congestion Control Dual Engine

### 2.1 BBRv1 Restoration & `bbr_turbo` ([`patches/quiche/0001-bbrv1-and-bbr-turbo.patch`](../patches/quiche/0001-bbrv1-and-bbr-turbo.patch))

Upstream `quiche` in `tuic v2.1.0` removed BBRv1 and aliased `"bbr"` to `Bbr2Gcongestion`. Patch `quiche/0001` restores `quiche/src/recovery/congestion/bbr/` (`mod.rs`, `init.rs`, `pacing.rs`, `per_ack.rs`, `per_transmit.rs`) adapted to `quiche`'s 64-bit `Rate::delivered() -> u64` (`delivery_rate.rs`) and exposes two algorithms:

1. **Bug-Fixed `bbr` (`CongestionControlAlgorithm::BBR`)**:
   - **`bbr_exit_recovery()` Dead-Code Fix** (`bbr/mod.rs:on_packets_acked`): Captures `last_acked_time_sent = packets.last().map(|p| p.time_sent)` *before* `packets.drain(..)` so `bbr_exit_recovery()` actually executes and restores `prior_cwnd` when recovery ends.
   - **`bbr_init()` Sentinel & Pacing Fix** (`bbr/init.rs:bbr_init`): Sets `bbr.rtprop = Duration::MAX` until the first real RTT sample arrives (avoiding `333 ms` initial-RTT BDP inflation), and enters `Startup` *before* calling `bbr_init_pacing_rate()` so `pacing_gain` is non-zero (`2.89`).
2. **Cross-Ocean `bbr_turbo` (`CongestionControlAlgorithm::BbrTurbo`)**:
   - **ACK Aggregation Compensation (`ExtraAcked`)** (`bbr/per_ack.rs:bbr_update_ack_aggregation`, `bbr_extra_acked`): Uses a zero-allocation 2-slot 5-RTT windowed tracker (`EXTRA_ACKED_WIN_RTTS = 5`) to absorb `20–50 ms` cross-ocean / Wi-Fi ACK clustering. Only active after `filled_pipe == true` and capped at `extra_acked_max_bdp_ratio * BDP` (default `0.5`) to prevent memory spikes.
   - **Smooth `ProbeRTT`** (`bbr_probe_rtt_cwnd`, `bbr_handle_restart_from_idle`): Instead of collapsing `cwnd` to `4 * MSS` every 10 s (causing `400–600 ms` stalls), `bbr_turbo` drops to `max(probe_rtt_bdp_fraction * BDP, 4 * MSS)` (default `0.5 * BDP`), relaxes `probe_rtt_interval_ms` to `15000`, holds for `min(200ms, rtprop)`, and refreshes `rtprop_stamp` when restarting from idle (`bytes_in_flight == 0`).
   - **Micro-Loss Fast Path** (`bbr/mod.rs:congestion_event`): Random cross-ocean losses below `micro_loss_threshold` (`0.03`) and `<= 4 * max_datagram_size` skip `packet_conservation` lockup, holding `cwnd >= 0.9 * target_cwnd`. Larger losses enter recovery with a `0.75 * BDP` floor.
   - **Decoupled Startup & 6-Phase `ProbeBW`**: Startup uses `pacing_gain = 2.885` and `startup_cwnd_gain = 2.25` (reducing end-of-Startup queue overshoot). `ProbeBW` uses a 6-phase cycle `[1.25, 0.85, 1.0, 1.0, 1.0, 1.0]` (`probe_bw_drain_gain = 0.85`) and tolerates micro-loss `< micro_loss_threshold` during the `1.25x` probe phase.
   - **Soft Guardrails**: Optional `max_cwnd_bytes` and `bandwidth_ceiling_mbps` (`Bbr1TurboParams`) clamp `target_cwnd` and sampled `btlbw` without timer stalls.

### 2.2 Healing BBRv2: `bbr2_turbo` ([`patches/quiche/0002-bbr2-turbo.patch`](../patches/quiche/0002-bbr2-turbo.patch))

On cross-ocean links with `0.5%–3%` random loss, stock `bbr2_gcongestion` suffers a **7-link ratchet collapse**:

```mermaid
flowchart TD
    L["0.5%-3% Cross-Ocean Random Loss"] --> L1["1. ProbeUp hits loss_threshold=0.015<br/>probe_bw_full_loss_count=2"]
    L1 --> L2["2. inflight_hi pushed down + 15% headroom cut"]
    L --> L3["3. Cruise/Down: 1 lost packet cuts bw_lo/inflight_lo by 30%<br/>(adapt_lower_bounds ignores loss_threshold)"]
    L2 --> L4["4. Locked low for 2000ms (10 RTT) + Reno coexistence"]
    L3 --> L4
    L4 --> L5["5. ProbeUp starts at 1 MSS/RTT, kicked by<br/>is_risky & max_probe_up_queue_rounds=2"]
    L5 --> L6["6. 2-slot MaxBandwidthFilter erases 300 Mbps peak in ~5s"]
    L6 --> L7["7. Permanent 10-55 Mbps lockup"]
```

`bbr2_turbo` (`TURBO_PARAMS` in `quiche/src/recovery/gcongestion/bbr2.rs`) breaks every link:

| Parameter / Mechanism | Stock `bbr2_gcongestion` | `bbr2_turbo` (`TURBO_PARAMS`) | Effect |
| :--- | :--- | :--- | :--- |
| `loss_threshold` | `0.015` (1.5%) | **`0.08`** (8%) | Ignores 0.5%–3% random micro-loss |
| `startup_full_loss_count` / `probe_bw_full_loss_count` | `8` / `2` | **`16`** / **`4`** | Prevents premature `Startup`/`ProbeUp` exits |
| `beta` & `micro_loss_lower_bound_exempt` | `0.30` / `false` | **`0.15`** / **`true`** | Exempts losses `<= 0.5 * loss_threshold` (4%) in `adapt_lower_bounds()` |
| `probe_bw_probe_base_duration` / `enable_reno_coexistence` | `2000 ms` / `true` | **`800 ms`** / **`false`** | Rapidly clears `bw_lo` / `inflight_lo` without TCP-Reno backoff |
| `inflight_hi_headroom` / `inflight_hi_floor_bdp_ratio` | `0.15` / `0.0` | **`0.05`** / **`1.0`** | Prevents `inflight_hi` from collapsing below `max(1.0 * bdp0, 2 * initial_cwnd)` |
| `probe_up_initial_step_shift` / `max_probe_up_queue_rounds` | `0` (`1 MSS`) / `2` | **`3`** (`8 MSS`) / **`0`** | Fast `ProbeUp` recovery; `weaken_is_risky = true` requires 2 consecutive high-loss cycles |
| `max_bandwidth_filter_cycles` | `2` slots | **`4`** slots | Preserves peak `btlbw` across transient jitter |
| `is_in_recovery()` & `DEFAULT_MSS` | `last_quiescence_start.is_none()` / `1300` | **`self.in_recovery`** / **dynamic `self.mss`** | Fixes `Pacer` burst reset & aligns math to `1350 B` |

---

## 3. Memory, `rc=56` Elimination & Flow Control ([`patches/quiche/0003-transport-memory-flowcontrol.patch`](../patches/quiche/0003-transport-memory-flowcontrol.patch))

1. **`LegacyRecovery::recent_lost` Ring Buffer** (`quiche/src/recovery/congestion/recovery.rs`):
   - Upstream `drain_acked_and_lost_packets()` stopped popping `sent_packets` at the first `time_lost` packet within 1 RTT (`loss_thresh`), trapping 20,000+ already-acked `Sent` structs behind it (causing RSS bloat and `max_outstanding_sent_packets` exhaustion / `rc=56` stalls).
   - `tuic-turbo` pops contiguous acked/lost packets immediately and moves unacked `time_lost` metadata `(pkt_num, time_lost, in_flight)` (24 B/entry) into `recent_lost: VecDeque`. Spurious-loss detection checks `recent_lost` via binary search, preserving full RFC 9002 reordering detection with zero head-of-line blocking.
   - Adds **lazy shrinking**: when `capacity > 4096 && len * 4 < capacity`, `sent_packets.shrink_to(cap / 2)` (and `recent_lost` above `1024`) reclaims peak burst allocations.
2. **Early Window Update** (`quiche/src/flowcontrol.rs`):
   - When `early_window_update = true` (default in `[backend.quiche.turbo]`), `FlowControl::should_update_max_data()` triggers `MAX_DATA` / `MAX_STREAM_DATA` when remaining window `< window * 2 / 3` (1/3 consumed) rather than `< window / 2` (1/2 consumed), giving clients earlier flow-control credit on ~200 ms RTT paths.
3. **Cross-Ocean Loss Threshold** (`RecoveryConfig`, `LossThreshold`):
   - Plumbs `enable_relaxed_loss_threshold` (`true` default -> raises `LegacyRecovery::pkt_thresh` to at least `8` on spurious loss) and optional `initial_packet_threshold` (`Option<u64>`, RFC 9002 default `3`).

---

## 4. Zero-Copy Driver, SJF Scheduling & Asymmetric Windows ([`patches/wind/0002-quiche-turbo-cc-zc-sjf-windows.patch`](../patches/wind/0002-quiche-turbo-cc-zc-sjf-windows.patch))

1. **Zero-Copy `stream_send_zc`** (`wind-quic/src/quiche/driver.rs:BridgeDriver::drain_out_queue_zc`):
   - Instead of `qconn.stream_send()` slicing every write into `4096 B` heap copies, `BridgeDriver` clones the `bytes::Bytes` handle (`O(1)` atomic refcount bump) and transfers ownership directly to `qconn.stream_send_zc()`. Partial writes and `Error::Done` preserve `front` intact in `out_queue` with zero byte loss and break immediately to prevent spin loops.
2. **Adaptive SJF Stream Scheduling** (`sjf_priority`, `BridgeDriver::ordered_stream_ids`):
   - Tracks `total_sent` per `StreamIo` and assigns tiers via `qconn.stream_priority(sid, urgency, incremental)`:
     - **Tier 0** (`total_sent < sjf_boost_bytes`, default `64 KiB`): `urgency = 16`, `incremental = false` (preempts bulk traffic for TLS, DNS, `204` probes, interactive requests).
     - **Tier 1** (`< sjf_elephant_bytes`, default `1 MiB`): `urgency = 127`, `incremental = true`.
     - **Tier 2** (`>= 1 MiB`): `urgency = 200`, `incremental = true`.
   - `ordered_stream_ids()` also sorts driver write loops by `priority_tier` so short flows never wait behind elephant streams in `BridgeDriver`.
3. **3:1 Asymmetric Receive Windows & Socket Buffers** (`wind-quic/src/quiche/mod.rs`, `wind-tuic/src/quiche/inbound.rs`):
   - Separates connection and stream receive windows so a single upload stream cannot exhaust connection-wide `MAX_DATA`: defaults to `6 MiB / 12 MiB` (connection) and `2 MiB / 4 MiB` (stream), or derives a `3:1` ratio from legacy `receive_window` (with `1 MiB` floor).
   - Configures explicit UDP `SO_RCVBUF` / `SO_SNDBUF` (`8 MiB` default), `dgram_max_queue_len = 2048`, `max_ack_delay_ms = 10`, and `disable_active_migration = false` with `active_connection_id_limit = 4`.
4. **Why `enable_pacing = false` by Default**:
   - In `tokio-quiche`'s `worker.rs`, `LegacyRecovery` pacing truncates release times `> 1 ms` in the future by parking the write loop for `0.8 ms` timers, colliding with Linux `UDP_SEGMENT` software GSO on `1 vCPU` `virtio_net` hosts and collapsing throughput (`2–4 Mbps` in our matrix). Leaving `enable_pacing = false` lets the Linux kernel `sch_fq` qdisc handle packet pacing with zero user-space timer wakeups.

---

## 5. QUIC Careful Resume ([`patches/quiche/0004-careful-resume.patch`](../patches/quiche/0004-careful-resume.patch), [`patches/wind/0003-careful-resume-cache-and-driver.patch`](../patches/wind/0003-careful-resume-cache-and-driver.patch), [`patches/tuic/0002-careful-resume-config.patch`](../patches/tuic/0002-careful-resume-config.patch))

```mermaid
sequenceDiagram
    participant C as Client
    participant T as wind-tuic (CarefulResumeCache)
    participant D as BridgeDriver (wind-quic)
    participant Q as quiche (BBR / BBR-Turbo)

    Note over T: Keyed strictly by (User UUID, ClientSubnet)<br/>IPv4 /32 & IPv6 /64, max 1024 entries
    C->>T: Authenticate (UUID + IP)
    T->>T: cache.get(ResumeKey, ttl_secs)
    alt Cache Hit
        T->>D: apply_careful_resume(btlbw, min_rtt, cfg)
        D->>Q: bbr_apply_careful_resume()
        Note over Q: Check RTT <= saved_min_rtt * rtt_match_max_ratio<br/>Jump cwnd = min(btlbw * jump_ratio * rtt, max_jump_bytes)<br/>Temporarily enable pacing_during_resume
        alt Loss or RTT > baseline * retreat_rtt_ratio within safe_retreat_rounds
            Q->>Q: bbr_careful_resume_retreat() -> scale cwnd/btlbw * retreat_factor, enter ProbeBW, restore pacing
        else Observation window clean
            Q->>Q: skip_drain_on_success -> enter ProbeBW, restore pacing
        end
    end
    Note over C,T: On Disconnect (if sent_bytes >= min_sample_bytes)
    T->>D: byte_stats() + bbr_resume_snapshot()
    T->>T: cache.record(ResumeKey, btlbw, min_rtt)
```

Key design invariants verified in unit tests:
- **Strict Tenant Isolation**: `ResumeKey` hashes `(Uuid, ClientSubnet)` (`V4(Ipv4Addr)` for IPv4 and IPv4-mapped IPv6; `V6Prefix(u64)` `/64` for IPv6). Cross-user sharing is structurally impossible (`share_across_users` is explicitly rejected by `#[serde(deny_unknown_fields)]`).
- **Temporary Pacing Override**: `LegacyRecovery::sync_careful_resume_pacing()` turns pacing on only during the `safe_retreat_rounds` burst window (`pacing_during_resume = true`) and restores `original_pacing_enabled` (`false`) immediately upon safe landing or Safe Retreat.
- **Short-Flow Filtering**: Connections transferring less than `min_sample_bytes` (`512 KiB` default; `10 MiB` recommended in high-traffic presets) do not overwrite cached `btlbw` samples.

---

## 6. Authenticated Malformed Stream Isolation ([`patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch`](../patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch))

1. **Stream Dispatch Isolation** (`wind-tuic/src/server/mod.rs:dispatch_uni_stream`, `dispatch_bi_stream`):
   - Upstream `wind-tuic` routed any stream without a valid `CommandTag (0..=4)` prefix to `route_non_tuic()`, which called `ctx.conn.close(0, b"")` whenever masquerade was disabled — killing all active streams when an authenticated client (such as Shadowrocket) emitted `[0x05, 0xC1]`.
   - With `wind/0001`, if `conn.is_authenticated()` is `true`, malformed streams are isolated by calling `recv.stop(TUIC_ERR_MALFORMED_STREAM)` (`0x100`, plus `send.reset(0x100)` on bi-streams) and logged via `record_malformed_stream()` (rate-limited to 1 `warn!` per `5_000 ms`, `debug!` thereafter).
   - **Abuse Circuit Breaker**: An authenticated connection is only closed if `malformed_stream_count > MAX_MALFORMED_STREAMS_PER_CONN` (`2_000`), while **unauthenticated** connections retain the original `route_non_tuic()` / close behavior so active-probe resistance is unchanged.
2. **Quota & Map Cleanup** (`wind-quic/src/quiche/stream.rs`, `driver.rs`, `tuic/0001`):
   - `QuicheRecv` tracks `finished_or_stopped` and sends `DriverCommand::StreamShutdown { write: false, code: 0 }` in `Drop` if dropped early.
   - `BridgeDriver::apply_stream_shutdown_state()` clears `st.recv` and calls `maybe_cleanup(sid)` on `Shutdown::Read`, and `flush_inbound()` does the same on `TrySendError::Closed`.
   - `QuicheConfig` raises default `max_concurrent_bi_streams` and `max_concurrent_uni_streams` from `100` to **`512`**.
