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
/// The same limit for processes, or three intervals if that is longer. Disks and containers are instead
/// marked as stale, because without them a full disk would look like an empty one.
const SLOW_MIN_MAX_AGE: Duration = Duration::from_secs(60);

type GpuThermal = (GpuMetrics, ThermalMetrics);

/// The last values of a collector and when they were stored.
#[derive(Default, Clone)]
struct Cached<T>(Arc<Mutex<Option<(T, Instant)>>>);

impl<T: Clone + Default> Cached<T> {
    fn store(&self, value: T) {
        if let Ok(mut slot) = self.0.lock() {
            *slot = Some((value, Instant::now()));
        }
    }

    /// Empty when the values are too old, so that those of a stuck collector do not look live.
    fn fresh(&self, max_age: Duration) -> T {
        let slot = self.0.lock().ok().and_then(|slot| slot.clone());
        slot.filter(|(_, at)| at.elapsed() < max_age)
            .map(|(value, _)| value)
            .unwrap_or_default()
    }

    /// The last values, and whether they are too old or were never collected.
    fn last_known(&self, max_age: Duration) -> (T, bool) {
        match self.0.lock().ok().and_then(|slot| slot.clone()) {
            Some((value, at)) => (value, at.elapsed() >= max_age),
            None => (T::default(), true),
        }
    }
}

/// Collectors that can block, on a dead mount or a hung driver, run on blocking threads, so that they
/// hold up neither each other nor the rest of the snapshot.
pub struct CollectorSuite {
    system: Mutex<SystemCollector>,
    gpu_thermal: Arc<Mutex<GpuThermalCollector>>,
    disks: Arc<Mutex<DiskCollector>>,
    processes: Arc<Mutex<ProcessCollector>>,
    docker: Arc<tokio::sync::Mutex<DockerCollector>>,
    gpu_cache: Cached<GpuThermal>,
    disk_cache: Cached<Vec<DiskMetrics>>,
    process_cache: Cached<Vec<ProcessMetrics>>,
    docker_cache: Cached<DockerMetrics>,
    slow_max_age: Duration,
}

impl CollectorSuite {
    /// `slow_interval` is how often `refresh_slow` will be called.
    pub fn new(
        top_processes: usize,
        docker_socket: Option<String>,
        slow_interval: Duration,
    ) -> Self {
        Self {
            system: Mutex::new(SystemCollector::new()),
            gpu_thermal: Arc::new(Mutex::new(GpuThermalCollector::new())),
            disks: Arc::new(Mutex::new(DiskCollector::new())),
            processes: Arc::new(Mutex::new(ProcessCollector::new(top_processes))),
            docker: Arc::new(tokio::sync::Mutex::new(DockerCollector::new(docker_socket))),
            gpu_cache: Cached::default(),
            disk_cache: Cached::default(),
            process_cache: Cached::default(),
            docker_cache: Cached::default(),
            slow_max_age: SLOW_MIN_MAX_AGE.max(slow_interval * 3),
        }
    }

    /// The caller may stop waiting. Collections that are still running then store their values later.
    pub async fn refresh_slow(&self) {
        tokio::join!(
            refresh_blocking(&self.disks, &self.disk_cache, DiskCollector::collect),
            refresh_blocking(
                &self.processes,
                &self.process_cache,
                ProcessCollector::collect
            ),
            self.refresh_docker(),
        );
    }

    async fn refresh_docker(&self) {
        let collector = self.docker.clone();
        let cache = self.docker_cache.clone();
        let _ = tokio::spawn(async move {
            if let Ok(collector) = collector.try_lock() {
                if let Some(metrics) = collector.collect().await {
                    cache.store(metrics);
                }
            }
        })
        .await;
    }

    async fn collect_gpu_thermal(&self) -> GpuThermal {
        let refresh = refresh_blocking(
            &self.gpu_thermal,
            &self.gpu_cache,
            GpuThermalCollector::collect,
        );
        let _ = tokio::time::timeout(GPU_WAIT, refresh).await;
        self.gpu_cache.fresh(GPU_MAX_AGE)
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

        let (disks, disks_stale) = self.disk_cache.last_known(self.slow_max_age);
        let (docker, docker_stale) = self.docker_cache.last_known(self.slow_max_age);

        TelemetrySnapshot {
            schema_version: SCHEMA_VERSION,
            timestamp: Utc::now().to_rfc3339_opts(SecondsFormat::Secs, true),
            host,
            cpu,
            memory,
            disks,
            disks_stale,
            network,
            gpu,
            thermal,
            docker,
            docker_stale,
            top_processes: self.process_cache.fresh(self.slow_max_age),
        }
    }
}

/// Collects on a blocking thread and stores the values there, because a slow collection finishes after
/// its caller stopped waiting. Does nothing if an earlier call is still stuck, so that stuck calls do not
/// pile up threads.
async fn refresh_blocking<C, T>(
    collector: &Arc<Mutex<C>>,
    cache: &Cached<T>,
    collect: fn(&mut C) -> T,
) where
    C: Send + 'static,
    T: Clone + Default + Send + 'static,
{
    let collector = collector.clone();
    let cache = cache.clone();
    let _ = tokio::task::spawn_blocking(move || {
        if let Ok(mut collector) = collector.try_lock() {
            cache.store(collect(&mut collector));
        }
    })
    .await;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn old_values_are_dropped() {
        let cache = Cached::default();
        cache.store(vec![1]);
        assert_eq!(cache.fresh(Duration::from_secs(60)), [1]);
        std::thread::sleep(Duration::from_millis(5));
        assert!(cache.fresh(Duration::from_millis(5)).is_empty());
    }

    #[test]
    fn last_known_values_are_kept_but_marked_as_stale() {
        let cache = Cached::default();
        assert_eq!(cache.last_known(Duration::from_secs(60)), (vec![], true));
        cache.store(vec![1]);
        assert_eq!(cache.last_known(Duration::from_secs(60)), (vec![1], false));
        std::thread::sleep(Duration::from_millis(5));
        assert_eq!(cache.last_known(Duration::from_millis(5)), (vec![1], true));
    }

    #[tokio::test]
    async fn a_collection_outlasting_its_caller_is_still_stored() {
        let collector = Arc::new(Mutex::new(()));
        let cache = Cached::default();
        let slow = refresh_blocking(&collector, &cache, |_| {
            std::thread::sleep(Duration::from_millis(100));
            7
        });
        assert!(tokio::time::timeout(Duration::from_millis(10), slow)
            .await
            .is_err());
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert_eq!(cache.fresh(Duration::from_secs(60)), 7);
    }

    // Holding the locks is what makes the collectors look stuck.
    #[allow(clippy::await_holding_lock)]
    #[tokio::test]
    async fn a_stuck_collector_is_skipped_and_the_others_continue() {
        let suite = CollectorSuite::new(
            5,
            Some("/nonexistent.sock".to_string()),
            Duration::from_secs(5),
        );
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

        assert!(snapshot.disks.is_empty() && snapshot.disks_stale);
        assert!(snapshot.to_summary().disks_stale);
        assert!(!snapshot.docker_stale);
        assert!(!snapshot.gpu.available);
        assert!(!snapshot.top_processes.is_empty());
        assert!(snapshot.memory.total_bytes > 0);
    }
}
