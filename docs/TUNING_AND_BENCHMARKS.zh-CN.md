# 调优指南与实测基准矩阵（`TUIC v2.1.0-turbo`）

[← 返回简体中文主页](../README.md) · [English](../README.en.md) · [English Benchmarks](TUNING_AND_BENCHMARKS.md) · [架构设计](ARCHITECTURE.zh-CN.md) · [客户端兼容性](CLIENT_COMPATIBILITY.zh-CN.md)

---

## 1. 测试环境与方法论

以下全部基准数据均在隔离、可复现的受控环境下采集：

- **服务端宿主机**：Cross-Ocean VPS（1 vCPU, 1 GiB RAM, Debian 12），开启 Linux 内核 `sch_fq` 队列（`limit 30000 flow_limit 8000 initial_quantum 60560`），`rmem_max` / `wmem_max = 32 MiB`，启用 `jemallocator`。
- **客户端链路**：Residential Broadband（下行 ~300 Mbps / 上行 ~50 Mbps，RTT ~200 ms，IPv6 双栈），每轮测试前干净重启独立的客户端进程实例。
- **首尾双锚点穿插盲测（Interleaved Anchor Design）**：在每一组测试矩阵中，基准对照节点都会在第 1 轮（开场）与最后 1 轮（收尾）各跑一次，以消除跨洋线路分时段自然波动带来的偏差。
- **单轮标准测试序列**：冷启 `generate_204` → 10× 空闲热连接 `generate_204` → 10 MB / 100 MB 单流下载 → 4 并发 15s 下载同时穿插 10× `generate_204` 探针（满载并发延迟） → 10 MB 上传 → 停流静置 5 秒采集空闲 RSS 内存及 cgroup / qdisc 计数器。

---

## 2. 5 轮穿插 A/B 实测（原版基准 `Baseline TUIC` vs `v2.1.0-turbo`）

在完全一致的 TLS/ECH 配置与 `initial_window = 40500` 基线初窗下，对比 **Baseline TUIC (Clean `quiche` v2)** 与 `v2.1.0-turbo` 的 `bbr`、`bbr_turbo`、`bbr2_turbo` 表现：

| 轮次 | 构建版本与拥塞算法 | 冷启 `204` (ms) | 空闲 10× `204` P50 / Avg / Max (ms) | 100 MB 单流 (Mbps) | 4 并发聚合 (Mbps / 耗时 / Err) | 满载 10× `204` P50 / Avg (ms) | 峰值 / 停流 5s 内存 (MiB) | `memory.high` 次数 | CPU (`ms/MB`) | `fq` Drop / Requeue 增量 | 告警 / 错误 |
| :--- | :--- | ---: | :--- | ---: | :--- | :--- | :--- | ---: | ---: | :--- | ---: |
| **Run 1** | Baseline TUIC (`bbr`) [锚点 1] | 731.3 | 239.0 / 233.3 / 241.9 (`10/10`) | 121.44 | 274.82 (`12.21s`, `0`) | 728.9 / 878.9 (`10/10`) | 108.43 / 52.60 | 5 | 17.40 | `0` / +38,251 | 0 |
| **Run 2** | **`v2.1.0-turbo` (`bbr`)** | **668.5** | **202.8** / 206.0 / 228.7 (`10/10`) | **164.85** | **310.38** (`10.81s`, `0`) | **557.5 / 633.7** (`10/10`) | **86.36** / 58.29 | **0** | 9.92 | `0` / +34,422 | 0 |
| **Run 3** | `v2.1.0-turbo` (`bbr_turbo`) | 740.9 | 213.2 / 217.9 / 244.5 (`10/10`) | 135.07 | 274.34 (`12.23s`, `0`) | 862.7 / 908.5 (`10/10`) | 101.72 / 60.60 | **0** | 10.31 | `0` / +51,270 | 0 |
| **Run 4** | `v2.1.0-turbo` (`bbr2_turbo`) | 1069.6 | 205.7 / 268.4 / 563.1 (`10/10`) | 141.65 | **307.98** (`10.89s`, `0`) | 742.8 / 765.2 (`10/10`) | 105.34 / 57.54 | **0** | **9.63** | `0` / +59,273 | 0 |
| **Run 5** | Baseline TUIC (`bbr`) [锚点 2] | 1160.5 | 222.2 / 230.9 / 302.4 (`10/10`) | 119.81 | 256.34 (`13.09s`, `0`) | 871.9 / 925.9 (`10/10`) | 121.54 / 75.72 | 0 | 16.34 | `0` / +35,645 | 0 |

### 相对基准均值（Run 1 & Run 5）的增减幅度

| 测试指标 | 基准均值 | `v2.1.0-turbo` (`bbr`) | `v2.1.0-turbo` (`bbr_turbo`) | `v2.1.0-turbo` (`bbr2_turbo`) |
| :--- | ---: | ---: | ---: | ---: |
| **100 MB 单流下载** | 120.63 Mbps | **164.85 Mbps (+36.7%)** | 135.07 Mbps (+12.0%) | 141.65 Mbps (+17.4%) |
| **4 并发 15s 聚合** | 265.58 Mbps | **310.38 Mbps (+16.9%)** | 274.34 Mbps (+3.3%) | **307.98 Mbps (+16.0%)** |
| **满载 `204` P50** | 800.4 ms | **557.5 ms (-30.3%)** | 862.7 ms (+7.8%) | 742.8 ms (-7.2%) |
| **VPS 峰值内存 (RSS)** | 114.99 MiB | **86.36 MiB (-24.9%)** | 101.72 MiB (-11.5%) | 105.34 MiB (-8.4%) |
| **VPS CPU 效率** | 16.87 ms/MB | **9.92 ms/MB (-41.2%)** | **10.31 ms/MB (-38.9%)** | **9.63 ms/MB (-42.9%)** |
| **`memory.high` 触发次数** | 均值 2.5 次 | **0** | **0** | **0** |

> [!NOTE]
> **为什么在 300 Mbps 宽带上限环境下 `bbr` 反超 `bbr_turbo`**：`bbr_turbo` 激进的 `ExtraAcked` 补偿会把 `cwnd` 推向 ~300 Mbps 家宽瓶颈上限，产生更多 `fq` 重入队（`+51,270` vs `+34,422`）并推高满载并发延迟（`862.7 ms`）。因此推荐将 **`bbr`** 作为默认首选；而在高丢包晚高峰时段，**`bbr2_turbo`** 是最佳备选（4 并发 `307.98 Mbps`，单核 CPU 低至全场最低 `9.63 ms/MB`）。

---

## 3. 跨协议横向对比（`TUIC v2.1.0-turbo` vs `TUIC-Go` vs `Hysteria 2`）

4 轮首尾穿插实测（`Run 1` 与 `Run 4` 为 `TUIC-Go (sing-box)` 锚点；`TUIC v2.1.0-turbo (bbr)` 配置 `MALLOC_CONF="background_thread:true"`）：

| 测试指标 | `TUIC-Go (sing-box)` 均值 | `TUIC v2.1.0-turbo (bbr)` | `Hysteria 2 (250/50 Mbps 限速)` | 单项胜出 |
| :--- | ---: | ---: | ---: | :--- |
| **10 MB 冷启突发** | 24.90 Mbps | **37.63 Mbps (+51.1%)** | **72.64 Mbps (+191.7%)** | **Hysteria 2**（`turbo` 在 TUIC 中胜出） |
| **100 MB 单流持续** | 145.86 Mbps | **175.57 Mbps (+20.4%)** | 140.47 Mbps (-3.7%) | **`TUIC v2.1.0-turbo (bbr)`** |
| **4 并发 15s 聚合** | **300.20 Mbps** | 275.90 Mbps (0 报错) | 236.25 Mbps (受 250M 限速) | **`TUIC-Go`**（`turbo` 紧随其后居第 2） |
| **满载 `204` P50** | 275.0 / 856.7 ms (`1/10`*) | 659.7 ms (`10/10`) | **230.8 ms (`10/10`)** | **Hysteria 2**（250M 余量空间） |
| **10 MB 上行上传** | 23.55 Mbps | **28.36 Mbps (+20.4%)** | **32.00 Mbps (+35.9%)** | **Hysteria 2**（`turbo` 在 TUIC 中胜出） |
| **VPS 峰值内存 (RSS)** | 179.49 MiB | **88.57 MiB (-50.7%)** | 165.89 MiB | **`TUIC v2.1.0-turbo (bbr)`** |
| **VPS 停流 5s 内存 (RSS)** | 159.54 MiB | **48.11 MiB** | 153.52 MiB | **`TUIC v2.1.0-turbo (bbr)`** |
| **`memory.high` 触发次数** | +63.5 次均值 (+45 / +82) | **0** | **0** | **`v2.1.0-turbo` & Hysteria 2** |
| **VPS CPU 效率** | 13.75 ms/MB | **10.91 ms/MB (-20.6%)** | 16.76 ms/MB (+21.9%) | **`TUIC v2.1.0-turbo (bbr)`** |

*\*注：本轮实测中 `TUIC-Go` 锚点在明文 HTTP `generate_204` 探针上返回了非 204 状态码（Run 1 仅 `1/10`、Run 4 为 `0/10`），HTTPS 传输则 100% 正常；`TUIC v2.1.0-turbo` 与 `Hysteria 2` 均实现了 `10/10` HTTP `204` 成功率。*

---

## 4. `initial_window` 三档阶梯调优

在 `[backend.quiche.congestion_control]` 配置段中，唯一合法的初始窗口配置键为以**字节**为单位的 **`initial_window`**（并非包数量键名；`wind-quic` 内部按 `bytes / max_send_udp_payload_size` 换算并限制在 `1..=20000` 包之间）。在默认 `1350 B` UDP 负载下，各档 3 轮均值如下：

| 档位 | `initial_window`（字节 / 包数） | 冷启 `204` (ms) | 热连 `204` P50 / P95 (ms) | 10 MB 单流 (Mbps) | 50 MB 单流 (Mbps) | 4×25 MB 并发 (Mbps) | 10 MB 上传 (Mbps) | 错误数 | 峰值 RSS (MiB) | `fq` Drop / Req 增量 | 日志告警 |
| :--- | :--- | ---: | :--- | ---: | ---: | ---: | ---: | ---: | ---: | :--- | ---: |
| **Tier A（基线）** | `40500`（`30` 包） | 765.67 | 235.0 / 642.9 | 32.14 | 140.84 | 225.35 | 27.71 | 0 | 59.42 | `0` / +35,740 | 0 |
| **Tier B（甜点最优）** | **`202500`（`150` 包）** | **676.47 (-11.6%)** | **218.93 (-6.9%) / 379.0** | **43.70 (+36.0%)** | **168.09 (+19.3%)** | **241.61 (+7.2%)** | 29.04 (+4.8%) | **0** | 72.36 | `0` / +35,978 | **0** |
| **Tier C** | `337500`（`250` 包） | 679.93 | 223.1 / 392.8 | 39.89 (+24.1%) | 127.88 (-9.2%) | 216.55 (-3.9%) | **29.29 (+5.7%)** | 0 | 76.95 | `0` / +37,615 | 0 |

**结论提炼**：**`initial_window = 202500`**（150 包）是毫无疑问的黄金甜点（`10 MB` 突发 **+36.0%**、`50 MB` 单流 **+19.3%**、`fq` 零丢包）。继续盲目加码到 `337500`（250 包）会造成首轮队列过冲丢包，反而把持续 `50 MB`（**-9.2%**）和 `4×25 MB`（**-3.9%**）吞吐拉低。

---

## 5. 晚高峰 Careful Resume 全矩阵与 Pacing 深度分析

在晚高峰时段使用 `initial_window = 202500` 与 `max_idle_time = "50s"` 进行验证。对于开启 `careful_resume.enabled = true` 的档位，先进行一次 2 MB 预热传输，随后彻底清空客户端连接池再测全新冷启动突发：

| 档位 / 基准 | `204` TLS / 总耗时 (ms) | 10 MB 突发均值（首轮） | 50 MB 单流 (Mbps) | 4×25 MB 并发 (Mbps) | 10 MB 上传 (Mbps) | VPS CPU 增量 | 峰值 RSS (MiB) | `fq` Drop / Req 增量 |
| :--- | ---: | :--- | ---: | ---: | ---: | ---: | ---: | :--- |
| **`TUIC-Go (sing-box)` 参照** | 335.2 / 568.5 | 20.79 Mbps (15.51) | 52.99 | 116.22 | **40.17** | — | — | `0` / +10,312 |
| **Tier 1 (`CR=off, pacing=off`)** | 426.8 / 827.0 | 15.05 Mbps (11.71) | 49.78 | 86.85 | 29.50 | +6s | 65.1 | `0` / +11,523 |
| **Tier 2 (`CR 50%, pacing=off`)** | 270.3 / **535.7** | 15.57 Mbps (11.82) | 39.89 | 82.04 | 29.79 | +6s | 66.3 | `0` / +9,442 |
| **Tier 3 (`CR 70%, pacing=off`)** | **219.9** / 574.1 | **47.84 Mbps (56.44)** | **95.13** | **182.83** | 38.21 | **+5s** | 90.5 | `0` / +23,426 |
| **Tier 4 (`CR 70%, pacing=on`)** | 498.4 / 882.3 | 4.81 Mbps (7.66) | 2.38 | 2.23 | 23.25 | +12s | 40.8 | `0` / 0 |

### 关键实证结论

1. **Tier 3（`jump_ratio = 0.70`、`enable_pacing = false`、`pacing_during_resume = true`、`skip_drain_on_success = true`）** 在晚高峰将 `10 MB` 冷启突发均值推高 **+217.9%**（首轮冲至 `56.44 Mbps`）、`50 MB` 单流提速 **+91.1%**、`4×25 MB` 并发提速 **+110.5%**（峰值达到 **`200.01 Mbps`**），下载全维度反超 `TUIC-Go`，同时 CPU 增量更低（`+5s`）且保持 `fq` 零丢包。
2. **切勿全局开启 `enable_pacing = true`**：Tier 4 实测证明，在 `quiche` + `tokio-quiche` 中全局打开 `enable_pacing = true` 会引发严重的定时器休眠饿死问题（速度跌到 `2.23–4.81 Mbps`）。**请始终保持 `enable_pacing = false`**，仅依赖 `pacing_during_resume = true`（仅在 2 轮 Careful Resume 突发窗口内临时开启 pacing）+ Linux `sch_fq`。
3. **生产环境样本过滤建议**：设置 `min_sample_bytes = 10485760`（`10 MiB`）与 `ttl_secs = 7200`（2 小时），可避免日常小流量探针把低速噪点样本写回缓存覆盖高速率记录。

---

## 6. 完整配置参考与场景预设

### 源码精确默认值清单（`tuic/0001`、`tuic/0002`、`wind/0002`、`wind/0003`）

| 配置段 | 配置键（Key） | 代码默认值 | 说明 |
| :--- | :--- | :--- | :--- |
| `[backend.quiche]` | `max_outstanding_sent_packets` | `100000` | 防止高 BDP 突发期耗尽队列导致 `rc=56` 断流 |
| `[backend.quiche]` | `max_idle_time` | `"30s"` | 配合 Careful Resume 时建议设为 `"50s"` |
| `[backend.quiche]` | `max_concurrent_bi_streams` | `512` | 从原版 `100` 提升 |
| `[backend.quiche]` | `max_concurrent_uni_streams` | `512` | 从原版 `100` 提升（留足 Shadowrocket 突发余量） |
| `[backend.quiche]` | `receive_window` | `6291456`（6 MiB） | 未显式配置 `init_conn_receive_window` 时的回退值 |
| `[backend.quiche]` | `init_conn_receive_window` | `None`（6 MiB） | 默认回退至 `receive_window` |
| `[backend.quiche]` | `max_conn_receive_window` | `None`（12 MiB） | 连接级窗口自动调谐上限 |
| `[backend.quiche]` | `init_stream_receive_window` | `None`（2 MiB） | `3:1` 比例派生（`max(conn_init / 3, 1 MiB)`） |
| `[backend.quiche]` | `max_stream_receive_window` | `None`（4 MiB） | 单流窗口自动调谐上限 |
| `[backend.quiche]` | `max_recv_udp_payload_size` / `max_send_udp_payload_size` | `None`（`1350`） | 兼容 PPPoE（`1492`）与 IPv6 开销的安全值 |
| `[backend.quiche.congestion_control]` | `controller` | `"cubic"` | 支持 `bbr`、`bbr_turbo`、`bbr2`、`bbr2_turbo`、`bbr3`、`cubic`、`newreno` |
| `[backend.quiche.congestion_control]` | `initial_window` | `None`（`10` 包） | **单位为字节**（`1350 B` 下 `202500` 即 150 包） |
| `[backend.quiche.turbo]` | `enable_relaxed_loss_threshold` | `true` | 缓解 ECMP 路由乱序误判丢包 |
| `[backend.quiche.turbo]` | `initial_packet_threshold` | `None`（`3`） | 乱序严重的链路可提高至 `5` |
| `[backend.quiche.turbo]` | `max_ack_delay_ms` | `10` | 相比 `25 ms` 显著加快 PTO 尾部丢包探测 |
| `[backend.quiche.turbo]` | `disable_active_migration` / `active_connection_id_limit` | `false` / `4` | 支持 NAT 重绑定与 IPv6 前缀轮换不断连 |
| `[backend.quiche.turbo]` | `dgram_max_queue_len` | `2048` | 有界 UDP 数据报队列（原版 `65536`） |
| `[backend.quiche.turbo]` | `early_window_update` | `true` | 窗口消耗达 1/3 时即提前发出 `MAX_*_DATA` |
| `[backend.quiche.turbo]` | `stream_priority_sjf` / `sjf_boost_bytes` / `sjf_elephant_bytes` | `true` / `65536` / `1048576` | 短流抢占调度（`urgency 16 -> 127 -> 200`） |
| `[backend.quiche.turbo]` | `zero_copy_stream_send` | `true` | 启用 `stream_send_zc` 零拷贝发送 |
| `[backend.quiche.turbo]` | `max_cwnd_bytes` / `bandwidth_ceiling_mbps` | `0` / `0` | `0` 表示不限制（小内存可选 `16777216` 即 16 MiB 封顶） |
| `[backend.quiche.turbo]` | `enable_pacing` | `false` | 使用 Linux `sch_fq` 时**务必保持 `false`** |
| `[backend.quiche.turbo]` | `socket_recv_buffer_size` / `socket_send_buffer_size` | `8388608` / `8388608` | 需内核 `net.core.rmem_max` / `wmem_max >= 8388608` |
| `[backend.quiche.turbo.careful_resume]` | `enabled` | `false` | Careful Resume 总开关 |
| `[backend.quiche.turbo.careful_resume]` | `jump_ratio` / `max_jump_bytes` | `0.50` / `4194304` | 晚高峰突发预设推荐 `0.70` / `4194304` |
| `[backend.quiche.turbo.careful_resume]` | `ttl_secs` / `min_sample_bytes` | `1800` / `524288` | 推荐 `7200` / `10485760` 以保证高质量样本 |
| `[backend.quiche.turbo.careful_resume]` | `pacing_during_resume` / `skip_drain_on_success` | `true` / `true` | 恢复期临时 pacing 与成功后跳过排空直入 `ProbeBW` |
| `[backend.quiche.turbo.careful_resume]` | `rtt_match_max_ratio` / `retreat_on_loss` / `retreat_rtt_ratio` / `retreat_factor` / `safe_retreat_rounds` | `1.50` / `true` / `1.60` / `0.50` / `2` | Safe Retreat 安全回退护栏参数 |

*（所有 `turbo`、`bbr1`、`bbr2` 及 `careful_resume` 配置结构均强制启用 `#[serde(deny_unknown_fields)]`——任何未知键名都会在启动解析配置时直接报错退出，杜绝静默失效。）*

### 分场景推荐配置预设

#### 预设 A：通用跨洋 VPS（综合表现最佳）
直接使用 [`examples/config.turbo.toml`](../examples/config.turbo.toml)：
- `controller = "bbr"`，`initial_window = 202500`
- 保留 `[backend.quiche.turbo]` 默认值（`early_window_update = true`、`stream_priority_sjf = true`、`zero_copy_stream_send = true`、`enable_pacing = false`）
- 接收窗口：如服务 iOS Shadowrocket 客户端，建议设为 `init_conn_receive_window = 16777216`、`max_conn_receive_window = 25165824`、`init_stream_receive_window = 8388608`、`max_stream_receive_window = 16777216`（内存预算紧张时可保留 `6M/12M` + `2M/4M` 默认值）。

#### 预设 B：晚高峰高微丢包 + 冷启动突发加速
- 在预设 A 基础上追加：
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
- 若晚高峰丢包导致 `bbr` 出现明显速度抖动，可将 `controller` 切换为 `"bbr2_turbo"`（自动启用内置 `TURBO_PARAMS`：`loss_threshold = 0.08`、`beta = 0.15`、`800 ms` 冷却、`4` 槽位滤波）。

#### 预设 C：极小内存 VPS（512 MiB – 1 GiB RAM）
- 接收窗口保留 `3:1` 默认值（连接 `6 MiB / 12 MiB`、单流 `2 MiB / 4 MiB`），或直接基于 [`examples/config.minimal.toml`](../examples/config.minimal.toml) 部署。
- 设置 `max_cwnd_bytes = 16777216`（16 MiB 拥塞窗口封顶）。
- 在 [`examples/systemd/tuic-server.service`](../examples/systemd/tuic-server.service) 中保留：
  ```ini
  Environment="MALLOC_CONF=narenas:2,dirty_decay_ms:2000,muzzy_decay_ms:2000,background_thread:true"
  MemoryHigh=160M
  MemoryMax=224M
  ```
- 应用 [`examples/systemd/sysctl-quic.conf`](../examples/systemd/sysctl-quic.conf)（`net.core.default_qdisc = fq`、`rmem_max = 8388608`、`wmem_max = 8388608`；大内存机器可按需上调至 `33554432`）。
