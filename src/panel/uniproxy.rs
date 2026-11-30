//! Shared node API client for the V2Board family (V2Board, V3Board, Gvboard,
//! XiaoV2Board compatibility layer).
//!
//! The contract implemented here is taken from the panel sources, not from
//! guesses:
//!
//! * `GET  {base}/api/v1/server/UniProxy/config?node_type=&node_id=&token=`
//! * `GET  {base}/api/v2/server/config?node_type=v2node&node_id=&token=`
//! * `GET  {base}/api/v1/server/UniProxy/user?node_type=&node_id=&token=`
//! * `POST {base}/api/v1/server/UniProxy/push?node_type=&node_id=&token=`
//! * `POST {base}/api/v1/server/UniProxy/alive?node_type=&node_id=&token=`
//! * `GET  {base}/api/v1/server/UniProxy/alivelist?node_type=&node_id=&token=`
//! * `GET|POST {base}/api/v1/server/UniProxy/audit?...`  (Gvboard only)
//!
//! ETag / 304 rules differ per endpoint and are implemented byte-compatibly:
//!
//! | endpoint                   | If-None-Match sent as | 304 when              |
//! |----------------------------|-----------------------|-----------------------|
//! | UniProxy/{config,user,audit} | ETag header as received | header contains hash |
//! | /api/v2/server/config      | hash with quotes stripped | header == hash     |
//!
//! `UniProxy/*` returns no ETag on its 304, so the cached tag is kept.
//!
//! The panel never kicks a user for `device_limit`; the node enforces it. For
//! that to work the `alive` payload must carry real client IPs, keyed by the
//! subscription id, and the panel needs a stable `node_type`/`node_id` pair
//! because it keys its Redis field as `nodeType + nodeId`.

use crate::panel::types::{
    AuditHit, AuditRuleDef, NodeInfo, NodeStatusReport, OnlineDeviceItem, TrafficItem, User,
};
use parking_lot::RwLock;
use reqwest::header::IF_NONE_MATCH;
use reqwest::{Client, StatusCode};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

pub(crate) type BoxError = Box<dyn std::error::Error + Send + Sync>;

/// A failure that happened before/while talking to the panel (DNS, TCP, TLS,
/// proxy resets). Such failures must not trigger the classic-protocol probing:
/// the panel flavour is unknown only when it answers, not when it is unreachable.
#[derive(Debug)]
pub(crate) struct PanelTransportError {
    pub context: String,
}

impl std::fmt::Display for PanelTransportError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.context)
    }
}

impl std::error::Error for PanelTransportError {}

/// Format a reqwest failure with its whole source chain plus the classifier
/// flags, so the real cause (DNS / connect / TLS / body) is visible in the log
/// instead of a bare "error sending request".
pub(crate) fn describe_http_error(context: &str, err: &reqwest::Error) -> String {
    let mut kind = Vec::new();
    if err.is_timeout() {
        kind.push("timeout");
    }
    if err.is_connect() {
        kind.push("connect");
    }
    if err.is_request() {
        kind.push("request");
    }
    if err.is_body() {
        kind.push("body");
    }
    if err.is_decode() {
        kind.push("decode");
    }
    if err.is_redirect() {
        kind.push("redirect");
    }
    if kind.is_empty() {
        kind.push("unknown");
    }
    let mut causes = Vec::new();
    let mut source = std::error::Error::source(err);
    while let Some(cause) = source {
        causes.push(cause.to_string());
        source = cause.source();
    }
    let chain = if causes.is_empty() {
        String::new()
    } else {
        format!(" | cause: {}", causes.join(" -> "))
    };
    format!("{context}: {err} (kind={}{chain})", kind.join(","))
}

/// Build the transport error returned to the node runner.
pub(crate) fn transport_error(context: &str, err: &reqwest::Error) -> BoxError {
    Box::new(PanelTransportError {
        context: describe_http_error(context, err),
    })
}

/// True when `err` is (or wraps) a panel transport failure.
pub(crate) fn is_transport_error(err: &BoxError) -> bool {
    if err.downcast_ref::<PanelTransportError>().is_some() {
        return true;
    }
    // reqwest errors are always transport-level for our calls.
    err.is::<reqwest::Error>()
}

/// Which node API flavour the panel exposes for this node.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum NodeMode {
    /// Try the v2node API first, then fall back to the per-protocol UniProxy API.
    Auto,
    /// `/api/v1/server/UniProxy/*` with a per-protocol `node_type`.
    Classic,
    /// `/api/v2/server/config` plus `UniProxy` with `node_type=v2node`.
    V2Node,
}

impl NodeMode {
    pub fn parse(value: &str) -> Self {
        match value.trim().to_ascii_lowercase().as_str() {
            "classic" | "v1" | "uniproxy" | "per-protocol" => NodeMode::Classic,
            "v2node" | "v2" | "singbox" | "sing-box" => NodeMode::V2Node,
            _ => NodeMode::Auto,
        }
    }
}

/// Panel-side protocol name used in the `node_type` query parameter.
///
/// V2Board/Gvboard accept `v2ray`/`hysteria2` aliases and internally map them to
/// `vmess`/`hysteria`; the local core uses `vmess`/`hysteria2` everywhere.
pub fn panel_node_type(core_type: &str) -> &'static str {
    match core_type.trim().to_ascii_lowercase().as_str() {
        "vmess" | "v2ray" => "vmess",
        "vless" | "reality" => "vless",
        "trojan" => "trojan",
        "shadowsocks" | "ss" | "ss2022" => "shadowsocks",
        "hysteria" | "hysteria2" | "hy2" => "hysteria",
        "tuic" => "tuic",
        "anytls" => "anytls",
        "v2node" => "v2node",
        _ => "vless",
    }
}

/// Map a panel protocol string to the canonical core name.
pub fn core_node_type(panel_type: &str) -> String {
    match panel_type.trim().to_ascii_lowercase().as_str() {
        "v2ray" | "vmess" => "vmess".to_string(),
        "hysteria" => "hysteria".to_string(),
        "ssr" | "shadowsocksr" => "shadowsocksr".to_string(),
        "hysteria2" | "hy2" => "hysteria2".to_string(),
        "shadowsocks" | "ss" => "shadowsocks".to_string(),
        "tuic" => "tuic".to_string(),
        "anytls" => "anytls".to_string(),
        "vless" | "reality" => "vless".to_string(),
        "mieru" => "mieru".to_string(),
        "naive" => "naive".to_string(),
        "v2node" => "v2node".to_string(),
        other => other.to_string(),
    }
}

/// Strip the surrounding quotes of an ETag value (the v2 config endpoint
/// compares the header against the bare SHA-1).
pub(crate) fn unquote_etag(value: &str) -> String {
    value.trim().trim_matches('"').to_string()
}

#[derive(Default, Clone)]
struct ConfigCache {
    etag: Option<String>,
    info: Option<NodeInfo>,
}

struct UserCache {
    etag: Option<String>,
    users: Vec<User>,
}

struct AuditCache {
    etag: Option<String>,
    rules: Vec<AuditRuleDef>,
}

/// V2Board-family node API client.
pub struct UniProxyClient {
    client: Client,
    base_url: String,
    token: String,
    requested_mode: NodeMode,
    /// Protocol from the local configuration (`node_type`, `install.sh --node-type`).
    /// Written at runtime when the panel is probed (v2node-style auto-detect).
    node_type_hint: RwLock<Option<String>>,
    /// Whether the audit endpoint exists on this panel (Gvboard only).
    audit_supported: RwLock<bool>,
    resolved_mode: RwLock<Option<NodeMode>>,
    configs: RwLock<HashMap<u32, ConfigCache>>,
    users: RwLock<HashMap<u32, Arc<tokio::sync::Mutex<UserCache>>>>,
    audits: RwLock<HashMap<u32, AuditCache>>,
}

impl UniProxyClient {
    pub fn new(base_url: String, token: String) -> Self {
        Self::with_options(base_url, token, None, NodeMode::Auto)
    }

    pub fn with_options(
        base_url: String,
        token: String,
        node_type_hint: Option<String>,
        requested_mode: NodeMode,
    ) -> Self {
        Self::with_options_secure(base_url, token, node_type_hint, requested_mode, false)
    }

    /// `insecure` disables certificate verification for the panel connection
    /// (`panel_insecure` in the config / `install.sh --panel-insecure`).
    pub fn with_options_secure(
        base_url: String,
        token: String,
        node_type_hint: Option<String>,
        requested_mode: NodeMode,
        insecure: bool,
    ) -> Self {
        let mut builder = Client::builder()
            .timeout(Duration::from_secs(20))
            .connect_timeout(Duration::from_secs(10))
            .user_agent(concat!("Elise/", env!("CARGO_PKG_VERSION")));
        if insecure {
            builder = builder.danger_accept_invalid_certs(true);
        }
        let client = builder.build().unwrap_or_default();
        Self {
            client,
            base_url: base_url.trim_end_matches('/').to_string(),
            token,
            requested_mode,
            node_type_hint: RwLock::new(node_type_hint.map(|t| core_node_type(&t))),
            audit_supported: RwLock::new(true),
            resolved_mode: RwLock::new(None),
            configs: RwLock::new(HashMap::new()),
            users: RwLock::new(HashMap::new()),
            audits: RwLock::new(HashMap::new()),
        }
    }

    pub fn base_url(&self) -> &str {
        &self.base_url
    }

    fn resolved_mode(&self) -> Option<NodeMode> {
        *self.resolved_mode.read()
    }

    /// `node_type` used for `UniProxy` calls.
    fn request_node_type(&self, info: Option<&NodeInfo>) -> String {
        if self.resolved_mode() == Some(NodeMode::V2Node) {
            return "v2node".to_string();
        }
        if let Some(hint) = self.node_type_hint.read().clone() {
            return panel_node_type(&hint).to_string();
        }
        if let Some(info) = info {
            return panel_node_type(&info.node_type).to_string();
        }
        "v2node".to_string()
    }

    fn url(&self, path: &str, node_type: &str, node_id: u32) -> String {
        format!(
            "{}/api/v1/server/UniProxy/{}?node_type={}&node_id={}&token={}",
            self.base_url,
            path,
            node_type,
            node_id,
            urlencode(&self.token)
        )
    }

    fn v2_config_url(&self, node_id: u32) -> String {
        format!(
            "{}/api/v2/server/config?node_type=v2node&node_id={}&token={}",
            self.base_url,
            node_id,
            urlencode(&self.token)
        )
    }

    // --------------------------------------------------------------------- //
    // Node config
    // --------------------------------------------------------------------- //
    pub async fn get_node_info(&self, node_id: u32) -> Result<NodeInfo, BoxError> {
        let cached = self
            .configs
            .read()
            .get(&node_id)
            .and_then(|c| c.info.clone());

        // Once the flavour has been discovered, keep using it: a panel does not
        // switch a node id between v2node and a per-protocol row at runtime.
        if let Some(mode) = self.resolved_mode() {
            return match mode {
                NodeMode::V2Node => self.fetch_v2_config(node_id, cached).await,
                NodeMode::Classic => self.fetch_classic_config(node_id, cached).await,
                NodeMode::Auto => self.fetch_v2_config(node_id, cached).await,
            };
        }

        match self.requested_mode {
            NodeMode::V2Node => return self.fetch_v2_config(node_id, cached).await,
            NodeMode::Classic => return self.fetch_classic_config(node_id, cached).await,
            NodeMode::Auto => {}
        }

        // Auto: v2node first. A classic node answers with 404 (Gvboard) or a
        // 500 "server is not exist" (V3Board), so the failure is expected.
        match self.fetch_v2_config(node_id, cached.clone()).await {
            Ok(info) => Ok(info),
            Err(v2_err) => {
                if is_transport_error(&v2_err) {
                    // Connectivity problem, not a panel-flavour mismatch: the
                    // classic probing cannot succeed either.
                    return Err(format!(
                        "cannot reach the panel for node {node_id}: {v2_err}. \
                         Check DNS/IPv6, firewall and the panel TLS chain \
                         (panel_insecure=true / --panel-insecure skips verification)."
                    )
                    .into());
                }
                tracing::debug!(
                    node_id,
                    error = %v2_err,
                    "v2node config unavailable, trying the per-protocol UniProxy config"
                );
                match self.fetch_classic_config(node_id, cached).await {
                    Ok(info) => Ok(info),
                    Err(classic_err) => Err(format!(
                        "node {node_id} config failed: v2node API: {v2_err}; UniProxy API: {classic_err}. \
                         If the node is a classic (per-protocol) node, set node_type explicitly \
                         (install.sh --node-type=...)."
                    )
                    .into()),
                }
            }
        }
    }

    async fn fetch_v2_config(
        &self,
        node_id: u32,
        cached: Option<NodeInfo>,
    ) -> Result<NodeInfo, BoxError> {
        let url = self.v2_config_url(node_id);
        let cached_etag = self
            .configs
            .read()
            .get(&node_id)
            .and_then(|c| c.etag.clone());
        let mut req = self.client.get(&url);
        if let Some(etag) = &cached_etag {
            // v2 config compares If-None-Match with the *unquoted* hash.
            req = req.header(IF_NONE_MATCH, unquote_etag(etag));
        }
        let resp = req
            .send()
            .await
            .map_err(|e| transport_error("v2 node config request failed", &e))?;

        if resp.status() == StatusCode::NOT_MODIFIED {
            let Some(info) = cached else {
                return Err("panel returned 304 for the node config before any cached copy existed"
                    .into());
            };
            return Ok(info);
        }
        if !resp.status().is_success() {
            return Err(format!("v2 node config returned HTTP {}", resp.status()).into());
        }
        let etag = header_etag(&resp);
        let body: Value = resp.json().await?;
        // V3Board answers *200* with `{"status":"fail","message":...}` for a bad
        // token or a node that has no v2node row. That must not be parsed as a
        // node config.
        let data = body.get("data").filter(|v| v.is_object()).unwrap_or(&body);
        if let Some(err) = panel_failure(data) {
            return Err(format!("v2 node config rejected: {err}").into());
        }
        let mut info = parse_node_info(data, node_id, None)?;
        // `/api/v2/server/config` always describes a v2node row.
        if !data.get("protocol").is_some_and(|v| v.is_string()) {
            info.node_type = self
                .node_type_hint
                .read()
                .clone()
                .unwrap_or_else(|| info.node_type.clone());
        }
        *self.resolved_mode.write() = Some(NodeMode::V2Node);
        let mut guard = self.configs.write();
        guard.insert(
            node_id,
            ConfigCache {
                etag,
                info: Some(info.clone()),
            },
        );
        Ok(info)
    }

    async fn fetch_classic_config(
        &self,
        node_id: u32,
        cached: Option<NodeInfo>,
    ) -> Result<NodeInfo, BoxError> {
        let hint = self.node_type_hint.read().clone();
        let Some(hint) = hint else {
            return self.detect_classic_config(node_id).await;
        };
        let node_type = panel_node_type(&hint).to_string();
        let url = self.url("config", &node_type, node_id);
        let cached_etag = self
            .configs
            .read()
            .get(&node_id)
            .and_then(|c| c.etag.clone());
        let mut req = self.client.get(&url);
        if let Some(etag) = &cached_etag {
            // UniProxy endpoints use a contains-match: send the tag as received.
            req = req.header(IF_NONE_MATCH, etag.clone());
        }
        let resp = req
            .send()
            .await
            .map_err(|e| transport_error("UniProxy config request failed", &e))?;
        if resp.status() == StatusCode::NOT_MODIFIED {
            let Some(info) = cached else {
                return Err("panel returned 304 for the node config before any cached copy existed"
                    .into());
            };
            return Ok(info);
        }
        if !resp.status().is_success() {
            return Err(format!(
                "UniProxy config for node_type={node_type} returned HTTP {}",
                resp.status()
            )
            .into());
        }
        let etag = header_etag(&resp);
        let body: Value = resp.json().await?;
        let data = body.get("data").filter(|v| v.is_object()).unwrap_or(&body);
        if let Some(err) = panel_failure(data) {
            return Err(format!("UniProxy config rejected: {err}").into());
        }
        let mut info = parse_node_info(data, node_id, Some(&hint))?;
        info.node_type = core_node_type(&hint);
        *self.resolved_mode.write() = Some(NodeMode::Classic);
        let mut guard = self.configs.write();
        guard.insert(
            node_id,
            ConfigCache {
                etag,
                info: Some(info.clone()),
            },
        );
        Ok(info)
    }

    /// v2node-style auto-detection: no `node_type` was configured and the
    /// panel has no v2node row, so probe the per-protocol `UniProxy/config`
    /// endpoint until one answers with a usable config.
    ///
    /// The result is cached as the hint, so this runs at most once per process.
    async fn detect_classic_config(&self, node_id: u32) -> Result<NodeInfo, BoxError> {
        const CANDIDATES: [&str; 7] = [
            "vless",
            "vmess",
            "trojan",
            "shadowsocks",
            "hysteria",
            "anytls",
            "tuic",
        ];
        let mut last = String::from("no protocol answered");
        for candidate in CANDIDATES {
            let url = self.url("config", candidate, node_id);
            let resp = match self.client.get(&url).send().await {
                Ok(resp) => resp,
                // The panel is unreachable: probing the other protocols would
                // only produce seven identical failures.
                Err(e) => return Err(transport_error("UniProxy config probe failed", &e)),
            };
            if !resp.status().is_success() {
                last = format!("{candidate}: HTTP {}", resp.status());
                continue;
            }
            let etag = header_etag(&resp);
            let body: Value = match resp.json().await {
                Ok(body) => body,
                Err(e) => {
                    last = format!("{candidate}: invalid JSON ({e})");
                    continue;
                }
            };
            let data = body.get("data").filter(|v| v.is_object()).unwrap_or(&body);
            if panel_failure(data).is_some() || data.get("server_port").is_none() {
                last = format!("{candidate}: not a node config");
                continue;
            }
            match parse_node_info(data, node_id, Some(candidate)) {
                Ok(mut info) => {
                    info.node_type = core_node_type(candidate);
                    *self.node_type_hint.write() = Some(info.node_type.clone());
                    *self.resolved_mode.write() = Some(NodeMode::Classic);
                    self.configs.write().insert(
                        node_id,
                        ConfigCache {
                            etag,
                            info: Some(info.clone()),
                        },
                    );
                    tracing::info!(
                        node_id,
                        node_type = %info.node_type,
                        "node type auto-detected from the panel"
                    );
                    return Ok(info);
                }
                Err(e) => last = format!("{candidate}: {e}"),
            }
        }
        Err(format!(
            "cannot detect the protocol of node {node_id} on this panel ({last}); \
             set node_type explicitly (install.sh --node-type=...)"
        )
        .into())
    }

    fn cached_info(&self, node_id: u32) -> Option<NodeInfo> {
        self.configs
            .read()
            .get(&node_id)
            .and_then(|c| c.info.clone())
    }

    // --------------------------------------------------------------------- //
    // Users
    // --------------------------------------------------------------------- //
    pub async fn get_users(&self, node_id: u32) -> Result<Vec<User>, BoxError> {
        let node_type = self.request_node_type(self.cached_info(node_id).as_ref());
        let url = self.url("user", &node_type, node_id);

        let cache = self
            .users
            .write()
            .entry(node_id)
            .or_insert_with(|| {
                Arc::new(tokio::sync::Mutex::new(UserCache {
                    etag: None,
                    users: Vec::new(),
                }))
            })
            .clone();
        let mut cache = cache.lock().await;

        let mut req = self.client.get(&url);
        if let Some(etag) = cache.etag.as_ref() {
            req = req.header(IF_NONE_MATCH, etag.clone());
        }
        let resp = req
            .send()
            .await
            .map_err(|e| transport_error("UniProxy user request failed", &e))?;

        if resp.status() == StatusCode::NOT_MODIFIED {
            if cache.etag.is_none() {
                return Err("panel returned 304 for the user list without a cached ETag".into());
            }
            return Ok(cache.users.clone());
        }
        if !resp.status().is_success() {
            return Err(format!(
                "UniProxy user list (node_type={node_type}) returned HTTP {}",
                resp.status()
            )
            .into());
        }

        let response_etag = header_etag(&resp);
        let body: Value = resp.json().await?;
        let list = body
            .get("users")
            .or_else(|| body.get("data"))
            .and_then(|v| v.as_array())
            .ok_or_else(|| {
                BoxError::from("panel user response has no users array (token or node_id wrong?)")
            })?;

        let mut users = Vec::with_capacity(list.len());
        for item in list {
            users.push(parse_user(item)?);
        }
        cache.etag = response_etag;
        cache.users = users.clone();
        Ok(users)
    }

    // --------------------------------------------------------------------- //
    // Reports
    // --------------------------------------------------------------------- //
    pub async fn report_traffic(
        &self,
        node_id: u32,
        traffic: Vec<TrafficItem>,
    ) -> Result<(), BoxError> {
        if traffic.is_empty() {
            return Ok(());
        }
        let node_type = self.request_node_type(self.cached_info(node_id).as_ref());
        let url = self.url("push", &node_type, node_id);

        let mut payload = serde_json::Map::with_capacity(traffic.len());
        for item in traffic {
            payload.insert(
                item.user_id.to_string(),
                json!([item.u, item.d]),
            );
        }
        let resp = self
            .client
            .post(&url)
            .json(&Value::Object(payload))
            .send()
            .await
            .map_err(|e| transport_error("UniProxy push request failed", &e))?;
        if !resp.status().is_success() {
            return Err(format!("UniProxy push returned HTTP {}", resp.status()).into());
        }
        Ok(())
    }

    pub async fn report_online_devices(
        &self,
        node_id: u32,
        devices: Vec<OnlineDeviceItem>,
    ) -> Result<(), BoxError> {
        if devices.is_empty() {
            return Ok(());
        }
        let info = self.cached_info(node_id);
        let node_type = self.request_node_type(info.as_ref());
        let url = self.url("alive", &node_type, node_id);
        // Cosmetic suffix, matching the v2board/v2node convention: the panel
        // splits on the first `_` for its unique-IP count and keys its own
        // per-node field from node_type/node_id.
        let suffix = format!("{}{}", node_type, node_id);

        let mut payload = serde_json::Map::with_capacity(devices.len());
        for item in devices {
            let ips: Vec<String> = item
                .ips
                .into_iter()
                .map(|ip| {
                    if ip.contains('_') {
                        ip
                    } else {
                        format!("{ip}_{suffix}")
                    }
                })
                .collect();
            if !ips.is_empty() {
                payload.insert(item.user_id.to_string(), json!(ips));
            }
        }
        if payload.is_empty() {
            return Ok(());
        }
        let resp = self
            .client
            .post(&url)
            .json(&Value::Object(payload))
            .send()
            .await
            .map_err(|e| transport_error("UniProxy alive request failed", &e))?;
        if !resp.status().is_success() {
            return Err(format!("UniProxy alive returned HTTP {}", resp.status()).into());
        }
        Ok(())
    }

    pub async fn get_user_alivelist(&self, node_id: u32) -> Result<HashMap<u32, u32>, BoxError> {
        let node_type = self.request_node_type(self.cached_info(node_id).as_ref());
        let url = self.url("alivelist", &node_type, node_id);
        let resp = self
            .client
            .get(&url)
            .send()
            .await
            .map_err(|e| transport_error("UniProxy alivelist request failed", &e))?;
        if !resp.status().is_success() {
            tracing::debug!(node_id, status = %resp.status(), "alivelist unavailable");
            return Ok(HashMap::new());
        }
        let body: Value = resp.json().await?;
        Ok(parse_alivelist(&body))
    }

    // --------------------------------------------------------------------- //
    // Audit (Gvboard)
    // --------------------------------------------------------------------- //
    pub async fn get_audit_rules(
        &self,
        node_id: u32,
    ) -> Result<Option<Vec<AuditRuleDef>>, BoxError> {
        if !*self.audit_supported.read() {
            return Ok(None);
        }
        let node_type = self.request_node_type(self.cached_info(node_id).as_ref());
        let url = self.url("audit", &node_type, node_id);
        let cached_etag = self.audits.read().get(&node_id).and_then(|a| a.etag.clone());
        let mut req = self.client.get(&url);
        if let Some(etag) = &cached_etag {
            req = req.header(IF_NONE_MATCH, etag.clone());
        }
        let resp = req
            .send()
            .await
            .map_err(|e| transport_error("UniProxy audit request failed", &e))?;

        if resp.status() == StatusCode::NOT_MODIFIED {
            return Ok(self.audits.read().get(&node_id).map(|a| a.rules.clone()));
        }
        if resp.status() == StatusCode::NOT_FOUND {
            // V3Board has no node audit endpoint at all: stop polling.
            *self.audit_supported.write() = false;
            return Ok(None);
        }
        if !resp.status().is_success() {
            tracing::debug!(node_id, status = %resp.status(), "audit rule pull failed");
            return Ok(None);
        }
        let etag = header_etag(&resp);
        let body: Value = resp.json().await?;
        let Some(list) = body
            .get("rules")
            .or_else(|| body.get("data"))
            .and_then(|v| v.as_array())
        else {
            *self.audit_supported.write() = false;
            return Ok(None);
        };
        let rules = parse_audit_rules(list);
        self.audits.write().insert(
            node_id,
            AuditCache {
                etag,
                rules: rules.clone(),
            },
        );
        Ok(Some(rules))
    }

    pub async fn report_audit_records(
        &self,
        node_id: u32,
        records: Vec<AuditHit>,
    ) -> Result<(), BoxError> {
        if records.is_empty() || !*self.audit_supported.read() {
            return Ok(());
        }
        let node_type = self.request_node_type(self.cached_info(node_id).as_ref());
        let url = self.url("audit", &node_type, node_id);
        // The panel caps a batch at 5000 records and silently drops the rest.
        for chunk in records.chunks(5000) {
            let payload = json!({
                "records": chunk.iter().map(|r| json!({
                    "user_id": r.user_id,
                    "rule_id": r.rule_id,
                    "action": r.action,
                    "target": r.target,
                    "network": r.network,
                    "ip": r.ip,
                    "count": r.count.max(1),
                    "time": r.time,
                })).collect::<Vec<_>>()
            });
            let resp = self
                .client
                .post(&url)
                .json(&payload)
                .send()
                .await
                .map_err(|e| transport_error("UniProxy audit report request failed", &e))?;
            if resp.status() == StatusCode::NOT_FOUND {
                *self.audit_supported.write() = false;
                return Ok(());
            }
            if !resp.status().is_success() {
                return Err(format!("UniProxy audit report returned HTTP {}", resp.status()).into());
            }
        }
        Ok(())
    }
}

// ------------------------------------------------------------------------- //
// Helpers
// ------------------------------------------------------------------------- //
fn urlencode(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for byte in value.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(byte as char)
            }
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

/// Detect the soft-failure envelopes used by the panels:
///
/// * V3Board `/api/v2/server/config`: `200 {"status":"fail","message":"token is error"}`
/// * Gvboard errors: `500 {"code":500,"msg":"..."}`
/// * push/alive validation errors: `400 {"error":"..."}`
fn panel_failure(body: &Value) -> Option<String> {
    if body.get("status").and_then(|v| v.as_str()) == Some("fail") {
        let message = body
            .get("message")
            .and_then(|v| v.as_str())
            .unwrap_or("unknown panel error");
        return Some(message.to_string());
    }
    if let Some(error) = body.get("error").and_then(|v| v.as_str()) {
        return Some(error.to_string());
    }
    if body.get("code").is_some_and(|c| c.as_u64().is_some_and(|n| n != 0))
        && !body.get("server_port").is_some()
    {
        let message = body
            .get("msg")
            .and_then(|v| v.as_str())
            .unwrap_or("panel returned a non-zero code");
        return Some(message.to_string());
    }
    // A config payload always carries at least a port and a protocol.
    if body.get("server_port").is_none()
        && body.get("protocol").is_none()
        && body.get("server_type").is_none()
        && body.get("network").is_none()
        && body.get("cipher").is_none()
    {
        return Some("response does not look like a node config".to_string());
    }
    None
}

fn header_etag(resp: &reqwest::Response) -> Option<String> {
    resp.headers()
        .get(reqwest::header::ETAG)
        .and_then(|h| h.to_str().ok())
        .map(str::to_owned)
}

fn as_u64(value: Option<&Value>) -> Option<u64> {
    let value = value?;
    value
        .as_u64()
        .or_else(|| value.as_i64().map(|v| v.max(0) as u64))
        .or_else(|| value.as_f64().map(|v| v.max(0.0) as u64))
        .or_else(|| value.as_str().and_then(|s| s.parse().ok()))
}

fn as_bool(value: Option<&Value>) -> Option<bool> {
    let value = value?;
    value
        .as_bool()
        .or_else(|| value.as_u64().map(|v| v != 0))
        .or_else(|| {
            value
                .as_str()
                .map(|s| matches!(s.to_ascii_lowercase().as_str(), "1" | "true" | "yes"))
        })
}

fn as_str(value: Option<&Value>) -> Option<String> {
    let value = value?;
    value
        .as_str()
        .map(|s| s.to_string())
        .or_else(|| value.as_u64().map(|v| v.to_string()))
}

fn get<'a>(value: &'a Value, keys: &[&str]) -> Option<&'a Value> {
    keys.iter().find_map(|k| value.get(*k))
}

fn get_str(value: &Value, keys: &[&str]) -> Option<String> {
    as_str(get(value, keys))
}

fn string_list(value: Option<&Value>) -> Option<Vec<String>> {
    let value = value?;
    match value {
        Value::Array(items) => {
            let list: Vec<String> = items
                .iter()
                .filter_map(|v| as_str(Some(v)))
                .filter(|s| !s.is_empty())
                .collect();
            if list.is_empty() {
                None
            } else {
                Some(list)
            }
        }
        Value::String(s) => {
            if s.is_empty() {
                None
            } else {
                Some(vec![s.clone()])
            }
        }
        _ => None,
    }
}

/// Parse one node config payload into the internal `NodeInfo`.
///
/// `hint` is the locally configured protocol (classic mode). `None` means the
/// payload describes a v2node row, whose `protocol` field is authoritative.
pub(crate) fn parse_node_info(
    data: &Value,
    node_id: u32,
    hint: Option<&str>,
) -> Result<NodeInfo, BoxError> {
    // ShadowsocksR rows use `type`/`server_type` for the protocol family and
    // `protocol` for the SSR protocol plugin (`auth_aes128_sha1`, ...), so the
    // family has to win over the generic `protocol` field.
    let ssr = get_str(data, &["type", "server_type"])
        .is_some_and(|t| matches!(t.to_ascii_lowercase().as_str(), "ssr" | "shadowsocksr"));
    let panel_type = if ssr {
        "shadowsocksr".to_string()
    } else {
        get_str(data, &["protocol", "server_type", "node_type", "type"])
            .or_else(|| hint.map(|h| h.to_string()))
            .unwrap_or_else(|| "vless".to_string())
    };
    let mut node_type = core_node_type(&panel_type);

    let version = as_u64(get(data, &["version"])).map(|v| v as u32);
    if node_type == "hysteria"
        || (node_type == "hysteria2" && version == Some(1))
    {
        node_type = match version {
            Some(1) => "hysteria".to_string(),
            _ => "hysteria2".to_string(),
        };
    }
    if node_type == "hysteria2" && version.is_none() {
        // Hysteria2 configs from V3Board/Gvboard always carry `version`, but a
        // v2node row may omit it; the protocol string is then authoritative.
        node_type = "hysteria2".to_string();
    }

    let tls_settings = get(data, &["tls_settings", "tlsSettings"]).cloned();
    let network_settings = get(
        data,
        &[
            "network_settings",
            "networkSettings",
            "transport_settings",
            "transportSettings",
        ],
    )
    .cloned();

    let tls = as_u64(get(data, &["tls"])).map(|v| v as u8).or_else(|| {
        as_bool(get(data, &["tls"])).map(|enabled| if enabled { 1 } else { 0 })
    });

    let server_name = get_str(data, &["server_name", "serverName"])
        .or_else(|| {
            tls_settings.as_ref().and_then(|ts| {
                get_str(ts, &["server_name", "serverName"]).or_else(|| {
                    ts.get("server_names")
                        .and_then(|v| v.as_array())
                        .and_then(|a| a.first())
                        .and_then(|v| v.as_str())
                        .map(str::to_owned)
                })
            })
        })
        .or_else(|| get_str(data, &["host"]))
        .or_else(|| {
            network_settings.as_ref().and_then(|ns| {
                ns.get("headers")
                    .and_then(|h| h.get("Host").or_else(|| h.get("host")))
                    .and_then(|v| v.as_str())
                    .map(str::to_owned)
            })
        });

    // REALITY parameters live in `tls_settings` (V3Board/Gvboard) and may also
    // be flattened at the root (Xboard style).
    let (short_ids, public_key, private_key, reality_dest, reality_port) =
        reality_params(data, tls_settings.as_ref());

    let host = get_str(data, &["host"]).or_else(|| {
        network_settings.as_ref().and_then(|ns| {
            get_str(ns, &["host"]).or_else(|| {
                ns.get("headers")
                    .and_then(|h| h.get("Host").or_else(|| h.get("host")))
                    .and_then(|v| v.as_str())
                    .map(str::to_owned)
            })
        })
    });

    let path = get_str(data, &["path"]).or_else(|| {
        network_settings
            .as_ref()
            .and_then(|ns| get_str(ns, &["path"]))
    });

    let up_mbps = as_u64(get(data, &["up_mbps", "upMbps"])).map(|v| v as u32);
    let down_mbps = as_u64(get(data, &["down_mbps", "downMbps"])).map(|v| v as u32);
    let ignore_bandwidth = as_bool(get(data, &["ignore_client_bandwidth"])).unwrap_or(false);

    // Hysteria 2 keeps the obfuscation type in `obfs` and the password in
    // `obfs-password` (UniProxy) / `obfs_password` (v2 config). Hysteria 1 only
    // has `obfs`, which is the password itself.
    let (obfs, obfs_password) = match version {
        Some(1) => (
            Some("salamander".to_string()),
            get_str(data, &["obfs", "obfs_password", "obfs-password"]),
        ),
        _ => (
            get_str(data, &["obfs", "obfs_type", "obfsType"])
                .map(|s| s.to_ascii_lowercase())
                .filter(|s| s != "none" && !s.is_empty()),
            get_str(data, &["obfs-password", "obfs_password", "obfsPassword"]),
        ),
    };

    let cipher = get_str(data, &["cipher", "method"]).filter(|s| !s.is_empty());
    let server_key = get_str(data, &["server_key", "serverKey"])
        .or_else(|| {
            // Shadowsocks 2022 legacy panels expose the password as server_key.
            if node_type == "shadowsocks"
                && cipher.as_deref().is_some_and(|c| c.starts_with("2022-"))
            {
                get_str(data, &["password"])
            } else {
                None
            }
        })
        .or_else(|| {
            // SSR keeps the shared secret in `password`/`passwd`.
            if node_type == "shadowsocksr" {
                get_str(data, &["password", "passwd"])
            } else {
                None
            }
        });

    // Flow / encryption
    let flow = get_str(data, &["flow"]).filter(|s| !s.is_empty());
    let encryption = get_str(data, &["encryption"]).filter(|s| !s.is_empty());
    let decryption = get_str(data, &["decryption"]).filter(|s| !s.is_empty());
    let encryption_settings = get(data, &["encryption_settings", "encryptionSettings"]).cloned();

    let padding_scheme = get(data, &["padding_scheme", "paddingScheme"]).cloned();

    let alpn = tls_settings
        .as_ref()
        .and_then(|ts| ts.get("alpn").cloned())
        .or_else(|| get(data, &["alpn"]).cloned());

    let congestion_control = get_str(
        data,
        &["congestion_control", "congestion-controller", "congestionControl"],
    );
    let zero_rtt_handshake = as_bool(get(data, &["zero_rtt_handshake", "zeroRttHandshake"]));

    // Port hopping: `ports`/`server_ports` ("1000-2000" or "1000,1002") plus the
    // hop interval. Newer panels also nest them in network_settings.
    let ports = get_str(data, &["ports", "server_ports", "serverPorts", "port_range"]).or_else(|| {
        network_settings
            .as_ref()
            .and_then(|ns| get_str(ns, &["ports", "port_range", "portRange"]))
    });
    let hop_interval = as_u64(get(data, &["hop_interval", "hopInterval"]))
        .or_else(|| {
            network_settings
                .as_ref()
                .and_then(|ns| as_u64(get(ns, &["hop_interval", "hopInterval"])))
        })
        .map(|v| v as u32);

    // V2Board/V3Board/Gvboard expose Shadowsocks simple-obfs as
    // `obfs: "http"|"tls"` plus `obfs_settings: {host, path}`. Translate it into
    // the internal plugin contract (`plugin` + `plugin_opts` string) so the SS
    // listener enables obfuscation instead of ignoring it.
    let mut plugin = get_str(data, &["plugin"]);
    let mut plugin_opts = get(data, &["plugin_opts", "pluginOpts"]).cloned();
    if node_type == "shadowsocks" {
        if let Some(obfs) = get_str(data, &["obfs"]) {
            let kind = obfs.trim().to_ascii_lowercase();
            if kind == "http" || kind == "tls" {
                let settings = get(data, &["obfs_settings", "obfsSettings"]);
                let host = settings.and_then(|s| get_str(s, &["host", "Host"]));
                let path = settings.and_then(|s| get_str(s, &["path", "Path"]));
                let mut opts = format!("obfs={kind}");
                if let Some(host) = host.filter(|h| !h.is_empty()) {
                    opts.push_str(&format!(";obfs-host={host}"));
                }
                if let Some(path) = path.filter(|p| !p.is_empty()) {
                    opts.push_str(&format!(";obfs-path={path}"));
                }
                plugin = Some("simple-obfs".to_string());
                plugin_opts = Some(Value::String(opts));
            }
        }
    }

    let mut info = NodeInfo {
        id: node_id,
        node_type,
        server_port: as_u64(get(data, &["server_port", "serverPort"]))
            .unwrap_or(443)
            .min(u16::MAX as u64) as u16,
        host,
        path,
        server_name,
        tls,
        network: get_str(data, &["network", "transport"]).map(|s| s.to_ascii_lowercase()),
        cipher,
        plugin,
        plugin_opts,
        up_mbps: if ignore_bandwidth { Some(0) } else { up_mbps },
        down_mbps: if ignore_bandwidth { Some(0) } else { down_mbps },
        server_key,
        short_ids,
        public_key,
        alter_id: as_u64(get(data, &["alterId", "alter_id"])).map(|v| v as u32),
        routes: get(data, &["routes", "custom_routes"])
            .and_then(|v| v.as_array())
            .cloned(),
        custom_outbounds: get(data, &["custom_outbounds"])
            .and_then(|v| v.as_array())
            .cloned(),
        custom_routes: get(data, &["custom_routes"]).and_then(|v| v.as_array()).cloned(),
        cert_config: get(data, &["cert_config", "certConfig"]).cloned(),
        network_settings,
        obfs,
        obfs_password,
        tls_settings,
        multiplex: get(data, &["multiplex"]).cloned(),
        utls: get(data, &["utls"]).cloned(),
        listen_ip: get_str(data, &["listen_ip", "listenIp"]),
        rate: get(data, &["rate"]).and_then(|v| v.as_f64()),
        flow,
        encryption,
        decryption,
        encryption_settings,
        padding_scheme,
        version,
        congestion_control,
        alpn,
        udp_relay_mode: get_str(data, &["udp_relay_mode", "udp-relay-mode", "udpRelayMode"]),
        auth_timeout: get_str(data, &["auth_timeout", "authTimeout"]),
        heartbeat: get_str(data, &["heartbeat"]),
        zero_rtt_handshake,
        ports,
        hop_interval,
        traffic_pattern: get_str(data, &["traffic_pattern", "trafficPattern"]),
        transport: get_str(data, &["transport", "network"]).map(|s| s.to_ascii_uppercase()),
        ..Default::default()
    };

    // REALITY: expose the private key as `server_key` so the existing transport
    // layer can start the listener, and keep `dest` in tls_settings.
    if let Some(private_key) = private_key {
        info.server_key = Some(private_key);
    }
    if let (Some(dest), Some(port)) = (reality_dest, reality_port) {
        let ts = info
            .tls_settings
            .get_or_insert_with(|| Value::Object(Default::default()));
        if let Some(obj) = ts.as_object_mut() {
            obj.entry("dest").or_insert(json!(dest));
            obj.entry("server_port").or_insert(json!(port));
        }
    }

    // VMess/Trojan panels often omit the TLS block entirely. Trojans are always
    // TLS, and a host set on the node is the SNI fallback.
    if info.tls.is_none()
        && matches!(
            info.node_type.as_str(),
            "trojan" | "anytls" | "hysteria" | "hysteria2" | "tuic"
        )
    {
        info.tls = Some(1);
    }
    if info.server_name.is_none() {
        info.server_name = info.host.clone();
    }

    // ShadowsocksR carries its protocol/obfs parameters at the top level of the
    // config. The SSR inbound reads them back from `network_settings`.
    if info.node_type == "shadowsocksr" {
        info.network_settings = Some(data.clone());
    }

    // `base_config` is advisory: the node picks its own timers but honours the
    // panel values when present.
    if let Some(base) = get(data, &["base_config", "baseConfig"]) {
        info.pull_interval = as_u64(get(base, &["pull_interval", "pullInterval"])).map(|v| v.max(10));
        info.push_interval = as_u64(get(base, &["push_interval", "pushInterval"])).map(|v| v.max(10));
    }

    Ok(info)
}

fn reality_params(
    data: &Value,
    tls_settings: Option<&Value>,
) -> (
    Option<Vec<String>>,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<u64>,
) {
    let ts = tls_settings;
    let short_ids = ts
        .and_then(|t| {
            string_list(t.get("short_ids")).or_else(|| {
                t.get("short_id")
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty())
                    .map(|s| vec![s.to_string()])
            })
        })
        .or_else(|| string_list(data.get("short_ids")))
        .or_else(|| {
            data.get("short_id")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| vec![s.to_string()])
        });

    let public_key = ts
        .and_then(|t| get_str(t, &["public_key", "publicKey"]))
        .or_else(|| get_str(data, &["public_key", "publicKey"]))
        .filter(|s| !s.is_empty());
    let private_key = ts
        .and_then(|t| get_str(t, &["private_key", "privateKey"]))
        .or_else(|| get_str(data, &["private_key", "privateKey"]))
        .filter(|s| !s.is_empty());

    let dest = ts
        .and_then(|t| get_str(t, &["dest", "target"]))
        .or_else(|| get_str(data, &["dest"]))
        .filter(|s| !s.is_empty());
    let port = ts
        .and_then(|t| as_u64(get(t, &["server_port", "serverPort"])))
        .or_else(|| as_u64(get(data, &["server_port"])));

    (short_ids, public_key, private_key, dest, port)
}

pub(crate) fn parse_user(item: &Value) -> Result<User, BoxError> {
    let id = as_u64(item.get("id")).unwrap_or(0) as u32;
    let uuid = item
        .get("uuid")
        .and_then(|v| v.as_str())
        .unwrap_or_default()
        .to_string();
    let speed_limit = crate::panel::types::speed_limit_bps(item.get("speed_limit"))?;
    // Gvboard reports `device_limit`; some panels expose it as `node_connector`
    // (IP limit). Prefer the device-limit column and fall back to the latter.
    let device_limit = as_u64(item.get("device_limit"))
        .or_else(|| as_u64(item.get("node_connector")))
        .unwrap_or(0) as u32;
    Ok(User {
        id,
        uuid,
        speed_limit,
        device_limit,
        password: get_str(item, &["password"]),
        method: get_str(item, &["method", "cipher"]),
        port: as_u64(item.get("port")).map(|v| v as u16),
        flow: get_str(item, &["flow"]).filter(|s| !s.is_empty()),
    })
}

pub(crate) fn parse_alivelist(body: &Value) -> HashMap<u32, u32> {
    let map = body
        .get("alive")
        .or_else(|| body.get("data"))
        .unwrap_or(body);
    let mut out = HashMap::new();
    if let Some(obj) = map.as_object() {
        for (key, value) in obj {
            let Ok(uid) = key.parse::<u32>() else {
                continue;
            };
            if let Some(count) = as_u64(Some(value)).or_else(|| {
                value
                    .get("alive_ip")
                    .and_then(|v| as_u64(Some(v)))
            }) {
                out.insert(uid, count as u32);
            }
        }
    }
    out
}

pub(crate) fn parse_audit_rules(list: &[Value]) -> Vec<AuditRuleDef> {
    list.iter()
        .filter_map(|rule| {
            let id = as_u64(rule.get("id"))?;
            let action = get_str(rule, &["action"]).unwrap_or_else(|| "log".to_string());
            let lines = string_list(rule.get("match"))
                .or_else(|| string_list(rule.get("pattern")))
                .unwrap_or_default();
            Some(AuditRuleDef {
                id,
                action: action.to_ascii_lowercase(),
                lines,
            })
        })
        .filter(|rule| !rule.lines.is_empty())
        .collect()
}

/// No-op status report: neither V3Board nor Gvboard exposes a node status
/// endpoint (`UniProxy/status` and `/api/v2/server/report` are Xboard only).
pub fn no_status(_node_id: u32, _status: &NodeStatusReport) -> Result<(), BoxError> {
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    /// One scripted HTTP exchange: status, extra headers, body.
    struct Reply {
        status: &'static str,
        headers: Vec<(&'static str, String)>,
        body: String,
    }

    fn reply(status: &'static str, body: &str) -> Reply {
        Reply {
            status,
            headers: Vec::new(),
            body: body.to_string(),
        }
    }

    fn reply_with_etag(status: &'static str, etag: &str, body: &str) -> Reply {
        Reply {
            status,
            headers: vec![("ETag", format!("\"{etag}\""))],
            body: body.to_string(),
        }
    }

    struct Recorded {
        request_line: String,
        headers: String,
        body: String,
    }

    /// Serve `script` sequentially and return the base URL plus every request
    /// the client made (so tests can assert paths, headers and payloads).
    async fn serve(
        script: Vec<Reply>,
    ) -> (
        String,
        tokio::task::JoinHandle<Vec<Recorded>>,
    ) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let handle = tokio::spawn(async move {
            let mut seen = Vec::new();
            for item in script {
                let (mut socket, _) = listener.accept().await.unwrap();
                let mut buffer = Vec::new();
                let mut chunk = [0u8; 1024];
                // headers
                while !buffer.windows(4).any(|w| w == b"\r\n\r\n") {
                    let n = socket.read(&mut chunk).await.unwrap();
                    if n == 0 {
                        break;
                    }
                    buffer.extend_from_slice(&chunk[..n]);
                }
                let header_end = buffer
                    .windows(4)
                    .position(|w| w == b"\r\n\r\n")
                    .map(|p| p + 4)
                    .unwrap_or(buffer.len());
                let head = String::from_utf8_lossy(&buffer[..header_end]).to_string();
                let length = head
                    .lines()
                    .find_map(|line| {
                        let lower = line.to_ascii_lowercase();
                        lower
                            .strip_prefix("content-length:")
                            .and_then(|v| v.trim().parse::<usize>().ok())
                    })
                    .unwrap_or(0);
                let mut body = buffer[header_end..].to_vec();
                while body.len() < length {
                    let n = socket.read(&mut chunk).await.unwrap();
                    if n == 0 {
                        break;
                    }
                    body.extend_from_slice(&chunk[..n]);
                }
                let request_line = head.lines().next().unwrap_or_default().to_string();
                seen.push(Recorded {
                    request_line,
                    headers: head.to_ascii_lowercase(),
                    body: String::from_utf8_lossy(&body).to_string(),
                });

                let mut out = format!("HTTP/1.1 {}\r\n", item.status);
                for (name, value) in &item.headers {
                    out.push_str(&format!("{name}: {value}\r\n"));
                }
                out.push_str(&format!(
                    "Content-Length: {}\r\nConnection: close\r\n\r\n{}",
                    item.body.len(),
                    item.body
                ));
                socket.write_all(out.as_bytes()).await.unwrap();
                let _ = socket.flush().await;
            }
            seen
        });
        (format!("http://{addr}"), handle)
    }

    fn v3board_vless_config() -> String {
        serde_json::json!({
            "server_port": 443,
            "network": "tcp",
            "networkSettings": {"header": {"type": "none"}},
            "tls": 2,
            "flow": "xtls-rprx-vision",
            "tls_settings": {
                "server_name": "www.example.com",
                "public_key": "PUBKEY",
                "private_key": "PRIVKEY",
                "short_id": "0123456789abcdef",
                "server_port": "443",
                "dest": "www.example.com"
            },
            "encryption": "",
            "encryption_settings": null,
            "base_config": {"push_interval": 45, "pull_interval": 30}
        })
        .to_string()
    }

    #[tokio::test]
    async fn v2_config_uses_unquoted_etag_and_parses_v2node() {
        let body = serde_json::json!({
            "listen_ip": "0.0.0.0",
            "server_port": 8443,
            "network": "ws",
            "network_settings": {"path": "/tunnel"},
            "protocol": "vless",
            "tls": 2,
            "tls_settings": {"server_name": "cdn.example.com", "short_ids": ["aa", "bb"]},
            "flow": "xtls-rprx-vision",
            "base_config": {"push_interval": 60, "pull_interval": 60}
        })
        .to_string();
        let (base, server) = serve(vec![
            reply_with_etag("200 OK", "etag-one", &body),
            reply("304 Not Modified", ""),
        ])
        .await;
        let client = UniProxyClient::with_options(base, "tok\x01en".into(), None, NodeMode::Auto);
        let info = client.get_node_info(7).await.unwrap();
        assert_eq!(info.node_type, "vless");
        assert_eq!(info.server_port, 8443);
        assert_eq!(info.network.as_deref(), Some("ws"));
        assert_eq!(info.path.as_deref(), Some("/tunnel"));
        assert_eq!(info.short_ids, Some(vec!["aa".into(), "bb".into()]));
        assert_eq!(info.push_interval, Some(60));

        // A second call sends the cached tag without quotes and reuses the
        // cached parse on 304.
        let again = client.get_node_info(7).await.unwrap();
        assert_eq!(again.server_port, 8443);
        let requests = server.await.unwrap();
        assert_eq!(requests.len(), 2);
        assert!(requests[0].request_line.contains("/api/v2/server/config"));
        // the token is percent-encoded
        assert!(requests[0].request_line.contains("token=tok%01en"));
        assert!(requests[1].headers.contains("if-none-match: etag-one"));
    }

    #[tokio::test]
    async fn classic_fallback_handles_v3board_soft_failure() {
        let (base, server) = serve(vec![
            // V3Board answers HTTP 200 with a status:fail envelope when the
            // node has no v2node row.
            reply("200 OK", r#"{"status":"fail","message":"server is not exist"}"#),
            reply_with_etag("200 OK", "cfg", &v3board_vless_config()),
        ])
        .await;
        let client = UniProxyClient::with_options(
            base,
            "secret".into(),
            Some("vless".into()),
            NodeMode::Auto,
        );
        let info = client.get_node_info(12).await.unwrap();
        assert_eq!(info.node_type, "vless");
        assert_eq!(info.tls, Some(2));
        assert_eq!(info.flow.as_deref(), Some("xtls-rprx-vision"));
        assert_eq!(info.public_key.as_deref(), Some("PUBKEY"));
        assert_eq!(info.server_key.as_deref(), Some("PRIVKEY"));
        assert_eq!(info.short_ids, Some(vec!["0123456789abcdef".into()]));
        assert_eq!(info.server_name.as_deref(), Some("www.example.com"));
        assert_eq!(info.pull_interval, Some(30));
        let requests = server.await.unwrap();
        assert!(requests[1]
            .request_line
            .contains("/api/v1/server/UniProxy/config?node_type=vless&node_id=12"));
        // The first request against the classic endpoint has no cached ETag.
        assert!(!requests[1].headers.contains("if-none-match"));
    }

    #[tokio::test]
    async fn transport_failures_do_not_trigger_protocol_probing() {
        // A panel that accepts the TCP connection and closes it immediately
        // models a Cloudflare/WAF reset or a broken TLS endpoint.
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            // Accept whatever arrives for at most 1s, dropping every socket.
            // The client must give up after the first reset instead of probing.
            let _ = tokio::time::timeout(std::time::Duration::from_secs(1), async {
                loop {
                    match listener.accept().await {
                        Ok((socket, _)) => drop(socket),
                        Err(_) => break,
                    }
                }
            })
            .await;
        });
        let client = UniProxyClient::with_options(
            format!("http://{addr}"),
            "tok".into(),
            Some("vless".into()),
            NodeMode::Auto,
        );
        let err = client.get_node_info(1).await.unwrap_err().to_string();
        assert!(
            err.contains("cannot reach the panel") || err.contains("request failed"),
            "{err}"
        );
        // The message must be actionable, not the "cannot detect protocol" one.
        assert!(!err.contains("cannot detect the protocol of node"), "{err}");
        server.await.unwrap();
    }

    #[tokio::test]
    async fn node_type_is_detected_from_the_panel_when_not_configured() {
        let vmess = serde_json::json!({
            "server_port": 8443,
            "network": "ws",
            "networkSettings": {"path": "/ws", "headers": {"Host": "v.example.com"}},
            "tls": 1
        })
        .to_string();
        let (base, server) = serve(vec![
            // No v2node row for this id.
            reply("404 Not Found", ""),
            // Probing order starts with vless.
            reply("500 Internal Server Error", ""),
            reply_with_etag("200 OK", "cfg-vmess", &vmess),
            reply("304 Not Modified", ""),
        ])
        .await;
        let client = UniProxyClient::with_options(base, "tok".into(), None, NodeMode::Auto);
        let info = client.get_node_info(5).await.unwrap();
        assert_eq!(info.node_type, "vmess");
        assert_eq!(info.path.as_deref(), Some("/ws"));
        assert_eq!(info.server_name.as_deref(), Some("v.example.com"));
        assert_eq!(info.tls, Some(1));

        // The detected flavour is remembered: the next refresh goes straight to
        // the classic endpoint with the cached ETag.
        let again = client.get_node_info(5).await.unwrap();
        assert_eq!(again.node_type, "vmess");

        let requests = server.await.unwrap();
        assert_eq!(requests.len(), 4);
        assert!(requests[0].request_line.contains("/api/v2/server/config"));
        assert!(requests[1].request_line.contains("node_type=vless"));
        assert!(requests[2].request_line.contains("node_type=vmess"));
        assert!(requests[3].request_line.contains("node_type=vmess"));
        assert!(requests[3].headers.contains("if-none-match"));
    }

    #[tokio::test]
    async fn alive_payload_carries_ip_and_node_suffix() {
        let config = serde_json::json!({
            "server_port": 443,
            "network": "tcp",
            "tls": 1
        })
        .to_string();
        let (base, server) = serve(vec![
            reply("200 OK", &config),
            reply("200 OK", r#"{"data":true}"#),
        ])
        .await;
        let client = UniProxyClient::with_options(
            base,
            "secret".into(),
            Some("trojan".into()),
            NodeMode::Classic,
        );
        client.get_node_info(9).await.unwrap();
        client
            .report_online_devices(
                9,
                vec![OnlineDeviceItem {
                    user_id: 42,
                    ips: vec!["203.0.113.7".into(), "2001:db8::1".into()],
                }],
            )
            .await
            .unwrap();
        let requests = server.await.unwrap();
        assert!(requests[1].request_line.starts_with("POST "));
        assert!(requests[1]
            .request_line
            .contains("/UniProxy/alive?node_type=trojan&node_id=9"));
        assert!(requests[1]
            .body
            .contains(r#""42":["203.0.113.7_trojan9","2001:db8::1_trojan9"]"#));
    }

    #[tokio::test]
    async fn user_list_survives_304_and_reports_invalid_speed_limit() {
        let users = serde_json::json!({
            "users": [
                {"id": 5, "uuid": "uuid-5", "speed_limit": 2, "device_limit": 3},
                {"id": 6, "uuid": "uuid-6", "node_connector": 4}
            ]
        })
        .to_string();
        let (base, server) = serve(vec![
            reply_with_etag("200 OK", "u1", &users),
            reply("304 Not Modified", ""),
        ])
        .await;
        let client = UniProxyClient::with_options(
            base,
            "secret".into(),
            Some("vless".into()),
            NodeMode::Classic,
        );
        let first = client.get_users(3).await.unwrap();
        assert_eq!(first.len(), 2);
        assert_eq!(first[0].speed_limit, 250_000);
        assert_eq!(first[0].device_limit, 3);
        assert_eq!(first[1].device_limit, 4);
        let second = client.get_users(3).await.unwrap();
        assert_eq!(second.len(), 2);
        let requests = server.await.unwrap();
        assert!(requests[1].headers.contains("if-none-match: \"u1\""));
    }

    #[tokio::test]
    async fn audit_rules_404_disables_polling() {
        let (base, server) = serve(vec![reply("404 Not Found", "<html>404</html>")]).await;
        let client = UniProxyClient::with_options(
            base,
            "secret".into(),
            Some("vless".into()),
            NodeMode::Classic,
        );
        assert!(client.get_audit_rules(1).await.unwrap().is_none());
        // Second call must not hit the network again.
        assert!(client.get_audit_rules(1).await.unwrap().is_none());
        let requests = server.await.unwrap();
        assert_eq!(requests.len(), 1);
    }

    #[tokio::test]
    async fn audit_rules_and_records_use_the_panel_shape() {
        let rules = serde_json::json!({
            "rules": [
                {"id": 7, "action": "block", "match": ["domain:evil.test", "keyword:torrent"]},
                {"id": 8, "action": "ban", "match": ["full:bad.test"]}
            ]
        })
        .to_string();
        let (base, server) = serve(vec![
            reply_with_etag("200 OK", "r1", &rules),
            reply("200 OK", r#"{"data":true}"#),
        ])
        .await;
        let client = UniProxyClient::with_options(
            base,
            "secret".into(),
            Some("vless".into()),
            NodeMode::Classic,
        );
        let parsed = client.get_audit_rules(1).await.unwrap().unwrap();
        assert_eq!(parsed.len(), 2);
        assert_eq!(parsed[0].id, 7);
        assert_eq!(parsed[0].action, "block");
        assert_eq!(parsed[0].lines.len(), 2);

        client
            .report_audit_records(
                1,
                vec![AuditHit {
                    user_id: 42,
                    rule_id: 7,
                    action: "block".into(),
                    target: "evil.test:443".into(),
                    network: "tcp".into(),
                    ip: "203.0.113.7".into(),
                    count: 3,
                    time: 1_700_000_000,
                }],
            )
            .await
            .unwrap();
        let requests = server.await.unwrap();
        assert!(requests[1].request_line.starts_with("POST "));
        let body: Value = serde_json::from_str(&requests[1].body).unwrap();
        let record = &body["records"][0];
        assert_eq!(record["user_id"], 42);
        assert_eq!(record["rule_id"], 7);
        assert_eq!(record["count"], 3);
        assert_eq!(record["target"], "evil.test:443");
    }

    #[test]
    fn hysteria2_and_anytls_fields_are_normalized() {
        // Gvboard UniProxy hysteria v2 uses `obfs` (type) and `obfs-password`.
        let payload = serde_json::json!({
            "version": 2,
            "host": "hy.example.com",
            "server_port": 8443,
            "server_name": "hy.example.com",
            "up_mbps": 100,
            "down_mbps": 200,
            "ignore_client_bandwidth": false,
            "obfs": "Salamander",
            "obfs-password": "pw",
            "base_config": {"push_interval": 60, "pull_interval": 60}
        });
        let info = parse_node_info(&payload, 1, Some("hysteria2")).unwrap();
        assert_eq!(info.node_type, "hysteria2");
        assert_eq!(info.version, Some(2));
        assert_eq!(info.obfs.as_deref(), Some("salamander"));
        assert_eq!(info.obfs_password.as_deref(), Some("pw"));
        assert_eq!(info.up_mbps, Some(100));
        assert_eq!(info.down_mbps, Some(200));
        assert_eq!(info.tls, Some(1));

        // v2 config spells it `obfs_password` (underscore).
        let v2 = serde_json::json!({
            "protocol": "hysteria2",
            "server_port": 8443,
            "obfs": "salamander",
            "obfs_password": "pw2",
            "up_mbps": 0,
            "down_mbps": 0,
            "ignore_client_bandwidth": true,
            "ports": "20000-20010",
            "hop_interval": 30
        });
        let info = parse_node_info(&v2, 2, None).unwrap();
        assert_eq!(info.obfs_password.as_deref(), Some("pw2"));
        assert_eq!(info.up_mbps, Some(0));
        assert_eq!(info.ports.as_deref(), Some("20000-20010"));
        assert_eq!(info.hop_interval, Some(30));

        // AnyTLS padding_scheme is a JSON array of lines.
        let anytls = serde_json::json!({
            "protocol": "anytls",
            "server_port": 443,
            "server_name": "any.example.com",
            "padding_scheme": ["stop=8", "0=30-30", "1=100-400"]
        });
        let info = parse_node_info(&anytls, 3, None).unwrap();
        assert_eq!(info.node_type, "anytls");
        assert_eq!(
            info.padding_scheme.as_ref().and_then(|v| v.as_array()).map(|a| a.len()),
            Some(3)
        );
    }

    #[test]
    fn shadowsocks_2022_and_trojan_are_parsed() {
        let ss = serde_json::json!({
            "server_port": 8388,
            "cipher": "2022-blake3-aes-256-gcm",
            "obfs": "http",
            "obfs_settings": {"host": "cloudfront.example.com", "path": "/"},
            "server_key": "SERVERKEY"
        });
        let info = parse_node_info(&ss, 4, Some("shadowsocks")).unwrap();
        assert_eq!(info.node_type, "shadowsocks");
        assert_eq!(info.cipher.as_deref(), Some("2022-blake3-aes-256-gcm"));
        assert_eq!(info.server_key.as_deref(), Some("SERVERKEY"));
        // V3Board/Gvboard simple-obfs is normalized into the plugin contract.
        assert_eq!(info.plugin.as_deref(), Some("simple-obfs"));
        let opts = info
            .plugin_opts
            .as_ref()
            .and_then(|v| v.as_str())
            .unwrap_or_default();
        assert!(opts.contains("obfs=http"), "{opts}");
        assert!(opts.contains("obfs-host=cloudfront.example.com"), "{opts}");

        let trojan = serde_json::json!({
            "host": "trojan.example.com",
            "network": "ws",
            "networkSettings": {"path": "/tr", "headers": {"Host": "trojan.example.com"}},
            "server_port": 443,
            "server_name": "trojan.example.com"
        });
        let info = parse_node_info(&trojan, 5, Some("trojan")).unwrap();
        assert_eq!(info.node_type, "trojan");
        assert_eq!(info.tls, Some(1));
        assert_eq!(info.path.as_deref(), Some("/tr"));
        assert_eq!(info.server_name.as_deref(), Some("trojan.example.com"));
    }

    #[test]
    fn panel_failure_detects_soft_errors() {
        assert!(panel_failure(&serde_json::json!({
            "status": "fail", "message": "token is error"
        }))
        .is_some());
        assert!(panel_failure(&serde_json::json!({"error": "Invalid traffic data"})).is_some());
        assert!(panel_failure(&serde_json::json!({"code": 500, "msg": "内部错误"})).is_some());
        assert!(panel_failure(&serde_json::json!({"listen_ip": "0.0.0.0"})).is_some());
        assert!(panel_failure(&serde_json::json!({"server_port": 443, "cipher": "aes-128-gcm"})).is_none());
    }

    #[test]
    fn alivelist_accepts_numbers_and_objects() {
        let body = serde_json::json!({
            "alive": {"7": 3, "9": {"alive_ip": 2}, "bad": 1}
        });
        let map = parse_alivelist(&body);
        assert_eq!(map.get(&7), Some(&3));
        assert_eq!(map.get(&9), Some(&2));
        assert_eq!(map.len(), 2);
    }

    #[test]
    fn etag_quotes_are_stripped_for_v2_config_only() {
        assert_eq!(unquote_etag("\"abc\""), "abc");
        assert_eq!(unquote_etag("abc"), "abc");
        assert_eq!(panel_node_type("hysteria2"), "hysteria");
        assert_eq!(panel_node_type("vmess"), "vmess");
        assert_eq!(core_node_type("hysteria"), "hysteria");
    }
}
