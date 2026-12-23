use std::convert::Infallible;
use std::sync::Arc;
use std::time::Duration;

use axum::extract::{Query, Request, State};
use axum::http::{header, StatusCode};
use axum::middleware::{self, Next};
use axum::response::sse::{Event, KeepAlive, Sse};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use futures_util::stream::{self, Stream, StreamExt};
use serde::Deserialize;
use subtle::ConstantTimeEq;
use tokio::sync::watch;
use tokio::time::MissedTickBehavior;

use crate::model::{BootstrapEvent, HealthResponse, AGENT_VERSION, SCHEMA_VERSION};
use crate::scheduler::TelemetryScheduler;

#[derive(Clone)]
pub struct AppServerState {
    token: Arc<String>,
    scheduler: Arc<TelemetryScheduler>,
    shutdown: watch::Receiver<bool>,
}

impl AppServerState {
    /// Whitespace around the token is ignored, because an HTTP header cannot carry it.
    /// `shutdown` ends open SSE streams once it becomes `true`; otherwise they would keep
    /// graceful shutdown waiting forever.
    pub fn new(
        token: String,
        scheduler: Arc<TelemetryScheduler>,
        shutdown: watch::Receiver<bool>,
    ) -> Self {
        Self {
            token: Arc::new(token.trim().to_string()),
            scheduler,
            shutdown,
        }
    }

    pub fn verify_bearer(&self, auth_header: Option<&str>) -> bool {
        let Some(raw) = auth_header else {
            return false;
        };
        let Some(provided) = raw.strip_prefix("Bearer ") else {
            return false;
        };
        if provided.len() != self.token.len() {
            return false;
        }
        bool::from(provided.as_bytes().ct_eq(self.token.as_bytes()))
    }
}

pub fn build_router(state: AppServerState) -> Router {
    let protected = Router::new()
        .route("/v1/summary", get(handle_summary))
        .route("/v1/snapshot", get(handle_snapshot))
        .route("/v1/history", get(handle_history))
        .route("/v1/stream", get(handle_stream))
        .route_layer(middleware::from_fn_with_state(
            state.clone(),
            require_bearer_auth,
        ));

    Router::new()
        .route("/v1/health", get(handle_health))
        .merge(protected)
        .with_state(state)
}

async fn require_bearer_auth(
    State(state): State<AppServerState>,
    req: Request,
    next: Next,
) -> Response {
    let header_val = req
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok());

    if !state.verify_bearer(header_val) {
        return (
            StatusCode::UNAUTHORIZED,
            [(header::WWW_AUTHENTICATE, "Bearer realm=\"pulse-agent\"")],
            Json(serde_json::json!({ "error": "unauthorized" })),
        )
            .into_response();
    }

    next.run(req).await
}

async fn handle_health() -> Json<HealthResponse> {
    Json(HealthResponse {
        status: "ok".to_string(),
        schema_version: SCHEMA_VERSION,
        agent_version: AGENT_VERSION.to_string(),
    })
}

async fn handle_summary(State(state): State<AppServerState>) -> impl IntoResponse {
    let snap = state.scheduler.latest();
    Json(snap.to_summary())
}

async fn handle_snapshot(State(state): State<AppServerState>) -> impl IntoResponse {
    let snap = state.scheduler.latest();
    Json((*snap).clone())
}

#[derive(Debug, Deserialize)]
struct HistoryQuery {
    points: Option<usize>,
}

async fn handle_history(
    State(state): State<AppServerState>,
    Query(query): Query<HistoryQuery>,
) -> impl IntoResponse {
    let limit = query.points.unwrap_or(90).clamp(1, 1000);
    Json(state.scheduler.history(limit))
}

#[derive(Debug, Deserialize)]
struct StreamQuery {
    interval: Option<String>,
    history_points: Option<usize>,
}

fn parse_interval(raw: Option<&str>) -> Duration {
    let default = Duration::from_secs(2);
    let Some(s) = raw else {
        return default;
    };
    let trimmed = s.trim().trim_end_matches('s');
    match trimmed.parse::<u64>() {
        Ok(secs) => Duration::from_secs(secs.clamp(1, 30)),
        Err(_) => default,
    }
}

async fn handle_stream(
    State(state): State<AppServerState>,
    Query(query): Query<StreamQuery>,
) -> Sse<impl Stream<Item = Result<Event, Infallible>>> {
    let interval = parse_interval(query.interval.as_deref());
    let history_points = query.history_points.unwrap_or(90).clamp(1, 450);

    let initial_snap = state.scheduler.latest();
    let bootstrap = BootstrapEvent {
        snapshot: (*initial_snap).clone(),
        history: state.scheduler.history(history_points),
    };
    let bootstrap_json = serde_json::to_string(&bootstrap).unwrap_or_else(|_| "{}".to_string());
    let first_event = stream::once(async move {
        Ok::<Event, Infallible>(Event::default().event("bootstrap").data(bootstrap_json))
    });

    let scheduler = state.scheduler.clone();
    let mut ticker = tokio::time::interval(interval);
    ticker.set_missed_tick_behavior(MissedTickBehavior::Skip);

    let periodic = stream::unfold(
        (scheduler, ticker, true),
        |(sched, mut tick, first)| async move {
            if first {
                tick.tick().await;
            }
            tick.tick().await;
            let snap = sched.latest();
            let data = serde_json::to_string(&*snap).unwrap_or_else(|_| "{}".to_string());
            let evt = Event::default().event("snapshot").data(data);
            Some((Ok::<Event, Infallible>(evt), (sched, tick, false)))
        },
    );

    let mut shutdown = state.shutdown.clone();
    let stopped = async move {
        if shutdown.wait_for(|stop| *stop).await.is_err() {
            // Sender dropped without signalling: no shutdown will ever be requested.
            std::future::pending::<()>().await;
        }
    };

    Sse::new(first_event.chain(periodic).take_until(stopped)).keep_alive(
        KeepAlive::new()
            .interval(Duration::from_secs(15))
            .text("keepalive"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::Request as HttpRequest;
    use http_body_util::BodyExt;
    use tower::ServiceExt;

    use crate::model::{SummaryResponse, TelemetrySnapshot};

    fn test_state() -> AppServerState {
        test_state_with_shutdown(watch::channel(false).1)
    }

    fn test_state_with_shutdown(shutdown: watch::Receiver<bool>) -> AppServerState {
        let raw = include_str!("../../protocol/fixtures/snapshot-macos.json");
        let snap: TelemetrySnapshot = serde_json::from_str(raw).unwrap();
        let hist = vec![snap.to_history_point()];
        let sched = Arc::new(TelemetryScheduler::from_static(snap, hist));
        AppServerState::new(
            "super-secret-test-token-123456".to_string(),
            sched,
            shutdown,
        )
    }

    #[tokio::test]
    async fn health_is_public_and_returns_ok() {
        let app = build_router(test_state());
        let resp = app
            .oneshot(HttpRequest::get("/v1/health").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
        let bytes = resp.into_body().collect().await.unwrap().to_bytes();
        let health: HealthResponse = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(health.status, "ok");
        assert_eq!(health.schema_version, 1);
    }

    #[tokio::test]
    async fn protected_endpoints_require_valid_bearer() {
        let app = build_router(test_state());
        let missing = app
            .clone()
            .oneshot(HttpRequest::get("/v1/summary").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(missing.status(), StatusCode::UNAUTHORIZED);

        let wrong = app
            .clone()
            .oneshot(
                HttpRequest::get("/v1/summary")
                    .header(header::AUTHORIZATION, "Bearer wrong-token")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(wrong.status(), StatusCode::UNAUTHORIZED);

        let valid = app
            .oneshot(
                HttpRequest::get("/v1/summary")
                    .header(
                        header::AUTHORIZATION,
                        "Bearer super-secret-test-token-123456",
                    )
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(valid.status(), StatusCode::OK);
        let bytes = valid.into_body().collect().await.unwrap().to_bytes();
        let summary: SummaryResponse = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(summary.hostname, "mac-mini");
    }

    #[test]
    fn whitespace_around_the_configured_token_is_ignored() {
        let mut state = test_state();
        state = AppServerState::new(
            " token-0123456789\n".into(),
            state.scheduler,
            state.shutdown,
        );
        assert!(state.verify_bearer(Some("Bearer token-0123456789")));
    }

    #[tokio::test]
    async fn sse_stream_emits_bootstrap_event_first() {
        let app = build_router(test_state());
        let resp = app
            .oneshot(
                HttpRequest::get("/v1/stream?interval=1s")
                    .header(
                        header::AUTHORIZATION,
                        "Bearer super-secret-test-token-123456",
                    )
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);

        let mut body = resp.into_body();
        let first_frame = body.frame().await.expect("first SSE frame").unwrap();
        let text = String::from_utf8(first_frame.into_data().unwrap().to_vec()).unwrap();
        assert!(text.contains("event: bootstrap"));
        assert!(text.contains("mac-mini"));
    }

    #[tokio::test]
    async fn sse_stream_ends_on_shutdown() {
        let (shutdown_tx, shutdown_rx) = watch::channel(false);
        let app = build_router(test_state_with_shutdown(shutdown_rx));
        let resp = app
            .oneshot(
                HttpRequest::get("/v1/stream?interval=30s")
                    .header(
                        header::AUTHORIZATION,
                        "Bearer super-secret-test-token-123456",
                    )
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        let mut body = resp.into_body();
        body.frame().await.expect("bootstrap frame").unwrap();

        shutdown_tx.send(true).unwrap();
        let end = tokio::time::timeout(Duration::from_secs(2), body.frame())
            .await
            .expect("stream should end promptly after shutdown");
        assert!(end.is_none());
    }

    #[test]
    fn interval_parser_clamps_values() {
        assert_eq!(parse_interval(None), Duration::from_secs(2));
        assert_eq!(parse_interval(Some("5s")), Duration::from_secs(5));
        assert_eq!(parse_interval(Some("0s")), Duration::from_secs(1));
        assert_eq!(parse_interval(Some("999s")), Duration::from_secs(30));
        assert_eq!(parse_interval(Some("bad")), Duration::from_secs(2));
    }
}
