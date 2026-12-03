# 客户端兼容性与调优指南（`TUIC v2.1.0-turbo`）

[← 返回简体中文主页](../README.md) · [English](../README.en.md) · [English Compatibility](CLIENT_COMPATIBILITY.md) · [架构设计](ARCHITECTURE.zh-CN.md) · [调优与压测](TUNING_AND_BENCHMARKS.zh-CN.md)

---

## 1. iOS Shadowrocket（小火箭）

在跨洋链路下使用 iOS Shadowrocket 进行高并发上传测速时，原版 TUIC 服务端容易暴露出两种截然不同的断连故障。`TUIC v2.1.0-turbo` 在传输层与协议层同时根治了这两类问题，并配合简洁的客户端规则实现完全稳定。

### 1.1 `open uni stream` 洪泛与 `[0x05, 0xC1]`（`unknown command 193`）

#### 问题根因
- 在 `udp_relay_mode = native` 模式下，TUIC v5 会把 UDP 数据包封装进 QUIC `DATAGRAM` 帧（RFC 9221）并附加额外协议头（`2 B` 帧头 + `8 B` 元数据 + 可变长目标地址）。当大体积 UDP 测速探针包（例如 Speedtest `UDP 8080` 探测包）超出链路 `max_datagram_payload_size` 或对端长时间无回包（`receive => 0`）时，Shadowrocket 会回退为**每个包单独开启一条单向 QUIC 流（`open uni stream`）**——实测每 5 秒即可轰炸出 **139–346 条单向流**。
- 在高并发 TCP 上传打满带宽的极限压力下，Shadowrocket 偶发会发出畸形的单向流前缀 `[0x05, 0xC1]`（`0x05` 为 TUIC v5 版本号，而 `0xC1` 即十进制 `193`，不属于合法的 `CommandTag 0..=4`）。
- 上游 `wind-tuic`（`route_non_tuic`）与 `sing-box` 都会将 `[0x05, 0xC1]` 判定为整条连接级别的致命协议错误并立即下发 `CONNECTION_CLOSE`，**直接连坐踢断该连接上全部 50+ 条正在正常传输的 TCP 流**。

#### 双端修复方案
1. **服务端根治（已内置于 `v2.1.0-turbo`）**：
   - [`patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch`](../patches/wind/0001-shadowrocket-uni-isolation-and-recv-cleanup.patch) 对已经完成认证的连接启用单流隔离机制：遇到畸形流时仅发送单流级别的 `STOP_SENDING`（`TUIC_ERR_MALFORMED_STREAM = 0x100`）并输出限频警告日志（`ignoring malformed stream on authenticated TUIC connection`，每 5 秒最多 1 条 `warn!`），**只要未触发恶意滥用熔断阈值（`2000` 条畸形流），绝不关闭整条 QUIC 连接**。
   - `QuicheRecv::Drop` 会在提前丢弃流时主动发送 `STOP_SENDING` 并回收 `BridgeDriver::streams` 映射表；同时 [`patches/tuic/0001-release-opt3-and-turbo-config.patch`](../patches/tuic/0001-release-opt3-and-turbo-config.patch) 将默认 `max_concurrent_uni_streams` 提升至 **`512`**。
2. **客户端建议规则**：
   - 在 Shadowrocket 配置文件顶部添加一条本地 `REJECT` 规则（详见 [`examples/clients/shadowrocket.conf`](../examples/clients/shadowrocket.conf)），在本地直接拦截无应答的 `UDP 8080` 测速探针，避免其穿透到服务端制造大量无效 QUIC 单向流：
     ```ini
     AND,((PROTOCOL,UDP),(DEST-PORT,8080)),REJECT
     ```
   - 如果你日常需要使用正常的外部 UDP 8080 业务，可将规则收窄到 `DOMAIN-KEYWORD,speedtest` / `DOMAIN-KEYWORD,ookla`。

---

### 1.2 上传报错 `ERR_STREAM_DATA_BLOCKED` 与 iOS 内存压力

#### 问题根因
- 在上下行严重不对称的家宽链路上（例如上行 ~50 Mbps、RTT ~180–200 ms，真实 BDP 仅约 `~1.1–1.25 MiB`），Shadowrocket 底层 `ngtcp2` BBR 发送端可能以 ~100 Mbps 的本地速度从 iOS TUN 网卡吞入待发 TCP 数据（远高于广域网上行排空速度），导致 iOS Network Extension（NE）内存迅速冲破 `100–110 MB`（触发系统 `critical` 内存压力）。
- 当本地 UDP 缓冲区触发 `No buffer space available`（`ENOBUFS`）或单流用尽 `max_stream_data` 额度时，`ngtcp2` 会返回 `NGTCP2_ERR_STREAM_DATA_BLOCKED`。合规的 QUIC 客户端通常只暂停当前流等待 `MAX_STREAM_DATA` 续窗即可，但 Shadowrocket 会把 `ERR_STREAM_DATA_BLOCKED` 视为致命写错误并直接关闭整条 TUIC 复用会话。
- **为什么调小服务端接收窗口反而会让问题恶化**：人为把服务端接收窗口调小（如 `256 KiB–512 KiB`）或降低读取速度，只会迫使 Shadowrocket *更快*撞上流控上限并更早触发 `ERR_STREAM_DATA_BLOCKED`。

#### 双端缓解与调优方案
1. **服务端窗口配比 + 提前续窗**：
   - `TUIC v2.1.0-turbo` 默认采用 **`3:1` 非对称接收窗口**（连接级 `6 MiB / 12 MiB`、单流 `2 MiB / 4 MiB`），防止单条大上传流饿死连接全局 `MAX_DATA`，并默认开启 **`early_window_update = true`**（窗口消耗达 1/3 时即提前下发 `MAX_DATA` / `MAX_STREAM_DATA`，而非原版的 1/2）。
   - 如果你的 iOS Shadowrocket 用户需要高频跑大并发上传测速，且在 `2M/4M` 流窗口下仍偶发 `ERR_STREAM_DATA_BLOCKED`，请按如下配置将 `[backend.quiche]` 窗口放宽至 **连接级 `16 MiB / 24 MiB` + 单流 `8 MiB / 16 MiB`**：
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
     *（已在生产实测中验证：16 并发 iOS 上传测速全程零 `ERR_STREAM_DATA_BLOCKED` 断连，同时服务端 RSS 内存保持平稳。）*

2. **客户端 iOS 设置与节点 URI 建议**：
   - **开启内存压力监测**：务必打开 Shadowrocket 的 **设置 → 内存压力监测（Memory Pressure Monitor）**，防止 iOS NE 扩展突破系统内存上限被杀进程。
   - **精简常驻内存开销**：裁剪体积过大的远程分流规则集，并关闭非必要的 HTTPS MITM 解密。
   - **Shadowrocket TUIC 节点 URI 示例**：
     ```text
     tuic://00000000-0000-4000-8000-000000000000:CHANGE_ME_PASSWORD@your-server.example.com:443?congestion_control=bbr&alpn=h3&sni=your-server.example.com&udp_relay_mode=native&allowInsecure=0#TUIC-Turbo
     ```
   - **窄上行带宽实用提示**：保持 `udp_relay_mode=native` 与 `alpn=h3`。如果在极窄上行（`<= 50 Mbps`）环境下 `ngtcp2` BBR 大文件上传仍容易把 iOS NE 内存顶满，可尝试在**客户端 URI** 上改用 `congestion_control=cubic` —— `cubic` 的上行爬坡更温和，同时服务端下载方向依然全速运行 `bbr` / `bbr2_turbo`。

---

## 2. Mihomo（Clash Meta）与 `sing-box`

Mihomo 与 `sing-box` 均能按照标准 QUIC 流控背压机制优雅处理 `ERR_STREAM_DATA_BLOCKED`，无论服务端采用默认的 `3:1` 窗口（`6M/12M` + `2M/4M`）还是放宽后的大窗口（`16M/24M` + `8M/16M`）均可开箱即用。

### 推荐配置参数

- **`udp-relay-mode` / `udp_relay_mode`**：`native`（通过 QUIC `DATAGRAM` 转发 UDP，服务端配额 `dgram_max_queue_len = 2048`）。
- **`alpn`**：`["h3"]`。
- **`congestion-controller` / `congestion_control`**：`bbr`（推荐默认选项）。
- **`reduce-rtt` / `zero_rtt_handshake`**：与服务端 `zero_rtt` 开关保持一致（默认推荐 `false`，兼顾严格抗重放安全与稳定的 Careful Resume 热起步）。
- **ECH（Encrypted ClientHello）**：当服务端 `[tls]` 启用 ECH 时原生支持，在 Mihomo 节点配置中填入对应 ECH 参数即可。

完整脱敏客户端配置模板请参阅 [`examples/clients/mihomo.yaml`](../examples/clients/mihomo.yaml)（使用 `your-server.example.com`、`00000000-0000-4000-8000-000000000000` 与 `CHANGE_ME_PASSWORD` 占位符）。
