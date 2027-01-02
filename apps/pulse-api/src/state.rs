use crate::{auth::jwks::JwksCache, config::Config, notify::apns::Apns};
use axum::extract::FromRef;
use sqlx::PgPool;
use std::sync::Arc;

#[derive(Clone)]
pub struct AppState {
    pub pool: PgPool,
    pub cfg: Arc<Config>,
    pub jwks: Arc<JwksCache>,
    /// Missing while pushes are turned off.
    pub apns: Option<Arc<Apns>>,
}

impl FromRef<AppState> for PgPool {
    fn from_ref(s: &AppState) -> PgPool {
        s.pool.clone()
    }
}
