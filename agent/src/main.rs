use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use clap::{Parser, Subcommand};
use futures_util::future::try_join_all;
use pulse_agent::config::{generate_token, AgentConfig};
use pulse_agent::net_bind::{bind_when_available, detect_tailscale_ipv4, resolve_bind_addrs};
use pulse_agent::scheduler::TelemetryScheduler;
use pulse_agent::server::{build_router, AppServerState};
use tokio::net::TcpListener;
use tokio::sync::watch;
use tracing::{info, warn};

const TAILSCALE_CHECK_INTERVAL: Duration = Duration::from_secs(10);
/// How long open connections may delay the shutdown. A client that stalls would otherwise block it.
const SHUTDOWN_LIMIT: Duration = Duration::from_secs(3);

#[derive(Debug, Parser)]
#[command(
    name = "pulse-agent",
    version,
    about = "Lightweight telemetry agent for NodePulse"
)]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Debug, Subcommand)]
enum Commands {
    /// Run the telemetry agent HTTP/SSE server
    Run {
        /// Path to TOML config file (optional)
        #[arg(short, long, env = "PULSE_CONFIG")]
        config: Option<PathBuf>,

        /// Listen address ("auto-tailscale", "127.0.0.1:9199", "100.x.y.z:9199", etc.)
        #[arg(short, long, env = "PULSE_LISTEN")]
        listen: Option<String>,

        /// Default port used with auto-tailscale bind mode
        #[arg(short, long, env = "PULSE_PORT")]
        port: Option<u16>,

        /// Bearer token required on all telemetry endpoints
        #[arg(short, long, env = "PULSE_TOKEN")]
        token: Option<String>,

        /// Explicitly allow binding 0.0.0.0 or [::] (unsafe on public networks)
        #[arg(long, env = "PULSE_ALLOW_ALL_INTERFACES")]
        allow_all_interfaces: bool,

        /// Explicit Docker Unix socket path (auto-detected if omitted)
        #[arg(long, env = "PULSE_DOCKER_SOCKET")]
        docker_socket: Option<String>,
    },
    /// Check a TOML config file without starting the agent
    CheckConfig {
        /// Path to TOML config file
        #[arg(short, long)]
        config: PathBuf,
    },
    /// Generate a cryptographically secure random Bearer token
    TokenGen,
    /// Print an example TOML configuration
    PrintConfig,
}

#[tokio::main]
async fn main() {
    let result = run().await;
    if let Err(err) = &result {
        eprintln!("Error: {err}");
    }
    // Returning would wait for collectors that are stuck on a dead mount or driver, and so keep the
    // supervisor from restarting the agent.
    std::process::exit(i32::from(result.is_err()));
}

async fn run() -> Result<(), Box<dyn std::error::Error>> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info")),
        )
        .with_target(false)
        .init();

    let cli = Cli::parse();
    match cli.command {
        Commands::CheckConfig { config } => {
            let cfg = AgentConfig::from_file(&config)?;
            cfg.validate()?;
            resolve_bind_addrs(&cfg.listen, cfg.port, cfg.allow_all_interfaces)?;
            println!("Configuration is valid");
            Ok(())
        }
        Commands::TokenGen => {
            println!("{}", generate_token());
            Ok(())
        }
        Commands::PrintConfig => {
            println!("{}", AgentConfig::example_toml());
            Ok(())
        }
        Commands::Run {
            config,
            listen,
            port,
            token,
            allow_all_interfaces,
            docker_socket,
        } => {
            let mut cfg = match config {
                Some(path) => AgentConfig::from_file(&path)?,
                None => AgentConfig::default(),
            };
            if let Some(l) = listen {
                cfg.listen = l;
            }
            if let Some(p) = port {
                cfg.port = p;
            }
            if let Some(t) = token {
                cfg.token = t;
            }
            if allow_all_interfaces {
                cfg.allow_all_interfaces = true;
            }
            if docker_socket.is_some() {
                cfg.docker_socket = docker_socket;
            }

            cfg.validate()?;

            let bind_resolution =
                resolve_bind_addrs(&cfg.listen, cfg.port, cfg.allow_all_interfaces)?;
            if let Some(note) = &bind_resolution.note {
                warn!("{note}");
            }

            let scheduler = Arc::new(
                TelemetryScheduler::start(
                    Duration::from_secs(cfg.fast_interval_secs),
                    Duration::from_secs(cfg.slow_interval_secs),
                    cfg.history_capacity,
                    cfg.top_processes,
                    cfg.docker_socket.clone(),
                )
                .await,
            );

            let (shutdown_tx, shutdown_rx) = watch::channel(false);
            let state =
                AppServerState::new(cfg.token.clone(), scheduler.clone(), shutdown_rx.clone());
            let app = build_router(state);

            let mut listeners = Vec::with_capacity(bind_resolution.addrs.len());
            for (idx, addr) in bind_resolution.addrs.iter().enumerate() {
                let listener = match TcpListener::bind(*addr).await {
                    Ok(listener) => listener,
                    // The first address is the primary one and must bind, so a supervisor can
                    // retry on failure. Additional addresses are best effort.
                    Err(err) if idx > 0 => {
                        warn!(listen = %addr, error = %err, "skipping additional listen address");
                        continue;
                    }
                    Err(err) => return Err(format!("failed to bind {addr}: {err}").into()),
                };
                info!(
                    listen = %addr,
                    fast_interval_secs = cfg.fast_interval_secs,
                    slow_interval_secs = cfg.slow_interval_secs,
                    "pulse-agent listening"
                );
                listeners.push(listener);
            }

            tokio::spawn(async move {
                shutdown_signal().await;
                let _ = shutdown_tx.send(true);
            });

            let serve = |listener| {
                let router = app.clone();
                let mut rx = shutdown_rx.clone();
                async move {
                    axum::serve(listener, router)
                        .with_graceful_shutdown(async move {
                            let _ = rx.wait_for(|v| *v).await;
                        })
                        .await
                }
            };
            let late_tailscale = async {
                if !bind_resolution.awaits_tailscale {
                    return Ok(());
                }
                let mut rx = shutdown_rx.clone();
                tokio::select! {
                    _ = rx.wait_for(|v| *v) => Ok(()),
                    listener = bind_when_available(
                        detect_tailscale_ipv4,
                        cfg.port,
                        TAILSCALE_CHECK_INTERVAL,
                    ) => {
                        if let Ok(addr) = listener.local_addr() {
                            info!(listen = %addr, "Tailscale is up, pulse-agent listening");
                        }
                        serve(listener).await
                    }
                }
            };

            let mut stopping = shutdown_rx.clone();
            let limit = async move {
                let _ = stopping.wait_for(|v| *v).await;
                tokio::time::sleep(SHUTDOWN_LIMIT).await;
            };
            let servers = async {
                tokio::try_join!(
                    try_join_all(listeners.into_iter().map(&serve)),
                    late_tailscale
                )
            };
            tokio::select! {
                result = servers => {
                    result?;
                    info!("pulse-agent stopped cleanly");
                }
                () = limit => warn!("closed connections that were still open after {SHUTDOWN_LIMIT:?}"),
            }
            scheduler.shutdown();
            Ok(())
        }
    }
}

async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };

    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut sigterm) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        {
            sigterm.recv().await;
        }
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }
}
