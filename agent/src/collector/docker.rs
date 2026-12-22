use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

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

pub struct DockerCollector {
    configured_socket: Option<String>,
}

impl DockerCollector {
    pub fn new(configured_socket: Option<String>) -> Self {
        Self { configured_socket }
    }

    pub async fn collect(&self) -> DockerMetrics {
        let Some(socket_path) = self.resolve_socket() else {
            return DockerMetrics::default();
        };

        match collect_from_socket(&socket_path).await {
            Ok(metrics) => metrics,
            Err(_) => DockerMetrics {
                available: false,
                socket: Some(socket_path.to_string_lossy().to_string()),
                ..DockerMetrics::default()
            },
        }
    }

    fn resolve_socket(&self) -> Option<PathBuf> {
        if let Some(explicit) = &self.configured_socket {
            let p = PathBuf::from(explicit);
            if p.exists() {
                return Some(p);
            }
            return None;
        }

        if let Ok(docker_host) = std::env::var("DOCKER_HOST") {
            if let Some(stripped) = docker_host.strip_prefix("unix://") {
                let p = PathBuf::from(stripped);
                if p.exists() {
                    return Some(p);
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

        candidates.into_iter().find(|p| p.exists())
    }
}

pub async fn collect_from_socket(socket_path: &Path) -> Result<DockerMetrics, String> {
    let raw_list = unix_http_get(socket_path, "/containers/json?all=1").await?;
    let api_containers: Vec<ApiContainer> =
        serde_json::from_slice(&raw_list).map_err(|e| format!("parse containers: {e}"))?;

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
        let image = item.image;
        let status_text = item.status;

        let sem = semaphore.clone();
        let sock = socket_path.to_path_buf();

        handles.push(tokio::spawn(async move {
            let (cpu_percent, mem_used, mem_limit) = if is_running {
                let _permit = sem.acquire().await.ok();
                fetch_container_stats(&sock, &full_id).await
            } else {
                (None, None, None)
            };

            DockerContainer {
                id: short,
                name,
                image,
                state,
                health,
                status_text,
                cpu_percent,
                memory_used_bytes: mem_used,
                memory_limit_bytes: mem_limit,
            }
        }));
    }

    let mut containers = Vec::with_capacity(handles.len());
    for h in handles {
        if let Ok(c) = h.await {
            containers.push(c);
        }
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

async fn fetch_container_stats(
    socket_path: &Path,
    container_id: &str,
) -> (Option<f64>, Option<u64>, Option<u64>) {
    let path = format!("/containers/{container_id}/stats?stream=false&one-shot=true");
    let Ok(bytes) = unix_http_get(socket_path, &path).await else {
        return (None, None, None);
    };
    let Ok(stats) = serde_json::from_slice::<ApiContainerStats>(&bytes) else {
        return (None, None, None);
    };

    let cpu_percent = compute_docker_cpu_percent(&stats);
    let mem_used = stats.memory_stats.usage.map(|u| {
        let cache = stats
            .memory_stats
            .stats
            .as_ref()
            .and_then(|s| s.inactive_file.or(s.cache))
            .unwrap_or(0);
        u.saturating_sub(cache)
    });
    let mem_limit = stats.memory_stats.limit;
    (cpu_percent, mem_used, mem_limit)
}

fn compute_docker_cpu_percent(stats: &ApiContainerStats) -> Option<f64> {
    let cur_total = stats.cpu_stats.cpu_usage.total_usage?;
    let prev_total = stats.precpu_stats.cpu_usage.total_usage.unwrap_or(0);
    let cur_sys = stats.cpu_stats.system_cpu_usage?;
    let prev_sys = stats.precpu_stats.system_cpu_usage.unwrap_or(0);

    let cpu_delta = cur_total.saturating_sub(prev_total) as f64;
    let sys_delta = cur_sys.saturating_sub(prev_sys) as f64;
    if sys_delta <= 0.0 || cpu_delta < 0.0 {
        return Some(0.0);
    }

    let online_cpus = stats
        .cpu_stats
        .online_cpus
        .or_else(|| {
            stats
                .cpu_stats
                .cpu_usage
                .percpu_usage
                .as_ref()
                .map(|v| v.len() as u32)
        })
        .unwrap_or(1)
        .max(1) as f64;

    Some(round1((cpu_delta / sys_delta) * online_cpus * 100.0))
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

async fn unix_http_get(socket_path: &Path, uri_path: &str) -> Result<Vec<u8>, String> {
    tokio::time::timeout(REQUEST_TIMEOUT, async move {
        let stream = UnixStream::connect(socket_path)
            .await
            .map_err(|e| format!("connect unix socket: {e}"))?;
        let io = TokioIo::new(stream);
        let (mut sender, conn) = http1::handshake(io)
            .await
            .map_err(|e| format!("http1 handshake: {e}"))?;

        tokio::spawn(async move {
            let _ = conn.await;
        });

        let req = Request::builder()
            .method("GET")
            .uri(uri_path)
            .header("Host", "localhost")
            .header("Connection", "close")
            .body(Empty::<Bytes>::new())
            .map_err(|e| format!("build request: {e}"))?;

        let resp = sender
            .send_request(req)
            .await
            .map_err(|e| format!("send request: {e}"))?;

        if !resp.status().is_success() {
            return Err(format!("docker api status {}", resp.status()));
        }

        let collected = resp
            .into_body()
            .collect()
            .await
            .map_err(|e| format!("read body: {e}"))?;
        Ok(collected.to_bytes().to_vec())
    })
    .await
    .map_err(|_| "docker unix socket request timed out".to_string())?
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
    precpu_stats: ApiCpuStats,
    #[serde(default)]
    memory_stats: ApiMemoryStats,
}

#[derive(Debug, Deserialize, Default)]
struct ApiCpuStats {
    #[serde(default)]
    cpu_usage: ApiCpuUsage,
    system_cpu_usage: Option<u64>,
    online_cpus: Option<u32>,
}

#[derive(Debug, Deserialize, Default)]
struct ApiCpuUsage {
    total_usage: Option<u64>,
    percpu_usage: Option<Vec<u64>>,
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
    fn parses_health_labels_and_cpu_percent() {
        assert_eq!(
            parse_health_from_status("Up 3 days (healthy)").as_deref(),
            Some("healthy")
        );
        assert_eq!(
            parse_health_from_status("Up 10 minutes (unhealthy)").as_deref(),
            Some("unhealthy")
        );
        assert_eq!(parse_health_from_status("Up 5 hours"), None);

        let stats = ApiContainerStats {
            cpu_stats: ApiCpuStats {
                cpu_usage: ApiCpuUsage {
                    total_usage: Some(300_000_000),
                    percpu_usage: None,
                },
                system_cpu_usage: Some(2_000_000_000),
                online_cpus: Some(4),
            },
            precpu_stats: ApiCpuStats {
                cpu_usage: ApiCpuUsage {
                    total_usage: Some(200_000_000),
                    percpu_usage: None,
                },
                system_cpu_usage: Some(1_000_000_000),
                online_cpus: Some(4),
            },
            memory_stats: ApiMemoryStats::default(),
        };
        assert_eq!(compute_docker_cpu_percent(&stats), Some(40.0));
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
            // Serve 2 requests: /containers/json and /containers/<id>/stats
            for _ in 0..2 {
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
                } else {
                    r#"{
                        "cpu_stats":{"cpu_usage":{"total_usage":250000000},"system_cpu_usage":2000000000,"online_cpus":2},
                        "precpu_stats":{"cpu_usage":{"total_usage":200000000},"system_cpu_usage":1000000000,"online_cpus":2},
                        "memory_stats":{"usage":104857600,"limit":1073741824,"stats":{"inactive_file":4857600}}
                    }"#
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = stream.write_all(resp.as_bytes()).await;
            }
        });

        let metrics = collect_from_socket(&sock_path)
            .await
            .expect("docker collect");
        assert!(metrics.available);
        assert_eq!(metrics.running_count, 1);
        assert_eq!(metrics.stopped_count, 1);
        assert_eq!(metrics.unhealthy_count, 0);
        assert_eq!(metrics.containers.len(), 2);
        assert_eq!(metrics.containers[0].name, "web");
        assert_eq!(metrics.containers[0].cpu_percent, Some(10.0));
        assert_eq!(metrics.containers[0].memory_used_bytes, Some(100_000_000));
        assert_eq!(metrics.containers[1].name, "job");
        assert_eq!(metrics.containers[1].cpu_percent, None);

        server_task.abort();
        let _ = std::fs::remove_file(&sock_path);
    }
}
