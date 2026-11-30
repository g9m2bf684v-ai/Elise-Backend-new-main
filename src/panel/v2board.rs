//! V2Board / V3Board / Gvboard-compatible adapter.
//!
//! V3Board and Gvboard expose the same node API as V2Board (`UniProxy/*` plus
//! `/api/v2/server/config`), so the actual implementation lives in
//! [`crate::panel::uniproxy`] and this type only fixes the defaults:
//!
//! * node mode `auto`: a v2node row is served by `/api/v2/server/config`, a
//!   classic per-protocol row (`vless`, `trojan`, ...) by `UniProxy/config`;
//! * audit rules are pulled only when the panel answers them (Gvboard).

use crate::panel::types::{AuditHit, AuditRuleDef, NodeInfo, NodeStatusReport, OnlineDeviceItem, TrafficItem, User};
use crate::panel::uniproxy::{BoxError, NodeMode, UniProxyClient};
use async_trait::async_trait;
use std::collections::HashMap;

pub struct V2BoardClient {
    inner: UniProxyClient,
}

impl V2BoardClient {
    pub fn new(base_url: String, token: String) -> Self {
        Self {
            inner: UniProxyClient::with_options(base_url, token, None, NodeMode::Auto),
        }
    }

    /// `node_type` is the locally configured protocol (`install.sh --node-type`).
    /// It is required for classic (non-v2node) panels and optional otherwise.
    pub fn with_options(
        base_url: String,
        token: String,
        node_type: Option<String>,
        node_mode: NodeMode,
    ) -> Self {
        Self::with_options_secure(base_url, token, node_type, node_mode, false)
    }

    /// `insecure` skips certificate verification for the panel connection.
    pub fn with_options_secure(
        base_url: String,
        token: String,
        node_type: Option<String>,
        node_mode: NodeMode,
        insecure: bool,
    ) -> Self {
        Self {
            inner: UniProxyClient::with_options_secure(
                base_url, token, node_type, node_mode, insecure,
            ),
        }
    }

    pub async fn get_node_info(&self, node_id: u32) -> Result<NodeInfo, BoxError> {
        self.inner.get_node_info(node_id).await
    }

    pub async fn get_users(&self, node_id: u32) -> Result<Vec<User>, BoxError> {
        self.inner.get_users(node_id).await
    }

    pub async fn report_traffic(
        &self,
        node_id: u32,
        traffic: Vec<TrafficItem>,
    ) -> Result<(), BoxError> {
        self.inner.report_traffic(node_id, traffic).await
    }

    pub async fn report_online_devices(
        &self,
        node_id: u32,
        devices: Vec<OnlineDeviceItem>,
    ) -> Result<(), BoxError> {
        self.inner.report_online_devices(node_id, devices).await
    }

    pub async fn get_user_alivelist(&self, node_id: u32) -> Result<HashMap<u32, u32>, BoxError> {
        self.inner.get_user_alivelist(node_id).await
    }

    pub async fn report_node_status(
        &self,
        _node_id: u32,
        _status: &NodeStatusReport,
    ) -> Result<(), BoxError> {
        // V2Board/V3Board/Gvboard have no node status endpoint. Heartbeats are
        // implicit: `user` pulls and `push`/`alive` reports mark the node online.
        Ok(())
    }

    pub async fn get_audit_rules(
        &self,
        node_id: u32,
    ) -> Result<Option<Vec<AuditRuleDef>>, BoxError> {
        self.inner.get_audit_rules(node_id).await
    }

    pub async fn report_audit_records(
        &self,
        node_id: u32,
        records: Vec<AuditHit>,
    ) -> Result<(), BoxError> {
        self.inner.report_audit_records(node_id, records).await
    }
}

#[async_trait]
impl crate::panel::PanelClient for V2BoardClient {
    async fn get_node_info(&self, node_id: u32) -> Result<NodeInfo, BoxError> {
        V2BoardClient::get_node_info(self, node_id).await
    }
    async fn get_users(&self, node_id: u32) -> Result<Vec<User>, BoxError> {
        V2BoardClient::get_users(self, node_id).await
    }
    async fn report_traffic(
        &self,
        node_id: u32,
        traffic: Vec<TrafficItem>,
    ) -> Result<(), BoxError> {
        V2BoardClient::report_traffic(self, node_id, traffic).await
    }
    async fn report_online_devices(
        &self,
        node_id: u32,
        devices: Vec<OnlineDeviceItem>,
    ) -> Result<(), BoxError> {
        V2BoardClient::report_online_devices(self, node_id, devices).await
    }
    async fn get_user_alivelist(&self, node_id: u32) -> Result<HashMap<u32, u32>, BoxError> {
        V2BoardClient::get_user_alivelist(self, node_id).await
    }
    async fn report_node_status(
        &self,
        node_id: u32,
        status: &NodeStatusReport,
    ) -> Result<(), BoxError> {
        V2BoardClient::report_node_status(self, node_id, status).await
    }
    async fn get_audit_rules(
        &self,
        node_id: u32,
    ) -> Result<Option<Vec<AuditRuleDef>>, BoxError> {
        V2BoardClient::get_audit_rules(self, node_id).await
    }
    async fn report_audit_records(
        &self,
        node_id: u32,
        records: Vec<AuditHit>,
    ) -> Result<(), BoxError> {
        V2BoardClient::report_audit_records(self, node_id, records).await
    }
}
