pub mod auth;
pub mod config;
pub mod db;
pub mod error;
pub mod feedcheck;
pub mod health;
pub mod history;
pub mod notify;
pub mod reconciliation;
pub mod routes;
pub mod seed;
pub mod state;

use config::Config;
use sqlx::postgres::PgPoolOptions;
use std::sync::Arc;
use tracing::info;

pub async fn run() -> Result<(), Box<dyn std::error::Error>> {
    dotenvy::dotenv().ok();
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()),
        )
        .json()
        .init();

    let cfg = Arc::new(Config::from_env()?);
    let pool = PgPoolOptions::new()
        .max_connections(8)
        .acquire_timeout(std::time::Duration::from_secs(5))
        .connect(&cfg.database_url)
        .await?;
    sqlx::migrate!("./migrations").run(&pool).await?; // refuse to serve if migrations fail

    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().map(String::as_str) == Some("seed") {
        return seed::run(&pool, &args[1..]).await.map_err(Into::into);
    }

    if args.first().map(String::as_str) == Some("import-history") {
        return history::run(&pool, &args[1..]).await.map_err(Into::into);
    }

    // Bounded: a refresh holds a lock every request needing a key waits on.
    let http = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(5))
        .build()?;
    let jwks = Arc::new(auth::jwks::JwksCache::new(
        cfg.supabase_jwks_url.clone(),
        http,
    ));
    // A bad key stops startup before /healthz can answer.
    let apns = cfg.apns.clone().map(notify::apns::Apns::new).transpose()?;
    let state = state::AppState {
        pool,
        cfg: cfg.clone(),
        jwks,
        apns: apns.map(Arc::new),
    };
    let listener = tokio::net::TcpListener::bind(&cfg.bind_addr).await?;
    info!(bind = %cfg.bind_addr, "pulse-api listening");
    let server = async { axum::serve(listener, routes::router(state.clone())).await };
    let reconcile = async {
        if cfg.reconcile_history_enabled {
            reconciliation::run(state.pool.clone(), cfg.notify_push_enabled).await?;
            Err::<(), String>("reconciliation worker stopped unexpectedly".into())
        } else {
            std::future::pending().await
        }
    };
    let push = async {
        let Some(apns) = &state.apns else {
            return std::future::pending().await;
        };
        notify::run(state.pool.clone(), apns.as_ref()).await?;
        Err::<(), String>("notification worker stopped unexpectedly".into())
    };
    tokio::select! {
        result = server => result?,
        result = reconcile => result?,
        result = push => result?,
    }
    Ok(())
}
