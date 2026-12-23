use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use http_body_util::{BodyExt, Empty};
use hyper::body::Bytes;
use hyper::client::conn::http1;
use hyper::Request;
use hyper_util::rt::TokioIo;
use serde::Deserialize;
use tokio::net::UnixStream;
use tokio::sync::Semaphore;

use crate::collector::system::round1;
use crate::model::{DockerContainer, DockerMetrics};

const REQUEST_TIMEOUT: Duration = Duration::from_secs(2);
const MAX_CONCURRENT_STATS: usize = 4;

/// A container's total CPU time and when it was read.
#[derive(Debug, Clone, Copy)]
struct CpuSample {
    total_nanos: u64,
    at: Instant,
}

/// Docker's `one-shot` stats answer at once but carry no previous sample to compare with, so the
/// samples of the last collection are kept here, by container ID.
type CpuSamples = HashMap<String, CpuSample>;

#[derive(Debug, PartialEq)]
enum DockerError {
    /// Nobody serves the socket, or the agent may not use it.
    Unavailable,
    /// The daemon is there, but gave no usable answer, for example because the machine is busy.
    NoAnswer,
}

pub struct DockerCollector {
    configured_socket: Option<String>,
    cpu_samples: Mutex<CpuSamples>,
}

impl DockerCollector {
    pub fn new(configured_socket: Option<String>) -> Self {
        Self {
            configured_socket,
            cpu_samples: Mutex::default(),
        }
    }

    /// None if a daemon is there but does not answer, which says nothing about its containers.
    pub async fn collect(&self) -> Option<DockerMetrics> {
        self.collect_from_first(&self.sockets()).await
    }

    /// Uses the first socket that answers, because a Docker tool that is stopped or was replaced can
    /// leave its socket file behind.
    async fn collect_from_first(&self, sockets: &[PathBuf]) -> Option<DockerMetrics> {
        let mut has_silent_daemon = false;
        for socket in sockets {
            match self.collect_from_socket(socket).await {
                Ok(metrics) => return Some(metrics),
                Err(DockerError::NoAnswer) => has_silent_daemon = true,
                Err(DockerError::Unavailable) => {}
            }
        }
        (!has_silent_daemon).then(|| DockerMetrics {
            socket: sockets.first().map(|s| s.to_string_lossy().to_string()),
            ..DockerMetrics::default()
        })
    }

    async fn collect_from_socket(&self, socket_path: &Path) -> Result<DockerMetrics, DockerError> {
        let previous = self
            .cpu_samples
            .lock()
            .map(|samples| samples.clone())
            .unwrap_or_default();
        let raw_list = unix_http_get(socket_path, "/containers/json?all=1").await?;
        let api_containers: Vec<ApiContainer> =
            serde_json::from_slice(&raw_list).map_err(|_| DockerError::NoAnswer)?;

        let mut running_count = 0u32;
        let mut stopped_count = 0u32;
        let mut unhealthy_count = 0u32;

        let semaphore = Arc::new(Semaphore::new(MAX_CONCURRENT_STATS));
        let mut handles = Vec::with_capacity(api_containers.len());

        for item in api_containers {
            let state = item.state.to_lowercase();
            let is_running = state == "running";
            if is_running {
                running_count += 1;
            } else {
                stopped_count += 1;
            }

            let health = parse_health_from_status(&item.status);
            if health.as_deref() == Some("unhealthy") {
                unhealthy_count += 1;
            }

            let name = item
                .names
                .first()
                .map(|n| n.trim_start_matches('/').to_string())
                .unwrap_or_else(|| short_id(&item.id));
            let short = short_id(&item.id);
            let full_id = item.id;
            let previous_cpu = previous.get(&full_id).copied();
            let image = item.image;
            let status_text = item.status;

            let sem = semaphore.clone();
            let sock = socket_path.to_path_buf();

            handles.push(tokio::spawn(async move {
                let stats = if is_running {
                    let _permit = sem.acquire().await.ok();
                    fetch_container_stats(&sock, &full_id).await
                } else {
                    ContainerStats::default()
                };
                let cpu_percent = stats
                    .cpu
                    .zip(previous_cpu)
                    .and_then(|(current, previous)| compute_cpu_percent(previous, current));

                let container = DockerContainer {
                    id: short,
                    name,
                    image,
                    state,
                    health,
                    status_text,
                    cpu_percent,
                    memory_used_bytes: stats.memory_used,
                    memory_limit_bytes: stats.memory_limit,
                };
                (container, stats.cpu.map(|sample| (full_id, sample)))
            }));
        }

        let mut containers = Vec::with_capacity(handles.len());
        let mut samples = CpuSamples::new();
        for h in handles {
            if let Ok((container, sample)) = h.await {
                containers.push(container);
                samples.extend(sample);
            }
        }
        if let Ok(mut guard) = self.cpu_samples.lock() {
            *guard = samples;
        }

        // Running containers first, then alphabetical by name
        containers.sort_by(|a, b| {
            let a_run = a.state == "running";
            let b_run = b.state == "running";
            b_run.cmp(&a_run).then_with(|| a.name.cmp(&b.name))
        });

        Ok(DockerMetrics {
            available: true,
            socket: Some(socket_path.to_string_lossy().to_string()),
            running_count,
            stopped_count,
            unhealthy_count,
            containers,
        })
    }

    /// The existing sockets to try, in order. An explicit choice is the only one.
    fn sockets(&self) -> Vec<PathBuf> {
        if let Some(explicit) = &self.configured_socket {
            let p = PathBuf::from(explicit);
            return if p.exists() { vec![p] } else { Vec::new() };
        }

        if let Ok(docker_host) = std::env::var("DOCKER_HOST") {
            if let Some(stripped) = docker_host.strip_prefix("unix://") {
                let p = PathBuf::from(stripped);
                if p.exists() {
                    return vec![p];
                }
            }
        }

        let mut candidates: Vec<PathBuf> = vec![PathBuf::from("/var/run/docker.sock")];
        if let Ok(home) = std::env::var("HOME") {
            let h = PathBuf::from(home);
            candidates.push(h.join(".colima/default/docker.sock"));
            candidates.push(h.join(".orbstack/run/docker.sock"));
            candidates.push(h.join(".docker/run/docker.sock"));
            candidates.push(h.join(".rd/docker.sock"));
        }

        candidates.retain(|p| p.exists());
        candidates
    }
}

#[derive(Default)]
struct ContainerStats {
    cpu: Option<CpuSample>,
    memory_used: Option<u64>,
    memory_limit: Option<u64>,
}

async fn fetch_container_stats(socket_path: &Path, container_id: &str) -> ContainerStats {
    let path = format!("/containers/{container_id}/stats?stream=false&one-shot=true");
    let Ok(bytes) = unix_http_get(socket_path, &path).await else {
        return ContainerStats::default();
    };
    let at = Instant::now();
    let Ok(stats) = serde_json::from_slice::<ApiContainerStats>(&bytes) else {
        return ContainerStats::default();
    };

    let memory = stats.memory_stats;
    let cache = memory
        .stats
        .and_then(|s| s.inactive_file.or(s.cache))
        .unwrap_or(0);
    ContainerStats {
        cpu: stats
            .cpu_stats
            .cpu_usage
            .total_usage
            .map(|total_nanos| CpuSample { total_nanos, at }),
        memory_used: memory.usage.map(|used| used.saturating_sub(cache)),
        memory_limit: memory.limit,
    }
}

/// 100% is one fully used core, as in `docker stats`. None when the counter went back, because the
/// container was restarted.
fn compute_cpu_percent(previous: CpuSample, current: CpuSample) -> Option<f64> {
    let used = current.total_nanos.checked_sub(previous.total_nanos)?;
    let elapsed = current.at.checked_duration_since(previous.at)?.as_nanos();
    (elapsed > 0).then(|| round1(used as f64 / elapsed as f64 * 100.0))
}

fn parse_health_from_status(status: &str) -> Option<String> {
    if status.contains("(unhealthy)") {
        Some("unhealthy".to_string())
    } else if status.contains("(healthy)") {
        Some("healthy".to_string())
    } else if status.contains("(health: starting)") {
        Some("starting".to_string())
    } else {
        None
    }
}

fn short_id(id: &str) -> String {
    id.chars().take(12).collect()
}

async fn unix_http_get(socket_path: &Path, uri_path: &str) -> Result<Vec<u8>, DockerError> {
    tokio::time::timeout(REQUEST_TIMEOUT, async move {
        let stream = UnixStream::connect(socket_path)
            .await
            .map_err(|_| DockerError::Unavailable)?;
        let io = TokioIo::new(stream);
        let (mut sender, conn) = http1::handshake(io)
            .await
            .map_err(|_| DockerError::NoAnswer)?;

        tokio::spawn(async move {
            let _ = conn.await;
        });

        let req = Request::builder()
            .method("GET")
            .uri(uri_path)
            .header("Host", "localhost")
            .header("Connection", "close")
            .body(Empty::<Bytes>::new())
            .map_err(|_| DockerError::NoAnswer)?;

        let resp = sender
            .send_request(req)
            .await
            .map_err(|_| DockerError::NoAnswer)?;

        if !resp.status().is_success() {
            return Err(DockerError::NoAnswer);
        }

        let collected = resp
            .into_body()
            .collect()
            .await
            .map_err(|_| DockerError::NoAnswer)?;
        Ok(collected.to_bytes().to_vec())
    })
    .await
    .map_err(|_| DockerError::NoAnswer)?
}

#[derive(Debug, Deserialize)]
struct ApiContainer {
    #[serde(rename = "Id")]
    id: String,
    #[serde(rename = "Names", default)]
    names: Vec<String>,
    #[serde(rename = "Image", default)]
    image: String,
    #[serde(rename = "State", default)]
    state: String,
    #[serde(rename = "Status", default)]
    status: String,
}

#[derive(Debug, Deserialize, Default)]
struct ApiContainerStats {
    #[serde(default)]
    cpu_stats: ApiCpuStats,
    #[serde(default)]
    memory_stats: ApiMemoryStats,
}

#[derive(Debug, Deserialize, Default)]
struct ApiCpuStats {
    #[serde(default)]
    cpu_usage: ApiCpuUsage,
}

#[derive(Debug, Deserialize, Default)]
struct ApiCpuUsage {
    total_usage: Option<u64>,
}

#[derive(Debug, Deserialize, Default)]
struct ApiMemoryStats {
    usage: Option<u64>,
    limit: Option<u64>,
    stats: Option<ApiMemorySubStats>,
}

#[derive(Debug, Deserialize, Default)]
struct ApiMemorySubStats {
    inactive_file: Option<u64>,
    cache: Option<u64>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::UnixListener;

    #[test]
    fn parses_health_labels() {
        assert_eq!(
            parse_health_from_status("Up 3 days (healthy)").as_deref(),
            Some("healthy")
        );
        assert_eq!(
            parse_health_from_status("Up 10 minutes (unhealthy)").as_deref(),
            Some("unhealthy")
        );
        assert_eq!(parse_health_from_status("Up 5 hours"), None);
    }

    #[test]
    fn cpu_percent_covers_only_the_time_between_two_samples() {
        let start = Instant::now();
        let sample = |total_nanos, secs| CpuSample {
            total_nanos,
            at: start + Duration::from_secs(secs),
        };
        // Two cores busy for 5 s, on top of a long idle history.
        let previous = sample(3_000_000_000, 0);
        assert_eq!(
            compute_cpu_percent(previous, sample(13_000_000_000, 5)),
            Some(200.0)
        );
        assert_eq!(compute_cpu_percent(previous, sample(1_000, 5)), None);
        assert_eq!(compute_cpu_percent(previous, previous), None);
    }

    #[tokio::test]
    async fn skips_a_socket_that_nobody_serves() {
        let path = |name: &str| {
            std::env::temp_dir().join(format!("pulse-agent-{name}-{}.sock", std::process::id()))
        };
        let (stale, live) = (path("stale"), path("live"));
        for sock in [&stale, &live] {
            let _ = std::fs::remove_file(sock);
        }
        // Closing a listener leaves its socket file behind.
        drop(UnixListener::bind(&stale).expect("bind stale socket"));
        let listener = UnixListener::bind(&live).expect("bind live socket");
        let server = tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let _ = stream.read(&mut [0u8; 2048]).await;
            let answer = b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n[]";
            let _ = stream.write_all(answer).await;
        });

        let collector = DockerCollector::new(None);
        let found = collector
            .collect_from_first(&[stale.clone(), live.clone()])
            .await
            .unwrap();
        assert!(found.available);
        assert_eq!(found.socket.as_deref(), live.to_str());

        let missing = collector
            .collect_from_first(std::slice::from_ref(&stale))
            .await
            .unwrap();
        assert!(!missing.available);
        assert_eq!(missing.socket.as_deref(), stale.to_str());

        server.await.unwrap();
        for sock in [&stale, &live] {
            let _ = std::fs::remove_file(sock);
        }
    }

    #[tokio::test]
    async fn a_daemon_that_does_not_answer_is_not_reported_as_missing() {
        let sock =
            std::env::temp_dir().join(format!("pulse-agent-silent-{}.sock", std::process::id()));
        let _ = std::fs::remove_file(&sock);
        let _listener = UnixListener::bind(&sock).expect("bind silent socket");
        let collector = DockerCollector::new(None);
        let found = collector
            .collect_from_first(std::slice::from_ref(&sock))
            .await;
        assert_eq!(found, None);
        let _ = std::fs::remove_file(&sock);
    }

    #[tokio::test]
    async fn collects_containers_and_stats_from_mock_unix_socket() {
        let sock_path = std::env::temp_dir().join(format!(
            "pulse-agent-docker-test-{}.sock",
            std::process::id()
        ));
        let _ = std::fs::remove_file(&sock_path);
        let listener = UnixListener::bind(&sock_path).expect("bind test unix socket");

        let server_task = tokio::spawn(async move {
            // Two collections, each asking for /containers/json and /containers/<id>/stats
            let mut cpu_nanos = 200_000_000u64;
            for _ in 0..4 {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let mut buf = [0u8; 2048];
                let n = stream.read(&mut buf).await.unwrap_or(0);
                let req_str = String::from_utf8_lossy(&buf[..n]);
                let body = if req_str.contains("/containers/json") {
                    r#"[
                        {"Id":"abcdef1234567890","Names":["/web"],"Image":"nginx:alpine","State":"running","Status":"Up 2 hours (healthy)"},
                        {"Id":"1122334455667788","Names":["/job"],"Image":"alpine","State":"exited","Status":"Exited (0) 1 hour ago"}
                    ]"#
                    .to_string()
                } else {
                    // One-shot answers have an empty previous sample.
                    cpu_nanos += 50_000_000;
                    format!(
                        r#"{{
                        "cpu_stats":{{"cpu_usage":{{"total_usage":{cpu_nanos}}},"system_cpu_usage":2000000000,"online_cpus":2}},
                        "precpu_stats":{{"cpu_usage":{{"total_usage":0}}}},
                        "memory_stats":{{"usage":104857600,"limit":1073741824,"stats":{{"inactive_file":4857600}}}}
                    }}"#
                    )
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = stream.write_all(resp.as_bytes()).await;
            }
        });

        let collector = DockerCollector::new(None);
        let first = collector
            .collect_from_socket(&sock_path)
            .await
            .expect("docker collect");
        assert_eq!(first.containers[0].cpu_percent, None);

        tokio::time::sleep(Duration::from_millis(100)).await;
        let metrics = collector
            .collect_from_socket(&sock_path)
            .await
            .expect("docker collect");
        assert!(metrics.available);
        assert_eq!(metrics.running_count, 1);
        assert_eq!(metrics.stopped_count, 1);
        assert_eq!(metrics.unhealthy_count, 0);
        assert_eq!(metrics.containers.len(), 2);
        assert_eq!(metrics.containers[0].name, "web");
        // 50 ms of CPU time in at least 100 ms.
        let cpu = metrics.containers[0].cpu_percent.unwrap();
        assert!(cpu > 0.0 && cpu <= 50.0, "{cpu}");
        assert_eq!(metrics.containers[0].memory_used_bytes, Some(100_000_000));
        assert_eq!(metrics.containers[1].name, "job");
        assert_eq!(metrics.containers[1].cpu_percent, None);

        server_task.abort();
        let _ = std::fs::remove_file(&sock_path);
    }
}
