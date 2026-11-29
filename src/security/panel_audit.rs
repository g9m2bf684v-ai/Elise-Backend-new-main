//! Panel-driven audit rules (Gvboard `UniProxy/audit`).
//!
//! Gvboard is the only panel in the family that exposes node audit rules:
//!
//! ```text
//! GET  /api/v1/server/UniProxy/audit?node_type=&node_id=&token=
//!      -> {"rules":[{"id":7,"action":"block","match":["example.com","keyword:torrent"]}]}
//! POST /api/v1/server/UniProxy/audit?node_type=&node_id=&token=
//!      {"records":[{"user_id":42,"rule_id":7,"action":"block","target":"x.com:443",
//!                   "network":"tcp","ip":"1.2.3.4","count":1,"time":1700000000}]}
//! ```
//!
//! Rules arrive already normalized (lowercase, comments stripped) by the panel
//! and use the block-list syntax of [`crate::security::audit::RuleMatcher`], so
//! they are compiled with the same matcher as the local `blockList` file.
//!
//! Enforcement happens in the outbound dialer (`block`/`ban` deny the dial);
//! the panel performs the account ban when it receives a `ban` record, so the
//! node only has to block and report.

use crate::observability::AuditRecord;
use crate::panel::types::{AuditHit, AuditRuleDef};
use crate::security::audit::RuleMatcher;
use parking_lot::RwLock;
use std::collections::HashMap;
use std::net::IpAddr;
use std::hash::{Hash, Hasher};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;

/// Hard cap on buffered, unreported hits (bounded memory on a traffic spike).
const MAX_PENDING_HITS: usize = 4096;

/// What the dialer must do with a target.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PanelVerdict {
    Allow,
    Block,
    Ban,
}

struct CompiledRule {
    id: u64,
    action: String,
    matcher: RuleMatcher,
}

#[derive(Hash, PartialEq, Eq, Clone)]
struct HitKey {
    user_id: u32,
    rule_id: u64,
    target: String,
    network: String,
}

pub struct PanelAudit {
    geo: Arc<crate::geo::GeoEngine>,
    active: AtomicBool,
    /// Hash of the installed rule set, so a 60 s ETag refresh that returns the
    /// same rules does not rebuild every matcher.
    fingerprint: AtomicU64,
    rules: RwLock<Vec<CompiledRule>>,
    hits: RwLock<HashMap<HitKey, AuditHit>>,
}

impl PanelAudit {
    pub fn new(geo: Arc<crate::geo::GeoEngine>) -> Self {
        Self {
            geo,
            active: AtomicBool::new(false),
            fingerprint: AtomicU64::new(0),
            rules: RwLock::new(Vec::new()),
            hits: RwLock::new(HashMap::new()),
        }
    }

    /// Install the rules downloaded from the panel. An empty rule set disables
    /// enforcement but keeps the object usable for later refreshes.
    pub fn set_rules(&self, rules: &[AuditRuleDef]) {
        let mut hasher = std::collections::hash_map::DefaultHasher::new();
        rules.len().hash(&mut hasher);
        for rule in rules {
            rule.id.hash(&mut hasher);
            rule.action.hash(&mut hasher);
            rule.lines.hash(&mut hasher);
        }
        let fingerprint = hasher.finish();
        if self.active.load(Ordering::Acquire) && self.fingerprint.load(Ordering::Acquire) == fingerprint
        {
            return;
        }
        let compiled: Vec<CompiledRule> = rules
            .iter()
            .filter(|rule| !rule.lines.is_empty())
            .map(|rule| {
                let matcher = RuleMatcher::new(self.geo.clone());
                matcher.reload(&rule.lines.join("\n"));
                CompiledRule {
                    id: rule.id,
                    action: rule.action.to_ascii_lowercase(),
                    matcher,
                }
            })
            .collect();
        let count = compiled.len();
        *self.rules.write() = compiled;
        self.fingerprint.store(fingerprint, Ordering::Release);
        self.active.store(count > 0, Ordering::Release);
        tracing::info!(rules = count, "panel audit rules updated");
    }

    /// Clear all rules (panel has audit disabled or the endpoint disappeared).
    pub fn clear(&self) {
        if !self.active.load(Ordering::Acquire) && self.rules.read().is_empty() {
            return;
        }
        self.rules.write().clear();
        self.fingerprint.store(0, Ordering::Release);
        self.active.store(false, Ordering::Release);
    }

    pub fn is_active(&self) -> bool {
        self.active.load(Ordering::Acquire)
    }

    pub fn rule_count(&self) -> usize {
        self.rules.read().len()
    }

    /// Decide whether a dial to `host:port` (optionally resolved to `ip`) is
    /// forbidden by a `block`/`ban` rule.
    pub fn check(&self, host: &str, ip: Option<IpAddr>, port: u16) -> PanelVerdict {
        if !self.is_active() {
            return PanelVerdict::Allow;
        }
        let mut verdict = PanelVerdict::Allow;
        for rule in self.rules.read().iter() {
            if !rule.matcher.matches_full(host, ip, port, None, None) {
                continue;
            }
            match rule.action.as_str() {
                "ban" => return PanelVerdict::Ban,
                "block" => verdict = PanelVerdict::Block,
                // `log` only records.
                _ => {}
            }
        }
        verdict
    }

    /// Match a completed connection against the rules and buffer a hit.
    ///
    /// Called from [`crate::observability::AuditLogger`], which is the one place
    /// where user id, target, network and client IP are all available.
    pub fn observe(&self, record: &AuditRecord) {
        if !self.is_active() {
            return;
        }
        let host = if record.target_host.is_empty() {
            record.target_ip.as_str()
        } else {
            record.target_host.as_str()
        };
        let ip: Option<IpAddr> = record.target_ip.parse().ok();
        let matcher_hit: Option<(u64, String)> = {
            let rules = self.rules.read();
            let mut found = None;
            for rule in rules.iter() {
                if rule
                    .matcher
                    .matches_full(host, ip, record.target_port, Some(record.node_id), Some(&record.network))
                {
                    // Keep the most severe match for reporting; `ban` wins.
                    let better = match (&found, rule.action.as_str()) {
                        (None, _) => true,
                        (Some((_, prev)), "ban") => prev != "ban",
                        (Some((_, prev)), "block") => prev == "log",
                        _ => false,
                    };
                    if better {
                        found = Some((rule.id, rule.action.clone()));
                    }
                }
            }
            found
        };
        let Some((rule_id, action)) = matcher_hit else {
            return;
        };
        let target = if record.target.is_empty() {
            format!("{}:{}", host, record.target_port)
        } else {
            record.target.clone()
        };
        let key = HitKey {
            user_id: record.user_id,
            rule_id,
            target: target.clone(),
            network: record.network.clone(),
        };
        let mut hits = self.hits.write();
        if hits.len() >= MAX_PENDING_HITS && !hits.contains_key(&key) {
            // Drop new keys instead of growing unbounded; existing keys keep
            // aggregating so the panel still sees the volume.
            return;
        }
        let entry = hits.entry(key).or_insert_with(|| AuditHit {
            user_id: record.user_id,
            rule_id,
            action: action.clone(),
            target: target.clone(),
            network: record.network.clone(),
            ip: record.client_ip.clone(),
            count: 0,
            time: chrono::Utc::now().timestamp(),
        });
        entry.count = entry.count.saturating_add(1);
        entry.time = chrono::Utc::now().timestamp();
        if record.client_ip.parse::<IpAddr>().is_ok() {
            entry.ip = record.client_ip.clone();
        }
    }

    /// Take the buffered hits, leaving the buffer empty.
    pub fn drain(&self) -> Vec<AuditHit> {
        let mut hits = self.hits.write();
        if hits.is_empty() {
            return Vec::new();
        }
        std::mem::take(&mut *hits).into_values().collect()
    }

    /// Put hits back after a failed report so the next round retries them.
    pub fn requeue(&self, hits: Vec<AuditHit>) {
        let mut pending = self.hits.write();
        for hit in hits {
            let key = HitKey {
                user_id: hit.user_id,
                rule_id: hit.rule_id,
                target: hit.target.clone(),
                network: hit.network.clone(),
            };
            if let Some(existing) = pending.get_mut(&key) {
                existing.count = existing.count.saturating_add(hit.count);
            } else if pending.len() < MAX_PENDING_HITS {
                pending.insert(key, hit);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn record(user: u32, host: &str, network: &str) -> AuditRecord {
        let mut r = AuditRecord::new(
            1, user, "vless", network, "203.0.113.9", host, 443, 10, 20, 30, "direct", "ok",
        );
        r.target_ip = host.to_string();
        r
    }

    #[test]
    fn block_rules_are_enforced_and_hits_aggregate() {
        let audit = PanelAudit::new(Arc::new(crate::geo::GeoEngine::default()));
        audit.set_rules(&[
            AuditRuleDef {
                id: 3,
                action: "block".into(),
                lines: vec!["keyword:torrent".into()],
            },
            AuditRuleDef {
                id: 4,
                action: "ban".into(),
                lines: vec!["domain:evil.test".into()],
            },
            AuditRuleDef {
                id: 5,
                action: "log".into(),
                lines: vec!["domain:example.com".into()],
            },
        ]);
        assert_eq!(audit.rule_count(), 3);
        assert_eq!(
            audit.check("tracker.torrent.io", None, 80),
            PanelVerdict::Block
        );
        assert_eq!(audit.check("cdn.evil.test", None, 443), PanelVerdict::Ban);
        assert_eq!(audit.check("example.com", None, 443), PanelVerdict::Allow);
        assert_eq!(audit.check("other.test", None, 443), PanelVerdict::Allow);

        audit.observe(&record(42, "tracker.torrent.io", "tcp"));
        audit.observe(&record(42, "tracker.torrent.io", "tcp"));
        audit.observe(&record(42, "example.com", "tcp"));
        let hits = audit.drain();
        assert_eq!(hits.len(), 2);
        let blocked = hits.iter().find(|h| h.rule_id == 3).unwrap();
        assert_eq!(blocked.count, 2);
        assert_eq!(blocked.user_id, 42);
        assert!(audit.drain().is_empty());
    }

    #[test]
    fn empty_rules_disable_enforcement() {
        let audit = PanelAudit::new(Arc::new(crate::geo::GeoEngine::default()));
        audit.set_rules(&[AuditRuleDef {
            id: 1,
            action: "block".into(),
            lines: vec!["*".into()],
        }]);
        assert!(audit.is_active());
        audit.set_rules(&[]);
        assert!(!audit.is_active());
        assert_eq!(audit.check("anything.test", None, 1), PanelVerdict::Allow);
        audit.observe(&record(1, "anything.test", "tcp"));
        assert!(audit.drain().is_empty());
    }
}
