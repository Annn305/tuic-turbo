<div align="center">

# TUIC v2.1.0-turbo

**面向跨境高丢包链路打造的高吞吐、低内存、抗断连 `tuic-server` 增强发行版**

[![Language](https://img.shields.io/badge/lang-English%20%7C%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-blue.svg)](README.md)
[![CI](https://github.com/Annn305/tuic-turbo/actions/workflows/ci.yml/badge.svg)](https://github.com/Annn305/tuic-turbo/actions/workflows/ci.yml)
[![Release](https://github.com/Annn305/tuic-turbo/actions/workflows/release.yml/badge.svg)](https://github.com/Annn305/tuic-turbo/actions/workflows/release.yml)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-orange.svg)](LICENSE)
[![Upstream Base](https://img.shields.io/badge/Upstream-tuic%20v2.1.0-informational.svg)](https://github.com/Annn305/tuic-turbo)
[![Rust](https://img.shields.io/badge/Built%20with-Rust%20%2B%20quiche-black.svg)](#从源码构建)

[English](README.md) · [简体中文](README.zh-CN.md) · [架构设计](docs/ARCHITECTURE.md) · [调优与压测](docs/TUNING_AND_BENCHMARKS.md) · [客户端兼容性](docs/CLIENT_COMPATIBILITY.md)

</div>

---

## 为什么需要 `TUIC v2.1.0-turbo`？

上游 [`Itsusinn/tuic v2.1.0`](https://github.com/Itsusinn/tuic) 带来了诸多工程改进，但在真实的跨境直连链路（`~200 ms RTT`、`0.5%–3%` 晚高峰随机微丢包、`1 vCPU / 1 GiB RAM` 轻量 VPS）上直接运行原版 `v2.1.0`（`quiche` 后端）存在四大痛点：

1. **移除 BBRv1 且原版 BBRv2 棘轮塌缩**：上游 `quiche` 分支移除了 BBRv1 并将 `bbr` 映射到 `bbr2_gcongestion`。在 `0.5%–3%` 随机微丢包环境下，原版 `bbr2_gcongestion` 会陷入七环棘轮塌缩（`1.5%` 丢包红线、巡航期丢 1 个包砍 30%、`2000 ms` 低位锁死、首轮 `1 MSS` 爬坡、仅 2 槽带宽记忆），实测 4 并发吞吐从 `~277 Mbps` 暴跌至 `10–55 Mbps`。
2. **内存膨胀与 `rc=56` 断流**：`LegacyRecovery::sent_packets` 队头只要有 1 个 `time_lost` 包未过期，后续数万个已确认包全部被堵在 `VecDeque` 中无法释放，推高 RSS（`115–150+ MiB`）并触发在途包上限导致断流；叠加 `SendBuf` 的 `4 KiB` 切片拷贝与 `glibc` 内存不归还问题，小内存 VPS 极易撞上 cgroup 上限。
3. **队头拥塞与单核 CPU 消耗偏高**：QUIC 流默认平权调度，后台大文件下载会饿死前台 `204` 探针、DNS、TLS 握手与网页首包；非零拷贝 `stream_send()` 在单核 VPS 上产生大量 `memcpy` 与堆碎片。
4. **iOS Shadowrocket（小火箭）断连踢线**：高并发上传测速时，小火箭可能发出畸形单向流（如 `[0x05, 0xC1]` / `unknown command 193`）或触发 `ERR_STREAM_DATA_BLOCKED`。原版服务端遇到非法前缀直接下发 `CONNECTION_CLOSE` 踢断整条连接，导致全部并发流连坐中断。

`TUIC v2.1.0-turbo` 通过 **9 份可独立审计的模块化 `.patch`** 对锁定上游版本（`tuic v2.1.0` + `wind` + `quiche`）进行全链路强化，配合 `opt-level = 3`、`lto = "thin"` 与 `jemallocator` 编译，彻底解决上述四大难题。

---

## 核心特性一览

- **双引擎增强拥塞控制**：
  - **`bbr`**：完整恢复适配 64 位 `delivered` 的 BBRv1，并修复 `bbr_exit_recovery()` 死代码与 `bbr_init()` 初始零 pacing / `rtprop` 哨兵失效双原生 Bug。
  - **`bbr_turbo`**：新增 Linux 同款 `ExtraAcked` ACK 聚合补偿（`0.5 × BDP` 防爆封顶）、`0.5 × BDP` 无感平滑 `ProbeRTT`（消灭每 10 秒 400–600 ms 断崖卡顿）、`<3%` 微丢包免锁死快速路径、Startup 增益解耦（`2.885 / 2.25`）及 6 阶段敏捷 `ProbeBW`。
  - **`bbr2_turbo`**：斩断 `bbr2_gcongestion` 七环塌缩死锁（`loss_threshold = 0.08`、`beta = 0.15`、巡航期微丢包豁免降速、`800 ms` 基础探测周期、关闭 Reno 共存、`8 MSS` 起跳爬坡、`1.0 × BDP` `inflight_hi` 地板、4 槽 `MaxBandwidthFilter`、修复 `is_in_recovery()` 与动态 `mss`）。
- **QUIC Careful Resume 热起步（`[backend.quiche.turbo.careful_resume]`）**：
  - 严格按 `(User UUID, ClientSubnet)` 隔离的历史带宽缓存（IPv4 `/32`、IPv6 `/64`，上限 `1024` 条，绝不跨用户共享）。
  - 新连接鉴权后按历史 `btlbw` 比例（如 `jump_ratio = 0.70`，受 `max_jump_bytes` 封顶）直接起跳窗口，结合 RTT 校验、恢复期临时 pacing（`pacing_during_resume`）与 `safe_retreat_rounds` 安全回退护栏——实测晚高峰 `10 MB` 冷启动突发吞吐暴涨 **+217.9%**。
- **全链路零拷贝驱动 + SJF 短流抢占调度**：
  - `BridgeDriver` 全面切换 `quiche::Connection::stream_send_zc` 零拷贝移交 `Bytes`（`zero_copy_stream_send = true`）。
  - 自适应 **最短作业优先（SJF）** 流优先级（`< 64 KiB` 短流 `urgency = 16` 非增量抢占、`< 1 MiB` 中等流 `127`、`>= 1 MiB` 大象流 `200`）+ 驱动层分层排序，满载下 `204` P50 延迟降低 **-30.3%**。
- **内存瘦身与 `rc=56` 断流根治**：
  - `LegacyRecovery::recent_lost` 拆分轻量丢包元数据，消除 `sent_packets` 队头堵塞并加入懒惰 `shrink_to`，默认 `max_outstanding_sent_packets = 100000`。
  - 默认 `3:1` 非对称接收窗口（连接 `6 MiB / 12 MiB`、单流 `2 MiB / 4 MiB`）+ `jemallocator`，4 并发峰值内存压至 `86–91 MiB`，停流 5 秒自动回落至 `~48 MiB`。
- **已认证畸形流单流隔离（防小火箭连坐踢线）**：
  - 对已认证连接上的 `[0x05, 0xC1]` 等畸形单向/双向流仅发送单流 `STOP_SENDING`（`0x100`）并限频输出警告（`ignoring malformed stream on authenticated TUIC connection`），**绝不关闭整条会话**；未认证探测流仍保持严格拒连。
  - 补齐 `QuicheRecv::Drop` 自动发送 `STOP_SENDING` 与 `BridgeDriver::streams` 彻底回收，同时将 `max_concurrent_bi/uni_streams` 默认值提升至 `512`。

---

## 整体架构图

```mermaid
flowchart LR
    Client["QUIC / TUIC 客户端<br/>(Mihomo / sing-box / Shadowrocket)"] -->|UDP + TLS / ECH| Socket["UDP Socket<br/>(SO_RCVBUF/SNDBUF = 8 MiB)"]
    Socket --> Quiche["quiche / tokio-quiche<br/>• bbr / bbr_turbo / bbr2_turbo<br/>• Careful Resume 安全护栏<br/>• recent_lost + shrink_to<br/>• early_window_update (1/3 续窗)"]
    Quiche --> WindQuic["wind-quic (BridgeDriver)<br/>• 零拷贝 stream_send_zc<br/>• SJF 优先级 (16 / 127 / 200)<br/>• 3:1 非对称接收窗<br/>• QuicheRecv Drop 回收"]
    WindQuic --> WindTuic["wind-tuic (Inbound)<br/>• 已认证畸形流单流隔离<br/>• CarefulResumeCache (UUID + 子网)"]
    WindTuic --> TuicServer["tuic-server v2.1.0-turbo<br/>• opt-level=3 + thin LTO + jemallocator<br/>• [backend.quiche.turbo] TOML 配置"]
```

### 9 份模块化补丁清单

| 仓库 | 补丁文件 | 核心改造内容 |
| :--- | :--- | :--- |
| **`quiche`** | [`0001-bbrv1-and-bbr-turbo.patch`](patches/quiche/0001-bbrv1-and-bbr-turbo.patch) | 恢复 64 位 `delivered` 版 BBRv1，修复 `bbr_exit_recovery` 与 `bbr_init` 双 Bug，新增 `bbr_turbo` 与 `Bbr1TurboParams` |
| **`quiche`** | [`0002-bbr2-turbo.patch`](patches/quiche/0002-bbr2-turbo.patch) | 新增 `bbr2_turbo` 抗塌缩参数、4 槽 `MaxBandwidthFilter`、修复 `is_in_recovery()` 与动态 `mss` |
| **`quiche`** | [`0003-transport-memory-flowcontrol.patch`](patches/quiche/0003-transport-memory-flowcontrol.patch) | `LegacyRecovery::recent_lost` + 懒惰 `shrink_to`、`early_window_update`、`initial_packet_threshold` |
| **`quiche`** | [`0004-careful-resume.patch`](patches/quiche/0004-careful-resume.patch) | QUIC Careful Resume 状态机、恢复期临时 pacing、RTT 与丢包 Safe Retreat 安全回退 |
| **`wind`** | [`0001-shadowrocket-uni-isolation-and-recv-cleanup.patch`](patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch) | 已认证连接单流 `STOP_SENDING` 隔离、`QuicheRecv::Drop` 与驱动层清理闭环 |
| **`wind`** | [`0002-quiche-turbo-cc-zc-sjf-windows.patch`](patches/wind/0002-quiche-turbo-cc-zc-sjf-windows.patch) | `stream_send_zc`、SJF 优先级、6 种拥塞算法映射、3:1 接收窗、`SO_RCVBUF`/`SO_SNDBUF`、`TurboTuning` |
| **`wind`** | [`0003-careful-resume-cache-and-driver.patch`](patches/wind/0003-careful-resume-cache-and-driver.patch) | `CarefulResumeCache`（`(Uuid, ClientSubnet)`）、`BridgeDriver` 快照采集与热起步集成 |
| **`tuic`** | [`0001-release-opt3-and-turbo-config.patch`](patches/tuic/0001-release-opt3-and-turbo-config.patch) | `opt-level = 3`、`lto = "thin"`、`512` 并发流、`100000` 在途包、`[backend.quiche.turbo]` |
| **`tuic`** | [`0002-careful-resume-config.patch`](patches/tuic/0002-careful-resume-config.patch) | 暴露 `[backend.quiche.turbo.careful_resume]` TOML 配置并严格校验 `deny_unknown_fields` |

详细源码级剖析请参阅 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

---

## 核心实测亮点

以下全部数据均在 **Cross-Ocean VPS（1 vCPU, 1 GiB RAM, Debian 12，启用 Linux `fq` 队列）** 与 **Residential Broadband（下行 ~300 Mbps / 上行 ~50 Mbps，RTT ~200 ms）** 之间通过头尾双锚点穿插盲测采集。

### 1. 同协议代际飞跃（5 轮穿插 A/B 实测）

| 测试指标 | Baseline TUIC (Clean `quiche` v2) | `v2.1.0-turbo` (`bbr`) | `v2.1.0-turbo` (`bbr2_turbo`) |
| :--- | ---: | ---: | ---: |
| **100 MB 单流下载** | 120.63 Mbps | **164.85 Mbps (+36.7%)** | 141.65 Mbps (+17.4%) |
| **4 并发 15s 聚合** | 265.58 Mbps | **310.38 Mbps (+16.9%)** | **307.98 Mbps (+16.0%)** |
| **重载 `204` P50 (SJF)** | 800.4 ms | **557.5 ms (-30.3%)** | 742.8 ms (-7.2%) |
| **VPS 峰值内存 (RSS)** | 114.99 MiB | **86.36 MiB (-24.9%)** | 105.34 MiB (-8.4%) |
| **VPS 单核 CPU 效率** | 16.87 ms/MB | **9.92 ms/MB (-41.2%)** | **9.63 ms/MB (-42.9%)** |
| **`memory.high` 触发次数** | 均值 2.5 次（单轮最高 5 次） | **0** | **0** |

### 2. 跨协议横向对比（4 轮头尾锚点 PK）

| 测试指标 | `TUIC-Go (sing-box)` | `TUIC v2.1.0-turbo (bbr)` | `Hysteria 2 (250/50 Mbps cap)` |
| :--- | ---: | ---: | ---: |
| **10 MB 冷启突发** | 24.90 Mbps | **37.63 Mbps (较 TUIC-Go +51.1%)** | **72.64 Mbps** |
| **100 MB 单流持续** | 145.86 Mbps | **175.57 Mbps (全场第 1)** | 140.47 Mbps |
| **4 并发 15s 聚合** | **300.20 Mbps** | 275.90 Mbps (0 报错) | 236.25 Mbps (受 250M 限速) |
| **10 MB 上行上传** | 23.55 Mbps | **28.36 Mbps (较 TUIC-Go +20.4%)** | **32.00 Mbps** |
| **VPS 峰值 / 停流 5s 内存** | 179.49 / 159.54 MiB | **88.57 / 48.11 MiB (-50.7%)** | 165.89 / 153.52 MiB |
| **VPS 单核 CPU 效率** | 13.75 ms/MB | **10.91 ms/MB (-20.6%)** | 16.76 ms/MB |

### 3. 晚高峰 Careful Resume 与 `initial_window` 调优效果

- **`initial_window` 三档阶梯实测**：将 `[backend.quiche.congestion_control]` 的 `initial_window` 从 `40500`（30 包）调优至 **`202500`**（150 包 @ 1350 B MSS）后，`10 MB` 突发提升 **+36.0%**（`32.14 → 43.70 Mbps`），`50 MB` 单流提升 **+19.3%**（`140.84 → 168.09 Mbps`），冷启动 `204` 降低 **-11.6%**；而进一步放大到 `337500`（250 包）反而在 `50 MB`（`-9.2%`）出现退化。
- **晚高峰 Careful Resume 全矩阵实测**：开启 `careful_resume` 并采用 **`jump_ratio = 0.70`**、**`enable_pacing = false`**、**`pacing_during_resume = true`** 与 **`skip_drain_on_success = true`** 后，晚高峰 `10 MB` 冷启突发均值从 `15.05 → 47.84 Mbps`（**+217.9%**，首轮 `56.44 Mbps`），`50 MB` 单流从 `49.78 → 95.13 Mbps`（**+91.1%**），`4×25 MB` 并发从 `86.85 → 182.83 Mbps`（**+110.5%**，峰值 **`200.01 Mbps`**），且 `fq dropped = 0`；而全程强开 `enable_pacing = true` 会导致吞吐跌至 `2.23–4.81 Mbps`。

完整对比表格与场景预设请参阅 [docs/TUNING_AND_BENCHMARKS.md](docs/TUNING_AND_BENCHMARKS.md)。

---

## 预编译产物选型指南

| 产物文件名 | 目标架构 / 指令集 | 适用场景 |
| :--- | :--- | :--- |
| **`tuic-server-linux-x86_64`** | 通用 `x86-64`（SSE2 基线） | 兼容性最强，适合未知宿主机指令集或跨平台通用迁移 |
| **`tuic-server-linux-x86_64-v3`** | `x86-64-v3`（AVX2、FMA、BMI2） | 现代 Intel（Haswell+）与 AMD（Excavator+/EPYC）VPS，加解密与并发性能最佳 |
| **`tuic-server-linux-x86_64-ivybridge`** | Intel Ivy Bridge+（SSE4.2、AVX、AES-NI；**不含 AVX2/FMA**） | 老一代 Ivy Bridge 架构宿主机（直接运行 `-v3` 会触发 `SIGILL` 非法指令崩溃） |
| **`tuic-server-linux-aarch64`** | ARM64（`aarch64`） | Oracle Ampere、AWS Graviton、树莓派 4/5 等 ARM64 服务器 |

> [!TIP]
> 部署前建议先在 VPS 执行 `lscpu | grep -E "Flags|Architecture"` 查看指令集：若支持 `avx2` 优先选 `linux-x86_64-v3`；若仅有 `avx` 与 `aes` 而无 `avx2` 请务必选择 `linux-x86_64-ivybridge`；不确定时选 `linux-x86_64`。

---

## 快速上手

### 方式一：使用预编译 Release 二进制（推荐）

1. **下载并校验二进制 SHA256**（以 `linux-x86_64-v3` 为例）：
   ```bash
   mkdir -p /tmp/tuic-release && cd /tmp/tuic-release
   # 从 GitHub Releases 下载 tuic-server-linux-x86_64-v3.tar.gz 与 SHA256SUMS.txt
   sha256sum -c SHA256SUMS.txt --ignore-missing
   tar -xzf tuic-server-linux-x86_64-v3.tar.gz
   sudo install -m 755 tuic-server /usr/local/bin/tuic-server
   sudo mkdir -p /etc/tuic
   tuic-server --version
   ```

2. **部署配置与内核调优**：
   - 复制 [`examples/config.turbo.toml`](examples/config.turbo.toml)（完整跨境优化预设）或 [`examples/config.minimal.toml`](examples/config.minimal.toml) 到 `/etc/tuic/config.toml`（`chmod 600`），替换 TLS 证书路径及 `[users]` UUID/密码。
   - 应用 [`examples/systemd/sysctl-quic.conf`](examples/systemd/sysctl-quic.conf) 中的 UDP 缓冲区与 `fq` 队列配置。
   - 部署 [`examples/systemd/tuic-server.service`](examples/systemd/tuic-server.service)（内置 `MALLOC_CONF` 2 秒归还内存页与 cgroup 护栏）：
     ```bash
     sudo systemctl daemon-reload
     sudo systemctl enable --now tuic-server
     sudo systemctl status tuic-server --no-pager
     ```

3. **配置客户端**：
   - **Mihomo / Clash Meta**：参考 [`examples/clients/mihomo.yaml`](examples/clients/mihomo.yaml)。
   - **iOS Shadowrocket（小火箭）**：参考 [`examples/clients/shadowrocket.conf`](examples/clients/shadowrocket.conf) 与 [docs/CLIENT_COMPATIBILITY.md](docs/CLIENT_COMPATIBILITY.md)（强烈建议添加 `UDP 8080 REJECT` 分流规则消除测速单向流风暴）。

### 方式二：从源码编译

**环境依赖（Ubuntu 22.04+ / Debian 12+）**：
```bash
sudo apt-get update && sudo apt-get install -y --no-install-recommends \
  clang llvm libclang-dev cmake perl pkg-config git ca-certificates binutils python3
```

**一键拉取、打补丁、单测并构建**：
```bash
git clone https://github.com/Annn305/tuic-turbo.git
cd tuic-turbo
bash scripts/build.sh
```

[`scripts/build.sh`](scripts/build.sh) 会自动拉取锁定上游提交、调用 [`scripts/apply_patches.py`](scripts/apply_patches.py) 审计并应用全部 9 份补丁、运行三仓回归单测、启用 `--features jemallocator` 编译 release 二进制，并通过 [`scripts/verify_binary.sh`](scripts/verify_binary.sh) 校验 GLIBC 版本与核心符号。

### 方式三：Google Colab 云端构建

直接打开 [`notebooks/build_tuic_server_colab.ipynb`](notebooks/build_tuic_server_colab.ipynb) 即可在云端完成全流程编译与门禁校验并下载成品。

---

## 延伸文档

- **[架构设计与源码剖析](docs/ARCHITECTURE.md)** — 深度拆解全部 9 份补丁的工程实现（`bbr_turbo`、`bbr2_turbo`、`recent_lost`、`stream_send_zc`、SJF 调度、Careful Resume 与畸形流单流隔离）。
- **[调优指南与压测数据](docs/TUNING_AND_BENCHMARKS.md)** — 完整脱敏压测表、`initial_window` 与 Careful Resume 实测矩阵、TOML 全字段说明及分场景预设。
- **[客户端兼容性指南](docs/CLIENT_COMPATIBILITY.md)** — iOS Shadowrocket `unknown command 193`、`ERR_STREAM_DATA_BLOCKED` 与内存飙升根因及双端联防方案，以及 Mihomo / `sing-box` 最佳实践。
- **[第三方声明](THIRD_PARTY_NOTICES.md)** — 上游项目 `Itsusinn/tuic`、`rust-proxy/wind` 与 `rust-proxy/quiche` 版权及许可说明。

---

## 开源协议

`TUIC v2.1.0-turbo` 基于 **GNU Affero General Public License v3.0 (AGPL-3.0)** 协议发布 —— 详情请参阅 [LICENSE](LICENSE) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
