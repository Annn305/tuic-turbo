<div align="center">

# TUIC v2.1.0-turbo

**基于 [`Itsusinn/tuic v2.1.0`](https://github.com/Itsusinn/tuic) 的开源模块化补丁集与弱网优化发行版**

[![Language](https://img.shields.io/badge/lang-English%20%7C%20%E7%AE%80%E4%BD%93%E4%B8%AD%E6%96%87-blue.svg)](README.md)
[![CI](https://github.com/Annn305/tuic-turbo/actions/workflows/ci.yml/badge.svg)](https://github.com/Annn305/tuic-turbo/actions/workflows/ci.yml)
[![Release](https://github.com/Annn305/tuic-turbo/actions/workflows/release.yml/badge.svg)](https://github.com/Annn305/tuic-turbo/actions/workflows/release.yml)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-orange.svg)](LICENSE)
[![Upstream Base](https://img.shields.io/badge/Upstream-Itsusinn%2Ftuic%20v2.1.0-informational.svg)](https://github.com/Itsusinn/tuic)

[English](README.md) · [简体中文](README.zh-CN.md) · [架构设计](docs/ARCHITECTURE.md) · [调优与压测](docs/TUNING_AND_BENCHMARKS.md) · [客户端兼容性](docs/CLIENT_COMPATIBILITY.md) · [第三方致谢与许可](THIRD_PARTY_NOTICES.md)

</div>

> [!NOTE]
> **尊重原作者与社区秩序声明**：`tuic-turbo` **绝非**对上游 TUIC 的恶意分叉或替代品，而是立足于 [`Itsusinn/tuic v2.1.0`](https://github.com/Itsusinn/tuic)（承接 [`EAimTY`](https://github.com/EAimTY) 原创 TUIC 协议）、[`rust-proxy/wind`](https://github.com/rust-proxy/wind) 与 [`rust-proxy/quiche`](https://github.com/rust-proxy/quiche) 锁定提交之上的**透明、可逐行审计的 9 份模块化 `.patch` 增强与自动化构建工具链**。如遇本增强版相关问题，请在本仓库提交 Issue，**切勿拿魔改版问题去打扰上游原作者**；本仓库所有通用修复（如 BBRv1 死代码、`sent_packets` 队头堵塞等）均开放供上游社区自由采纳。

---

## 核心痛点与 `v2.1.0-turbo` 解决方案全景

上游 `Itsusinn/tuic v2.1.0` 引入了 ECH、伪装、64 位传输统计等优秀工程重构，但在**普通非优化跨境线路（`~200 ms RTT`、`0.5%–3%` 晚高峰随机微丢包、ECMP 乱序）**与**轻量入门级 VPS（`1 vCPU / 512 MiB–1 GiB RAM`）**上直接运行原版 `quiche` 后端，会集中暴露四大痛点 —— `v2.1.0-turbo` 逐一给出了源码级根治方案：

| 原版 / 跨境链路痛点 | 底层根因 | `v2.1.0-turbo` 新版突破 | 实测量化收益 |
| :--- | :--- | :--- | :--- |
| **1. 普通丢包线路吞吐暴跌** | 原版 `v2.1.0` 移除 BBRv1 并将 `"bbr"` 指向 `bbr2_gcongestion`，遇 `0.5%–3%` 随机微丢包陷入**七环棘轮塌缩**（`1.5%` 丢包红线、巡航期丢 1 包砍 `30%`、`2000 ms` 锁死、`1 MSS` 爬坡）。 | 恢复并修复 **BBRv1 (`bbr`)**，新增 **`bbr_turbo`**（`ExtraAcked` + `0.5×BDP` 平滑 `ProbeRTT`），并彻底解锁 **`bbr2_turbo`** 七环死锁。 | 从 **`10–55 Mbps` 崩盘恢复至 `275–310+ Mbps`**；100 MB 单流暴涨 **`+36.7%`**（`164.85 Mbps`）。 |
| **2. 高延迟冷启动爬坡慢** | 每次新建连接从极小的 `10` 包初始窗口（`~13.5 KiB`）盲目起步，跨洋 `~200 ms` RTT 下需多轮握手才起速，网页/突发卡顿。 | 实证甜点 **`initial_window = 202500`**（`150` 包）+ **QUIC Careful Resume**（按 `(UUID, 子网)` 隔离缓存历史速率，带 RTT 校验与安全回退护栏）。 | 晚高峰 `10 MB` 冷启突发 **`+217.9%`**（`15.05 → 47.84 Mbps`，首轮 `56.44 Mbps`），4 并发 **`+110.5%`**。 |
| **3. 内存膨胀、OOM 与 `rc=56` 断流** | `LegacyRecovery::sent_packets` 队头 1 个 `time_lost` 包阻塞数万已确认包释放；`4 KiB` `SendBuf` 拷贝 + `glibc` 不还页导致小鸡 RSS 冲至 `115–180 MiB` 甚至撞上限断流。 | 拆分轻量 `recent_lost` + 懒惰 `shrink_to`，默认 `100000` 在途包上限、编译集成 **`jemallocator`**（`2s` 归还物理页）与 **`3:1` 非对称接收窗**。 | 峰值内存压降 **`24.9%–50.7%`**（`86–89 MiB`，停流 5s 自动回落至 **`~48 MiB`**）；**`0`** `memory.high`、**`0`** `rc=56`。 |
| **4. CPU 过载、短流卡顿与小火箭踢线** | 非零拷贝 `stream_send()` 堆碎片高；大文件下载饿死 `204`/DNS/TLS 首包；Shadowrocket 上传遇 `[0x05, 0xC1]` 畸形单向流连坐 `CONNECTION_CLOSE` 踢断全连接。 | **`stream_send_zc`** 全链路零拷贝 + **SJF 短流抢占调度**（`16/127/200`）+ **已认证连接单流 `STOP_SENDING` 隔离** + `1/3` 提前续窗。 | 单核 CPU 消耗 **`-41.2%`**（`16.87 → 9.92 ms/MB`）；满载 `204` P50 延迟 **`-30.3%`**；iOS 上传 **零连坐断连**。 |

---

## 技术选型深析：为什么选择 TUIC（UDP/QUIC）？适合“线路没那么好”的机子吗？

### 1. 为什么用 UDP（QUIC）协议而不用传统 TCP？
- **彻底消除跨流队头阻塞（HOL Blocking）**：传统 TCP 代理连接中只要丢失 1 个数据包，整条隧道内所有并发网页、API 和图片请求都必须原地卡住等重传；QUIC 基于 UDP 在传输层实现多流完全独立，单流丢包绝不连累其他流。
- **用户态拥塞控制与独立演进**：TCP 拥塞算法死绑在 VPS Linux 内核上（大量小厂、LXC 容器或旧版系统无法随意魔改最新 BBR / Careful Resume）；QUIC 将传输与拥塞引擎全量放在用户态，得以无门槛运行 `bbr_turbo`、`bbr2_turbo` 与 Careful Resume。
- **无缝连接迁移与原生 ECH**：支持手机 Wi-Fi ↔ 5G 切换、运营商 NAT 重绑定不断流（`disable_active_migration = false`），并原生内置 TLS 1.3 + Encrypted ClientHello（ECH）。

### 2. 为什么选择 `TUIC v2.1.0-turbo` 而不是 Hysteria 2（HY2）？
两者设计哲学截然不同，**客观对比各自强项、互为最佳拍档**：

| 对比维度 | `TUIC v2.1.0-turbo`（QUIC + BBR / Careful Resume） | `Hysteria 2`（QUIC + Brutal 恒定速率） |
| :--- | :--- | :--- |
| **拥塞哲学** | **遵循标准 BBR 与拥塞感知**：精准探测真实瓶颈带宽、遇真拥塞主动回退，不盲目超发浪费流量，对共享链路与 ISP 限速更友好。 | **Brutal 固定倍率强抢发包**：忽略传统丢包信号按设定上下行带宽强发；高估带宽会造成重传暴增且易触发部分地区 UDP QoS 针对。 |
| **吞吐侧重点** | **100 MB 单流全场第 1（`175.57 Mbps`）**，多流聚合稳定拉满带宽（`276–310+ Mbps`），无需人工猜着填限速值。 | **极速冷启动突发（`72.64 Mbps`）**与重度丢包下爆发力强，依赖准确填写 `up/down` 带宽上限。 |
| **VPS 内存与 CPU 开销** | **极致轻量**：峰值内存 **`88.57 MiB`**（停流回落 **`48.11 MiB`**），CPU 仅 **`10.91 ms/MB`**，`fq` 丢包为 `0`，极其省小鸡资源。 | **资源消耗明显更高**：实测内存 **`165.89 MiB`**、单核 CPU **`16.76 ms/MB`**（比 `v2.1.0-turbo` 多耗约 **53.6%** CPU）。 |
| **协议特征与隐蔽性** | 标准 HTTP/3 ALPN（`h3`）+ 原生 **ECH** + TLS 伪装，发包模型贴近常规 QUIC 流量。 | Salamander 混淆 + HTTP/3 伪装，Brutal 恒定速率发包流量轮廓相对显著。 |
| **推荐使用定位** | **日常全天候主力首选**：4K/8K 单线程流媒体、AI 编程/长连接开发、低配小内存 VPS、追求低风控高稳态场景。 | **晚高峰极端弱网搭档**：物理丢包严重（`>5%–8%`）导致常规拥塞控制全部退让时，作为强力突发备线。 |

### 3. 是不是对“线路没那么好”和“低配小机”更适应？
**是的！这正是 `TUIC v2.1.0-turbo` 诞生的核心使命（同时保持客观技术边界）：**
- **如果你用的是 CN2 GIA / IPLC 等接近零丢包的高端专线**：原版 TCP 或原版 TUIC 本来就能轻松跑满，新版主要带来更低的 CPU/内存占用和更快的冷启突发；
- **而如果你使用的是普通非优化跨境线路（例如普通 163 / 4837 / CMI / 绕道节点：特征是 `~200 ms` 高延迟 + `0.5%–3%` 晚高峰随机微丢包 + 路由乱序）以及低配轻量 VPS（`1 vCPU / 512 MiB–1 GiB RAM`）**：
  原版 `tuic v2.1.0` 在这种环境下极易发生 BBRv2 塌缩到 `10–55 Mbps`、小内存撞墙 OOM、`rc=56` 断流。`v2.1.0-turbo` 的全部 9 项补丁就是**专门针对普通线路小机调优的——抗微丢包、抗 ECMP 乱序、历史带宽热起步、低内存零拷贝榨干单核性能**，让普通机器也能跑出顺滑稳定、接近专线体验的单流与并发速度。
- **客观边界提示**：如果所在地区运营商在物理层对 UDP 实施**严苛阻断或一刀切 UDP 限速（如 UDP 被锁死在几 Mbps）**，任何 UDP 协议（包括 TUIC 与 HY2）都会受制于物理丢弃，此时建议配合 TCP 伪装链路（如 AnyTLS / Reality）作为兜底。

---

## 整体架构图与 9 份模块化补丁

```mermaid
flowchart LR
    Client["QUIC / TUIC 客户端<br/>(Mihomo / sing-box / Shadowrocket)"] -->|UDP + TLS 1.3 / ECH| Socket["UDP Socket<br/>(SO_RCVBUF/SNDBUF = 8 MiB)"]
    Socket --> Quiche["quiche / tokio-quiche<br/>• bbr (修复版) / bbr_turbo / bbr2_turbo<br/>• Careful Resume + 安全回退护栏<br/>• recent_lost + 懒惰 shrink_to<br/>• early_window_update (1/3 续窗)"]
    Quiche --> WindQuic["wind-quic (BridgeDriver)<br/>• 全链路零拷贝 stream_send_zc<br/>• SJF 优先级 (16 / 127 / 200)<br/>• 3:1 非对称接收窗<br/>• QuicheRecv Drop 回收"]
    WindQuic --> WindTuic["wind-tuic (Inbound)<br/>• 已认证畸形流单流隔离<br/>• CarefulResumeCache (UUID + 子网)"]
    WindTuic --> TuicServer["tuic-server v2.1.0-turbo<br/>• opt-level=3 + thin LTO + jemallocator<br/>• [backend.quiche.turbo] TOML 配置"]
```

### 9 份可独立审计模块化补丁清单

| 仓库 | 补丁文件 | 核心改造内容 |
| :--- | :--- | :--- |
| **`quiche`** | [`0001-bbrv1-and-bbr-turbo.patch`](patches/quiche/0001-bbrv1-and-bbr-turbo.patch) | 恢复 64 位 `delivered` 版 BBRv1，修复 `bbr_exit_recovery()` 死代码与 `bbr_init()` 双原生 Bug，新增 `bbr_turbo`（`ExtraAcked`、平滑 `ProbeRTT`、`<3%` 微丢包快通） |
| **`quiche`** | [`0002-bbr2-turbo.patch`](patches/quiche/0002-bbr2-turbo.patch) | 新增 `bbr2_turbo` 打破七环塌缩死锁（`loss_threshold=0.08`、`beta=0.15`、`800 ms` 冷却、`8 MSS` 起跳、4 槽带宽记忆、修复 `is_in_recovery()` 与动态 `mss`） |
| **`quiche`** | [`0003-transport-memory-flowcontrol.patch`](patches/quiche/0003-transport-memory-flowcontrol.patch) | `LegacyRecovery::recent_lost` 消除 `sent_packets` 队头堵塞 + 懒惰 `shrink_to`、`early_window_update`（1/3 续窗）、`enable_relaxed_loss_threshold` 与 `initial_packet_threshold` |
| **`quiche`** | [`0004-careful-resume.patch`](patches/quiche/0004-careful-resume.patch) | QUIC Careful Resume 状态机、恢复期临时 pacing、RTT 与丢包 Safe Retreat 安全回退护栏 |
| **`wind`** | [`0001-shadowrocket-uni-isolation-and-recv-cleanup.patch`](patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch) | 已认证连接单流 `STOP_SENDING`（`0x100`）隔离畸形流（防连坐断连）、`QuicheRecv::Drop` 与驱动层流配额清理闭环 |
| **`wind`** | [`0002-quiche-turbo-cc-zc-sjf-windows.patch`](patches/wind/0002-quiche-turbo-cc-zc-sjf-windows.patch) | `BridgeDriver::stream_send_zc` 零拷贝、SJF 流优先级（`16/127/200`）、6 种拥塞算法映射、3:1 接收窗、`SO_RCVBUF`/`SO_SNDBUF`、`TurboTuning` |
| **`wind`** | [`0003-careful-resume-cache-and-driver.patch`](patches/wind/0003-careful-resume-cache-and-driver.patch) | `CarefulResumeCache`（`(Uuid, ClientSubnet)` `/32` & `/64` 严格隔离，上限 `1024`）、`BridgeDriver` 快照采集与热起步集成 |
| **`tuic`** | [`0001-release-opt3-and-turbo-config.patch`](patches/tuic/0001-release-opt3-and-turbo-config.patch) | `opt-level = 3`、`lto = "thin"`、`512` 并发流、`100000` 在途包上限、暴露 `[backend.quiche.turbo]` 配置段 |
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

- **`initial_window` 三档阶梯实测**：将 `initial_window` 从 `40500`（30 包）调优至 **`202500`**（150 包 @ 1350 B MSS）后，`10 MB` 突发提升 **+36.0%**（`32.14 → 43.70 Mbps`），`50 MB` 单流提升 **+19.3%**（`140.84 → 168.09 Mbps`），冷启动 `204` 降低 **-11.6%**。
- **晚高峰 Careful Resume 全矩阵实测**：开启 `careful_resume`（`jump_ratio = 0.70`、`enable_pacing = false`、`pacing_during_resume = true`、`skip_drain_on_success = true`）后，晚高峰 `10 MB` 冷启突发均值提升 **+217.9%**（`15.05 → 47.84 Mbps`，首轮 `56.44 Mbps`），`50 MB` 单流提升 **+91.1%**（`49.78 → 95.13 Mbps`），`4×25 MB` 并发提升 **+110.5%**（`86.85 → 182.83 Mbps`，峰值 **`200.01 Mbps`**），且 `fq dropped = 0`。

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
   - 复制 [`examples/config.turbo.toml`](examples/config.turbo.toml) 或 [`examples/config.minimal.toml`](examples/config.minimal.toml) 到 `/etc/tuic/config.toml`（`chmod 600`），替换 TLS 证书路径及 `[users]` UUID/密码。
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

```bash
sudo apt-get update && sudo apt-get install -y --no-install-recommends \
  clang llvm libclang-dev cmake perl pkg-config git ca-certificates binutils python3

git clone https://github.com/Annn305/tuic-turbo.git
cd tuic-turbo
bash scripts/build.sh
```

[`scripts/build.sh`](scripts/build.sh) 会自动拉取锁定上游提交、调用 [`scripts/apply_patches.py`](scripts/apply_patches.py) 审计并应用全部 9 份补丁、运行三仓回归单测、启用 `--features jemallocator` 编译 release 二进制，并通过 [`scripts/verify_binary.sh`](scripts/verify_binary.sh) 校验 GLIBC 版本与核心符号。

### 方式三：Google Colab 云端构建

直接打开 [`notebooks/build_tuic_server_colab.ipynb`](notebooks/build_tuic_server_colab.ipynb) 即可在云端完成全流程编译与门禁校验并下载成品。

---

## 致谢原作者、社区秩序与开源协议

`TUIC v2.1.0-turbo` 的实现完全建立在开源代理与 QUIC 社区前辈的杰出成果之上，特此诚挚致谢：

- **[`EAimTY`](https://github.com/EAimTY)** — TUIC 协议与原始 Rust 项目创始作者。
- **[`Itsusinn/tuic`](https://github.com/Itsusinn/tuic)**（`v2.1.0`, commit `d1f0ca83`, `GPL-3.0`）— 上游核心维护者，持续推进了 ECH、HTTP/3 伪装与状态机工程化重构。
- **[`rust-proxy/wind`](https://github.com/rust-proxy/wind)**（`5ca876ae`, `AGPL-3.0`）与 **[`rust-proxy/quiche`](https://github.com/rust-proxy/quiche)**（`4a75e1e0`, `BSD-2-Clause`）— 提供了高性能异步 QUIC/TUIC 桥接框架及基于 [`cloudflare/quiche`](https://github.com/cloudflare/quiche) 的 `tokio-quiche` 传输引擎。
- **标准与算法理论来源** — Google BBR / BBRv2 研究与 IETF [`draft-ietf-tsvwg-careful-resume`](https://datatracker.ietf.org/doc/draft-ietf-tsvwg-careful-resume/) 草案规范。

### 社区秩序公约
1. **清晰区分、不越位**：本仓库定位为“基于上游的模块化补丁与构建分发方案”，所有功能明确标注来源，绝不混淆或取代上游原版声誉。
2. **Issue 边界自律**：如使用本仓库编译产物或开启 `[backend.quiche.turbo]` / Careful Resume 后遇到任何问题，**请优先向 [`Annn305/tuic-turbo`](https://github.com/Annn305/tuic-turbo/issues) 提交反馈，切勿把魔改版行为反馈给上游 `Itsusinn/tuic` 或 `rust-proxy` 维护者增加排查负担**。
3. **开源反哺与完全合规**：全部源码修改以透明 `.patch` 形式呈现，严格遵循 **GNU Affero General Public License v3.0 (AGPL-3.0)** 协议（[LICENSE](LICENSE)）与 [第三方声明](THIRD_PARTY_NOTICES.md)，欢迎上游或社区自由审计与借鉴通用修复。
