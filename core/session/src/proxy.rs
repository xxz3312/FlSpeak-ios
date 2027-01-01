//! 出站 HTTP 的系统代理选择。
//!
//! 图片抓取与更新检查共用同一套规则：环境变量优先，其次读取系统代理。

use reqwest::ClientBuilder;

/// 当前出站代理状态快照，用作共享 `reqwest::Client` 连接池缓存键。
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum ProxyConfig {
    Env(String),
    System(String),
    None,
}

impl ProxyConfig {
    pub(crate) fn has_proxy(&self) -> bool {
        !matches!(self, Self::None)
    }
}

/// 读取当前代理配置快照（环境变量优先，其次系统代理）。
pub(crate) fn snapshot() -> ProxyConfig {
    if let Some(env_sig) = env_proxy_signature() {
        return ProxyConfig::Env(env_sig);
    }
    match system_proxy_url() {
        Some(url) => ProxyConfig::System(url),
        None => ProxyConfig::None,
    }
}

/// 将已读取的代理快照应用到 `ClientBuilder`。
pub(crate) fn apply(builder: ClientBuilder, config: &ProxyConfig) -> ClientBuilder {
    match config {
        ProxyConfig::System(url) => match reqwest::Proxy::all(url) {
            Ok(proxy) => builder.proxy(proxy),
            Err(_) => builder,
        },
        ProxyConfig::Env(_) | ProxyConfig::None => builder,
    }
}

/// 应用系统代理；返回是否配置了代理。
///
/// reqwest 自身会读取环境变量代理，这里的返回值用于跳过 DNS 预解析等直连步骤。
pub(crate) fn configure(builder: ClientBuilder) -> (ClientBuilder, bool) {
    let config = snapshot();
    let has_proxy = config.has_proxy();
    (apply(builder, &config), has_proxy)
}

fn env_proxy_signature() -> Option<String> {
    const KEYS: [&str; 6] = [
        "HTTP_PROXY",
        "http_proxy",
        "HTTPS_PROXY",
        "https_proxy",
        "ALL_PROXY",
        "all_proxy",
    ];
    let mut parts = Vec::new();
    for key in KEYS {
        if let Some(val) = std::env::var_os(key).filter(|v| !v.is_empty()) {
            parts.push(format!("{key}={}", val.to_string_lossy()));
        }
    }
    if parts.is_empty() {
        None
    } else {
        Some(parts.join(";"))
    }
}

#[cfg(any(target_os = "windows", target_os = "macos", target_os = "linux"))]
fn system_proxy_url() -> Option<String> {
    if let Ok(sys_proxy) = sysproxy::Sysproxy::get_system_proxy()
        && sys_proxy.enable
        && !sys_proxy.host.is_empty()
        && sys_proxy.port > 0
    {
        return Some(format!("http://{}:{}", sys_proxy.host, sys_proxy.port));
    }
    None
}

#[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
fn system_proxy_url() -> Option<String> {
    None
}
