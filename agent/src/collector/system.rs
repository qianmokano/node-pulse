use std::collections::HashMap;
use std::time::Instant;

use sysinfo::{CpuRefreshKind, MemoryRefreshKind, Networks, RefreshKind, System};

use crate::model::{CpuMetrics, HostInfo, MemoryMetrics, NetworkMetrics, AGENT_VERSION};

/// sysinfo constructors fail only on unsupported platforms or when basic kernel queries fail.
pub(crate) const UNSUPPORTED_OS: &str = "system metrics are unavailable on this OS";

/// Received and sent bytes of each counted interface since it exists.
type Traffic = HashMap<String, (u64, u64)>;

pub struct SystemCollector {
    sys: System,
    networks: Networks,
    last_net_sample: Instant,
    last_traffic: Traffic,
}

impl SystemCollector {
    pub fn new() -> Self {
        let mut sys = System::new_with_specifics(
            RefreshKind::nothing()
                .with_cpu(CpuRefreshKind::everything())
                .with_memory(MemoryRefreshKind::everything()),
        )
        .expect(UNSUPPORTED_OS);
        sys.refresh_cpu_all();
        sys.refresh_memory();

        let networks = Networks::new_with_refreshed_list().expect(UNSUPPORTED_OS);
        let last_traffic = counted_traffic(&networks);

        Self {
            sys,
            networks,
            last_net_sample: Instant::now(),
            last_traffic,
        }
    }

    pub fn collect_fast(&mut self) -> (HostInfo, CpuMetrics, MemoryMetrics, NetworkMetrics) {
        self.sys.refresh_cpu_usage();
        self.sys.refresh_memory();
        self.networks.refresh(true);

        let host = self.collect_host();
        let cpu = self.collect_cpu();
        let memory = self.collect_memory();
        let network = self.collect_network();
        (host, cpu, memory, network)
    }

    pub fn fallback_fast() -> (HostInfo, CpuMetrics, MemoryMetrics, NetworkMetrics) {
        (
            HostInfo {
                hostname: "unknown".to_string(),
                os: normalized_os().to_string(),
                arch: std::env::consts::ARCH.to_string(),
                platform: "unknown".to_string(),
                kernel: "unknown".to_string(),
                cpu_model: "unknown".to_string(),
                cpu_cores_logical: 0,
                uptime_seconds: 0,
                agent_version: AGENT_VERSION.to_string(),
            },
            CpuMetrics {
                usage_percent: 0.0,
                per_core_percent: Vec::new(),
                load1: 0.0,
                load5: 0.0,
                load15: 0.0,
            },
            MemoryMetrics {
                total_bytes: 0,
                used_bytes: 0,
                available_bytes: 0,
                used_percent: 0.0,
                swap_total_bytes: 0,
                swap_used_bytes: 0,
                pressure: "normal".to_string(),
            },
            NetworkMetrics {
                rx_bytes_per_sec: 0,
                tx_bytes_per_sec: 0,
                rx_total_bytes: 0,
                tx_total_bytes: 0,
                primary_interface: String::new(),
            },
        )
    }

    fn collect_host(&self) -> HostInfo {
        let cpu_model = self
            .sys
            .cpus()
            .first()
            .map(|c| c.brand().trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "Unknown CPU".to_string());

        HostInfo {
            hostname: System::host_name().unwrap_or_else(|_| "unknown".to_string()),
            os: normalized_os().to_string(),
            arch: std::env::consts::ARCH.to_string(),
            platform: System::long_os_version()
                .unwrap_or_else(|_| format!("{} {}", std::env::consts::OS, std::env::consts::ARCH)),
            kernel: System::kernel_version().unwrap_or_else(|_| "unknown".to_string()),
            cpu_model,
            cpu_cores_logical: self.sys.cpus().len() as u32,
            uptime_seconds: System::uptime().unwrap_or(0),
            agent_version: AGENT_VERSION.to_string(),
        }
    }

    fn collect_cpu(&self) -> CpuMetrics {
        let per_core: Vec<f64> = self
            .sys
            .cpus()
            .iter()
            .map(|c| round1(c.usage() as f64))
            .collect();
        let usage = round1(self.sys.global_cpu_usage() as f64);
        let load = System::load_average().unwrap_or_default();
        CpuMetrics {
            usage_percent: usage.clamp(0.0, 100.0),
            per_core_percent: per_core,
            load1: round2(load.one),
            load5: round2(load.five),
            load15: round2(load.fifteen),
        }
    }

    fn collect_memory(&self) -> MemoryMetrics {
        let total = self.sys.total_memory();
        let (used, available) = platform_memory_usage(&self.sys, total);
        let used_percent = if total > 0 {
            round1((used as f64 / total as f64) * 100.0).clamp(0.0, 100.0)
        } else {
            0.0
        };
        let pressure = if used_percent >= 90.0 {
            "critical"
        } else if used_percent >= 78.0 {
            "warn"
        } else {
            "normal"
        };

        MemoryMetrics {
            total_bytes: total,
            used_bytes: used,
            available_bytes: available,
            used_percent,
            swap_total_bytes: self.sys.total_swap(),
            swap_used_bytes: self.sys.used_swap(),
            pressure: pressure.to_string(),
        }
    }

    fn collect_network(&mut self) -> NetworkMetrics {
        let now = Instant::now();
        let elapsed = now.duration_since(self.last_net_sample).as_secs_f64();
        let traffic = counted_traffic(&self.networks);

        let (rx_rate, tx_rate) = if elapsed >= 0.1 {
            let (rx, tx) = traffic_since(&self.last_traffic, &traffic);
            ((rx as f64 / elapsed) as u64, (tx as f64 / elapsed) as u64)
        } else {
            (0, 0)
        };
        let primary = traffic
            .iter()
            .max_by_key(|(name, (rx, tx))| (rx.saturating_add(*tx), *name))
            .map(|(name, _)| name.clone())
            .unwrap_or_default();
        let rx_total = traffic.values().map(|(rx, _)| rx).sum();
        let tx_total = traffic.values().map(|(_, tx)| tx).sum();

        self.last_net_sample = now;
        self.last_traffic = traffic;

        NetworkMetrics {
            rx_bytes_per_sec: rx_rate,
            tx_bytes_per_sec: tx_rate,
            rx_total_bytes: rx_total,
            tx_total_bytes: tx_total,
            primary_interface: primary,
        }
    }
}

impl Default for SystemCollector {
    fn default() -> Self {
        Self::new()
    }
}

fn normalized_os() -> &'static str {
    std::env::consts::OS
}

fn counted_traffic(networks: &Networks) -> Traffic {
    let mut traffic: Traffic = networks
        .iter()
        .map(|(name, data)| {
            let bytes = (data.total_received(), data.total_transmitted());
            (name.to_string_lossy().into_owned(), bytes)
        })
        .collect();
    let counted = counted_ifaces(traffic.keys().cloned().collect(), is_physical_iface);
    traffic.retain(|name, _| counted.contains(name));
    traffic
}

/// Compares each interface with itself, because one that appears or is counted from now on brings along
/// all its earlier traffic.
fn traffic_since(previous: &Traffic, current: &Traffic) -> (u64, u64) {
    current
        .iter()
        .filter_map(|(name, now)| previous.get(name).map(|before| (before, now)))
        .fold((0, 0), |(rx, tx), (before, now)| {
            (
                rx + now.0.saturating_sub(before.0),
                tx + now.1.saturating_sub(before.1),
            )
        })
}

/// Bridges, bonds and VLANs repeat the traffic of the physical interfaces below them, so only physical
/// ones count where they can be told apart. Containers have none, and macOS does not say.
fn counted_ifaces(mut names: Vec<String>, is_physical: impl Fn(&str) -> bool) -> Vec<String> {
    names.retain(|name| !is_ignored_iface(name));
    if names.iter().any(|name| is_physical(name)) {
        names.retain(|name| is_physical(name));
    }
    names
}

fn is_physical_iface(name: &str) -> bool {
    cfg!(target_os = "linux")
        && std::path::Path::new("/sys/class/net")
            .join(name)
            .join("device")
            .exists()
}

fn is_ignored_iface(name: &str) -> bool {
    // Tunnelled traffic is counted again on the physical interface that carries it.
    const TUNNEL_PREFIXES: &[&str] = &["utun", "tun", "tap", "wg", "tailscale", "zt", "ipsec"];
    TUNNEL_PREFIXES.iter().any(|p| name.starts_with(p))
        || name == "lo"
        || name == "lo0"
        || name.starts_with("docker")
        || name.starts_with("veth")
        || name.starts_with("br-")
        || name.starts_with("awdl")
        || name.starts_with("llw")
        || name.starts_with("bridge")
        || name.starts_with("bond")
        || name.starts_with("vlan")
}

#[cfg(target_os = "macos")]
fn platform_memory_usage(sys: &System, total: u64) -> (u64, u64) {
    if let Some((used, available)) = macos_activity_monitor_memory(total) {
        return (used, available);
    }
    let available = sys.available_memory();
    let used = total.saturating_sub(available);
    (used, available)
}

#[cfg(not(target_os = "macos"))]
fn platform_memory_usage(sys: &System, total: u64) -> (u64, u64) {
    let available = sys.available_memory();
    let used = total.saturating_sub(available);
    (used, available)
}

/// Computes macOS memory usage aligned with Activity Monitor:
/// App Memory (internal - purgeable) + Wired + Compressed.
#[cfg(target_os = "macos")]
fn macos_activity_monitor_memory(total: u64) -> Option<(u64, u64)> {
    use libc::{c_int, c_uint, vm_statistics64, HOST_VM_INFO64, HOST_VM_INFO64_COUNT};

    extern "C" {
        fn mach_host_self() -> c_uint;
        fn host_page_size(host: c_uint, out_page_size: *mut libc::vm_size_t) -> c_int;
        fn host_statistics64(
            host_priv: c_uint,
            flavor: c_int,
            host_info_out: *mut libc::integer_t,
            host_info_outCnt: *mut c_uint,
        ) -> c_int;
    }

    unsafe {
        let host = mach_host_self();
        let mut page_size: libc::vm_size_t = 0;
        if host_page_size(host, &mut page_size) != 0 || page_size == 0 {
            return None;
        }
        let mut stats: vm_statistics64 = std::mem::zeroed();
        let mut count: c_uint = HOST_VM_INFO64_COUNT;
        let kr = host_statistics64(
            host,
            HOST_VM_INFO64,
            (&mut stats as *mut vm_statistics64).cast::<libc::integer_t>(),
            &mut count,
        );
        if kr != 0 {
            return None;
        }

        let ps = page_size as u64;
        let app_pages =
            (stats.internal_page_count as u64).saturating_sub(stats.purgeable_count as u64);
        let wired_pages = stats.wire_count as u64;
        let compressed_pages = stats.compressor_page_count as u64;

        let used = app_pages
            .saturating_add(wired_pages)
            .saturating_add(compressed_pages)
            .saturating_mul(ps)
            .min(total);
        let available = total.saturating_sub(used);
        Some((used, available))
    }
}

pub fn round1(v: f64) -> f64 {
    (v * 10.0).round() / 10.0
}

pub fn round2(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ignores_tunnels_whose_traffic_also_crosses_a_physical_interface() {
        for name in ["utun7", "tailscale0", "wg0", "tun0", "tap0", "lo0"] {
            assert!(is_ignored_iface(name), "{name}");
        }
        for name in ["en0", "eth0", "wlan0", "enp3s0"] {
            assert!(!is_ignored_iface(name), "{name}");
        }
    }

    #[test]
    fn counts_traffic_only_on_physical_interfaces_if_there_are_any() {
        let names = |list: &[&str]| list.iter().map(|n| n.to_string()).collect::<Vec<_>>();
        let host = names(&["lo", "enp3s0", "br0", "enp3s0.100", "virbr0", "cni0"]);
        assert_eq!(counted_ifaces(host, |n| n == "enp3s0"), ["enp3s0"]);
        let container = names(&["lo", "eth0"]);
        assert_eq!(counted_ifaces(container, |_| false), ["eth0"]);
    }

    #[test]
    fn interfaces_that_come_and_go_do_not_count_as_traffic() {
        let traffic = |list: &[(&str, u64)]| -> Traffic {
            list.iter()
                .map(|(name, bytes)| (name.to_string(), (*bytes, *bytes)))
                .collect()
        };
        let adapter = traffic(&[("enx1", 2_000)]);
        let bridge = traffic(&[("cni0", 50_000)]);
        assert_eq!(traffic_since(&adapter, &bridge), (0, 0));
        assert_eq!(traffic_since(&bridge, &adapter), (0, 0));
        let both = traffic(&[("enx1", 2_300), ("eth0", 9_000)]);
        assert_eq!(traffic_since(&adapter, &both), (300, 300));
        // The counters started again at zero.
        assert_eq!(traffic_since(&adapter, &traffic(&[("enx1", 5)])), (0, 0));
    }

    #[test]
    fn collector_produces_valid_fast_metrics() {
        let mut col = SystemCollector::new();
        let (host, cpu, mem, _net) = col.collect_fast();
        assert!(!host.hostname.is_empty());
        assert!(host.cpu_cores_logical >= 1);
        assert!(mem.total_bytes > 0);
        assert!((0.0..=100.0).contains(&cpu.usage_percent));
        assert!((0.0..=100.0).contains(&mem.used_percent));
    }
}
