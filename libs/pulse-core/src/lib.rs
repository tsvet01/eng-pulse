//! Shared JSON contract types for the Eng Pulse pipeline and API.
//!
//! These types mirror the JSON that the daily-agent already uploads to
//! `summaries/v3/{date}.json` and friends. Phase 1's API and the mobile
//! clients decode the same shape; `fixtures()` below is the single source
//! of truth for what that shape looks like, written out as
//! `docs/contracts/*.json` by the `fixtures` binary so drift shows up in CI.

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
pub mod preferences;
pub mod speech;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Feed {
    pub slug: String,
    pub name: String,
    pub description: Option<String>,
    pub topics: Vec<String>,
    pub sources: Vec<FeedSource>,
    pub is_active: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FeedSource {
    pub url: String,
    pub kind: SourceKind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SourceKind {
    Rss,
    Atom,
    #[serde(rename = "hackernews")]
    HackerNews,
}

/// The V3 Insight Brief as the model emits it; also the schema sent to the
/// model, so field docs double as output instructions.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct InsightBrief {
    /// One sentence: the distilled insight, no hedging.
    #[serde(default)]
    pub key_idea: String,
    /// Two or three sentences on why this matters to the reader.
    #[serde(default)]
    pub why_it_matters: String,
    /// One concrete action to try this week, or null when the article supports none.
    pub what_to_change: Option<String>,
    /// Full technical analysis in markdown.
    pub deep_dive: String,
    pub meta: Option<BriefMeta>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct BriefMeta {
    /// Confidence in the brief, 0 to 1.
    pub confidence: Option<f64>,
    /// Category named in the prompt.
    pub category: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Brief {
    pub feed_slug: String,
    /// YYYY-MM-DD
    pub date: String,
    /// "insight-brief-v3"
    pub format: String,
    /// Preserve the complete V3 document, including fields added by the pipeline.
    #[serde(deserialize_with = "deserialize_payload")]
    pub payload: serde_json::Value,
    pub article_url: String,
    pub article_title: String,
    pub model: Option<String>,
    pub eval_score: Option<f64>,
    /// Outside `payload`, so late audio never makes a new version of the brief.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio: Option<BriefAudio>,
}

pub const MAX_AUDIO_BYTES: u64 = 20 * 1024 * 1024;

/// The spoken brief: one lossless file that every reader plays.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BriefAudio {
    /// Brief date and a hash of the file, so a URL never changes content.
    pub id: String,
    pub url: String,
    pub sha256: String,
    pub bytes: u64,
    pub duration_seconds: f64,
    pub voice: String,
    /// Speaking rate used for synthesis; 1.0 is the voice's normal pace.
    pub speed: f64,
}

impl BriefAudio {
    /// Object path inside the bucket.
    pub fn object(id: &str) -> String {
        format!("audio/v3/{id}.flac")
    }

    /// `bucket_root` is the public bucket URL, ending in `/`.
    pub fn is_valid_for(&self, date: &str, bucket_root: &str) -> bool {
        let hash = self
            .id
            .strip_prefix(date)
            .and_then(|rest| rest.strip_prefix('-'));
        hash.is_some_and(|hash| is_lower_hex(hash, 16))
            && self.url == format!("{bucket_root}{}", Self::object(&self.id))
            && is_lower_hex(&self.sha256, 64)
            && (1..=MAX_AUDIO_BYTES).contains(&self.bytes)
            && [self.duration_seconds, self.speed]
                .iter()
                .all(|value| value.is_finite() && *value > 0.0)
    }
}

fn is_lower_hex(text: &str, length: usize) -> bool {
    text.len() == length && text.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Validate the known contract without projecting away unknown or absent fields.
pub fn validate_payload(payload: &serde_json::Value) -> Result<(), serde_json::Error> {
    serde_json::from_value::<InsightBrief>(payload.clone()).map(|_| ())
}

fn deserialize_payload<'de, D: serde::Deserializer<'de>>(
    d: D,
) -> Result<serde_json::Value, D::Error> {
    let value = serde_json::Value::deserialize(d)?;
    validate_payload(&value).map_err(serde::de::Error::custom)?;
    Ok(value)
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RunReport {
    pub date: String,
    pub feeds: Vec<FeedRun>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FeedRun {
    pub feed_slug: String,
    pub status: RunStatus,
    pub article_url: Option<String>,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub est_cost_usd: f64,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum RunStatus {
    Ok,
    Skipped,
    Failed,
}

const AUDIO_FIXTURE_ROOT: &str = "https://storage.googleapis.com/tsvet01-agent-brain/";

fn audio_fixture(date: &str, bucket_root: &str) -> BriefAudio {
    let sha256 = "0123456789abcdef".repeat(4);
    let id = format!("{date}-{}", &sha256[..16]);
    BriefAudio {
        url: format!("{bucket_root}{}", BriefAudio::object(&id)),
        id,
        sha256,
        bytes: 4_400_000,
        duration_seconds: 152.5,
        voice: "en-US-Neural2-J".into(),
        speed: 1.2,
    }
}

/// Briefs and the text they are spoken from.
fn speech_fixture() -> serde_json::Value {
    let deep_dive = "## What changed\n\nThe **new** cache keeps _hot_ keys in `L1`. Block 192.0.2.10 first.\n\n```rust\nlet x = 1;\n```\n\n- See [the docs](https://example.com/a)\n* Second item\n1. Numbered\n\n> A quote with <b>HTML</b>\n\n---\n\n![chart](https://example.com/c.png)\n\nIt ends  here — “done”.";
    let cases = [
        serde_json::json!({
            "key_idea": "One clear sentence.",
            "why_it_matters": "Why the **reader** cares.",
            "what_to_change": "One concrete action.",
            "deep_dive": deep_dive
        }),
        serde_json::json!({
            "key_idea": "One clear sentence.",
            "why_it_matters": "Why the reader cares.",
            "what_to_change": null,
            "deep_dive": "Plain text."
        }),
        serde_json::json!({"deep_dive": "## Deep dive\n\nMinimal body."}),
    ];
    cases
        .into_iter()
        .map(|payload| {
            let brief: InsightBrief = serde_json::from_value(payload.clone()).unwrap();
            serde_json::json!({"payload": payload, "text": speech::speech_text(&brief)})
        })
        .collect()
}

/// Deterministic samples of every contract type; mobile tests decode these.
pub fn fixtures() -> Vec<(&'static str, serde_json::Value)> {
    let feed = Feed {
        slug: "engineering".into(),
        name: "Engineering".into(),
        description: Some("Systems, infrastructure, AI tooling".into()),
        topics: vec!["distributed systems".into(), "rust".into()],
        sources: vec![FeedSource {
            url: "https://blog.cloudflare.com/rss/".into(),
            kind: SourceKind::Rss,
        }],
        is_active: true,
    };
    let brief = Brief {
        feed_slug: "engineering".into(),
        date: "2026-09-01".into(),
        format: "insight-brief-v3".into(),
        payload: serde_json::json!({
            "key_idea": "One clear sentence.",
            "why_it_matters": "Why the reader cares.",
            "what_to_change": "One concrete action.",
            "deep_dive": "## Deep dive\n\nMarkdown body.",
            "meta": {"confidence": 0.9, "category": "platform-engineering", "tags": ["rust"]},
            "further_reading": [{"url": "https://example.com/reference", "title": "Reference"}]
        }),
        article_url: "https://example.com/post".into(),
        article_title: "Example post".into(),
        model: Some("claude-opus-4-8".into()),
        eval_score: Some(0.95),
        audio: Some(audio_fixture("2026-09-01", AUDIO_FIXTURE_ROOT)),
    };
    let mut minimal = brief.clone();
    minimal.payload = serde_json::json!({"deep_dive": "## Deep dive\n\nMinimal body."});
    minimal.model = None;
    minimal.eval_score = None;
    minimal.audio = None;
    let run = RunReport {
        date: "2026-09-01".into(),
        feeds: vec![FeedRun {
            feed_slug: "engineering".into(),
            status: RunStatus::Ok,
            article_url: Some("https://example.com/post".into()),
            input_tokens: 2845,
            output_tokens: 1410,
            est_cost_usd: 0.049,
            error: None,
        }],
    };
    vec![
        ("feed", serde_json::to_value(feed).unwrap()),
        ("brief", serde_json::to_value(brief).unwrap()),
        ("brief_minimal", serde_json::to_value(minimal).unwrap()),
        ("run_report", serde_json::to_value(run).unwrap()),
        ("speech_text", speech_fixture()),
        (
            "preferences",
            serde_json::to_value(preferences::preference_fixture()).unwrap(),
        ),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn insight_brief_decodes_production_shape() {
        // Exact shape the daily-agent uploads to summaries/v3/{date}.json today.
        let json = r#"{"key_idea":"k","why_it_matters":"w","what_to_change":null,"deep_dive":"d","meta":{"confidence":0.9,"category":"platform-engineering"}}"#;
        let b: InsightBrief = serde_json::from_str(json).unwrap();
        assert_eq!(b.key_idea, "k");
        assert!(b.what_to_change.is_none());
        assert_eq!(
            b.meta.unwrap().category.as_deref(),
            Some("platform-engineering")
        );
    }

    #[test]
    fn insight_brief_defaults_missing_why_it_matters() {
        // The pipeline's parser does not require why_it_matters; match that leniency.
        let json = r#"{"key_idea":"k","what_to_change":null,"deep_dive":"d"}"#;
        let b: InsightBrief = serde_json::from_str(json).unwrap();
        assert_eq!(b.why_it_matters, "");
    }

    const ROOT: &str = "https://storage.googleapis.com/bucket/";

    #[test]
    fn audio_is_valid_only_for_its_brief_and_bucket() {
        let good = audio_fixture("2026-09-01", ROOT);
        assert!(good.is_valid_for("2026-09-01", ROOT));
        assert!(!good.is_valid_for("2026-09-02", ROOT));
        assert!(!good.is_valid_for("2026-09-01", "https://storage.googleapis.com/other/"));
        let broken: [fn(&mut BriefAudio); 11] = [
            |a| a.id = "2026-09-01-../secret".into(),
            |a| a.id = a.id.to_uppercase(),
            |a| a.url = a.url.replace("https", "http"),
            |a| a.url.push_str("?x=1"),
            |a| a.sha256.truncate(63),
            |a| a.sha256 = "g".repeat(64),
            |a| a.bytes = 0,
            |a| a.bytes = MAX_AUDIO_BYTES + 1,
            |a| a.duration_seconds = 0.0,
            |a| a.duration_seconds = f64::NAN,
            |a| a.speed = 0.0,
        ];
        for (index, spoil) in broken.iter().enumerate() {
            let mut audio = good.clone();
            spoil(&mut audio);
            assert!(!audio.is_valid_for("2026-09-01", ROOT), "case {index}");
        }
    }

    #[test]
    fn brief_without_audio_omits_the_field() {
        let fixture = |wanted: &str| {
            fixtures()
                .into_iter()
                .find(|(name, _)| *name == wanted)
                .unwrap()
                .1
        };
        assert!(fixture("brief_minimal").get("audio").is_none());
        let brief: Brief = serde_json::from_value(fixture("brief")).unwrap();
        let audio = brief.audio.unwrap();
        assert!(audio.is_valid_for(&brief.date, AUDIO_FIXTURE_ROOT));
    }

    #[test]
    fn source_kind_serializes_like_sources_json() {
        assert_eq!(
            serde_json::to_string(&SourceKind::HackerNews).unwrap(),
            "\"hackernews\""
        );
        assert_eq!(serde_json::to_string(&SourceKind::Rss).unwrap(), "\"rss\"");
    }

    #[test]
    fn fixtures_are_deterministic_and_round_trip() {
        let a = fixtures();
        let b = fixtures();
        assert_eq!(a, b);
        for (name, value) in a {
            match name {
                "feed" => {
                    let _: Feed = serde_json::from_value(value).unwrap();
                }
                "brief" | "brief_minimal" => {
                    let _: Brief = serde_json::from_value(value).unwrap();
                }
                "run_report" => {
                    let _: RunReport = serde_json::from_value(value).unwrap();
                }
                "speech_text" => {
                    for case in value.as_array().unwrap() {
                        let brief: InsightBrief =
                            serde_json::from_value(case["payload"].clone()).unwrap();
                        assert_eq!(speech::speech_text(&brief), case["text"].as_str().unwrap());
                    }
                }
                "preferences" => {
                    let _: preferences::PreferenceSnapshot = serde_json::from_value(value).unwrap();
                }
                other => panic!("unexpected fixture {other}"),
            }
        }
    }
}
