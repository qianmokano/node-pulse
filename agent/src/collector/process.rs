use std::collections::{HashMap, HashSet};

use sysinfo::{ProcessRefreshKind, ProcessesToUpdate, RefreshKind, System, Users};

use crate::collector::system::{round1, UNSUPPORTED_OS};
use crate::model::ProcessMetrics;

pub struct ProcessCollector {
    sys: System,
    users: Users,
    limit: usize,
}

impl ProcessCollector {
    pub fn new(limit: usize) -> Self {
        let mut sys = System::new_with_specifics(
            RefreshKind::nothing().with_processes(
                ProcessRefreshKind::nothing()
                    .with_cpu()
                    .with_memory()
                    .with_user(sysinfo::UpdateKind::OnlyIfNotSet)
                    .with_cmd(sysinfo::UpdateKind::OnlyIfNotSet),
            ),
        )
        .expect(UNSUPPORTED_OS);
        sys.refresh_processes(ProcessesToUpdate::All, true);
        let users = Users::new_with_refreshed_list().expect(UNSUPPORTED_OS);
        Self {
            sys,
            users,
            limit: limit.clamp(1, 50),
        }
    }

    pub fn collect(&mut self) -> Vec<ProcessMetrics> {
        self.sys.refresh_processes(ProcessesToUpdate::All, true);

        let user_map: HashMap<String, String> = self
            .users
            .iter()
            .map(|u| (u.id().to_string(), u.name().to_string()))
            .collect();

        let mut all: Vec<ProcessMetrics> = self
            .sys
            .processes()
            .values()
            .map(|p| {
                let uid_str = p
                    .user_id()
                    .map(|u| u.to_string())
                    .unwrap_or_else(|| "-".to_string());
                let user = user_map.get(&uid_str).cloned().unwrap_or(uid_str);
                let name = p.name().to_string_lossy().to_string();
                let cmd_parts: Vec<String> = p
                    .cmd()
                    .iter()
                    .map(|s| s.to_string_lossy().to_string())
                    .collect();
                let command = if cmd_parts.is_empty() {
                    name.clone()
                } else {
                    truncate_str(&cmd_parts.join(" "), 160)
                };

                ProcessMetrics {
                    pid: p.pid().as_u32(),
                    name,
                    user,
                    cpu_percent: round1(p.cpu_usage() as f64),
                    memory_bytes: p.memory(),
                    command,
                }
            })
            .collect();

        // Take top N by CPU and top N by memory, deduplicated, sorted by CPU desc then memory desc.
        let mut by_cpu = all.clone();
        by_cpu.sort_by(|a, b| {
            b.cpu_percent
                .total_cmp(&a.cpu_percent)
                .then_with(|| b.memory_bytes.cmp(&a.memory_bytes))
        });

        all.sort_by(|a, b| {
            b.memory_bytes
                .cmp(&a.memory_bytes)
                .then_with(|| b.cpu_percent.total_cmp(&a.cpu_percent))
        });

        let mut seen = HashSet::new();
        let mut merged = Vec::with_capacity(self.limit * 2);
        for proc_item in by_cpu
            .into_iter()
            .take(self.limit)
            .chain(all.into_iter().take(self.limit))
        {
            if seen.insert(proc_item.pid) {
                merged.push(proc_item);
            }
        }

        merged.sort_by(|a, b| {
            b.cpu_percent
                .total_cmp(&a.cpu_percent)
                .then_with(|| b.memory_bytes.cmp(&a.memory_bytes))
        });
        merged
    }
}

fn truncate_str(s: &str, max_chars: usize) -> String {
    if s.chars().count() <= max_chars {
        s.to_string()
    } else {
        let mut out: String = s.chars().take(max_chars.saturating_sub(1)).collect();
        out.push('…');
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn truncate_handles_utf8_safely() {
        assert_eq!(truncate_str("hello", 10), "hello");
        assert_eq!(truncate_str("你好世界测试字符串", 5), "你好世界…");
    }

    #[test]
    fn process_collector_returns_non_empty_list() {
        let mut col = ProcessCollector::new(5);
        let procs = col.collect();
        assert!(!procs.is_empty());
        assert!(procs.len() <= 10);
    }
}
