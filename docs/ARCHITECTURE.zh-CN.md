# 架构设计与补丁源码剖析（`TUIC v2.1.0-turbo`）

[← 返回简体中文主页](../README.md) · [English](../README.en.md) · [English Architecture](ARCHITECTURE.md) · [调优与压测](TUNING_AND_BENCHMARKS.zh-CN.md) · [客户端兼容性](CLIENT_COMPATIBILITY.zh-CN.md)

本文档从源码层面逐一拆解 `TUIC v2.1.0-turbo` 横跨 `quiche`、`wind` 与 `tuic` 三个上游仓库的 **9 份模块化补丁**的工程设计与实现细节。

---

## 1. 锁定上游基线与编译配置

| 仓库 | 锁定上游提交（Commit） | 在整体架构中的职责 |
| :--- | :--- | :--- |
| `Itsusinn/tuic` | `d1f0ca833dd77f2036063d6761870773a79f3b4c`（`v2.1.0`） | `tuic-server` 守护进程、TOML 配置解析、ECH 与 HTTP/3 伪装 |
| `rust-proxy/wind` | `5ca876ae0e96ba2efc3cc2fe7b0d7d7daafb0966` | `wind-tuic` 协议帧编解码、`wind-quic` 桥接驱动、`wind-core` 抽象特征 |
| `rust-proxy/quiche` | `4a75e1e0781812cec88aa4d0dd300d2b13546448` | `quiche` 丢包恢复/拥塞控制/流控引擎与 `tokio-quiche` 异步 I/O 工作线程 |

在 [`patches/tuic/0001-release-opt3-and-turbo-config.patch`](../patches/tuic/0001-release-opt3-and-turbo-config.patch) 中：
- 将 `Cargo.toml` 内的 `[profile.release]` 从上游的 `opt-level = "z"` 调整为 **`opt-level = 3`**、**`lto = "thin"`**、`strip = true` 与 `codegen-units = 1`，显著提升加密与数据转发热路径吞吐，同时保持较快的 LTO 链接速度。
- 正式发布构建默认开启 `--features jemallocator`，并配合 `MALLOC_CONF`（`dirty_decay_ms:2000,muzzy_decay_ms:2000`），让突发流量申请的临时内存页在停流 **2 秒内归还给操作系统**，避免滞留在 `glibc` 内存池中导致小机 RSS 虚高。

---

## 2. 拥塞控制双引擎

### 2.1 恢复修复版 BBRv1 与新增 `bbr_turbo`（[`patches/quiche/0001-bbrv1-and-bbr-turbo.patch`](../patches/quiche/0001-bbrv1-and-bbr-turbo.patch)）

上游 `tuic v2.1.0` 所依赖的 `quiche` 移除了 BBRv1 实现，并将 `"bbr"` 别名直接路由到 `Bbr2Gcongestion`。补丁 `quiche/0001` 恢复了 `quiche/src/recovery/congestion/bbr/`（包含 `mod.rs`、`init.rs`、`pacing.rs`、`per_ack.rs`、`per_transmit.rs`），将其适配至 `quiche` 新版 64 位 `Rate::delivered() -> u64`（`delivery_rate.rs`），并同时提供两套算法：

1. **修复原生 Bug 的 `bbr`（`CongestionControlAlgorithm::BBR`）**：
   - **修复 `bbr_exit_recovery()` 死代码**（`bbr/mod.rs:on_packets_acked`）：在调用 `packets.drain(..)` 清空队列*之前*先捕获 `last_acked_time_sent = packets.last().map(|p| p.time_sent)`，确保恢复期结束时 `bbr_exit_recovery()` 能真正被触发并还原 `prior_cwnd`。
   - **修复 `bbr_init()` 哨兵值与零 pacing 缺陷**（`bbr/init.rs:bbr_init`）：在首个真实 RTT 样本到达前将 `bbr.rtprop` 初始化为 `Duration::MAX`（避免用默认 `333 ms` 初始 RTT 虚高计算 BDP），并调整为*先*进入 `Startup` 状态*再*调用 `bbr_init_pacing_rate()`，确保初始 `pacing_gain` 非零（`2.89`）。
2. **跨洋弱网专调 `bbr_turbo`（`CongestionControlAlgorithm::BbrTurbo`）**：
   - **ACK 聚合补偿（`ExtraAcked`）**（`bbr/per_ack.rs:bbr_update_ack_aggregation`、`bbr_extra_acked`）：采用零堆分配的 2 槽位 5-RTT 滑动窗口跟踪器（`EXTRA_ACKED_WIN_RTTS = 5`），吸收跨洋路由或 Wi-Fi 环境下常见的 `20–50 ms` ACK 成簇聚合。仅在 `filled_pipe == true` 后激活，且上限严格封顶为 `extra_acked_max_bdp_ratio * BDP`（默认 `0.5`）以防内存与队列膨胀。
   - **平滑 `ProbeRTT`**（`bbr_probe_rtt_cwnd`、`bbr_handle_restart_from_idle`）：避免原版每 10 秒将 `cwnd` 暴力压低到 `4 * MSS` 引发 `400–600 ms` 卡顿，`bbr_turbo` 仅平滑回落至 `max(probe_rtt_bdp_fraction * BDP, 4 * MSS)`（默认 `0.5 * BDP`），将 `probe_rtt_interval_ms` 放宽至 `15000`，仅维持 `min(200ms, rtprop)`，并在从空闲恢复发送时（`bytes_in_flight == 0`）刷新 `rtprop_stamp`。
   - **微丢包快速通道**（`bbr/mod.rs:congestion_event`）：对于低于 `micro_loss_threshold`（`0.03`）且丢包量 `<= 4 * max_datagram_size` 的跨洋随机微丢包，直接跳过 `packet_conservation` 锁死阶段，维持 `cwnd >= 0.9 * target_cwnd`；仅当丢包规模更大时才进入常规恢复，并保留 `0.75 * BDP` 下限保护。
   - **解耦式 Startup 与 6 相位 `ProbeBW`**：Startup 阶段采用 `pacing_gain = 2.885` 与 `startup_cwnd_gain = 2.25`（降低 Startup 末期队列过冲）；`ProbeBW` 采用 6 相位周期 `[1.25, 0.85, 1.0, 1.0, 1.0, 1.0]`（`probe_bw_drain_gain = 0.85`），并在 `1.25x` 探测相位容忍 `< micro_loss_threshold` 的随机微丢包。
   - **软性护栏限幅**：支持通过 `Bbr1TurboParams` 配置可选的 `max_cwnd_bytes` 与 `bandwidth_ceiling_mbps`，直接对 `target_cwnd` 与采样 `btlbw` 进行柔和限幅，不触发定时器卡顿。

### 2.2 根治 BBRv2 塌缩：`bbr2_turbo`（[`patches/quiche/0002-bbr2-turbo.patch`](../patches/quiche/0002-bbr2-turbo.patch)）

在具有 `0.5%–3%` 随机微丢包的跨洋链路上，原版 `bbr2_gcongestion` 会触发**七环棘轮塌缩（7-link ratchet collapse）**——就像单向棘轮一样，速率一旦被压低就再也升不回去：

```mermaid
flowchart TD
    L["0.5%–3% 跨洋随机微丢包"] --> L1["1. ProbeUp 触及 loss_threshold=0.015<br/>probe_bw_full_loss_count=2"]
    L1 --> L2["2. inflight_hi 被压低并再削减 15% 余量"]
    L --> L3["3. Cruise/Down：丢 1 个包即砍 30% bw_lo/inflight_lo<br/>(adapt_lower_bounds 忽略 loss_threshold)"]
    L2 --> L4["4. 锁死低速 2000ms (10 RTT) + Reno 共存退让"]
    L3 --> L4
    L4 --> L5["5. ProbeUp 仅从 1 MSS/RTT 起步，被<br/>is_risky 与 max_probe_up_queue_rounds=2 踢出"]
    L5 --> L6["6. 2 槽位 MaxBandwidthFilter 在约 5 秒内抹除 300 Mbps 峰值"]
    L6 --> L7["7. 永久锁死在 10–55 Mbps 低速区"]
```

`bbr2_turbo`（位于 `quiche/src/recovery/gcongestion/bbr2.rs` 的 `TURBO_PARAMS`）逐环打破了这 7 道死锁：

| 参数 / 机制 | 原版 `bbr2_gcongestion` | `bbr2_turbo`（`TURBO_PARAMS`） | 工程效果 |
| :--- | :--- | :--- | :--- |
| `loss_threshold` | `0.015`（1.5%） | **`0.08`**（8%） | 过滤 0.5%–3% 随机微丢包误判 |
| `startup_full_loss_count` / `probe_bw_full_loss_count` | `8` / `2` | **`16`** / **`4`** | 防止过早退出 `Startup` 或 `ProbeUp` |
| `beta` 与 `micro_loss_lower_bound_exempt` | `0.30` / `false` | **`0.15`** / **`true`** | 在 `adapt_lower_bounds()` 中豁免 `<= 0.5 * loss_threshold`（4%）的微丢包 |
| `probe_bw_probe_base_duration` / `enable_reno_coexistence` | `2000 ms` / `true` | **`800 ms`** / **`false`** | 快速清理过期的 `bw_lo` / `inflight_lo`，取消 TCP-Reno 退让 |
| `inflight_hi_headroom` / `inflight_hi_floor_bdp_ratio` | `0.15` / `0.0` | **`0.05`** / **`1.0`** | 防止 `inflight_hi` 跌破 `max(1.0 * bdp0, 2 * initial_cwnd)` |
| `probe_up_initial_step_shift` / `max_probe_up_queue_rounds` | `0`（`1 MSS`）/ `2` | **`3`**（`8 MSS`）/ **`0`** | `ProbeUp` 快速起量；`weaken_is_risky = true` 要求连续 2 个高丢包周期才退出 |
| `max_bandwidth_filter_cycles` | `2` 槽位 | **`4`** 槽位 | 在瞬时抖动下保留峰值 `btlbw` 记忆 |
| `is_in_recovery()` 与 `DEFAULT_MSS` | `last_quiescence_start.is_none()` / `1300` | **`self.in_recovery`** / **动态 `self.mss`** | 修复 `Pacer` 突发重置逻辑并将数学计算对齐至 `1350 B` |

---

## 3. 内存优化、消除 `rc=56` 与流控改造（[`patches/quiche/0003-transport-memory-flowcontrol.patch`](../patches/quiche/0003-transport-memory-flowcontrol.patch)）

1. **`LegacyRecovery::recent_lost` 环形缓冲区**（`quiche/src/recovery/congestion/recovery.rs`）：
   - 上游 `drain_acked_and_lost_packets()` 只要在 `sent_packets` 队头遇到首个处于 1 RTT（`loss_thresh`）观察期内的 `time_lost` 数据包就会停止弹出，导致其后超过 20,000 个已确认的 `Sent` 结构体被全部堵死无法释放（引发 RSS 暴涨，并最终耗尽 `max_outstanding_sent_packets` 触发 `rc=56` 断流）。
   - `tuic-turbo` 立即弹出连续的已确认/已丢失包，并将尚未确认的 `time_lost` 元数据 `(pkt_num, time_lost, in_flight)`（仅 24 B/条）移入独立的 `recent_lost: VecDeque`。虚假丢包检测（Spurious-loss detection）通过二分查找检索 `recent_lost`，在完全保留 RFC 9002 乱序检测能力的同时彻底消除队头堵塞。
   - 新增**懒惰缩容（Lazy shrinking）**：当 `capacity > 4096 && len * 4 < capacity` 时执行 `sent_packets.shrink_to(cap / 2)`（`recent_lost` 超过 `1024` 时同理缩容），及时回收峰值突发占用的内存。
2. **提前续窗（Early Window Update）**（`quiche/src/flowcontrol.rs`）：
   - 当启用 `early_window_update = true`（`[backend.quiche.turbo]` 默认开启）时，`FlowControl::should_update_max_data()` 在剩余窗口 `< window * 2 / 3`（即消耗 1/3）时就提前发送 `MAX_DATA` / `MAX_STREAM_DATA`，而非原版等到 `< window / 2`（消耗 1/2），在 `~200 ms` RTT 链路上为客户端提前 1/6 窗口补给流控额度。
3. **跨洋丢包阈值调整**（`RecoveryConfig`、`LossThreshold`）：
   - 接入 `enable_relaxed_loss_threshold`（默认 `true`，遇到虚假丢包时将 `LegacyRecovery::pkt_thresh` 至少抬升至 `8`）以及可选的 `initial_packet_threshold`（`Option<u64>`，RFC 9002 默认值为 `3`）。

---

## 4. 零拷贝驱动、SJF 短流调度与非对称接收窗口（[`patches/wind/0002-quiche-turbo-cc-zc-sjf-windows.patch`](../patches/wind/0002-quiche-turbo-cc-zc-sjf-windows.patch)）

1. **全链路零拷贝 `stream_send_zc`**（`wind-quic/src/quiche/driver.rs:BridgeDriver::drain_out_queue_zc`）：
   - 摒弃原版 `qconn.stream_send()` 将每次写入切片为 `4096 B` 堆拷贝的做法，`BridgeDriver` 直接克隆 `bytes::Bytes` 句柄（`O(1)` 原子引用计数递增）并将缓冲区所有权零拷贝移交给 `qconn.stream_send_zc()`。遇到部分写入或 `Error::Done` 时，未发完的 `front` 切片会原封不动保留在 `out_queue` 中确保零丢字节，并立即跳出循环避免空转。
2. **自适应 SJF（最短作业优先）流调度**（`sjf_priority`、`BridgeDriver::ordered_stream_ids`）：
   - 按 `StreamIo` 统计累计已发送字节数 `total_sent`，并通过 `qconn.stream_priority(sid, urgency, incremental)` 动态分档：
     - **Tier 0**（`total_sent < sjf_boost_bytes`，默认 `64 KiB`）：`urgency = 16`, `incremental = false`（让 TLS 握手、DNS 查询、`204` 探针与交互小请求抢占大流量传输）。
     - **Tier 1**（`< sjf_elephant_bytes`，默认 `1 MiB`）：`urgency = 127`, `incremental = true`。
     - **Tier 2**（`>= 1 MiB`）：`urgency = 200`, `incremental = true`。
   - `ordered_stream_ids()` 同时按 `priority_tier` 对驱动层的写入轮询顺序排序，确保短流在 `BridgeDriver` 内部也不会被大象流阻塞。
3. **3:1 非对称接收窗口与 Socket 缓冲区**（`wind-quic/src/quiche/mod.rs`、`wind-tuic/src/quiche/inbound.rs`）：
   - 将连接级与流级接收窗口解耦，防止单条高速上传流吃光整个连接的 `MAX_DATA` 配额：默认连接级 `6 MiB / 12 MiB`、流级 `2 MiB / 4 MiB`，或按 `3:1` 比例由传统 `receive_window` 自动派生（下限 `1 MiB`）。
   - 显式设置 UDP `SO_RCVBUF` / `SO_SNDBUF`（默认 `8 MiB`）、`dgram_max_queue_len = 2048`、`max_ack_delay_ms = 10`，以及 `disable_active_migration = false` 配合 `active_connection_id_limit = 4`。
4. **为什么默认必须保持 `enable_pacing = false`**：
   - 在 `tokio-quiche` 的 `worker.rs` 中，当 `LegacyRecovery` 启用用户态 pacing 时，一旦发包释放时间落在未来 `> 1 ms` 处就会挂起写循环并等待 `0.8 ms` 定时器；这会与 `1 vCPU` `virtio_net` 宿主机上的 Linux `UDP_SEGMENT` 软件 GSO 发生严重冲突，导致吞吐断崖式跌至 `2–4 Mbps`。保持 `enable_pacing = false` 可完全交由 Linux 内核 `sch_fq` 队列调度发包节奏，实现零用户态定时器唤醒开销。

---

## 5. QUIC Careful Resume（历史速率热起步）（[`patches/quiche/0004-careful-resume.patch`](../patches/quiche/0004-careful-resume.patch)、[`patches/wind/0003-careful-resume-cache-and-driver.patch`](../patches/wind/0003-careful-resume-cache-and-driver.patch)、[`patches/tuic/0002-careful-resume-config.patch`](../patches/tuic/0002-careful-resume-config.patch)）

```mermaid
sequenceDiagram
    participant C as 客户端
    participant T as wind-tuic (CarefulResumeCache)
    participant D as BridgeDriver (wind-quic)
    participant Q as quiche (BBR / BBR-Turbo)

    Note over T: 严格按 (User UUID, ClientSubnet) 隔离索引<br/>IPv4 /32 & IPv6 /64，上限 1024 条
    C->>T: 身份认证 (UUID + 来源 IP)
    T->>T: cache.get(ResumeKey, ttl_secs)
    alt 缓存命中
        T->>D: apply_careful_resume(btlbw, min_rtt, cfg)
        D->>Q: bbr_apply_careful_resume()
        Note over Q: 校验 RTT <= saved_min_rtt * rtt_match_max_ratio<br/>跃升 cwnd = min(btlbw * jump_ratio * rtt, max_jump_bytes)<br/>临时启用 pacing_during_resume
        alt 在 safe_retreat_rounds 内出现丢包或 RTT > baseline * retreat_rtt_ratio
            Q->>Q: bbr_careful_resume_retreat() -> 按 retreat_factor 缩减 cwnd/btlbw，切回 ProbeBW 并还原 pacing
        else 观察窗口平稳无异常
            Q->>Q: skip_drain_on_success -> 直接进入 ProbeBW 并还原 pacing
        end
    end
    Note over C,T: 连接断开时 (若 sent_bytes >= min_sample_bytes)
    T->>D: byte_stats() + bbr_resume_snapshot()
    T->>T: cache.record(ResumeKey, btlbw, min_rtt)
```

单元测试已验证的核心设计不变量：
- **严格租户隔离**：`ResumeKey` 仅对 `(Uuid, ClientSubnet)` 取哈希（IPv4 及 IPv4-mapped IPv6 按 `V4(Ipv4Addr)` 精确匹配 `/32`；IPv6 按 `V6Prefix(u64)` 匹配 `/64`）。结构上彻底杜绝跨用户共享缓存（配置结构通过 `#[serde(deny_unknown_fields)]` 明确拒绝 `share_across_users` 字段）。
- **恢复期临时 Pacing 覆盖**：`LegacyRecovery::sync_careful_resume_pacing()` 仅在 `safe_retreat_rounds` 突发观察窗口内临时开启 pacing（`pacing_during_resume = true`），一旦平稳着陆或触发 Safe Retreat 即刻恢复原始 `original_pacing_enabled`（`false`）。
- **短流样本过滤**：传输字节数低于 `min_sample_bytes`（代码默认 `512 KiB`；高并发/大流量预设推荐 `10 MiB`）的短连接不会覆盖缓存中的高质量 `btlbw` 样本。

---

## 6. 已认证连接畸形流单流隔离（[`patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch`](../patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch)）

1. **流分发隔离**（`wind-tuic/src/server/mod.rs:dispatch_uni_stream`、`dispatch_bi_stream`）：
   - 上游 `wind-tuic` 只要收到不带有效 `CommandTag (0..=4)` 前缀的流就会转入 `route_non_tuic()`，在未开启伪装时直接调用 `ctx.conn.close(0, b"")` —— 当已认证客户端（例如 iOS Shadowrocket）在上传高压下发出 `[0x05, 0xC1]` 时，这会**连坐踢断整条连接上的所有正常会话**。
   - 合入 `wind/0001` 后，只要 `conn.is_authenticated()` 为 `true`，畸形流将通过单流 `recv.stop(TUIC_ERR_MALFORMED_STREAM)`（`0x100`，双向流同步调用 `send.reset(0x100)`）就地隔离，并通过 `record_malformed_stream()` 限频记录日志（每 `5_000 ms` 最多打印 1 条 `warn!`，其余降级为 `debug!`）。
   - **滥用熔断保护**：仅当 `malformed_stream_count > MAX_MALFORMED_STREAMS_PER_CONN`（`2_000`）时才强制关闭已认证连接；而**未认证**连接则完整保留原版 `route_non_tuic()` / 关闭行为，主动探测抗性毫无削弱。
2. **流配额与映射表闭环清理**（`wind-quic/src/quiche/stream.rs`、`driver.rs`、`tuic/0001`）：
   - `QuicheRecv` 维护 `finished_or_stopped` 状态标记，若被提前 Drop 会主动向驱动发送 `DriverCommand::StreamShutdown { write: false, code: 0 }`。
   - `BridgeDriver::apply_stream_shutdown_state()` 在处理 `Shutdown::Read` 时清理 `st.recv` 并调用 `maybe_cleanup(sid)`；`flush_inbound()` 在遇到 `TrySendError::Closed` 时执行相同清理。
   - `QuicheConfig` 将默认 `max_concurrent_bi_streams` 与 `max_concurrent_uni_streams` 从 `100` 提升至 **`512`**。
