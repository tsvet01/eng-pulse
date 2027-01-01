mod common;
use axum::{http::Method, Router};
use chrono::{NaiveDate, Utc};
use common::*;
use pulse_api::history::{import_window, ImportReport, PublicArchive, GCS_ROOT};
use serde_json::{json, Value};
use sqlx::PgPool;
use uuid::Uuid;
use wiremock::{matchers::path, Mock, MockServer, ResponseTemplate};

fn today() -> NaiveDate {
    Utc::now().date_naive()
}

fn audio(root: &str, hash: char) -> Value {
    let id = format!("{}-{}", today(), hash.to_string().repeat(16));
    json!({"id": id, "url": format!("{root}audio/v3/{id}.flac"), "sha256": hash.to_string().repeat(64),
        "bytes": 4_400_000, "duration_seconds": 152.5, "voice": "en-US-Neural2-J", "speed": 1.2})
}

fn brief(deep_dive: &str, audio: Option<Value>) -> Value {
    let mut brief = json!({"feed_slug": "engineering", "date": today().to_string(),
        "format": "insight-brief-v3", "payload": {"key_idea": "k", "deep_dive": deep_dive},
        "article_url": "https://example.com/a", "article_title": "t", "model": "m", "eval_score": 0.95});
    if let Some(audio) = audio {
        brief["audio"] = audio;
    }
    brief
}

struct Reader {
    app: Router,
    pool: PgPool,
    feed: Uuid,
    token: String,
}

impl Reader {
    async fn new(pool: PgPool, jwks_url: &str) -> Self {
        let feed = engineering_feed(&pool).await;
        let (user, token) = registered_user(&pool, "reader@example.com", false).await;
        sqlx::query("insert into memberships(user_id,feed_id,notify_push) values($1,$2,true)")
            .bind(user)
            .bind(feed)
            .execute(&pool)
            .await
            .unwrap();
        let app = app(pool.clone(), jwks_url);
        Self {
            app,
            pool,
            feed,
            token,
        }
    }

    async fn post(&self, brief: Value) {
        let sent = send(
            &self.app,
            Method::POST,
            "/internal/briefs",
            Some(SERVICE_TOKEN),
            Some(brief),
        );
        assert_eq!(sent.await.0, 200);
    }

    async fn get(&self, path: &str) -> Value {
        let (status, body) = send(&self.app, Method::GET, path, Some(&self.token), None).await;
        assert_eq!(status, 200, "{body}");
        body
    }

    /// The audio field of the list row and of the full brief, which must agree.
    async fn audio(&self) -> Option<Value> {
        let list = self.get(&format!("/v1/feeds/{}/briefs", self.feed)).await;
        let full = self.brief().await;
        assert_eq!(list[0].get("audio"), full.get("audio"));
        full.get("audio").cloned()
    }

    async fn brief(&self) -> Value {
        self.get(&format!("/v1/briefs/engineering/{}", today()))
            .await
    }

    async fn count(&self, table: &str) -> i64 {
        sqlx::query_scalar(sqlx::AssertSqlSafe(format!("select count(*) from {table}")))
            .fetch_one(&self.pool)
            .await
            .unwrap()
    }
}

async fn object(server: &MockServer, name: &str, created: &str, body: Value) {
    let metadata = format!("/storage/v1/b/archive/o/{}", urlencoding::encode(name));
    Mock::given(path(metadata))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_json(json!({"generation": "1", "timeCreated": created})),
        )
        .mount(server)
        .await;
    Mock::given(path(format!("/archive/{name}")))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("x-goog-generation", "1")
                .set_body_json(body),
        )
        .mount(server)
        .await;
}

/// Import today's brief from an archive whose manifest carries this audio.
async fn import(pool: &PgPool, audio: impl FnOnce(&str) -> Option<Value>) -> ImportReport {
    let server = MockServer::start().await;
    let root = format!("{}/archive/", server.uri());
    let source = brief("d", None);
    let name = format!("summaries/v3/{}.json", today());
    let mut entry = json!({"date": today().to_string(), "url": format!("{root}{name}"),
        "title": source["article_title"], "original_url": source["article_url"],
        "model": source["model"], "eval_score": source["eval_score"], "format": source["format"]});
    if let Some(audio) = audio(&root) {
        entry["audio"] = audio;
    }
    object(
        &server,
        "manifest.json",
        "2026-01-01T12:00:01Z",
        json!([entry]),
    )
    .await;
    object(
        &server,
        &name,
        "2026-01-01T12:00:00Z",
        source["payload"].clone(),
    )
    .await;
    let archive = PublicArchive::new(root.parse().unwrap()).unwrap();
    import_window(pool, &archive, today(), true).await.unwrap()
}

#[sqlx::test]
async fn audio_is_stored_listed_and_kept_on_replay(pool: PgPool) {
    let (_s, url) = jwks_mock().await;
    let reader = Reader::new(pool, &url).await;
    let first = audio(GCS_ROOT, 'a');
    reader.post(brief("d", Some(first.clone()))).await;
    assert_eq!(reader.audio().await, Some(first.clone()));
    reader.post(brief("d", None)).await;
    assert_eq!(reader.audio().await, Some(first));
    let second = audio(GCS_ROOT, 'b');
    reader.post(brief("d", Some(second.clone()))).await;
    assert_eq!(reader.audio().await, Some(second));
}

#[sqlx::test]
async fn changed_brief_without_audio_clears_the_old_audio(pool: PgPool) {
    let (_s, url) = jwks_mock().await;
    let reader = Reader::new(pool, &url).await;
    reader.post(brief("d", Some(audio(GCS_ROOT, 'a')))).await;
    reader.post(brief("new text", None)).await;
    assert_eq!(reader.brief().await["payload"]["deep_dive"], "new text");
    assert_eq!(reader.audio().await, None);
}

#[sqlx::test]
async fn invalid_audio_is_dropped_but_the_brief_is_stored(pool: PgPool) {
    let (_s, url) = jwks_mock().await;
    let reader = Reader::new(pool.clone(), &url).await;
    let elsewhere = audio("https://storage.googleapis.com/other/", 'a');
    reader.post(brief("d", Some(elsewhere))).await;
    assert_eq!(reader.brief().await["payload"]["deep_dive"], "d");
    assert_eq!(reader.audio().await, None);
    for bad in [
        json!({"id": 5}),
        audio("https://storage.googleapis.com/other/", 'a'),
    ] {
        let report = import(&pool, |_| Some(bad)).await;
        assert_eq!((report.verified, report.audio_updated), (1, 0));
    }
    assert_eq!(reader.audio().await, None);
}

#[sqlx::test]
async fn late_audio_keeps_feedback_identity_and_sends_nothing(pool: PgPool) {
    let (_s, url) = jwks_mock().await;
    let reader = Reader::new(pool.clone(), &url).await;
    let first = import(&pool, |_| None).await;
    assert_eq!((first.inserted, first.audio_updated), (1, 0));
    let before = reader.brief().await;
    let feedback = format!("/v1/briefs/engineering/{}/feedback", today());
    let vote = |value: i16| {
        send(
            &reader.app,
            Method::PUT,
            &feedback,
            Some(&reader.token),
            Some(json!({"aspect": "brief", "value": value})),
        )
    };
    assert_eq!(vote(1).await.0, 204);
    sqlx::query("update notification_outbox set state='sent'")
        .execute(&pool)
        .await
        .unwrap();

    let mut added = None;
    let late = import(&pool, |root| {
        added = Some(audio(root, 'a'));
        added.clone()
    })
    .await;
    assert_eq!((late.unchanged, late.audio_updated), (1, 1));
    assert_eq!(reader.audio().await, added);

    let mut after = reader.brief().await;
    after.as_object_mut().unwrap().remove("audio");
    assert_eq!(after, before);
    assert_eq!(reader.count("brief_publications").await, 1);
    assert_eq!(reader.count("notification_outbox").await, 1);
    assert_eq!(
        reader.count("notification_outbox where state='sent'").await,
        1
    );
    assert_eq!(reader.get(&feedback).await["brief"]["value"], 1);
    assert_eq!(vote(-1).await.0, 204);
}

#[sqlx::test]
async fn import_without_audio_keeps_stored_audio(pool: PgPool) {
    let (_s, url) = jwks_mock().await;
    let reader = Reader::new(pool.clone(), &url).await;
    let stored = audio(GCS_ROOT, 'a');
    reader.post(brief("d", Some(stored.clone()))).await;
    let report = import(&pool, |_| None).await;
    assert_eq!((report.unchanged, report.audio_updated), (1, 0));
    assert_eq!(reader.audio().await, Some(stored));
}
