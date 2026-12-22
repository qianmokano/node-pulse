use std::collections::HashSet;
use std::time::Instant;

use sysinfo::{CpuRefreshKind, Disks, MemoryRefreshKind, Networks, RefreshKind, System};

use crate::model::{
    CpuMetrics, DiskMetrics, HostInfo, MemoryMetrics, NetworkMetrics, AGENT_VERSION,
};

/// sysinfo constructors fail only on unsupported platforms or when basic kernel queries fail.
pub(crate) const UNSUPPORTED_OS: &str = "system metrics are unavailable on this OS";

pub struct SystemCollector {
    sys: System,
    disks: Disks,
    networks: Networks,
    last_net_sample: Instant,
    last_rx_total: u64,
    last_tx_total: u64,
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

        let disks = Disks::new_with_refreshed_list().expect(UNSUPPORTED_OS);
        let networks = Networks::new_with_refreshed_list().expect(UNSUPPORTED_OS);
        let (rx_total, tx_total, _) = aggregate_network(&networks);

        Self {
            sys,
            disks,
            networks,
            last_net_sample: Instant::now(),
            last_rx_total: rx_total,
            last_tx_total: tx_total,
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
        let (rx_total, tx_total, primary) = aggregate_network(&self.networks);

        let (rx_rate, tx_rate) = if elapsed >= 0.1 {
            let rx_delta = rx_total.saturating_sub(self.last_rx_total);
            let tx_delta = tx_total.saturating_sub(self.last_tx_total);
            (
                (rx_delta as f64 / elapsed) as u64,
                (tx_delta as f64 / elapsed) as u64,
            )
        } else {
            (0, 0)
        };

        self.last_net_sample = now;
        self.last_rx_total = rx_total;
        self.last_tx_total = tx_total;

        NetworkMetrics {
            rx_bytes_per_sec: rx_rate,
            tx_bytes_per_sec: tx_rate,
            rx_total_bytes: rx_total,
            tx_total_bytes: tx_total,
            primary_interface: primary,
        }
    }

    pub fn collect_disks(&mut self) -> Vec<DiskMetrics> {
        self.disks.refresh(true);
        let mut seen_mounts = HashSet::new();
        let mut result = Vec::new();

        for disk in &self.disks {
            let mount = disk.mount_point().to_string_lossy().to_string();
            let fs_type = disk.file_system().to_string_lossy().to_lowercase();
            let total = disk.total_space();
            if total == 0 || !should_include_disk(&mount, &fs_type) {
                continue;
            }
            if !seen_mounts.insert(mount.clone()) {
                continue;
            }
            let available = disk.available_space();
            let used = total.saturating_sub(available);
            let used_percent = round1((used as f64 / total as f64) * 100.0).clamp(0.0, 100.0);

            result.push(DiskMetrics {
                mount_point: mount,
                device: disk.name().to_string_lossy().to_string(),
                fs_type,
                total_bytes: total,
                used_bytes: used,
                used_percent,
                read_bytes_per_sec: 0,
                write_bytes_per_sec: 0,
            });
        }

        result.sort_by(|a, b| a.mount_point.cmp(&b.mount_point));
        result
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

fn should_include_disk(mount: &str, fs_type: &str) -> bool {
    const IGNORED_FS: &[&str] = &[
        "tmpfs",
        "devtmpfs",
        "devfs",
        "overlay",
        "squashfs",
        "proc",
        "sysfs",
        "cgroup",
        "cgroup2",
        "autofs",
        "ramfs",
        "fuse.lxcfs",
    ];
    if IGNORED_FS.contains(&fs_type) {
        return false;
    }
    if mount.starts_with("/System/Volumes/")
        || mount.starts_with("/private/var/vm")
        || mount.starts_with("/snap/")
        || mount.starts_with("/boot/efi")
        || mount.starts_with("/run/")
        || mount.starts_with("/dev")
    {
        return false;
    }
    true
}

fn aggregate_network(networks: &Networks) -> (u64, u64, String) {
    let mut rx_total = 0u64;
    let mut tx_total = 0u64;
    let mut primary = String::new();
    let mut primary_traffic = 0u64;

    for (name, data) in networks {
        let name = name.to_string_lossy();
        let name = name.as_ref();
        if is_ignored_iface(name) {
            continue;
        }
        let rx = data.total_received();
        let tx = data.total_transmitted();
        rx_total = rx_total.saturating_add(rx);
        tx_total = tx_total.saturating_add(tx);
        let traffic = rx.saturating_add(tx);
        if traffic >= primary_traffic {
            primary_traffic = traffic;
            primary = name.to_string();
        }
    }

    (rx_total, tx_total, primary)
}

fn is_ignored_iface(name: &str) -> bool {
    name == "lo"
        || name == "lo0"
        || name.starts_with("docker")
        || name.starts_with("veth")
        || name.starts_with("br-")
        || name.starts_with("awdl")
        || name.starts_with("llw")
        || name.starts_with("bridge")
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
    fn filters_virtual_and_system_snapshot_mounts() {
        assert!(should_include_disk("/", "apfs"));
        assert!(should_include_disk("/data", "ext4"));
        assert!(!should_include_disk("/System/Volumes/VM", "apfs"));
        assert!(!should_include_disk("/run/user/1000", "tmpfs"));
        assert!(!should_include_disk("/snap/core/123", "squashfs"));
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
