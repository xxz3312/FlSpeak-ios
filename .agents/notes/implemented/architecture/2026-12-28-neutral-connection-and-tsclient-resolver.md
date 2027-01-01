# Agent Note: 连接中立与地址发现收口至 tsclient-rs

Status: implemented

## Problem

原方案在 [连接边界收敛为最终出口](../../archived/architecture/2026-10-18-connection-boundary.md) 中把 `FORBIDDEN_HOST_SUFFIXES` 黑名单、裸昵称拒绝与 `DenyResolver` 放在 `core/proto` 和 `core/server`，并自研了一套仅支持 IPv4 与 `_ts3._udp` SRV 的地址解析器。这套约束导致用户无法连接官方托管主机、无法输入服务器裸昵称，也跳过了 `tsclient-rs` 已实现的 TSDNS（`_tsdns._tcp` 与 TCP 41144）和 IPv6/AAAA 双栈建连能力；同时仓库内被迫维护两套不兼容大版本的 `hickory-resolver` 依赖。

## Decision

- **连接中立，取消官方主机与裸昵称限制**：移除 `FORBIDDEN_HOST_SUFFIXES`、`forbidden_host()`、`ConnectError::Blocked`、`ImageError::BlockedHost`、`DenyResolver`、`AddressError::HostRequired`、前端 `!host.contains('.')` 拦截以及仓库静态规则 `forbidden-hosts-single-source`。客户端不对目标 TeamSpeak 服务器所属基础设施做域名黑名单审查，允许录入并连接任意域名、IPv4、方括号 IPv6 与服务器裸昵称。
- **地址发现与双栈解析统一收口至 `tsclient-rs`**：移除 `core/proto` 手工预解析为单个 IPv4 `SocketAddr` 的 `resolve_target` / `resolve_ipv4_socket` 链路，直接将用户目标地址交由 `tsclient-rs` `Client` 内置 `Resolver` 处理并开启 `nickname_lookup: true`，统一覆盖 Nickname（`named.myteamspeak.com/lookup`）、`_ts3._udp` SRV、`_tsdns._tcp` + TCP 41144 TSDNS 与 OS 原生双栈 A/AAAA（`tokio::net::lookup_host`，兼容 IPv6、`/etc/hosts`、透明代理 TUN 与 Android Bionic `netd`）。
- **代理、显式端口与 Android SRV 适配**：`core/proto` 通过 `ResolverOptions.http_client` 注入遵循系统代理且限时 4 秒的 `reqwest::Client` 供 Nickname 查询使用；通过 `ResolverOptions.resolve_srv` 处理两类场景——当 `ServerProfile.has_explicit_port()` 为真时（全平台）直接返回空列表跳过全部 SRV 查询（保留 `tsclient-rs` 的直连 TCP 41144 TSDNS 与直连 `host:port`）；非显式端口下，桌面三端（macOS / Windows / Linux）保持 `resolve_srv: None`，完全交由 `tsclient-rs 0.5.2` 默认每次刷新系统 DNS SRV 解析（含上游 macOS `/etc/resolv.conf` 容错），Android 端通过宿主 `ConnectivityManager` 注入的活跃网络 DNS（失败时回退 `223.5.5.5` / `1.1.1.1` / `2400:3200::1` / `2606:4700:4700::1111`）执行 SRV 查询，并对含下划线 `_` 的多标签 SRV/解析目标（如 Cloudflare `_dc-srv.*`，Android Bionic `getaddrinfo` 会按 RFC 952/1123 拒绝）经同一上游并发查询 `A`/`AAAA`（系统 DNS 全为 IPv6 时优先 IPv6，否则优先 IPv4）预先解析为 IP，常规主机名仍交 OS 原生解析。`core/proto` 将 `hickory-resolver` 与 `async-trait` 收紧为 Android 与测试依赖并对齐至 `0.26.4`，避免桌面端自建 DNS 逻辑与重复版本编译。
- **传输主机校验与保留边界**：建连完成后以 `client.remote_host()` 记录实际连接的远端 IP（含 IPv6 规范化比较），由 `proto::check_transfer_host` 校验 TS3 TCP 文件、头像、图标与频道图片传输主机一致；保留 `validate_s3_presigned_url` 的协议与非空主机检查；完整保留第三方图片的 SSRF 防护（禁非 http/https、禁凭据 URL、禁环回与私网地址、固定公网 IP 建连与逐跳复检重定向）。不接入 myTeamSpeak 账号登录或云同步，不实现 `ts.file.myts` 鉴权附件下载（保留占位提示，见 [TS6 图片附件与富文本](2026-10-18-ts6-attachments.md)），可选云图床例外策略不变（见 [FlSpeak 官方可选云图床与连接边界例外](2026-12-21-flspeak-cloud-image-host.md)）。

## Alternatives considered

- **继续在 `core/proto` 自研补齐 Nickname、TSDNS 与 IPv6**：需要在 FlSpeak 与自有上游 `tsclient-rs` 中维护两份几乎相同的发现与超时取消逻辑，且无法消除 `core/proto` 对 IP 预解析与 `hickory-resolver` 双版本依赖的额外复杂度。
- **显式端口下仅跳过 `_ts3._udp` SRV 并放行 `_tsdns._tcp` SRV**：需要在桌面端自建一层 `hickory-resolver` SRV 解析器来承接被放行的 `_tsdns._tcp` 查询，导致桌面端复写上游已解决的系统 DNS 配置容错逻辑。显式端口直接返回空 SRV 结果可彻底移除桌面端自建 DNS 代码，同时保留 `tsclient-rs` 的直连 TCP 41144 TSDNS 与直连 `host:port`。
- **完全移除 `core/proto` 的 SRV 定制直接透传 `tsclient-rs` 默认解析器**：会破坏两项已验证的行为——用户显式指定 `:port` 时会被 `_ts3._udp` SRV 覆盖端口，且 Android 无 `/etc/resolv.conf` 导致 `tsclient-rs` 默认 SRV 解析直接退化为空记录。通过 `ResolverOptions.resolve_srv` 精确介入这两处是最小耦合方案。
- **同时移除图片 SSRF 防护或传输主机校验**：官方主机黑名单属于连接中立策略，而 SSRF 防护与传输主机校验属于纵深安全边界，分别防范恶意链接探测内网与恶意服务器将文件传输重定向至第三方主机，两者性质不同，不能一并取消。

## Consequences

- 用户可直接连接任意自托管或官方托管 TeamSpeak 服务器、使用服务器裸昵称、经 TSDNS 解析与连接 IPv6/AAAA 目标，同时保留显式端口直连语义与 Android 动态 DNS 支持。
- 残余风险：`named.myteamspeak.com/lookup` 属于第三方官方 HTTP 接口，仅在用户输入无点非 `localhost` 服务器昵称时触发，可能受上游限流、可用性波动或协议变更影响；客户端通过限时 4 秒、遵循系统代理且失败自动回退直连/报错的方式限制影响面，且不向该接口提交账号凭据。Android 9+ 上针对 SRV 与含下划线多标签目标的查询经端口 53 明文发往注入的系统 DNS 或公共回退上游，会绕过系统 Private DNS（DoT/DoH），当前暂不引入 API 29+ `DnsResolver.rawQuery`。
- 当前边界全貌归属 [docs/connection-boundary.md](../../../../docs/connection-boundary.md)。

## Testing

- `cargo test -p server -p proto`
- `cargo test --workspace --all-features`
- `cargo clippy --workspace --all-targets --all-features -- -D warnings`
- `flutter test`
- `just rules-check && just rules-test && just language-check && just md-wrap-check`
