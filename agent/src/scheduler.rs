use std::sync::{Arc, RwLock};
use std::time::Duration;

use tokio::sync::{watch, Notify};
use tracing::warn;

use crate::collector::CollectorSuite;
use crate::model::{HistoryPoint, TelemetrySnapshot};
use crate::ringbuf::RingBuffer;

/// The agent listens only after the first collection, so a stuck collector must not hold it up for long.
const FIRST_COLLECTION_LIMIT: Duration = Duration::from_secs(3);

pub struct TelemetryScheduler {
    latest_tx: watch::Sender<Arc<TelemetrySnapshot>>,
    history: Arc<RwLock<RingBuffer<HistoryPoint>>>,
    shutdown: Arc<Notify>,
}

impl TelemetryScheduler {
    pub async fn start(
        fast_interval: Duration,
        slow_interval: Duration,
        history_capacity: usize,
        top_processes: usize,
        docker_socket: Option<String>,
    ) -> Self {
        let suite = Arc::new(CollectorSuite::new(
            top_processes,
            docker_socket,
            slow_interval,
        ));
        refresh_slow(&suite, FIRST_COLLECTION_LIMIT).await;
        let initial = Arc::new(suite.collect_fast().await);

        let mut rb = RingBuffer::new(history_capacity);
        rb.push(initial.to_history_point());

        let (latest_tx, _rx) = watch::channel(initial);
        let history = Arc::new(RwLock::new(rb));
        let shutdown = Arc::new(Notify::new());

        // Fast loop: CPU, memory, network, GPU, thermal -> merges latest slow state
        {
            let suite = suite.clone();
            let latest_tx = latest_tx.clone();
            let history = history.clone();
            let shutdown = shutdown.clone();
            tokio::spawn(async move {
                let mut ticker = tokio::time::interval(fast_interval);
                ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
                // First tick fires immediately; skip because the initial snapshot was just collected.
                ticker.tick().await;
                loop {
                    tokio::select! {
                        _ = shutdown.notified() => break,
                        _ = ticker.tick() => {
                            let snap = Arc::new(suite.collect_fast().await);
                            let point = snap.to_history_point();
                            if let Ok(mut guard) = history.write() {
                                guard.push(point);
                            }
                            // `send` drops the value when nobody subscribes; readers poll `latest`.
                            latest_tx.send_replace(snap);
                        }
                    }
                }
            });
        }

        // Slow loop: disks, Docker containers, top processes (isolated with timeout)
        {
            let suite = suite.clone();
            let shutdown = shutdown.clone();
            let limit = slow_interval.max(Duration::from_secs(3));
            tokio::spawn(async move {
                let mut ticker = tokio::time::interval(slow_interval);
                ticker.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
                ticker.tick().await;
                loop {
                    tokio::select! {
                        _ = shutdown.notified() => break,
                        _ = ticker.tick() => {
                            refresh_slow(&suite, limit).await;
                        }
                    }
                }
            });
        }

        Self {
            latest_tx,
            history,
            shutdown,
        }
    }

    /// Creates a deterministic scheduler backed by a fixed snapshot (for unit tests).
    pub fn from_static(snapshot: TelemetrySnapshot, history: Vec<HistoryPoint>) -> Self {
        let cap = history.len().max(10);
        let mut rb = RingBuffer::new(cap);
        for p in history {
            rb.push(p);
        }
        let (latest_tx, _rx) = watch::channel(Arc::new(snapshot));
        Self {
            latest_tx,
            history: Arc::new(RwLock::new(rb)),
            shutdown: Arc::new(Notify::new()),
        }
    }

    pub fn latest(&self) -> Arc<TelemetrySnapshot> {
        self.latest_tx.borrow().clone()
    }

    pub fn subscribe(&self) -> watch::Receiver<Arc<TelemetrySnapshot>> {
        self.latest_tx.subscribe()
    }

    pub fn history(&self, points: usize) -> Vec<HistoryPoint> {
        self.history
            .read()
            .map(|guard| guard.last_n(points))
            .unwrap_or_default()
    }

    pub fn shutdown(&self) {
        self.shutdown.notify_waiters();
    }
}

async fn refresh_slow(suite: &CollectorSuite, limit: Duration) {
    if tokio::time::timeout(limit, suite.refresh_slow())
        .await
        .is_err()
    {
        warn!("slow telemetry collection timed out after {limit:?}");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn latest_snapshot_keeps_advancing_without_subscribers() {
        let scheduler = TelemetryScheduler::start(
            Duration::from_millis(50),
            Duration::from_secs(60),
            10,
            1,
            None,
        )
        .await;
        let initial = scheduler.latest();

        let advanced = tokio::time::timeout(Duration::from_secs(10), async {
            while Arc::ptr_eq(&initial, &scheduler.latest()) {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        })
        .await;
        scheduler.shutdown();

        assert!(advanced.is_ok(), "latest() is stuck on the first snapshot");
    }
}
