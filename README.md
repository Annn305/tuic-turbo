<div align="center">

# TUIC v2.1.0-turbo

**基于 [`Itsusinn/tuic v2.1.0`](https://github.com/Itsusinn/tuic) 的开源模块化补丁集与弱网跨境优化发行版**

[![Language](https://img.shields.io/badge/lang-%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87%20%7C%20English-blue.svg)](README.en.md)
[![CI](https://github.com/Annn305/tuic-turbo/actions/workflows/ci.yml/badge.svg)](https://github.com/Annn305/tuic-turbo/actions/workflows/ci.yml)
[![Release](https://github.com/Annn305/tuic-turbo/actions/workflows/release.yml/badge.svg)](https://github.com/Annn305/tuic-turbo/actions/workflows/release.yml)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-orange.svg)](LICENSE)
[![Upstream Base](https://img.shields.io/badge/Upstream-Itsusinn%2Ftuic%20v2.1.0-informational.svg)](https://github.com/Itsusinn/tuic)

[简体中文](README.md) · [English](README.en.md) · [架构设计](docs/ARCHITECTURE.zh-CN.md) · [调优与压测](docs/TUNING_AND_BENCHMARKS.zh-CN.md) · [客户端兼容性](docs/CLIENT_COMPATIBILITY.zh-CN.md) · [第三方致谢与许可](THIRD_PARTY_NOTICES.md)

</div>

> [!NOTE]
> **尊重原作者与社区秩序声明**：`tuic-turbo` **绝非**恶意分叉，更无意取代上游原版。它是一套立足于 [`Itsusinn/tuic v2.1.0`](https://github.com/Itsusinn/tuic)（`d1f0ca83`，承接 [`EAimTY`](https://github.com/EAimTY) 原创 TUIC 协议）、[`rust-proxy/wind`](https://github.com/rust-proxy/wind)（`5ca876ae`）与 [`rust-proxy/quiche`](https://github.com/rust-proxy/quiche)（`4a75e1e0`，衍生自 [`cloudflare/quiche`](https://github.com/cloudflare/quiche)）锁定提交之上的**透明、可逐行审计的 9 份模块化 `.patch` 补丁集与构建工具链**。如使用本发行版产物或 `[backend.quiche.turbo]` 遇到问题，**请在本仓库提交 Issue，切勿拿魔改版问题去打扰上游原作者**；本仓库遵循 `AGPL-3.0` 完全合规开源，所有通用修复均欢迎上游社区自由采纳。

---

## 核心痛点与 `v2.1.0-turbo` 根治方案

上游 `Itsusinn/tuic v2.1.0` 带来了 ECH（加密客户端问候）、HTTP/3 伪装、64 位传输统计等重要工程重构。但一旦把它部署到**普通跨境线路（`~200 ms RTT`、晚高峰 `0.5%–3%` 随机微丢包、ECMP 路径乱序）**和**低配小内存 VPS（`1 vCPU / 512 MiB–1 GiB RAM`）**上，原版 `quiche` 后端就会集中暴露出四大顽疾 —— `v2.1.0-turbo` 从源码底层逐一予以根治：

| 原版 / 跨境链路痛点 | 底层症结（为什么会卡、会慢、会断） | `v2.1.0-turbo` 源码级根治方案 | 实测量化收益 |
| :--- | :--- | :--- | :--- |
| **1. 普通丢包线路吞吐塌缩** | 原版 `v2.1.0` 移除了 BBRv1，把 `"bbr"` 悄悄指向了 `bbr2_gcongestion`。在 `0.5%–3%` 随机微丢包下它会陷入**七环棘轮塌缩**（`1.5%` 丢包红线、巡航期丢 1 包直接砍 `30%`、锁死 `2000 ms` 不探测、只敢 `1 MSS` 爬坡），像单向棘轮一样越降越死。 | 恢复并修复 **BBRv1 (`bbr`)**，新增跨洋专调 **`bbr_turbo`**（`ExtraAcked` 聚合补偿 + `0.5×BDP` 平滑 `ProbeRTT`），并彻底打通 **`bbr2_turbo`** 七环死锁。 | 从 **`10–55 Mbps` 崩盘恢复至 `275–310+ Mbps`**；100 MB 单流暴涨 **`+36.7%`**（`164.85 Mbps`）。 |
| **2. 高延迟冷启动爬坡慢** | 每次新建 QUIC 连接都从区区 `10` 个包（`~13.5 KiB`）的初始窗口摸黑起步，在 `~200 ms` 跨洋高延迟下要来回多轮握手才能起速，开网页和短突发明显发滞。 | 实测甜点 **`initial_window = 202500`**（`150` 包）+ **QUIC Careful Resume“历史速率热起步”**（按 `(UUID, 客户端子网)` 严格隔离缓存历史带宽，附带 RTT 校验与安全回退护栏）。 | 晚高峰 `10 MB` 冷启突发 **`+217.9%`**（`15.05 → 47.84 Mbps`，首轮冲至 `56.44 Mbps`），4 并发 **`+110.5%`**。 |
| **3. 内存膨胀、OOM 与 `rc=56` 断流** | `LegacyRecovery::sent_packets` 队列只要队头卡住 1 个 `time_lost` 包，后面数万个已确认包就全部释放不掉；叠加 `4 KiB` `SendBuf` 反复拷贝和 `glibc` 占用内存不归还，小机 RSS 飙至 `115–180 MiB` 触发 OOM 甚至撞上限断流（`rc=56`）。 | 拆分轻量 `recent_lost` 队列 + 懒惰 `shrink_to` 缩容、`max_outstanding_sent_packets = 100000`、集成 **`jemallocator`**（**停流 2 秒自动归还物理内存**）与 **`3:1` 非对称接收窗**。 | 峰值内存直降 **`24.9%–50.7%`**（`86–89 MiB`，停流 5 秒回落至 **`~48 MiB`**）；**`0`** `memory.high`、**`0`** `rc=56`。 |
| **4. CPU 过载、短流卡顿与小火箭连坐踢线** | 非零拷贝 `stream_send()` 制造大量堆碎片；大流量下载饿死 `204` 探针/DNS/TLS 握手；iOS Shadowrocket 上传并发高时偶发 `[0x05, 0xC1]` 畸形单向流，原版直接 `CONNECTION_CLOSE` **连坐踢断全连接所有正常会话**。 | **`stream_send_zc`** 全链路零拷贝 + **SJF 短流抢占调度**（`16/127/200`）+ **已认证连接单流 `STOP_SENDING` 隔离** + `1/3` 提前续窗（`early_window_update`）。 | 单核 CPU 消耗 **`-41.2%`**（`16.87 → 9.92 ms/MB`）；满载 `204` P50 延迟 **`-30.3%`**（`800.4 → 557.5 ms`）；iOS 上传 **零连坐踢线**。 |

---

## 选型深析：为什么用 TUIC（UDP/QUIC）？与 Hysteria 2 如何取舍？

### 1. 为什么用 UDP（QUIC）而不用传统 TCP？
- **彻底消除跨流队头阻塞（HOL Blocking）**：传统 TCP 代理连接中，只要网络上丢了 1 个数据包，整条隧道里所有复用的网页、API 和图片请求都要原地停下来等它重传；QUIC 基于 UDP 在传输层将多条流完全独立，单条流丢包绝不会拖累其他流，页面交互与视频拖动更跟手。
- **用户态拥塞控制，摆脱 VPS 内核束缚**：TCP 拥塞算法死绑在宿主机 Linux 内核里，大量低价 KVM、LXC 容器或老系统既换不了新内核，也跑不了前沿拥塞算法；QUIC 把完整的拥塞控制与丢包恢复引擎全部放在用户态，只要跑起 `tuic-server` 就能直接用上 `bbr_turbo`、`bbr2_turbo` 和 Careful Resume。
- **无缝连接迁移与原生 ECH**：手机在 Wi-Fi 与 5G/LTE 之间切换、或者运营商 NAT 映射变更时会话不断流（`disable_active_migration = false`），同时在握手层原生支持 TLS 1.3 与 Encrypted ClientHello（ECH）。

### 2. 为什么主力用 `TUIC v2.1.0-turbo` 而不是 Hysteria 2（HY2）？
两者并非“谁淘汰谁”，而是设计取向截然不同的**互为拍档**：

| 对比维度 | `TUIC v2.1.0-turbo`（QUIC + BBR / Careful Resume） | `Hysteria 2`（QUIC + Brutal 恒定速率） |
| :--- | :--- | :--- |
| **拥塞控制哲学** | **遵循标准 BBR 与拥塞感知**：动态探测真实瓶颈带宽、遇真拥塞主动让步，不盲目超发浪费 VPS 流量，对共享带宽与运营商 UDP QoS 更友好。 | **Brutal 固定速率强行发包**：无视丢包信号按设定上下行带宽硬发；带宽填高了不仅重传飙升浪费流量，在敏感线路也更容易触发 UDP QoS 针对。 |
| **吞吐表现侧重** | **100 MB 单流 `175.57 Mbps` 全场第 1**，多流并发同样稳定拉满（`276–310+ Mbps`），省去手动猜测限速值的烦恼。 | **冷启动突发最强（`72.64 Mbps`）**、重度丢包下抢带宽能力突出，但高度依赖准确配置 `up/down` 速率上限。 |
| **小机资源开销** | **极其省资源**：峰值内存仅 **`88.57 MiB`**（停流 5 秒回落至 **`48.11 MiB`**），CPU 仅 **`10.91 ms/MB`**，`fq` 丢包为 `0`，专为 `1 vCPU / 512 MiB–1 GiB` 小鸡打造。 | **资源消耗明显偏高**：同场实测峰值内存 **`165.89 MiB`**、单核 CPU **`16.76 ms/MB`**（比 `v2.1.0-turbo` 多耗约 **53.6%** 的 CPU）。 |
| **隐蔽性与特性** | 原生 **ECH** + 标准 HTTP/3 ALPN（`h3`）+ TLS 伪装，发包节奏贴近正常 QUIC 浏览器流量。 | Salamander 混淆 + HTTP/3 伪装，Brutal 恒定速率在部分时段流量轮廓更显著。 |
| **最佳使用定位** | **全天候主力首选**：4K/8K 高码率单流视频、AI IDE 长连接、低配小内存 VPS，以及追求省流量与低风控稳态的日常场景。 | **极端弱网强力备线**：当晚高峰物理丢包极高（如 `>5%–8%`）导致常规 BBR 算法退让过多时，切换 HY2 暴力突发兜底。 |

### 3. 对“线路没那么好”和低配机子真的更有帮助吗？
**是的！这正是 `TUIC v2.1.0-turbo` 9 份补丁的主战场（同时必须说清客观物理边界）：**
- **CN2 GIA / IPLC 等近乎零丢包的优质专线**：原版 TCP 和原版 TUIC 本身就能轻松跑满，新版主要帮你省下一截 CPU/内存开销，并靠 Careful Resume 让冷启首包更快。
- **普通 163 / 4837 / CMI / 绕道跨境线路 + `1 vCPU / 512 MiB–1 GiB` 低配小鸡**：恰恰是这种“延迟 `~200 ms`、晚高峰微丢包 `0.5%–3%`、偶发 ECMP 乱序、内存抠搜”的机器，在原版 `tuic v2.1.0` 下最容易出现 BBRv2 锁死 `10–55 Mbps`、OOM 和 `rc=56` 断流。`v2.1.0-turbo` 的全部改造正是围绕**微丢包容忍、乱序放宽、历史带宽热起步、零拷贝与 2 秒内存归还**展开，让普通线路小机也能稳定跑出接近专线的流畅体感。
- **诚实的物理边界**：如果所在地区运营商在防火墙或物理层直接**彻底封堵 UDP 或一刀切把 UDP 限死在极低速率**，任何 UDP 协议（包括 TUIC 与 Hysteria 2）都无法绕过物理丢包 —— 这类场景建议搭配 AnyTLS、Reality 等 TCP 协议作为备用链路。

---

## 系统架构与 9 份模块化补丁

```mermaid
flowchart LR
    Client["QUIC / TUIC 客户端<br/>(Mihomo / sing-box / Shadowrocket)"] -->|UDP + TLS 1.3 / ECH| Socket["UDP Socket<br/>(SO_RCVBUF/SNDBUF = 8 MiB)"]
    Socket --> Quiche["quiche / tokio-quiche<br/>• bbr (修复版) / bbr_turbo / bbr2_turbo<br/>• Careful Resume + 安全回退护栏<br/>• recent_lost + 懒惰 shrink_to<br/>• early_window_update (1/3 续窗)"]
    Quiche --> WindQuic["wind-quic (BridgeDriver)<br/>• 全链路零拷贝 stream_send_zc<br/>• SJF 短流优先 (16 / 127 / 200)<br/>• 3:1 非对称接收窗<br/>• QuicheRecv Drop 回收"]
    WindQuic --> WindTuic["wind-tuic (Inbound)<br/>• 已认证畸形流单流隔离<br/>• CarefulResumeCache (UUID + 子网)"]
    WindTuic --> TuicServer["tuic-server v2.1.0-turbo<br/>• opt-level=3 + thin LTO + jemallocator<br/>• [backend.quiche.turbo] TOML 配置"]
```

### 9 份可逐行审计模块化补丁清单

| 上游仓库 | 补丁文件 | 核心改造内容 |
| :--- | :--- | :--- |
| **`quiche`** | [`0001-bbrv1-and-bbr-turbo.patch`](patches/quiche/0001-bbrv1-and-bbr-turbo.patch) | 恢复适配 64 位 `delivered` 的 BBRv1，修复 `bbr_exit_recovery()` 死代码与 `bbr_init()` 哨兵/零 pacing 原生 Bug，新增 `bbr_turbo`（`ExtraAcked`、平滑 `0.5×BDP` `ProbeRTT`、`<3%` 微丢包快通） |
| **`quiche`** | [`0002-bbr2-turbo.patch`](patches/quiche/0002-bbr2-turbo.patch) | 打破 `bbr2_gcongestion` 七环棘轮塌缩（`loss_threshold=0.08`、`beta=0.15`、`800 ms` 冷却、`8 MSS` 步进、4 槽带宽记忆、修复 `is_in_recovery()` 与动态 `mss`） |
| **`quiche`** | [`0003-transport-memory-flowcontrol.patch`](patches/quiche/0003-transport-memory-flowcontrol.patch) | `LegacyRecovery::recent_lost` 消除 `sent_packets` 队头堵塞 + 懒惰 `shrink_to`、`early_window_update`（1/3 续窗）、`enable_relaxed_loss_threshold` 与 `initial_packet_threshold` |
| **`quiche`** | [`0004-careful-resume.patch`](patches/quiche/0004-careful-resume.patch) | QUIC Careful Resume 状态机、恢复期临时 `pacing_during_resume` 覆盖、RTT 校验与丢包 Safe Retreat 安全回退护栏 |
| **`wind`** | [`0001-shadowrocket-uni-isolation-and-recv-cleanup.patch`](patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch) | 已认证连接遇到畸形流时仅通过单流 `STOP_SENDING`（`0x100`）隔离（防连坐全连接断开），以及 `QuicheRecv::Drop` 驱动层流配额清理闭环 |
| **`wind`** | [`0002-quiche-turbo-cc-zc-sjf-windows.patch`](patches/wind/0002-quiche-turbo-cc-zc-sjf-windows.patch) | `BridgeDriver::stream_send_zc` 零拷贝、自适应 SJF 流优先级（`16/127/200`）、6 种拥塞算法映射、3:1 非对称接收窗、`SO_RCVBUF`/`SO_SNDBUF`、`TurboTuning` |
| **`wind`** | [`0003-careful-resume-cache-and-driver.patch`](patches/wind/0003-careful-resume-cache-and-driver.patch) | `CarefulResumeCache`（`(Uuid, ClientSubnet)` `/32` & `/64` 租户严格隔离，上限 `1024`）、`BridgeDriver` 快照采集与热起步集成 |
| **`tuic`** | [`0001-release-opt3-and-turbo-config.patch`](patches/tuic/0001-release-opt3-and-turbo-config.patch) | `[profile.release]` 切换 `opt-level = 3` + `lto = "thin"`、并发流提至 `512`、在途包上限 `100000`、暴露 `[backend.quiche.turbo]` 配置段 |
| **`tuic`** | [`0002-careful-resume-config.patch`](patches/tuic/0002-careful-resume-config.patch) | 暴露 `[backend.quiche.turbo.careful_resume]` TOML 配置并通过 `#[serde(deny_unknown_fields)]` 严格防误配 |

完整源码级机制解析请参阅 [docs/ARCHITECTURE.zh-CN.md](docs/ARCHITECTURE.zh-CN.md)。

---

## 核心实测数据亮点

以下数据均采集自 **Cross-Ocean VPS（1 vCPU, 1 GiB RAM, Debian 12，启用 Linux `fq` 队列）** 与 **Residential Broadband（下行 ~300 Mbps / 上行 ~50 Mbps，RTT ~200 ms）** 之间的**首尾双锚点穿插盲测**（基准节点在首轮与末轮各跑一次以消除时段波动）：

### 1. 同协议代际对比（5 轮穿插 A/B 盲测）

| 测试指标 | 原版基准 TUIC (Clean `quiche` v2) | `v2.1.0-turbo` (`bbr`) | `v2.1.0-turbo` (`bbr2_turbo`) |
| :--- | ---: | ---: | ---: |
| **100 MB 单流下载** | 120.63 Mbps | **164.85 Mbps (+36.7%)** | 141.65 Mbps (+17.4%) |
| **4 并发 15s 聚合** | 265.58 Mbps | **310.38 Mbps (+16.9%)** | **307.98 Mbps (+16.0%)** |
| **满载 `204` P50 延迟 (SJF)** | 800.4 ms | **557.5 ms (-30.3%)** | 742.8 ms (-7.2%) |
| **VPS 峰值内存 (RSS)** | 114.99 MiB | **86.36 MiB (-24.9%)** | 105.34 MiB (-8.4%) |
| **VPS 单核 CPU 开销** | 16.87 ms/MB | **9.92 ms/MB (-41.2%)** | **9.63 ms/MB (-42.9%)** |
| **`memory.high` 触警次数** | 均值 2.5 次（最高 5 次） | **0** | **0** |

### 2. 跨协议横向对比（4 轮首尾锚点盲测）

| 测试指标 | `TUIC-Go (sing-box)` | `TUIC v2.1.0-turbo (bbr)` | `Hysteria 2 (250/50 Mbps 限速)` |
| :--- | ---: | ---: | ---: |
| **10 MB 冷启突发** | 24.90 Mbps | **37.63 Mbps (较 TUIC-Go +51.1%)** | **72.64 Mbps** |
| **100 MB 单流持续** | 145.86 Mbps | **175.57 Mbps (全场第 1)** | 140.47 Mbps |
| **4 并发 15s 聚合** | **300.20 Mbps** | 275.90 Mbps (0 报错) | 236.25 Mbps (受 250M 限速) |
| **10 MB 上行上传** | 23.55 Mbps | **28.36 Mbps (较 TUIC-Go +20.4%)** | **32.00 Mbps** |
| **VPS 峰值 / 停流 5s 内存** | 179.49 / 159.54 MiB | **88.57 / 48.11 MiB (-50.7%)** | 165.89 / 153.52 MiB |
| **VPS 单核 CPU 开销** | 13.75 ms/MB | **10.91 ms/MB (-20.6%)** | 16.76 ms/MB |

### 3. 晚高峰 Careful Resume 与 `initial_window` 调优效果

- **`initial_window` 三档实测**：将 `initial_window` 从 `40500`（30 包）调至 **`202500`**（150 包 @ 1350 B MSS）后，`10 MB` 突发提速 **+36.0%**（`32.14 → 43.70 Mbps`），`50 MB` 单流提速 **+19.3%**（`140.84 → 168.09 Mbps`），冷启 `204` 延迟降低 **-11.6%**。
- **晚高峰 Careful Resume 全矩阵实测**：开启 `careful_resume`（`jump_ratio = 0.70`、`enable_pacing = false`、`pacing_during_resume = true`、`skip_drain_on_success = true`）后，晚高峰 `10 MB` 冷启突发均值暴涨 **+217.9%**（`15.05 → 47.84 Mbps`，首轮 `56.44 Mbps`），`50 MB` 单流提速 **+91.1%**（`49.78 → 95.13 Mbps`），`4×25 MB` 并发提速 **+110.5%**（`86.85 → 182.83 Mbps`，峰值 **`200.01 Mbps`**），且 `fq dropped = 0`。

完整矩阵数据与三套开箱配置预设请参阅 [docs/TUNING_AND_BENCHMARKS.zh-CN.md](docs/TUNING_AND_BENCHMARKS.zh-CN.md)。

---

## 预编译产物选型指南（4 档指令集）

| 产物文件名 | 目标架构 / 指令集 | 适用场景 |
| :--- | :--- | :--- |
| **`tuic-server-linux-x86_64`** | 通用 `x86-64`（SSE2 基线） | 兼容性最强，适合未知宿主机指令集或跨主机通用迁移 |
| **`tuic-server-linux-x86_64-v3`** | `x86-64-v3`（AVX2、FMA、BMI2） | 现代 Intel（Haswell+）与 AMD（Excavator+/EPYC）VPS，加解密与转发吞吐最优 |
| **`tuic-server-linux-x86_64-ivybridge`** | Intel Ivy Bridge+（SSE4.2、AVX、AES-NI；**不含 AVX2/FMA**） | 老一代 Xeon E5 v2 / Ivy Bridge 宿主机（**切勿运行 `-v3`，否则会触发 `SIGILL` 非法指令崩溃**） |
| **`tuic-server-linux-aarch64`** | ARM64（`aarch64`） | Oracle Ampere、AWS Graviton、树莓派 4/5 等 ARM64 实例 |

> [!TIP]
> 部署前请先在 VPS 执行 `lscpu | grep -E "Flags|Architecture"` 查看 CPU 指令集：支持 `avx2` 优先选 `linux-x86_64-v3`；若只看到 `avx` 和 `aes` 而**没有 `avx2`**（常见于老 Intel Ivy Bridge 宿主机），请务必选择 `linux-x86_64-ivybridge` 以免 `SIGILL` 崩溃；拿不准时直接用通用版 `linux-x86_64`。

---

## 快速上手

### 方式一：直接下载预编译 Release 二进制（推荐）

1. **下载并校验 SHA256**（以 `linux-x86_64-v3` 为例）：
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
   - 复制 [`examples/config.turbo.toml`](examples/config.turbo.toml) 或 [`examples/config.minimal.toml`](examples/config.minimal.toml) 到 `/etc/tuic/config.toml`（`chmod 600`），替换 TLS 证书路径与 `[users]` UUID/密码。
   - 应用 [`examples/systemd/sysctl-quic.conf`](examples/systemd/sysctl-quic.conf) 中的 UDP 缓冲区与 `fq` 队列配置。
   - 部署 [`examples/systemd/tuic-server.service`](examples/systemd/tuic-server.service)（内置 `MALLOC_CONF` 2 秒归还内存页与 `MemoryHigh`/`MemoryMax` cgroup 护栏）：
     ```bash
     sudo systemctl daemon-reload
     sudo systemctl enable --now tuic-server
     sudo systemctl status tuic-server --no-pager
     ```

3. **配置客户端防坑指南**：
   - **Mihomo / Clash Meta**：参考 [`examples/clients/mihomo.yaml`](examples/clients/mihomo.yaml)。
   - **iOS Shadowrocket（小火箭）**：参考 [`examples/clients/shadowrocket.conf`](examples/clients/shadowrocket.conf) 与 [docs/CLIENT_COMPATIBILITY.zh-CN.md](docs/CLIENT_COMPATIBILITY.zh-CN.md)（强烈建议开启 `UDP 8080 REJECT` 规则消除测速单向流风暴，大并发上传场景建议将窗口放宽至 `16M/24M` + `8M/16M`）。

### 方式二：本地从源码编译

```bash
sudo apt-get update && sudo apt-get install -y --no-install-recommends \
  clang llvm libclang-dev cmake perl pkg-config git ca-certificates binutils python3

git clone https://github.com/Annn305/tuic-turbo.git
cd tuic-turbo
bash scripts/build.sh
```

[`scripts/build.sh`](scripts/build.sh) 会自动拉取锁定上游提交、调用 [`scripts/apply_patches.py`](scripts/apply_patches.py) 审计并应用全部 9 份补丁、运行三仓回归单元测试、启用 `--features jemallocator` 编译 release 二进制，并通过 [`scripts/verify_binary.sh`](scripts/verify_binary.sh) 校验 GLIBC 兼容性与核心符号。

### 方式三：Google Colab 云端一键构建

直接打开 [`notebooks/build_tuic_server_colab.ipynb`](notebooks/build_tuic_server_colab.ipynb)，即可在云端完成全流程编译与门禁校验并打包下载。

---

## 致谢原作者、社区秩序与开源协议

`TUIC v2.1.0-turbo` 的一切能力均建立在开源代理与 QUIC 社区前辈的杰出成果之上，特此诚挚致谢：

- **[`EAimTY`](https://github.com/EAimTY)** — TUIC 协议与原始 Rust 实现的创始作者。
- **[`Itsusinn/tuic`](https://github.com/Itsusinn/tuic)**（`v2.1.0`, commit `d1f0ca83`, `GPL-3.0`）— 上游 `tuic-server` 维护者，主导推进了 ECH、HTTP/3 伪装、64 位统计与状态机工程重构。
- **[`rust-proxy/wind`](https://github.com/rust-proxy/wind)**（`5ca876ae`, `AGPL-3.0`）与 **[`rust-proxy/quiche`](https://github.com/rust-proxy/quiche)**（`4a75e1e0`, `BSD-2-Clause`）— 提供了高性能异步 QUIC/TUIC 桥接框架及基于 [`cloudflare/quiche`](https://github.com/cloudflare/quiche) 的 `tokio-quiche` 传输引擎。
- **IETF 与学术理论基石** — Google BBR / BBRv2 拥塞控制研究以及 IETF [`draft-ietf-tsvwg-careful-resume`](https://datatracker.ietf.org/doc/draft-ietf-tsvwg-careful-resume/) 草案规范。

### 社区秩序公约
1. **尊重上游、清晰界定**：本仓库定位为“基于上游的透明模块化补丁与构建分发工具链”，所有能力均标注清晰出处，绝不混淆或取代上游原版声誉。
2. **Issue 边界自律**：如使用本仓库产物或开启 `[backend.quiche.turbo]` / Careful Resume 后遇到问题，**请在本仓库 [`Annn305/tuic-turbo/issues`](https://github.com/Annn305/tuic-turbo/issues) 反馈，切勿去打扰上游 `Itsusinn/tuic` 或 `rust-proxy` 维护者**（除非你已在未打补丁的原版提交上复现出相同问题）。
3. **AGPL-3.0 完全合规与反哺**：全部改动以透明 `.patch` 形式公开，遵循 **GNU Affero General Public License v3.0 (AGPL-3.0)**（[`LICENSE`](LICENSE)）与 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)，欢迎上游自由审计与采纳其中任何通用修复。
