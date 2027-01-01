use chrono::NaiveDate;
use pulse_core::BriefAudio;
use sqlx::{types::Json, PgPool, Postgres, Transaction};
use uuid::Uuid;

#[derive(Debug, sqlx::FromRow)]
pub struct BriefRow {
    pub feed_id: Uuid,
    pub date: NaiveDate,
    pub format: String,
    pub payload: serde_json::Value,
    pub article_url: String,
    pub article_title: String,
    pub model: Option<String>,
    pub eval_score: Option<f64>,
    pub audio: Option<Json<BriefAudio>>,
}

/// Returns true when a new row was created. A replay keeps known audio; new text drops it.
pub async fn upsert(
    tx: &mut Transaction<'_, Postgres>,
    feed_id: Uuid,
    date: NaiveDate,
    b: &pulse_core::Brief,
) -> sqlx::Result<bool> {
    let created: bool = sqlx::query_scalar(
        "insert into briefs (feed_id, date, format, payload, article_url, article_title, model, eval_score, audio) values ($1,$2,$3,$4,$5,$6,$7,$8,$9)
         on conflict (feed_id, date) do update set format = excluded.format, payload = excluded.payload, article_url = excluded.article_url, article_title = excluded.article_title, model = excluded.model, eval_score = excluded.eval_score, audio = coalesce(excluded.audio, case when briefs.payload = excluded.payload then briefs.audio end)
         returning (xmax = 0)")
        .bind(feed_id).bind(date).bind(&b.format).bind(&b.payload).bind(&b.article_url).bind(&b.article_title).bind(&b.model).bind(b.eval_score).bind(b.audio.as_ref().map(Json))
        .fetch_one(&mut **tx).await?;
    Ok(created)
}

/// Returns true when the stored audio changed.
pub async fn set_audio(
    tx: &mut Transaction<'_, Postgres>,
    feed_id: Uuid,
    date: NaiveDate,
    audio: &BriefAudio,
) -> sqlx::Result<bool> {
    let done = sqlx::query("update briefs set audio = $3 where feed_id = $1 and date = $2 and audio is distinct from $3")
        .bind(feed_id).bind(date).bind(Json(audio))
        .execute(&mut **tx).await?;
    Ok(done.rows_affected() == 1)
}

pub async fn get(pool: &PgPool, feed_id: Uuid, date: NaiveDate) -> sqlx::Result<Option<BriefRow>> {
    sqlx::query_as("select feed_id, date, format, payload, article_url, article_title, model, eval_score, audio from briefs where feed_id = $1 and date = $2").bind(feed_id).bind(date).fetch_optional(pool).await
}

#[derive(sqlx::FromRow)]
pub struct IdentifiedBriefRow {
    #[sqlx(flatten)]
    pub brief: BriefRow,
    pub article_id: Uuid,
    pub brief_id: Uuid,
}

pub async fn get_identified(
    pool: &PgPool,
    feed_id: Uuid,
    date: NaiveDate,
) -> sqlx::Result<Option<IdentifiedBriefRow>> {
    sqlx::query_as("select l.feed_id,l.date,b.format,b.payload,b.article_url,b.article_title,b.model,b.eval_score,p.audio,b.article_id,b.id as brief_id from legacy_brief_identity l join article_briefs b on b.id=l.brief_id join briefs p on p.feed_id=l.feed_id and p.date=l.date where l.feed_id=$1 and l.date=$2")
        .bind(feed_id).bind(date).fetch_optional(pool).await
}

#[derive(Debug, sqlx::FromRow, serde::Serialize)]
pub struct BriefSummary {
    pub date: NaiveDate,
    pub article_title: String,
    pub article_url: String,
    pub snippet: String,
    pub model: Option<String>,
    pub eval_score: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub audio: Option<Json<BriefAudio>>,
}

pub async fn list(
    pool: &PgPool,
    feed_id: Uuid,
    before: Option<NaiveDate>,
    limit: i64,
) -> sqlx::Result<Vec<BriefSummary>> {
    sqlx::query_as("select date, article_title, article_url, coalesce(left(payload->>'key_idea', 160), '') as snippet, model, eval_score, audio from briefs where feed_id = $1 and ($2::date is null or date < $2) order by date desc limit $3")
        .bind(feed_id).bind(before).bind(limit).fetch_all(pool).await
}

pub async fn feed_id_by_slug(pool: &PgPool, slug: &str) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar(
        "select id from feeds where slug = $1 and slug = 'engineering' and is_active",
    )
    .bind(slug)
    .fetch_optional(pool)
    .await
}

/// Same lookup as `feed_id_by_slug`, run on the caller's open transaction.
pub async fn feed_id_by_slug_tx(
    tx: &mut Transaction<'_, Postgres>,
    slug: &str,
) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar(
        "select id from feeds where slug = $1 and slug = 'engineering' and is_active",
    )
    .bind(slug)
    .fetch_optional(&mut **tx)
    .await
}
