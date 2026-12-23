pub mod disk;
pub mod docker;
pub mod gpu;
pub mod process;
pub mod system;

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use chrono::{SecondsFormat, Utc};

use crate::collector::disk::DiskCollector;
use crate::collector::docker::DockerCollector;
use crate::collector::gpu::GpuThermalCollector;
use crate::collector::process::ProcessCollector;
use crate::collector::system::SystemCollector;
use crate::model::{
    DiskMetrics, DockerMetrics, GpuMetrics, ProcessMetrics, TelemetrySnapshot, ThermalMetrics,
    SCHEMA_VERSION,
};

/// How long a snapshot waits for new GPU and thermal values before it reuses the last ones.
const GPU_WAIT: Duration = Duration::from_secs(1);
/// Older GPU and thermal values are dropped, because their source is stuck.
const GPU_MAX_AGE: Duration = Duration::from_secs(30);

#[derive(Default, Clone)]
struct SlowCache {
    disks: Vec<DiskMetrics>,
    docker: DockerMetrics,
    top_processes: Vec<ProcessMetrics>,
}

type GpuThermal = (GpuMetrics, ThermalMetrics);

/// Collectors that can block, on a dead mount or a hung driver, run on blocking threads, so that they
/// hold up neither each other nor the rest of the snapshot.
pub struct CollectorSuite {
    system: Mutex<SystemCollector>,
    gpu_thermal: Arc<Mutex<GpuThermalCollector>>,
    disks: Arc<Mutex<DiskCollector>>,
    processes: Arc<Mutex<ProcessCollector>>,
    docker: DockerCollector,
    slow_cache: Mutex<SlowCache>,
    gpu_cache: Arc<Mutex<Option<(GpuThermal, Instant)>>>,
}

impl CollectorSuite {
    pub fn new(top_processes: usize, docker_socket: Option<String>) -> Self {
        Self {
            system: Mutex::new(SystemCollector::new()),
            gpu_thermal: Arc::new(Mutex::new(GpuThermalCollector::new())),
            disks: Arc::new(Mutex::new(DiskCollector::new())),
            processes: Arc::new(Mutex::new(ProcessCollector::new(top_processes))),
            docker: DockerCollector::new(docker_socket),
            slow_cache: Mutex::new(SlowCache::default()),
            gpu_cache: Arc::default(),
        }
    }

    /// Each part is stored as soon as it is ready, so a stuck one does not discard the others.
    pub async fn refresh_slow(&self) {
        tokio::join!(
            async {
                if let Some(disks) = run_blocking(&self.disks, DiskCollector::collect).await {
                    self.update_slow(|cache| cache.disks = disks);
                }
            },
            async {
                if let Some(top) = run_blocking(&self.processes, ProcessCollector::collect).await {
                    self.update_slow(|cache| cache.top_processes = top);
                }
            },
            async {
                let docker = self.docker.collect().await;
                self.update_slow(|cache| cache.docker = docker);
            },
        );
    }

    fn update_slow(&self, update: impl FnOnce(&mut SlowCache)) {
        if let Ok(mut cache) = self.slow_cache.lock() {
            update(&mut cache);
        }
    }

    async fn collect_gpu_thermal(&self) -> GpuThermal {
        let cache = self.gpu_cache.clone();
        let refresh = run_blocking(&self.gpu_thermal, move |collector| {
            let values = collector.collect();
            // Stored here because a slow collection finishes after its caller stopped waiting.
            if let Ok(mut cache) = cache.lock() {
                *cache = Some((values, Instant::now()));
            }
        });
        let _ = tokio::time::timeout(GPU_WAIT, refresh).await;

        self.gpu_cache
            .lock()
            .ok()
            .and_then(|cache| cache.clone())
            .filter(|(_, at)| at.elapsed() < GPU_MAX_AGE)
            .map(|(values, _)| values)
            .unwrap_or_default()
    }

    pub async fn collect_fast(&self) -> TelemetrySnapshot {
        let (gpu, thermal) = self.collect_gpu_thermal().await;

        let (host, cpu, memory, network) = {
            if let Ok(mut sys) = self.system.lock() {
                sys.collect_fast()
            } else {
                SystemCollector::fallback_fast()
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

/// Runs `work` on a blocking thread. Returns None if an earlier call is still stuck, so that stuck
/// calls do not pile up threads.
async fn run_blocking<C, T>(
    collector: &Arc<Mutex<C>>,
    work: impl FnOnce(&mut C) -> T + Send + 'static,
) -> Option<T>
where
    C: Send + 'static,
    T: Send + 'static,
{
    let collector = collector.clone();
    tokio::task::spawn_blocking(move || collector.try_lock().ok().map(|mut c| work(&mut c)))
        .await
        .ok()
        .flatten()
}

#[cfg(test)]
mod tests {
    use super::*;

    // Holding the locks is what makes the collectors look stuck.
    #[allow(clippy::await_holding_lock)]
    #[tokio::test]
    async fn a_stuck_collector_is_skipped_and_the_others_continue() {
        let suite = CollectorSuite::new(5, Some("/nonexistent.sock".to_string()));
        let stuck_disks = suite.disks.clone();
        let stuck_gpu = suite.gpu_thermal.clone();
        let _disks = stuck_disks.lock().unwrap();
        let _gpu = stuck_gpu.lock().unwrap();

        let snapshot = tokio::time::timeout(Duration::from_secs(10), async {
            suite.refresh_slow().await;
            suite.collect_fast().await
        })
        .await
        .expect("stuck collectors must not block");

        assert!(snapshot.disks.is_empty());
        assert!(!snapshot.gpu.available);
        assert!(!snapshot.top_processes.is_empty());
        assert!(snapshot.memory.total_bytes > 0);
    }
}
