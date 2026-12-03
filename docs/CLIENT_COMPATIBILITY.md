# Client Compatibility Guide (`TUIC v2.1.0-turbo`)

[← English Home](../README.en.md) · [简体中文主页](../README.md) · [中文客户端兼容性](CLIENT_COMPATIBILITY.zh-CN.md) · [Architecture](ARCHITECTURE.md) · [Tuning & Benchmarks](TUNING_AND_BENCHMARKS.md)

---

## 1. iOS Shadowrocket

High-concurrency upload speedtests from iOS Shadowrocket over cross-ocean links can trigger two distinct failure modes on stock TUIC servers. `TUIC v2.1.0-turbo` mitigates both at the transport/protocol layers, paired with simple client-side configuration.

### 1.1 `open uni stream` Flood & `[0x05, 0xC1]` (`unknown command 193`)

#### Root Cause
- In `udp_relay_mode = native`, TUIC v5 carries UDP packets inside QUIC `DATAGRAM` frames (RFC 9221), adding a header (`2 B` header + `8 B` metadata + variable address). When large UDP probe packets (e.g., Speedtest `UDP 8080` probes) exceed the path `max_datagram_payload_size` or receive no replies (`receive => 0`), Shadowrocket falls back to opening a new unidirectional QUIC stream (`open uni stream`) for every packet — generating **139–346 uni streams every 5 seconds**.
- Under concurrent TCP upload saturation, Shadowrocket can emit a malformed uni-stream prefix `[0x05, 0xC1]` (`0x05` = TUIC v5, `0xC1` = `193`, outside valid `CommandTag 0..=4`).
- Upstream `wind-tuic` (`route_non_tuic`) and `sing-box` treat `[0x05, 0xC1]` as a connection-level violation and immediately send `CONNECTION_CLOSE`, **tearing down all 50+ healthy TCP streams on the session**.

#### Dual-End Fix
1. **Server-Side (Built into `v2.1.0-turbo`)**:
   - [`patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch`](../patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch) isolates malformed streams on already-authenticated connections using single-stream `STOP_SENDING` (`TUIC_ERR_MALFORMED_STREAM = 0x100`), logs a rate-limited warning (`ignoring malformed stream on authenticated TUIC connection`, max 1 `warn!` per 5 seconds), and **never closes the QUIC connection** unless an abuse threshold (`2000` malformed streams) is exceeded.
   - `QuicheRecv::Drop` sends `STOP_SENDING` and cleans up `BridgeDriver::streams`, while `max_concurrent_uni_streams` defaults to **`512`** ([`patches/tuic/0001-release-opt3-and-turbo-config.patch`](../patches/tuic/0001-release-opt3-and-turbo-config.patch)).
2. **Client-Side (Recommended Rule)**:
   - Add a `REJECT` rule at the top of your Shadowrocket configuration (see [`examples/clients/shadowrocket.conf`](../examples/clients/shadowrocket.conf)) to drop unresponsive `UDP 8080` speedtest probes locally before they open any QUIC uni streams:
     ```ini
     AND,((PROTOCOL,UDP),(DEST-PORT,8080)),REJECT
     ```
   - If you use legitimate external UDP 8080 services, scope the rule with `DOMAIN-KEYWORD,speedtest` / `DOMAIN-KEYWORD,ookla`.

---

### 1.2 Upload `ERR_STREAM_DATA_BLOCKED` & iOS Memory Pressure

#### Root Cause
- On asymmetric residential uplinks (e.g., ~50 Mbps up at ~180–200 ms RTT, true BDP `~1.1–1.25 MiB`), Shadowrocket's `ngtcp2` BBR sender can ingest local TUN TCP traffic at ~100 Mbps faster than the uplink drains, spiking iOS Network Extension (NE) memory above `100–110 MB` (`critical` memory pressure).
- When local UDP buffers hit `No buffer space available` (`ENOBUFS`) or a stream exhausts `max_stream_data`, `ngtcp2` returns `NGTCP2_ERR_STREAM_DATA_BLOCKED`. Unlike compliant QUIC clients that pause and wait for `MAX_STREAM_DATA`, Shadowrocket treats `ERR_STREAM_DATA_BLOCKED` as a fatal write error and closes the entire TUIC mux session.
- **Why shrinking server receive windows makes it worse**: Artificially shrinking server receive windows (e.g., `256 KiB–512 KiB`) or slowing server reads pushes Shadowrocket into `ERR_STREAM_DATA_BLOCKED` *earlier*.

#### Dual-End Mitigation
1. **Server-Side Receive Windows + Early Window Update**:
   - `TUIC v2.1.0-turbo` defaults to a **`3:1` asymmetric ratio** (`6 MiB / 12 MiB` connection, `2 MiB / 4 MiB` stream) so a single upload stream cannot starve connection-wide `MAX_DATA`, and enables **`early_window_update = true`** (emitting `MAX_DATA` / `MAX_STREAM_DATA` once 1/3 of the window is consumed instead of 1/2).
   - If your iOS Shadowrocket users run heavy multi-stream upload speedtests and hit `ERR_STREAM_DATA_BLOCKED` under `2M/4M` stream windows, widen `[backend.quiche]` in `config.toml` to **`16 MiB / 24 MiB` connection + `8 MiB / 16 MiB` stream**:
     ```toml
     [backend.quiche]
     max_concurrent_bi_streams = 512
     max_concurrent_uni_streams = 512
     receive_window = 16777216
     init_conn_receive_window = 16777216
     max_conn_receive_window = 25165824
     init_stream_receive_window = 8388608
     max_stream_receive_window = 16777216

     [backend.quiche.turbo]
     early_window_update = true
     ```
     *(Verified in production to eliminate `ERR_STREAM_DATA_BLOCKED` disconnects during 16-stream iOS uploads while keeping server RSS stable.)*

2. **Client-Side iOS Settings & URI**:
   - **Enable Memory Pressure Monitor**: Turn on Shadowrocket **Settings → Memory Pressure Monitor** (`内存压力监测`) so iOS NE stays within the system memory ceiling.
   - **Reduce Resident Footprint**: Trim oversized remote rule sets and disable unnecessary HTTPS MITM decryption.
   - **Example Shadowrocket TUIC URI**:
     ```text
     tuic://00000000-0000-4000-8000-000000000000:CHANGE_ME_PASSWORD@your-server.example.com:443?congestion_control=bbr&alpn=h3&sni=your-server.example.com&udp_relay_mode=native&allowInsecure=0#TUIC-Turbo
     ```
   - **Narrow-Uplink Tip**: Keep `udp_relay_mode=native` and `alpn=h3`. On very narrow uplinks (`<= 50 Mbps`), if `ngtcp2` BBR still over-buffers NE memory during bulk uploads, test `congestion_control=cubic` on the **client** URI — `cubic` ramps upload rate more conservatively while the server still uses `bbr` / `bbr2_turbo` for downloads.

---

## 2. Mihomo (Clash Meta) & `sing-box`

Both Mihomo and `sing-box` handle `ERR_STREAM_DATA_BLOCKED` gracefully via standard QUIC flow-control backpressure and work seamlessly with `TUIC v2.1.0-turbo`'s default `3:1` windows (`6M/12M` + `2M/4M`) or widened (`16M/24M` + `8M/16M`) windows.

### Recommended Settings

- **`udp-relay-mode` / `udp_relay_mode`**: `native` (uses QUIC `DATAGRAM` with `dgram_max_queue_len = 2048`).
- **`alpn`**: `["h3"]`.
- **`congestion-controller` / `congestion_control`**: `bbr` (recommended default).
- **`reduce-rtt` / `zero_rtt_handshake`**: Match your server `zero_rtt` setting (`false` by default for strict replay safety and clean Careful Resume warm-starts).
- **ECH (Encrypted ClientHello)**: Supported natively by `tuic-server` when `[tls]` ECH is configured; pass the matching ECH config in your Mihomo profile.

See [`examples/clients/mihomo.yaml`](../examples/clients/mihomo.yaml) for a complete ready-to-use client configuration snippet (using `your-server.example.com`, `00000000-0000-4000-8000-000000000000`, and `CHANGE_ME_PASSWORD` placeholders).
