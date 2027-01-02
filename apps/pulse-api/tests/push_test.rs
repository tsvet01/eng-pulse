mod common;
use axum::{http::Method, Router};
use base64::Engine;
use common::*;
use serde_json::{json, Value};
use sqlx::PgPool;
use uuid::Uuid;
use wiremock::{
    matchers::{method, path},
    Mock, MockServer, ResponseTemplate,
};

fn phone(letter: &str) -> String {
    letter.repeat(64)
}

async fn apple(answers: &[(&str, u16, Value)]) -> MockServer {
    let server = MockServer::start().await;
    for (letter, status, body) in answers {
        Mock::given(method("POST"))
            .and(path(format!("/3/device/{}", phone(letter))))
            .respond_with(ResponseTemplate::new(*status).set_body_json(body))
            .mount(&server)
            .await;
    }
    server
}

fn push_app(pool: &PgPool, jwks_url: &str, apple: &MockServer) -> Router {
    let key = base64::engine::general_purpose::STANDARD.encode(TEST_PRIVATE_KEY_PEM);
    app_with(
        pool.clone(),
        jwks_url,
        &[
            ("NOTIFY_PUSH_ENABLED", "true"),
            ("APNS_KEY_BASE64", &key),
            ("APNS_KEY_ID", "KEY123"),
            ("APNS_TEAM_ID", "TEAM456"),
            ("APNS_PRODUCTION_URL", &apple.uri()),
            ("APNS_SANDBOX_URL", &apple.uri()),
        ],
    )
}

async fn register(pool: &PgPool, user: Uuid, letter: &str, active: bool) {
    sqlx::query("insert into device_tokens(user_id,platform,token,environment,is_active) values($1,'ios',$2,'sandbox',$3)")
        .bind(user).bind(phone(letter)).bind(active).execute(pool).await.unwrap();
}

async fn test(app: &Router, token: &str) -> (u16, Value) {
    send(app, Method::POST, "/admin/push-test", Some(token), None).await
}

#[sqlx::test]
async fn reports_apples_answer_for_each_of_the_admins_phones(pool: PgPool) {
    let ((_jwks, url), apple) = (
        jwks_mock().await,
        apple(&[
            ("a", 200, json!({})),
            ("b", 410, json!({"reason": "Unregistered"})),
            ("c", 403, json!({"reason": "InvalidProviderToken"})),
        ])
        .await,
    );
    let app = push_app(&pool, &url, &apple);
    let (admin, token) = registered_user(&pool, "admin@example.com", true).await;
    let (other, _) = registered_user(&pool, "other@example.com", false).await;
    for letter in ["a", "b", "c"] {
        register(&pool, admin, letter, true).await;
    }
    register(&pool, admin, "d", false).await;
    register(&pool, other, "e", true).await;

    let (status, body) = test(&app, &token).await;
    assert_eq!(status, 200);
    assert_eq!(
        body,
        json!({"phones": [null, "Apple no longer knows this phone", "APNs 403 InvalidProviderToken"], "last_alert": null})
    );
    let sent = apple.received_requests().await.unwrap();
    assert_eq!(sent.len(), 3);
    let alert: Value = serde_json::from_slice(&sent[0].body).unwrap();
    assert_eq!(alert["feed"], "pilot-test"); // The app shows this feed even while it is open.
    let active: Vec<String> = sqlx::query_scalar(
        "select token from device_tokens where user_id=$1 and is_active order by token",
    )
    .bind(admin)
    .fetch_all(&pool)
    .await
    .unwrap();
    assert_eq!(active, [phone("a"), phone("c")]);
}

#[sqlx::test]
async fn says_what_happened_to_the_last_daily_alert(pool: PgPool) {
    let ((_jwks, url), apple) = (jwks_mock().await, apple(&[]).await);
    let app = push_app(&pool, &url, &apple);
    let (admin, token) = registered_user(&pool, "admin@example.com", true).await;
    let (other, _) = registered_user(&pool, "other@example.com", false).await;
    let feed = engineering_feed(&pool).await;
    for (user, date, state, reason) in [
        (admin, "2027-01-01", "sent", None),
        (admin, "2027-01-02", "skipped", Some("no_device")),
        (other, "2027-01-03", "sent", None),
    ] {
        sqlx::query("insert into notification_outbox(feed_id,date,user_id,channel,state,last_error,updated_at) values($1,$2::date,$3,'push',$4,$5,'2027-01-02T06:14:03.5Z')")
            .bind(feed).bind(date).bind(user).bind(state).bind(reason)
            .execute(&pool).await.unwrap();
    }
    let (status, body) = test(&app, &token).await;
    assert_eq!(status, 200);
    assert_eq!(
        body,
        json!({"phones": [], "last_alert": {"date": "2027-01-02", "state": "skipped", "reason": "no_device", "at": "2027-01-02T06:14:03Z"}})
    );
}

#[sqlx::test]
async fn only_admins_can_test_and_only_while_pushes_are_on(pool: PgPool) {
    let ((_jwks, url), apple) = (jwks_mock().await, apple(&[("a", 200, json!({}))]).await);
    let (reader, reader_token) = registered_user(&pool, "reader@example.com", false).await;
    register(&pool, reader, "a", true).await;
    let (_, admin_token) = registered_user(&pool, "admin@example.com", true).await;
    let on = push_app(&pool, &url, &apple);
    assert_eq!(test(&on, &reader_token).await.0, 403);
    let off = app(pool.clone(), &url);
    assert_eq!(test(&off, &admin_token).await.0, 503);
    assert!(apple.received_requests().await.unwrap().is_empty());
}
