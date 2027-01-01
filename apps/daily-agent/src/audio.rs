//! The spoken brief: Google Text-to-Speech in, one FLAC file in the public bucket out.
//! Every failure is an `Err` for the caller to log; audio never stops the brief.

use crate::manifest::{gcs_public_url, ManifestEntry};
use base64::{engine::general_purpose::STANDARD as BASE64, Engine};
use chrono::NaiveDate;
use flacenc::{component::BitRepr, error::Verify};
use gcloud_auth::{project::Config, token::DefaultTokenSourceProvider};
use gcloud_storage::client::Client;
use gcloud_storage::http::objects::{
    download::Range,
    get::GetObjectRequest,
    upload::{Media, UploadObjectRequest, UploadType},
};
use pulse_core::{
    speech::{speech_text, split_speech},
    BriefAudio, InsightBrief,
};
use sha2::{Digest, Sha256};
use std::{sync::Arc, time::Duration};
use token_source::{TokenSource, TokenSourceProvider};
use tokio::{sync::Mutex, time::Instant};
use tracing::{info, warn};

const ENDPOINT: &str = "https://texttospeech.googleapis.com";
const SCOPES: [&str; 1] = ["https://www.googleapis.com/auth/cloud-platform"];
const VOICE: &str = "en-US-Neural2-J";
const SPEED: f64 = 1.2;
/// The service takes 5,000 bytes a request.
const MAX_REQUEST_BYTES: usize = 4_500;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);
/// The project allows 10 requests a minute, shared with older app builds.
const REQUEST_GAP: Duration = Duration::from_secs(7);
const RETRY_GAP: Duration = Duration::from_secs(20);
const ATTEMPTS: usize = 3;
const CONNECT_LIMIT: Duration = Duration::from_secs(10);
/// Longest wait for today's audio.
pub(crate) const TODAY_LIMIT: Duration = Duration::from_secs(60);
/// Longest time spent on older briefs in one run.
pub(crate) const FILL_LIMIT: Duration = Duration::from_secs(120);
/// The API imports this many days, so older audio would not reach readers.
const FILL_DAYS: u64 = 30;

/// Mono 16-bit samples.
#[derive(Debug)]
pub(crate) struct Pcm {
    sample_rate: u32,
    samples: Vec<i16>,
}

pub(crate) struct Speech {
    http: reqwest::Client,
    url: String,
    tokens: Arc<dyn TokenSource>,
    request_gap: Duration,
    retry_gap: Duration,
    next_request: Mutex<Instant>,
}

struct RequestError {
    message: String,
    retry: bool,
}

impl Speech {
    /// Uses the job's own account; there is no key.
    pub(crate) async fn connect() -> Result<Self, String> {
        let config = Config::default().with_scopes(&SCOPES);
        let provider = tokio::time::timeout(CONNECT_LIMIT, DefaultTokenSourceProvider::new(config))
            .await
            .map_err(|_| "no Google credentials: timed out".to_string())?
            .map_err(|e| format!("no Google credentials: {e}"))?;
        Self::new(
            ENDPOINT.into(),
            provider.token_source(),
            (REQUEST_GAP, RETRY_GAP),
        )
    }

    fn new(
        endpoint: String,
        tokens: Arc<dyn TokenSource>,
        (request_gap, retry_gap): (Duration, Duration),
    ) -> Result<Self, String> {
        let http = reqwest::Client::builder()
            .timeout(REQUEST_TIMEOUT)
            .build()
            .map_err(|e| e.to_string())?;
        Ok(Self {
            http,
            url: format!("{endpoint}/v1/text:synthesize"),
            tokens,
            request_gap,
            retry_gap,
            next_request: Mutex::new(Instant::now()),
        })
    }

    pub(crate) async fn synthesize(&self, text: &str) -> Result<Pcm, String> {
        let mut joined: Option<Pcm> = None;
        for part in split_speech(text, MAX_REQUEST_BYTES) {
            let next = parse_wav(&self.request(part).await?)?;
            match &mut joined {
                Some(pcm) if pcm.sample_rate == next.sample_rate => {
                    pcm.samples.extend(next.samples)
                }
                Some(_) => return Err("parts have different sample rates".into()),
                None => joined = Some(next),
            }
        }
        joined.ok_or_else(|| "nothing to say".into())
    }

    async fn request(&self, text: &str) -> Result<Vec<u8>, String> {
        let mut attempt = 1;
        loop {
            // Held for the whole request, so two callers cannot share a turn.
            let mut next_request = self.next_request.lock().await;
            tokio::time::sleep_until(*next_request).await;
            *next_request = Instant::now() + self.request_gap;
            match self.send(text).await {
                Ok(audio) => return Ok(audio),
                Err(e) if e.retry && attempt < ATTEMPTS => {
                    warn!(attempt, error = %e.message, "Speech request failed, retrying");
                    *next_request = Instant::now() + self.retry_gap;
                    attempt += 1;
                }
                Err(e) => return Err(e.message),
            }
        }
    }

    async fn send(&self, text: &str) -> Result<Vec<u8>, RequestError> {
        let failed = |message: String, retry: bool| RequestError { message, retry };
        let token = self
            .tokens
            .token()
            .await
            .map_err(|e| failed(format!("no access token: {e}"), true))?;
        let response = self
            .http
            .post(&self.url)
            .header(reqwest::header::AUTHORIZATION, token)
            .json(&serde_json::json!({
                "input": {"text": text},
                "voice": {"languageCode": "en-US", "name": VOICE},
                "audioConfig": {"audioEncoding": "LINEAR16", "speakingRate": SPEED, "pitch": 0.0}
            }))
            .send()
            .await
            .map_err(|e| failed(e.to_string(), true))?;
        let status = response.status();
        if !status.is_success() {
            let reason: String = response
                .text()
                .await
                .unwrap_or_default()
                .chars()
                .take(300)
                .collect();
            let retry = status.as_u16() == 429 || status.is_server_error();
            return Err(failed(format!("speech service {status}: {reason}"), retry));
        }
        #[derive(serde::Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Reply {
            audio_content: String,
        }
        let reply: Reply = response
            .json()
            .await
            .map_err(|e| failed(e.to_string(), true))?;
        BASE64
            .decode(reply.audio_content)
            .map_err(|e| failed(e.to_string(), false))
    }
}

/// Reads the samples of a mono 16-bit PCM WAV file, skipping other chunks.
fn parse_wav(file: &[u8]) -> Result<Pcm, String> {
    if file.len() < 12 || &file[..4] != b"RIFF" || &file[8..12] != b"WAVE" {
        return Err("audio is not a WAV file".into());
    }
    let u16_at = |data: &[u8], at: usize| u16::from_le_bytes([data[at], data[at + 1]]);
    let u32_at = |data: &[u8], at: usize| {
        u32::from_le_bytes([data[at], data[at + 1], data[at + 2], data[at + 3]])
    };
    let mut sample_rate = None;
    let mut rest = &file[12..];
    while rest.len() >= 8 {
        let (header, body) = rest.split_at(8);
        let size = u32_at(header, 4) as usize;
        let data = &body[..size.min(body.len())];
        match &header[..4] {
            b"fmt " if data.len() >= 16 => {
                if (u16_at(data, 0), u16_at(data, 2), u16_at(data, 14)) != (1, 1, 16) {
                    return Err("audio is not mono 16-bit PCM".into());
                }
                sample_rate = Some(u32_at(data, 4));
            }
            b"data" => {
                let sample_rate = sample_rate.ok_or("audio has no format")?;
                let samples: Vec<i16> = data
                    .as_chunks()
                    .0
                    .iter()
                    .map(|s| i16::from_le_bytes(*s))
                    .collect();
                if samples.is_empty() || sample_rate == 0 {
                    return Err("audio is empty".into());
                }
                return Ok(Pcm {
                    sample_rate,
                    samples,
                });
            }
            _ => {}
        }
        // Chunks start on even offsets.
        rest = &body[(size + size % 2).min(body.len())..];
    }
    Err("audio has no samples".into())
}

/// Compress without loss and describe the file readers will download.
fn encode(date: &str, bucket: &str, pcm: &Pcm) -> Result<(BriefAudio, Vec<u8>), String> {
    let config = flacenc::config::Encoder::default()
        .into_verified()
        .map_err(|(_, e)| e.to_string())?;
    let samples: Vec<i32> = pcm.samples.iter().map(|s| i32::from(*s)).collect();
    let source =
        flacenc::source::MemSource::from_samples(&samples, 1, 16, pcm.sample_rate as usize);
    let mut stream = flacenc::encode_with_fixed_block_size(&config, source, config.block_size)
        .map_err(|e| format!("could not encode audio: {e}"))?;
    // The encoder counts the short last block; the format does not, and Apple's player insists.
    stream
        .stream_info_mut()
        .set_block_sizes(config.block_size, config.block_size)
        .map_err(|e| format!("could not describe audio: {e}"))?;
    let mut sink = flacenc::bitsink::ByteSink::new();
    stream
        .write(&mut sink)
        .map_err(|e| format!("could not write audio: {e}"))?;
    let file = sink.as_slice().to_vec();

    let sha256: String = Sha256::digest(&file)
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    let id = format!("{date}-{}", &sha256[..16]);
    let seconds = pcm.samples.len() as f64 / f64::from(pcm.sample_rate);
    let audio = BriefAudio {
        url: gcs_public_url(bucket, &BriefAudio::object(&id)),
        id,
        sha256,
        bytes: file.len() as u64,
        duration_seconds: (seconds * 100.0).round() / 100.0,
        voice: VOICE.into(),
        speed: SPEED,
    };
    if !audio.is_valid_for(date, &gcs_public_url(bucket, "")) {
        return Err(format!("audio is out of range: {} bytes", audio.bytes));
    }
    Ok((audio, file))
}

/// Speak one brief and upload the file.
pub(crate) async fn publish(
    speech: &Speech,
    gcs: &Client,
    bucket: &str,
    date: &str,
    brief: &InsightBrief,
) -> Result<BriefAudio, String> {
    let pcm = speech.synthesize(&speech_text(brief)).await?;
    let (day, place) = (date.to_string(), bucket.to_string());
    let (audio, file) = tokio::task::spawn_blocking(move || encode(&day, &place, &pcm))
        .await
        .map_err(|e| e.to_string())??;
    let mut media = Media::new(BriefAudio::object(&audio.id));
    media.content_type = "audio/flac".into();
    let request = UploadObjectRequest {
        bucket: bucket.to_string(),
        ..Default::default()
    };
    gcs.upload_object(&request, file, &UploadType::Simple(media))
        .await
        .map_err(|e| format!("could not upload audio: {e}"))?;
    Ok(audio)
}

/// Like `publish`, but gives up after `limit` and only warns on failure.
pub(crate) async fn publish_within(
    limit: Duration,
    speech: &Speech,
    gcs: &Client,
    bucket: &str,
    date: &str,
    brief: &InsightBrief,
) -> Option<BriefAudio> {
    let made = tokio::time::timeout(limit, publish(speech, gcs, bucket, date, brief));
    match made.await {
        Ok(Ok(audio)) => {
            info!(
                date,
                bytes = audio.bytes,
                seconds = audio.duration_seconds,
                "Audio uploaded"
            );
            return Some(audio);
        }
        Ok(Err(e)) => warn!(date, error = %e, "Brief has no audio yet"),
        Err(_) => warn!(date, "Brief has no audio yet: out of time"),
    }
    None
}

/// Add audio to recent briefs that lack it, newest first. Returns how many were added.
pub(crate) async fn fill_missing(
    speech: &Speech,
    gcs: &Client,
    bucket: &str,
    manifest: &mut [ManifestEntry],
    today: NaiveDate,
    limit: Duration,
) -> usize {
    let deadline = Instant::now() + limit;
    let oldest = today - chrono::Days::new(FILL_DAYS - 1);
    let mut added = 0;
    for entry in manifest.iter_mut().filter(|entry| {
        entry.audio.is_none()
            && entry.format.as_deref() == Some("insight-brief-v3")
            && NaiveDate::parse_from_str(&entry.date, "%Y-%m-%d")
                .is_ok_and(|date| (oldest..=today).contains(&date))
    }) {
        let made = tokio::time::timeout_at(deadline, async {
            let brief = stored_brief(gcs, bucket, &entry.date).await?;
            publish(speech, gcs, bucket, &entry.date, &brief).await
        });
        match made.await {
            Ok(Ok(audio)) => {
                info!(date = %entry.date, bytes = audio.bytes, "Added missing audio");
                entry.audio = Some(audio);
                added += 1;
            }
            Ok(Err(e)) => warn!(date = %entry.date, error = %e, "Could not add missing audio"),
            Err(_) => {
                info!("Time for missing audio is used up; the next run continues");
                break;
            }
        }
    }
    added
}

async fn stored_brief(gcs: &Client, bucket: &str, date: &str) -> Result<InsightBrief, String> {
    let request = GetObjectRequest {
        bucket: bucket.to_string(),
        object: format!("summaries/v3/{date}.json"),
        ..Default::default()
    };
    let data = gcs
        .download_object(&request, &Range::default())
        .await
        .map_err(|e| format!("could not read brief: {e}"))?;
    serde_json::from_slice(&data).map_err(|e| format!("could not parse brief: {e}"))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use gcloud_storage::client::ClientConfig;
    use serde_json::{json, Value};
    use wiremock::{
        matchers::{bearer_token, body_partial_json, header, method, path, query_param},
        Mock, MockServer, Request, ResponseTemplate,
    };

    #[derive(Debug)]
    struct FixedToken;
    #[async_trait::async_trait]
    impl TokenSource for FixedToken {
        async fn token(&self) -> Result<String, Box<dyn std::error::Error + Send + Sync>> {
            Ok("Bearer test-token".into())
        }
    }

    fn speech(server: &MockServer) -> Speech {
        let gaps = (Duration::from_millis(40), Duration::from_millis(80));
        Speech::new(server.uri(), Arc::new(FixedToken), gaps).unwrap()
    }

    pub(crate) async fn working_speech(server: &MockServer) -> Speech {
        Mock::given(path("/v1/text:synthesize"))
            .respond_with(spoken(&[1]))
            .mount(server)
            .await;
        speech(server)
    }

    pub(crate) async fn refused_speech(server: &MockServer) -> Speech {
        Mock::given(path("/v1/text:synthesize"))
            .respond_with(ResponseTemplate::new(403))
            .mount(server)
            .await;
        speech(server)
    }

    fn storage(server: &MockServer) -> Client {
        let mut config = ClientConfig::default().anonymous();
        config.storage_endpoint = server.uri();
        Client::new(config)
    }

    /// Mono 16-bit WAV with an extra chunk before the samples.
    fn wav(format: u16, channels: u16, samples: &[i16]) -> Vec<u8> {
        let data: Vec<u8> = samples.iter().flat_map(|s| s.to_le_bytes()).collect();
        let mut out = b"RIFF\0\0\0\0WAVEfmt \x10\0\0\0".to_vec();
        out.extend(format.to_le_bytes());
        out.extend(channels.to_le_bytes());
        out.extend(24_000u32.to_le_bytes());
        out.extend((48_000 * u32::from(channels)).to_le_bytes());
        out.extend((2 * channels).to_le_bytes());
        out.extend(16u16.to_le_bytes());
        out.extend(b"LIST\x03\0\0\0abc\0data");
        out.extend((data.len() as u32).to_le_bytes());
        out.extend(data);
        out
    }

    fn spoken(samples: &[i16]) -> ResponseTemplate {
        let audio = BASE64.encode(wav(1, 1, samples));
        ResponseTemplate::new(200).set_body_json(json!({ "audioContent": audio }))
    }

    fn tone(length: usize) -> Vec<i16> {
        (0..length)
            .map(|i| ((i as f64 * 0.11).sin() * 9_000.0) as i16)
            .collect()
    }

    fn brief(deep_dive: &str) -> InsightBrief {
        serde_json::from_value(json!({"key_idea": "Idea.", "deep_dive": deep_dive})).unwrap()
    }

    fn entry(date: &str, format: Option<&str>) -> ManifestEntry {
        serde_json::from_value(json!({"date": date, "title": "T", "summary_snippet": "s",
            "url": format!("https://storage.googleapis.com/bucket/summaries/v3/{date}.json"), "format": format}))
        .unwrap()
    }

    fn stored_object() -> Value {
        json!({"selfLink": "s", "mediaLink": "m", "metageneration": "1", "generation": "1",
            "bucket": "bucket", "name": "stored", "id": "stored", "etag": "e", "storageClass": "STANDARD"})
    }

    /// Accepts audio uploads.
    async fn accept_uploads(server: &MockServer) {
        Mock::given(method("POST"))
            .and(path("/upload/storage/v1/b/bucket/o"))
            .respond_with(ResponseTemplate::new(200).set_body_json(stored_object()))
            .mount(server)
            .await;
    }

    async fn stored_brief(server: &MockServer, date: &str, status: u16) {
        let object = format!("/storage/v1/b/bucket/o/summaries%2Fv3%2F{date}.json");
        Mock::given(method("GET"))
            .and(path(object))
            .respond_with(
                ResponseTemplate::new(status)
                    .set_body_json(json!({"key_idea": date, "deep_dive": "Text."})),
            )
            .mount(server)
            .await;
    }

    async fn requests(server: &MockServer, part: &str) -> Vec<Request> {
        let all = server.received_requests().await.unwrap();
        all.into_iter()
            .filter(|r| r.url.path().contains(part))
            .collect()
    }

    #[tokio::test]
    async fn asks_for_the_current_voice_uncompressed() {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/v1/text:synthesize"))
            .and(bearer_token("test-token"))
            .and(body_partial_json(json!({
                "input": {"text": "Hello."},
                "voice": {"languageCode": "en-US", "name": "en-US-Neural2-J"},
                "audioConfig": {"audioEncoding": "LINEAR16", "speakingRate": 1.2, "pitch": 0.0}
            })))
            .respond_with(spoken(&[1, -2, 3]))
            .expect(1)
            .mount(&server)
            .await;
        let pcm = speech(&server).synthesize("Hello.").await.unwrap();
        assert_eq!((pcm.sample_rate, pcm.samples), (24_000, vec![1, -2, 3]));
    }

    #[tokio::test]
    async fn long_text_is_joined_in_order_and_paced() {
        let server = MockServer::start().await;
        let text = format!(
            "{}\n\n{}",
            "First part. ".repeat(300),
            "Second part. ".repeat(200)
        );
        Mock::given(path("/v1/text:synthesize"))
            .respond_with(|request: &Request| {
                let body: Value = request.body_json().unwrap();
                let text = body["input"]["text"].as_str().unwrap();
                assert!(text.len() <= MAX_REQUEST_BYTES);
                spoken(if text.starts_with("First") {
                    &[1, 1]
                } else {
                    &[2]
                })
            })
            .mount(&server)
            .await;
        let speech = speech(&server);
        let started = std::time::Instant::now();
        let pcm = speech.synthesize(&text).await.unwrap();
        assert_eq!(pcm.samples, [1, 1, 2]);
        assert!(started.elapsed() >= Duration::from_millis(40));
        // The pause also applies between briefs.
        speech.synthesize("Third.").await.unwrap();
        assert!(started.elapsed() >= Duration::from_millis(80));
    }

    #[tokio::test]
    async fn busy_service_is_retried_and_bad_requests_are_not() {
        for (status, calls, works) in [
            (429, 2, true),
            (503, 2, true),
            (400, 1, false),
            (403, 1, false),
        ] {
            let server = MockServer::start().await;
            Mock::given(path("/v1/text:synthesize"))
                .respond_with(ResponseTemplate::new(status).set_body_string("reason"))
                .up_to_n_times(1)
                .mount(&server)
                .await;
            Mock::given(path("/v1/text:synthesize"))
                .respond_with(spoken(&[7]))
                .mount(&server)
                .await;
            let result = speech(&server).synthesize("Hi.").await;
            assert_eq!(result.is_ok(), works, "{status}");
            assert_eq!(
                requests(&server, "synthesize").await.len(),
                calls,
                "{status}"
            );
            if let Err(error) = result {
                assert!(error.contains(&status.to_string()) && error.contains("reason"));
                assert!(!error.contains("test-token"));
            }
        }
    }

    #[tokio::test]
    async fn a_service_that_stays_busy_is_an_error() {
        let server = MockServer::start().await;
        Mock::given(path("/v1/text:synthesize"))
            .respond_with(ResponseTemplate::new(429))
            .expect(3)
            .mount(&server)
            .await;
        assert!(speech(&server).synthesize("Hi.").await.is_err());
    }

    #[test]
    fn only_mono_16_bit_pcm_with_samples_is_accepted() {
        assert_eq!(parse_wav(&wav(1, 1, &[5, 6])).unwrap().samples, [5, 6]);
        for bad in [
            wav(3, 1, &[5]),
            wav(1, 2, &[5, 5]),
            wav(1, 1, &[]),
            wav(1, 1, &[5])[..30].to_vec(),
            b"ID3 not a wav file".to_vec(),
            Vec::new(),
        ] {
            assert!(parse_wav(&bad).is_err());
        }
    }

    #[test]
    fn flac_keeps_every_sample_and_describes_itself() {
        let pcm = Pcm {
            sample_rate: 24_000,
            samples: tone(60_001),
        };
        let (audio, file) = encode("2026-09-01", "bucket", &pcm).unwrap();
        let mut decoded = claxon::FlacReader::new(file.as_slice()).unwrap();
        let info = decoded.streaminfo();
        assert_eq!(
            (info.sample_rate, info.channels, info.bits_per_sample),
            (24_000, 1, 16)
        );
        // Apple's player refuses a file whose block sizes differ here.
        assert_eq!(info.min_block_size, info.max_block_size);
        let samples: Vec<i16> = decoded.samples().map(|s| s.unwrap() as i16).collect();
        assert_eq!(samples, pcm.samples);
        assert!(file.len() < pcm.samples.len() * 2);
        assert!(audio.is_valid_for("2026-09-01", "https://storage.googleapis.com/bucket/"));
        assert_eq!(
            (audio.bytes, audio.duration_seconds),
            (file.len() as u64, 2.5)
        );
        assert_eq!(
            (audio.voice.as_str(), audio.speed),
            ("en-US-Neural2-J", 1.2)
        );
        let louder = Pcm {
            samples: vec![1; 2_400],
            ..pcm
        };
        assert_ne!(
            encode("2026-09-01", "bucket", &louder).unwrap().0.id,
            audio.id
        );
    }

    #[tokio::test]
    async fn published_audio_is_the_uploaded_file() {
        let server = MockServer::start().await;
        Mock::given(path("/v1/text:synthesize"))
            .and(body_partial_json(
                json!({"input": {"text": "Idea.\n\nDeep."}}),
            ))
            .respond_with(spoken(&tone(5_000)))
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/upload/storage/v1/b/bucket/o"))
            .and(query_param("uploadType", "media"))
            .and(header("content-type", "audio/flac"))
            .respond_with(ResponseTemplate::new(200).set_body_json(stored_object()))
            .expect(1)
            .mount(&server)
            .await;
        let audio = publish(
            &speech(&server),
            &storage(&server),
            "bucket",
            "2026-09-01",
            &brief("Deep."),
        )
        .await
        .unwrap();
        let upload = &requests(&server, "/upload/").await[0];
        assert_eq!(upload.body.len() as u64, audio.bytes);
        let name = upload
            .url
            .query_pairs()
            .find(|(k, _)| k == "name")
            .unwrap()
            .1
            .into_owned();
        assert_eq!(
            audio.url,
            format!("https://storage.googleapis.com/bucket/{name}")
        );
    }

    #[tokio::test]
    async fn failed_upload_is_an_error() {
        let server = MockServer::start().await;
        Mock::given(path("/v1/text:synthesize"))
            .respond_with(spoken(&tone(2_400)))
            .mount(&server)
            .await;
        let result = publish(
            &speech(&server),
            &storage(&server),
            "bucket",
            "2026-09-01",
            &brief("d"),
        )
        .await;
        assert!(result.unwrap_err().contains("could not upload"));
    }

    #[tokio::test]
    async fn slow_or_failed_audio_is_left_out() {
        for reply in [
            spoken(&tone(2_400)).set_delay(Duration::from_secs(20)),
            ResponseTemplate::new(403),
        ] {
            let server = MockServer::start().await;
            accept_uploads(&server).await;
            Mock::given(path("/v1/text:synthesize"))
                .respond_with(reply)
                .mount(&server)
                .await;
            let (speech, storage, brief) = (speech(&server), storage(&server), brief("d"));
            let limit = Duration::from_millis(300);
            let started = Instant::now();
            let audio = publish_within(limit, &speech, &storage, "bucket", "2026-09-01", &brief);
            assert!(audio.await.is_none());
            assert!(started.elapsed() < Duration::from_secs(5));
            assert!(requests(&server, "/upload/").await.is_empty());
        }
    }

    #[tokio::test]
    async fn missing_audio_is_filled_newest_first_within_thirty_days() {
        let server = MockServer::start().await;
        Mock::given(path("/v1/text:synthesize"))
            .respond_with(spoken(&tone(2_400)))
            .mount(&server)
            .await;
        accept_uploads(&server).await;
        const V3: Option<&str> = Some("insight-brief-v3");
        for (date, status) in [
            ("2026-10-30", 200),
            ("2026-10-28", 404),
            ("2026-10-01", 200),
            ("2026-09-30", 200),
        ] {
            stored_brief(&server, date, status).await;
        }
        let mut done = entry("2026-10-29", V3);
        let pcm = Pcm {
            sample_rate: 24_000,
            samples: tone(2_400),
        };
        done.audio = Some(encode("2026-10-29", "bucket", &pcm).unwrap().0);
        let kept = done.audio.clone();
        let mut manifest = vec![
            entry("2026-10-30", V3),
            done,
            entry("2026-10-28", V3),
            entry("2026-10-27", None),
            entry("2026-10-01", V3),
            entry("2026-09-30", V3),
        ];
        let today = NaiveDate::from_ymd_opt(2026, 10, 30).unwrap();
        let added = fill_missing(
            &speech(&server),
            &storage(&server),
            "bucket",
            &mut manifest,
            today,
            FILL_LIMIT,
        )
        .await;
        assert_eq!(added, 2);
        let dates: Vec<_> = manifest
            .iter()
            .filter(|e| e.audio.is_some())
            .map(|e| e.date.as_str())
            .collect();
        assert_eq!(dates, ["2026-10-30", "2026-10-29", "2026-10-01"]);
        assert_eq!(manifest[1].audio, kept);
        let texts: Vec<String> = requests(&server, "synthesize")
            .await
            .iter()
            .map(|r| {
                r.body_json::<Value>().unwrap()["input"]["text"]
                    .as_str()
                    .unwrap()[..10]
                    .to_string()
            })
            .collect();
        assert_eq!(texts, ["2026-10-30", "2026-10-01"]);
        for upload in requests(&server, "/upload/").await {
            assert!(upload
                .url
                .query_pairs()
                .any(|(k, v)| k == "name" && v.starts_with("audio/v3/")));
        }
    }

    #[tokio::test]
    async fn filling_stops_at_its_limit_and_keeps_finished_audio() {
        let server = MockServer::start().await;
        Mock::given(path("/v1/text:synthesize"))
            .respond_with(spoken(&tone(2_400)))
            .up_to_n_times(1)
            .mount(&server)
            .await;
        Mock::given(path("/v1/text:synthesize"))
            .respond_with(spoken(&tone(2_400)).set_delay(Duration::from_secs(20)))
            .mount(&server)
            .await;
        accept_uploads(&server).await;
        let mut manifest = Vec::new();
        for date in ["2026-10-30", "2026-10-29", "2026-10-28"] {
            stored_brief(&server, date, 200).await;
            manifest.push(entry(date, Some("insight-brief-v3")));
        }
        let today = NaiveDate::from_ymd_opt(2026, 10, 30).unwrap();
        let limit = Duration::from_millis(1_500);
        let added = fill_missing(
            &speech(&server),
            &storage(&server),
            "bucket",
            &mut manifest,
            today,
            limit,
        )
        .await;
        assert_eq!(added, 1);
        assert!(manifest[0].audio.is_some() && manifest[1].audio.is_none());
        assert_eq!(requests(&server, "synthesize").await.len(), 2);
    }
}
