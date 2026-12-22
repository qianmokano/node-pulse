pub mod docker;
pub mod gpu;
pub mod process;
pub mod system;

use std::sync::Mutex;

use chrono::{SecondsFormat, Utc};

use crate::collector::docker::DockerCollector;
use crate::collector::gpu::GpuThermalCollector;
use crate::collector::process::ProcessCollector;
use crate::collector::system::SystemCollector;
use crate::model::{DiskMetrics, DockerMetrics, ProcessMetrics, TelemetrySnapshot, SCHEMA_VERSION};

#[derive(Default, Clone)]
struct SlowCache {
    disks: Vec<DiskMetrics>,
    docker: DockerMetrics,
    top_processes: Vec<ProcessMetrics>,
}

pub struct CollectorSuite {
    system: Mutex<SystemCollector>,
    gpu_thermal: Mutex<GpuThermalCollector>,
    processes: Mutex<ProcessCollector>,
    docker: DockerCollector,
    slow_cache: Mutex<SlowCache>,
}

impl CollectorSuite {
    pub fn new(top_processes: usize, docker_socket: Option<String>) -> Self {
        Self {
            system: Mutex::new(SystemCollector::new()),
            gpu_thermal: Mutex::new(GpuThermalCollector::new()),
            processes: Mutex::new(ProcessCollector::new(top_processes)),
            docker: DockerCollector::new(docker_socket),
            slow_cache: Mutex::new(SlowCache::default()),
        }
    }

    pub async fn collect_full(&self) -> TelemetrySnapshot {
        self.refresh_slow().await;
        self.collect_fast().await
    }

    pub async fn refresh_slow(&self) {
        let disks = {
            if let Ok(mut sys) = self.system.lock() {
                sys.collect_disks()
            } else {
                Vec::new()
            }
        };

        let top_processes = {
            if let Ok(mut proc_col) = self.processes.lock() {
                proc_col.collect()
            } else {
                Vec::new()
            }
        };

        let docker = self.docker.collect().await;

        if let Ok(mut cache) = self.slow_cache.lock() {
            cache.disks = disks;
            cache.docker = docker;
            cache.top_processes = top_processes;
        }
    }

    pub async fn collect_fast(&self) -> TelemetrySnapshot {
        let (host, cpu, memory, network) = {
            if let Ok(mut sys) = self.system.lock() {
                sys.collect_fast()
            } else {
                SystemCollector::fallback_fast()
            }
        };

        let (gpu, thermal) = {
            if let Ok(mut gt) = self.gpu_thermal.lock() {
                gt.collect()
            } else {
                Default::default()
            }
        };

        let slow = self
            .slow_cache
            .lock()
            .map(|g| g.clone())
            .unwrap_or_default();

        TelemetrySnapshot {
            schema_version: SCHEMA_VERSION,
            timestamp: Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true),
            host,
            cpu,
            memory,
            disks: slow.disks,
            network,
            gpu,
            thermal,
            docker: slow.docker,
            top_processes: slow.top_processes,
        }
    }
}
