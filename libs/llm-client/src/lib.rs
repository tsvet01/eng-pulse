use backoff::{future::retry, ExponentialBackoff};
use schemars::JsonSchema;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use std::time::Duration;

mod schema;
pub use schema::strict_schema;
use tracing::{debug, error, info, instrument, warn};
use tracing_subscriber::{fmt, EnvFilter};
use url::Url;

const MAX_RETRY_ELAPSED_SECS: u64 = 120;

/// Default GCS bucket for storing agent data
pub const DEFAULT_BUCKET: &str = "tsvet01-agent-brain";

/// Default Gemini model (available, unused by the pipeline today)
pub const DEFAULT_GEMINI_MODEL: &str = "gemini-4-neon";

/// Default OpenAI model (the judge)
pub const DEFAULT_OPENAI_MODEL: &str = "gpt-6.3-astra";

/// Default Claude model to use
pub const DEFAULT_CLAUDE_MODEL: &str = "claude-opus-5-6";

/// Supported LLM providers
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LlmProvider {
    Gemini,
    OpenAI,
    Claude,
}

impl LlmProvider {
    pub fn as_str(&self) -> &'static str {
        match self {
            LlmProvider::Gemini => "gemini",
            LlmProvider::OpenAI => "openai",
            LlmProvider::Claude => "claude",
        }
    }

    pub fn display_name(&self) -> &'static str {
        match self {
            LlmProvider::Gemini => "Gemini",
            LlmProvider::OpenAI => "OpenAI",
            LlmProvider::Claude => "Claude",
        }
    }

    /// Returns the exact model name/ID used for this provider
    pub fn model_name(&self) -> &'static str {
        match self {
            LlmProvider::Gemini => DEFAULT_GEMINI_MODEL,
            LlmProvider::OpenAI => DEFAULT_OPENAI_MODEL,
            LlmProvider::Claude => DEFAULT_CLAUDE_MODEL,
        }
    }
}

// --- Shared Utilities ---

/// Extract the domain/host from a URL string safely.
/// Returns "unknown" if the URL cannot be parsed.
pub fn extract_domain(url: &str) -> String {
    Url::parse(url)
        .ok()
        .and_then(|u| u.host_str().map(|s| s.to_string()))
        .unwrap_or_else(|| "unknown".to_string())
}

// --- Shared Types ---

/// Type of content source
#[derive(Deserialize, Serialize, Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[serde(rename_all = "lowercase")]
pub enum SourceType {
    Rss,
    Atom,
    #[serde(rename = "hackernews")]
    HackerNews,
}

/// Configuration for a news/article source
#[derive(Deserialize, Serialize, Debug, Clone, PartialEq, Eq, Hash)]
pub struct SourceConfig {
    pub name: String,
    #[serde(rename = "type")]
    pub source_type: SourceType,
    pub url: String,
}

/// Options for LLM calls (system message, model override, etc.)
#[derive(Debug, Clone, Default)]
pub struct LlmOptions {
    /// Temperature (0.0-2.0). Gemini only; Claude and OpenAI never send it.
    pub temperature: Option<f32>,
    /// System message (Claude/OpenAI). Ignored by Gemini.
    pub system: Option<String>,
    /// Per-call model override (beats env var and default).
    pub model: Option<String>,
    /// Per-call output cap. Claude: `max_tokens` (default 4096). OpenAI:
    /// `max_completion_tokens` (omitted when None). Thinking/reasoning tokens
    /// count against it on both, so callers expecting reasoning should raise it.
    pub max_tokens: Option<u32>,
    /// OpenAI `reasoning_effort` (`low|medium|high|xhigh`). Claude is pinned to `high`.
    pub effort: Option<String>,
}

/// A schema-constrained reply: the decoded value and the JSON the model sent.
#[derive(Debug, Clone)]
pub struct Typed<T> {
    pub value: T,
    pub json: String,
}

/// The model answered, but not with a value matching the requested schema.
/// Not retried by `call_llm_typed`; the caller decides whether to re-request.
#[derive(Debug)]
pub struct SchemaMismatch {
    pub detail: String,
    pub body: String,
}

impl std::fmt::Display for SchemaMismatch {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "Reply does not match the requested schema: {}",
            self.detail
        )
    }
}

impl std::error::Error for SchemaMismatch {}

/// True when a `call_llm_typed` error is a schema mismatch rather than a transport failure.
pub fn is_schema_mismatch(err: &(dyn std::error::Error + Send + Sync + 'static)) -> bool {
    err.downcast_ref::<SchemaMismatch>().is_some()
}

/// Schema handed to a provider: derived from `T`, tightened for strict modes.
#[derive(Debug, Clone)]
struct OutputSchema {
    name: String,
    schema: serde_json::Value,
}

fn output_schema_for<T: JsonSchema>() -> OutputSchema {
    let schema = serde_json::to_value(schemars::schema_for!(T)).expect("schema serializes");
    let name: String = schema
        .get("title")
        .and_then(|t| t.as_str())
        .unwrap_or("output")
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-')
        .collect();
    let name = if name.is_empty() {
        "output".to_string()
    } else {
        name
    };
    OutputSchema {
        name,
        schema: strict_schema(schema),
    }
}

/// What a provider returned: free text, or the JSON text of a structured reply.
#[derive(Debug)]
enum Reply {
    Text(String),
    Structured(String),
}

impl Reply {
    fn into_string(self) -> String {
        match self {
            Reply::Text(s) | Reply::Structured(s) => s,
        }
    }
}

/// Model precedence: per-call override > env var > provider default.
fn resolve_model_from(
    options_model: Option<&str>,
    env_model: Option<String>,
    default_model: &str,
) -> String {
    options_model
        .map(str::to_string)
        .or(env_model)
        .unwrap_or_else(|| default_model.to_string())
}

// --- Shared Logging ---

/// Initialize structured logging with JSON format in production (when RUST_LOG is set),
/// or pretty format for local development.
pub fn init_logging() {
    let is_production = std::env::var("RUST_LOG").is_ok();

    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info"));

    if is_production {
        let _ = fmt()
            .with_env_filter(filter)
            .json()
            .with_target(true)
            .with_thread_ids(false)
            .with_file(true)
            .with_line_number(true)
            .try_init();
    } else {
        let _ = fmt().with_env_filter(filter).with_target(false).try_init();
    }
}

// --- Gemini Structs ---
#[derive(Serialize, Deserialize, Debug)]
pub struct GeminiPart {
    pub text: String,
}

#[derive(Serialize, Deserialize, Debug)]
pub struct GeminiContent {
    pub parts: Vec<GeminiPart>,
}

#[derive(Serialize, Debug)]
#[serde(rename_all = "camelCase")]
pub struct GeminiGenerationConfig {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub temperature: Option<f32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub response_mime_type: Option<String>,
}

#[derive(Serialize, Debug)]
#[serde(rename_all = "camelCase")]
pub struct GeminiRequest {
    pub contents: Vec<GeminiContent>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub generation_config: Option<GeminiGenerationConfig>,
}

#[derive(Deserialize, Debug)]
pub struct GeminiCandidate {
    pub content: GeminiContent,
}

#[derive(Deserialize, Debug)]
pub struct GeminiUsageMetadata {
    #[serde(rename = "promptTokenCount", default)]
    pub prompt_token_count: u64,
    #[serde(rename = "candidatesTokenCount", default)]
    pub candidates_token_count: u64,
}

#[derive(Deserialize, Debug)]
pub struct GeminiResponse {
    pub candidates: Option<Vec<GeminiCandidate>>,
    pub error: Option<GeminiError>,
    #[serde(rename = "usageMetadata")]
    pub usage_metadata: Option<GeminiUsageMetadata>,
}

#[derive(Deserialize, Debug)]
pub struct GeminiError {
    pub message: String,
}

/// Call Gemini API with exponential backoff retry for transient failures
pub async fn call_gemini_with_retry(
    client: &reqwest::Client,
    api_key: &str,
    prompt: String,
) -> Result<String, Box<dyn std::error::Error + Send + Sync>> {
    call_llm_with_retry(client, LlmProvider::Gemini, api_key, prompt).await
}

fn is_transient_error(err: &str) -> bool {
    let transient_patterns = [
        "timeout",
        "timed out",
        "connection",
        "rate limit",
        "408", // Request Timeout
        "429", // Too Many Requests
        "500",
        "502",
        "503",
        "504",
        "temporarily",
        "overloaded",
        "no content returned", // 200 with no text block: seen on Opus 5, retry
    ];

    let err_lower = err.to_lowercase();
    // A refusal answers the prompt itself: retrying repeats it (12 of 12 on 2026-11-09).
    !err_lower.contains(REFUSAL_MARKER) && transient_patterns.iter().any(|p| err_lower.contains(p))
}

const REFUSAL_MARKER: &str = "stop_reason=refusal";

/// True when another provider should take the prompt: the model refused, or a
/// transient failure outlasted the retries. Auth and bad-request errors are false.
pub fn can_fall_back(err: &(dyn std::error::Error + Send + Sync + 'static)) -> bool {
    !is_schema_mismatch(err)
        && (err.to_string().contains(REFUSAL_MARKER) || is_transient_boxed(err))
}

/// Decide whether a boxed error is transient (worth retrying).
///
/// reqwest errors are the tricky case: a timeout or connection failure
/// stringifies via `Display` only as "error sending request for url (...)",
/// with no transient keyword — the real cause lives in the source chain. So we
/// (1) check the typed reqwest error directly, and (2) fall back to scanning the
/// full source chain, not just the top-level message.
fn is_transient_boxed(err: &(dyn std::error::Error + Send + Sync + 'static)) -> bool {
    if let Some(re) = err.downcast_ref::<reqwest::Error>() {
        if re.is_timeout() || re.is_connect() {
            return true;
        }
    }

    let mut message = err.to_string();
    let mut source = err.source();
    while let Some(cause) = source {
        message.push_str("; ");
        message.push_str(&cause.to_string());
        source = cause.source();
    }
    is_transient_error(&message)
}

/// Gemini gets JSON mode only; the schema is enforced when the reply is decoded.
async fn call_gemini(
    client: &reqwest::Client,
    api_key: &str,
    text: String,
    options: &LlmOptions,
    schema: Option<&OutputSchema>,
) -> Result<Reply, Box<dyn std::error::Error + Send + Sync>> {
    let model = resolve_model_from(
        options.model.as_deref(),
        std::env::var("GEMINI_MODEL").ok(),
        DEFAULT_GEMINI_MODEL,
    );

    // Allow overriding base URL for testing
    let base_url = std::env::var("GEMINI_BASE_URL")
        .unwrap_or_else(|_| "https://generativelanguage.googleapis.com".to_string());

    let url = format!("{}/v1beta/models/{}:generateContent", base_url, model);

    let generation_config =
        (options.temperature.is_some() || schema.is_some()).then(|| GeminiGenerationConfig {
            temperature: options.temperature,
            response_mime_type: schema.map(|_| "application/json".to_string()),
        });

    let request = GeminiRequest {
        contents: vec![GeminiContent {
            parts: vec![GeminiPart { text }],
        }],
        generation_config,
    };

    debug!("Sending request to Gemini API");

    let res = client
        .post(&url)
        .header("x-goog-api-key", api_key)
        .json(&request)
        .send()
        .await?;

    let status = res.status();
    debug!(status = %status, "Gemini API response received");

    if !status.is_success() {
        let error_body = res.text().await.unwrap_or_default();
        return Err(format!("Gemini API returned {}: {}", status, error_body).into());
    }

    let resp: GeminiResponse = res.json().await?;

    if let Some(error) = resp.error {
        return Err(format!("Gemini API Error: {}", error.message).into());
    }

    if let Some(usage) = &resp.usage_metadata {
        info!(
            provider = "gemini",
            model = %model,
            input_tokens = usage.prompt_token_count,
            output_tokens = usage.candidates_token_count,
            "LLM usage"
        );
    }

    if let Some(candidates) = resp.candidates {
        if let Some(first) = candidates.first() {
            if let Some(part) = first.content.parts.first() {
                return Ok(match schema {
                    Some(_) => Reply::Structured(part.text.clone()),
                    None => Reply::Text(part.text.clone()),
                });
            }
        }
    }

    Err("No content returned from Gemini".into())
}

// --- OpenAI API ---

#[derive(Serialize, Debug)]
struct OpenAIMessage {
    role: String,
    content: String,
}

/// Chat Completions body. `temperature`/`top_p` are never sent: gpt-6.3-astra
/// rejects them; reasoning is steered with `reasoning_effort` instead.
#[derive(Serialize, Debug)]
struct OpenAIRequest {
    model: String,
    messages: Vec<OpenAIMessage>,
    #[serde(skip_serializing_if = "Option::is_none")]
    reasoning_effort: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    max_completion_tokens: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    response_format: Option<serde_json::Value>,
}

#[derive(Deserialize, Debug)]
struct OpenAIChoice {
    message: OpenAIMessageResponse,
}

#[derive(Deserialize, Debug)]
struct OpenAIMessageResponse {
    content: Option<String>,
    refusal: Option<String>,
}

#[derive(Deserialize, Debug)]
struct OpenAIUsage {
    #[serde(default)]
    prompt_tokens: u64,
    #[serde(default)]
    completion_tokens: u64,
}

#[derive(Deserialize, Debug)]
struct OpenAIResponse {
    choices: Option<Vec<OpenAIChoice>>,
    error: Option<OpenAIError>,
    usage: Option<OpenAIUsage>,
}

#[derive(Deserialize, Debug)]
struct OpenAIError {
    message: String,
}

/// Call OpenAI API with exponential backoff retry for transient failures
pub async fn call_openai_with_retry(
    client: &reqwest::Client,
    api_key: &str,
    prompt: String,
) -> Result<String, Box<dyn std::error::Error + Send + Sync>> {
    call_llm_with_retry(client, LlmProvider::OpenAI, api_key, prompt).await
}

/// With a schema, strict Structured Outputs: the reply is JSON matching it.
fn build_openai_request(
    model: String,
    text: String,
    options: &LlmOptions,
    schema: Option<&OutputSchema>,
) -> OpenAIRequest {
    let mut messages = Vec::new();
    if let Some(ref system) = options.system {
        messages.push(OpenAIMessage {
            role: "system".to_string(),
            content: system.clone(),
        });
    }
    messages.push(OpenAIMessage {
        role: "user".to_string(),
        content: text,
    });
    OpenAIRequest {
        model,
        messages,
        reasoning_effort: options.effort.clone(),
        max_completion_tokens: options.max_tokens,
        response_format: schema.map(|s| {
            serde_json::json!({
                "type": "json_schema",
                "json_schema": {"name": s.name, "strict": true, "schema": s.schema}
            })
        }),
    }
}

async fn call_openai(
    client: &reqwest::Client,
    api_key: &str,
    text: String,
    options: &LlmOptions,
    schema: Option<&OutputSchema>,
) -> Result<Reply, Box<dyn std::error::Error + Send + Sync>> {
    let model = resolve_model_from(
        options.model.as_deref(),
        std::env::var("OPENAI_MODEL").ok(),
        DEFAULT_OPENAI_MODEL,
    );

    // Allow overriding base URL for testing
    let base_url = std::env::var("OPENAI_BASE_URL")
        .unwrap_or_else(|_| "https://api.openai.com/v1".to_string());

    let request = build_openai_request(model, text, options, schema);

    debug!("Sending request to OpenAI API");

    let res = client
        .post(format!("{}/chat/completions", base_url))
        .header("Authorization", format!("Bearer {}", api_key))
        .json(&request)
        .send()
        .await?;

    let status = res.status();
    debug!(status = %status, "OpenAI API response received");

    if !status.is_success() {
        let error_body = res.text().await.unwrap_or_default();
        return Err(format!("OpenAI API returned {}: {}", status, error_body).into());
    }

    let resp: OpenAIResponse = res.json().await?;

    if let Some(error) = resp.error {
        return Err(format!("OpenAI API Error: {}", error.message).into());
    }

    if let Some(usage) = &resp.usage {
        info!(
            provider = "openai",
            model = %request.model,
            input_tokens = usage.prompt_tokens,
            output_tokens = usage.completion_tokens,
            "LLM usage"
        );
    }

    if let Some(choices) = resp.choices {
        if let Some(first) = choices.first() {
            if let Some(refusal) = &first.message.refusal {
                return Err(format!("OpenAI refusal: {}", refusal).into());
            }
            if let Some(content) = &first.message.content {
                return Ok(match schema {
                    Some(_) => Reply::Structured(content.clone()),
                    None => Reply::Text(content.clone()),
                });
            }
        }
    }

    Err("No content returned from OpenAI".into())
}

// --- Claude API ---

#[derive(Serialize, Debug)]
struct ClaudeMessage {
    role: String,
    content: String,
}

#[derive(Serialize, Debug)]
struct ClaudeRequest {
    model: String,
    max_tokens: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    system: Option<String>,
    messages: Vec<ClaudeMessage>,
    output_config: serde_json::Value,
}

/// Only text blocks carry `text`; thinking blocks are skipped.
#[derive(Deserialize, Debug)]
struct ClaudeContentBlock {
    text: Option<String>,
}

#[derive(Deserialize, Debug)]
struct ClaudeUsage {
    #[serde(default)]
    input_tokens: u64,
    #[serde(default)]
    output_tokens: u64,
}

#[derive(Deserialize, Debug)]
struct ClaudeResponse {
    content: Option<Vec<ClaudeContentBlock>>,
    error: Option<ClaudeError>,
    usage: Option<ClaudeUsage>,
    stop_reason: Option<String>,
    stop_details: Option<ClaudeStopDetails>,
}

#[derive(Deserialize, Debug)]
struct ClaudeStopDetails {
    category: Option<String>,
}

#[derive(Deserialize, Debug)]
struct ClaudeError {
    message: String,
}

/// Call Claude API with exponential backoff retry for transient failures
pub async fn call_claude_with_retry(
    client: &reqwest::Client,
    api_key: &str,
    prompt: String,
) -> Result<String, Box<dyn std::error::Error + Send + Sync>> {
    call_llm_with_retry(client, LlmProvider::Claude, api_key, prompt).await
}

/// Build a Claude API request body. `temperature` is never sent: Opus 4.7+
/// rejects it with a 400 invalid_request_error. Effort is pinned to `high`
/// (Opus 5.5+ defaults to `medium`). With a schema, the reply is JSON text
/// constrained by `output_config.format`; Opus 5.5+ rejects forced tool use.
fn build_claude_request(
    model: String,
    text: String,
    options: &LlmOptions,
    schema: Option<&OutputSchema>,
) -> ClaudeRequest {
    let mut output_config = serde_json::json!({"effort": "high"});
    if let Some(s) = schema {
        output_config["format"] = serde_json::json!({"type": "json_schema", "schema": s.schema});
    }
    ClaudeRequest {
        model,
        max_tokens: options.max_tokens.unwrap_or(4096),
        system: options.system.clone(),
        messages: vec![ClaudeMessage {
            role: "user".to_string(),
            content: text,
        }],
        output_config,
    }
}

fn first_text_block(content: &[ClaudeContentBlock]) -> Option<&str> {
    content.iter().find_map(|b| b.text.as_deref())
}

/// Says why a reply had no text, so logs and alerts can tell a refusal from an empty answer.
fn claude_no_content_error(resp: &ClaudeResponse) -> String {
    let stop_reason = resp.stop_reason.as_deref().unwrap_or("unknown");
    let category = resp
        .stop_details
        .as_ref()
        .and_then(|d| d.category.as_deref());
    match category {
        Some(category) => format!(
            "No content returned from Claude (stop_reason={stop_reason}, category={category})"
        ),
        None => format!("No content returned from Claude (stop_reason={stop_reason})"),
    }
}

async fn call_claude(
    client: &reqwest::Client,
    api_key: &str,
    text: String,
    options: &LlmOptions,
    schema: Option<&OutputSchema>,
) -> Result<Reply, Box<dyn std::error::Error + Send + Sync>> {
    let model = resolve_model_from(
        options.model.as_deref(),
        std::env::var("CLAUDE_MODEL").ok(),
        DEFAULT_CLAUDE_MODEL,
    );

    // Allow overriding base URL for testing
    let base_url = std::env::var("CLAUDE_BASE_URL")
        .unwrap_or_else(|_| "https://api.anthropic.com/v1".to_string());

    let request = build_claude_request(model, text, options, schema);

    debug!("Sending request to Claude API");

    let res = client
        .post(format!("{}/messages", base_url))
        .header("x-api-key", api_key)
        .header("anthropic-version", "2023-06-01")
        .header("content-type", "application/json")
        .json(&request)
        .send()
        .await?;

    let status = res.status();
    debug!(status = %status, "Claude API response received");

    if !status.is_success() {
        let error_body = res.text().await.unwrap_or_default();
        return Err(format!("Claude API returned {}: {}", status, error_body).into());
    }

    let resp: ClaudeResponse = res.json().await?;

    if let Some(error) = resp.error {
        return Err(format!("Claude API Error: {}", error.message).into());
    }

    if let Some(usage) = &resp.usage {
        info!(
            provider = "claude",
            model = %request.model,
            input_tokens = usage.input_tokens,
            output_tokens = usage.output_tokens,
            "LLM usage"
        );
    }

    // Claude 5.6 stops with `schema_enforcement_failed` when a structured reply
    // could not satisfy the schema; discard it so callers never parse partial output.
    if resp.stop_reason.as_deref() == Some("schema_enforcement_failed") {
        let body = resp
            .content
            .as_deref()
            .and_then(first_text_block)
            .unwrap_or_default()
            .to_string();
        return Err(Box::new(SchemaMismatch {
            detail: "Claude stop_reason=schema_enforcement_failed".to_string(),
            body,
        }));
    }

    // A refusal may carry partial text that does not match the schema.
    let refused = resp.stop_reason.as_deref() == Some("refusal");
    if let Some(text) = resp.content.as_deref().and_then(first_text_block) {
        if !refused {
            return Ok(match schema {
                Some(_) => Reply::Structured(text.to_string()),
                None => Reply::Text(text.to_string()),
            });
        }
    }

    Err(claude_no_content_error(&resp).into())
}

// --- Unified API ---

/// `call_llm` with default options; retries are built into `call_llm` itself.
#[instrument(skip(client, api_key, prompt), fields(provider = %provider.as_str(), prompt_len = prompt.len()))]
pub async fn call_llm_with_retry(
    client: &reqwest::Client,
    provider: LlmProvider,
    api_key: &str,
    prompt: String,
) -> Result<String, Box<dyn std::error::Error + Send + Sync>> {
    call_llm(client, provider, api_key, prompt, &LlmOptions::default()).await
}

/// Call any LLM provider with options. Transient failures (timeouts,
/// connection errors, 408/429/5xx) are retried with exponential backoff for
/// up to MAX_RETRY_ELAPSED_SECS; other errors return immediately.
#[instrument(skip(client, api_key, prompt, options), fields(provider = %provider.as_str(), prompt_len = prompt.len()))]
pub async fn call_llm(
    client: &reqwest::Client,
    provider: LlmProvider,
    api_key: &str,
    prompt: String,
    options: &LlmOptions,
) -> Result<String, Box<dyn std::error::Error + Send + Sync>> {
    call_llm_reply(client, provider, api_key, prompt, options, None)
        .await
        .map(Reply::into_string)
}

/// Call any provider for a reply shaped like `T`, using its structured-output
/// mode (OpenAI strict JSON schema, Claude JSON outputs, Gemini JSON mode).
/// Transport failures retry as in `call_llm`; a reply that does not decode as
/// `T` returns a `SchemaMismatch` so the caller can re-request or give up.
#[instrument(skip(client, api_key, prompt, options), fields(provider = %provider.as_str(), prompt_len = prompt.len()))]
pub async fn call_llm_typed<T: DeserializeOwned + JsonSchema>(
    client: &reqwest::Client,
    provider: LlmProvider,
    api_key: &str,
    prompt: String,
    options: &LlmOptions,
) -> Result<Typed<T>, Box<dyn std::error::Error + Send + Sync>> {
    let schema = output_schema_for::<T>();
    let json = call_llm_reply(client, provider, api_key, prompt, options, Some(&schema))
        .await?
        .into_string();
    match serde_json::from_str::<T>(&json) {
        Ok(value) => Ok(Typed { value, json }),
        Err(e) => {
            warn!(schema = %schema.name, error = %e, body_len = json.len(), "Reply does not match schema");
            Err(Box::new(SchemaMismatch {
                detail: e.to_string(),
                body: json,
            }))
        }
    }
}

async fn call_llm_reply(
    client: &reqwest::Client,
    provider: LlmProvider,
    api_key: &str,
    prompt: String,
    options: &LlmOptions,
    schema: Option<&OutputSchema>,
) -> Result<Reply, Box<dyn std::error::Error + Send + Sync>> {
    let backoff = ExponentialBackoff {
        max_elapsed_time: Some(Duration::from_secs(MAX_RETRY_ELAPSED_SECS)),
        ..Default::default()
    };

    let client = client.clone();
    let api_key = api_key.to_string();
    let provider_name = provider.as_str();
    let options = options.clone();
    let schema = schema.cloned();

    retry(backoff, || {
        let client = client.clone();
        let api_key = api_key.clone();
        let prompt = prompt.clone();
        let options = options.clone();
        let schema = schema.clone();

        async move {
            let schema = schema.as_ref();
            let result = match provider {
                LlmProvider::Gemini => {
                    call_gemini(&client, &api_key, prompt, &options, schema).await
                }
                LlmProvider::OpenAI => {
                    call_openai(&client, &api_key, prompt, &options, schema).await
                }
                LlmProvider::Claude => {
                    call_claude(&client, &api_key, prompt, &options, schema).await
                }
            };
            match result {
                Ok(response) => Ok(response),
                Err(e) => {
                    let err_str = e.to_string();
                    if is_transient_boxed(e.as_ref()) {
                        warn!(error = %err_str, provider = %provider_name, "Transient error, retrying");
                        Err(backoff::Error::transient(e))
                    } else {
                        error!(error = %err_str, provider = %provider_name, "Permanent error, not retrying");
                        Err(backoff::Error::permanent(e))
                    }
                }
            }
        }
    }).await
}

/// Get the API key environment variable name for a provider
pub fn get_api_key_env_var(provider: LlmProvider) -> &'static str {
    match provider {
        LlmProvider::Gemini => "GEMINI_API_KEY",
        LlmProvider::OpenAI => "OPENAI_API_KEY",
        LlmProvider::Claude => "ANTHROPIC_API_KEY",
    }
}

/// Get the model environment variable name for a provider
pub fn get_model_env_var(provider: LlmProvider) -> &'static str {
    match provider {
        LlmProvider::Gemini => "GEMINI_MODEL",
        LlmProvider::OpenAI => "OPENAI_MODEL",
        LlmProvider::Claude => "CLAUDE_MODEL",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_options_model_beats_env_and_default() {
        let resolved = resolve_model_from(
            Some("claude-haiku-4-5"),
            Some("claude-opus-4-8".to_string()),
            DEFAULT_CLAUDE_MODEL,
        );
        assert_eq!(resolved, "claude-haiku-4-5");
    }

    #[test]
    fn test_env_model_beats_default() {
        let resolved = resolve_model_from(None, Some("env-model".to_string()), "default-model");
        assert_eq!(resolved, "env-model");
    }

    #[test]
    fn test_default_model_when_nothing_set() {
        let resolved = resolve_model_from(None, None, DEFAULT_CLAUDE_MODEL);
        assert_eq!(resolved, DEFAULT_CLAUDE_MODEL);
    }

    #[test]
    fn test_claude_response_parses_usage() {
        let json = r#"{"content":[{"type":"text","text":"hi"}],"usage":{"input_tokens":100,"output_tokens":50}}"#;
        let resp: ClaudeResponse = serde_json::from_str(json).unwrap();
        let usage = resp.usage.unwrap();
        assert_eq!(usage.input_tokens, 100);
        assert_eq!(usage.output_tokens, 50);
    }

    #[test]
    fn test_claude_response_without_usage_still_parses() {
        let json = r#"{"content":[{"type":"text","text":"hi"}]}"#;
        let resp: ClaudeResponse = serde_json::from_str(json).unwrap();
        assert!(resp.usage.is_none());
    }

    #[test]
    fn test_openai_response_parses_usage() {
        let json = r#"{"choices":[{"message":{"content":"hi"}}],"usage":{"prompt_tokens":10,"completion_tokens":5}}"#;
        let resp: OpenAIResponse = serde_json::from_str(json).unwrap();
        let usage = resp.usage.unwrap();
        assert_eq!(usage.prompt_tokens, 10);
        assert_eq!(usage.completion_tokens, 5);
    }

    #[test]
    fn test_gemini_response_parses_usage_metadata() {
        let json = r#"{"candidates":[{"content":{"parts":[{"text":"hi"}]}}],"usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":5}}"#;
        let resp: GeminiResponse = serde_json::from_str(json).unwrap();
        let usage = resp.usage_metadata.unwrap();
        assert_eq!(usage.prompt_token_count, 10);
        assert_eq!(usage.candidates_token_count, 5);
    }

    #[test]
    fn test_is_transient_error_timeout() {
        assert!(is_transient_error("Connection timeout occurred"));
        assert!(is_transient_error("Request TIMEOUT"));
    }

    #[test]
    fn test_is_transient_error_rate_limit() {
        assert!(is_transient_error("Rate limit exceeded"));
        assert!(is_transient_error("HTTP 429 Too Many Requests"));
    }

    #[test]
    fn test_is_transient_error_server_errors() {
        assert!(is_transient_error("HTTP 408 Request Timeout"));
        assert!(is_transient_error("HTTP 500 Internal Server Error"));
        assert!(is_transient_error("502 Bad Gateway"));
        assert!(is_transient_error("503 Service Unavailable"));
        assert!(is_transient_error("504 Gateway Timeout"));
    }

    #[test]
    fn test_is_transient_error_connection() {
        assert!(is_transient_error("Connection refused"));
        assert!(is_transient_error("connection reset by peer"));
    }

    #[test]
    fn test_is_transient_error_empty_model_answer() {
        assert!(is_transient_error("No content returned from Claude"));
        assert!(is_transient_error("No content returned from OpenAI"));
    }

    #[test]
    fn test_fallback_is_for_refusals_and_outages_not_config_errors() {
        let boxed = |message: &str| -> Box<dyn std::error::Error + Send + Sync> { message.into() };
        for message in [
            "No content returned from Claude (stop_reason=refusal, category=cyber)",
            "Claude API returned 529 Overloaded: temporarily overloaded",
            "Claude API returned 503 Service Unavailable: ",
        ] {
            assert!(can_fall_back(boxed(message).as_ref()), "{message}");
        }
        // The serde detail can carry digits that look like a status code.
        let mismatch: Box<dyn std::error::Error + Send + Sync> = Box::new(SchemaMismatch {
            detail: "invalid type at line 1 column 500".into(),
            body: String::new(),
        });
        assert!(!can_fall_back(mismatch.as_ref()));
        for message in [
            "Claude API returned 401 Unauthorized: invalid x-api-key",
            "Claude API returned 400 Bad Request: model: unknown",
        ] {
            assert!(!can_fall_back(boxed(message).as_ref()), "{message}");
        }
    }

    #[test]
    fn test_claude_no_content_error_reports_refusal() {
        let resp: ClaudeResponse = serde_json::from_str(
            r#"{"content":[],"stop_reason":"refusal","stop_details":{"type":"refusal","category":"cyber","explanation":"x"},"usage":{"input_tokens":1941,"output_tokens":0}}"#,
        )
        .unwrap();
        let err = claude_no_content_error(&resp);
        assert_eq!(
            err,
            "No content returned from Claude (stop_reason=refusal, category=cyber)"
        );
        assert!(!is_transient_error(&err), "a refusal repeats on retry");
    }

    #[test]
    fn test_claude_no_content_error_without_category() {
        let resp: ClaudeResponse =
            serde_json::from_str(r#"{"content":[],"stop_reason":"end_turn","stop_details":null}"#)
                .unwrap();
        assert_eq!(
            claude_no_content_error(&resp),
            "No content returned from Claude (stop_reason=end_turn)"
        );
    }

    #[test]
    fn test_claude_no_content_error_without_stop_reason() {
        let resp: ClaudeResponse = serde_json::from_str(r#"{"content":[]}"#).unwrap();
        assert_eq!(
            claude_no_content_error(&resp),
            "No content returned from Claude (stop_reason=unknown)"
        );
    }

    #[test]
    fn test_is_transient_error_overloaded() {
        assert!(is_transient_error("Server temporarily overloaded"));
        assert!(is_transient_error("Service is temporarily unavailable"));
    }

    #[test]
    fn test_is_not_transient_error() {
        assert!(!is_transient_error("Invalid API key"));
        assert!(!is_transient_error("Bad request: malformed JSON"));
        assert!(!is_transient_error("HTTP 400 Bad Request"));
        assert!(!is_transient_error("HTTP 401 Unauthorized"));
        assert!(!is_transient_error("HTTP 403 Forbidden"));
        assert!(!is_transient_error("HTTP 404 Not Found"));
    }

    // An error whose own Display omits any transient keyword, but whose cause
    // (in the source chain) is the real signal — mirrors reqwest's shape, where
    // a timeout stringifies only as "error sending request for url (...)".
    #[derive(Debug)]
    struct WrappedRequestError {
        cause: Box<dyn std::error::Error + Send + Sync>,
    }
    impl std::fmt::Display for WrappedRequestError {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            write!(f, "error sending request for url (https://example.com)")
        }
    }
    impl std::error::Error for WrappedRequestError {
        fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
            Some(self.cause.as_ref())
        }
    }

    #[test]
    fn test_transient_detected_via_source_chain() {
        // Regression: a reqwest-shaped timeout error is NOT transient by its
        // top-level message alone (this is the bug that killed the explorer job).
        assert!(!is_transient_error(
            "error sending request for url (https://example.com)"
        ));
        // Walking the source chain must surface the real cause and retry.
        let err: Box<dyn std::error::Error + Send + Sync> = Box::new(WrappedRequestError {
            cause: "operation timed out".into(),
        });
        assert!(is_transient_boxed(err.as_ref()));
    }

    #[tokio::test]
    async fn test_reqwest_connection_error_is_transient() {
        // A real reqwest connection failure (refused on a closed local port) must
        // be classified transient so the retry loop engages.
        let err = reqwest::Client::new()
            .get("http://127.0.0.1:1/")
            .send()
            .await
            .unwrap_err();
        let boxed: Box<dyn std::error::Error + Send + Sync> = Box::new(err);
        assert!(is_transient_boxed(boxed.as_ref()));
    }

    #[test]
    fn test_gemini_request_serialization() {
        let request = GeminiRequest {
            contents: vec![GeminiContent {
                parts: vec![GeminiPart {
                    text: "Hello, Gemini!".to_string(),
                }],
            }],
            generation_config: None,
        };

        let json = serde_json::to_string(&request).unwrap();
        assert!(json.contains("Hello, Gemini!"));
        assert!(json.contains("contents"));
        assert!(json.contains("parts"));
        assert!(json.contains("text"));
    }

    #[test]
    fn test_gemini_response_deserialization_success() {
        let json = r#"{
            "candidates": [{
                "content": {
                    "parts": [{"text": "Hello from Gemini!"}]
                }
            }]
        }"#;

        let response: GeminiResponse = serde_json::from_str(json).unwrap();
        assert!(response.candidates.is_some());
        assert!(response.error.is_none());

        let candidates = response.candidates.unwrap();
        assert_eq!(candidates.len(), 1);
        assert_eq!(candidates[0].content.parts[0].text, "Hello from Gemini!");
    }

    #[test]
    fn test_gemini_response_deserialization_error() {
        let json = r#"{
            "error": {
                "message": "API key invalid"
            }
        }"#;

        let response: GeminiResponse = serde_json::from_str(json).unwrap();
        assert!(response.candidates.is_none());
        assert!(response.error.is_some());
        assert_eq!(response.error.unwrap().message, "API key invalid");
    }

    #[test]
    fn test_gemini_response_deserialization_empty() {
        let json = r#"{}"#;

        let response: GeminiResponse = serde_json::from_str(json).unwrap();
        assert!(response.candidates.is_none());
        assert!(response.error.is_none());
    }

    #[test]
    fn test_extract_domain_valid_url() {
        assert_eq!(extract_domain("https://example.com/path"), "example.com");
        assert_eq!(
            extract_domain("http://blog.example.org/article?id=1"),
            "blog.example.org"
        );
        assert_eq!(
            extract_domain("https://sub.domain.co.uk/"),
            "sub.domain.co.uk"
        );
    }

    #[test]
    fn test_extract_domain_invalid_url() {
        assert_eq!(extract_domain("not a url"), "unknown");
        assert_eq!(extract_domain(""), "unknown");
        assert_eq!(extract_domain("ftp://"), "unknown");
    }

    #[test]
    fn test_source_config_serialization() {
        let source = SourceConfig {
            name: "Test Blog".to_string(),
            source_type: SourceType::Rss,
            url: "https://example.com/feed".to_string(),
        };

        let json = serde_json::to_string(&source).unwrap();
        assert!(json.contains("Test Blog"));
        assert!(json.contains("rss"));
        assert!(json.contains("https://example.com/feed"));
    }

    #[test]
    fn test_source_config_deserialization() {
        let json = r#"{"name": "My Blog", "type": "rss", "url": "https://myblog.com/feed"}"#;
        let source: SourceConfig = serde_json::from_str(json).unwrap();

        assert_eq!(source.name, "My Blog");
        assert_eq!(source.source_type, SourceType::Rss);
        assert_eq!(source.url, "https://myblog.com/feed");
    }

    #[test]
    fn test_source_type_serde_all_variants() {
        for (json_str, expected) in [
            (r#""rss""#, SourceType::Rss),
            (r#""atom""#, SourceType::Atom),
            (r#""hackernews""#, SourceType::HackerNews),
        ] {
            let parsed: SourceType = serde_json::from_str(json_str).unwrap();
            assert_eq!(parsed, expected);
        }
    }

    // --- LlmProvider tests ---

    #[test]
    fn test_llm_provider_as_str() {
        assert_eq!(LlmProvider::Gemini.as_str(), "gemini");
        assert_eq!(LlmProvider::OpenAI.as_str(), "openai");
        assert_eq!(LlmProvider::Claude.as_str(), "claude");
    }

    #[test]
    fn test_llm_provider_display_name() {
        assert_eq!(LlmProvider::Gemini.display_name(), "Gemini");
        assert_eq!(LlmProvider::OpenAI.display_name(), "OpenAI");
        assert_eq!(LlmProvider::Claude.display_name(), "Claude");
    }

    #[test]
    fn test_llm_provider_model_name() {
        assert_eq!(LlmProvider::Gemini.model_name(), DEFAULT_GEMINI_MODEL);
        assert_eq!(LlmProvider::OpenAI.model_name(), DEFAULT_OPENAI_MODEL);
        assert_eq!(LlmProvider::Claude.model_name(), DEFAULT_CLAUDE_MODEL);
    }

    #[test]
    fn test_llm_provider_serde_roundtrip() {
        let provider = LlmProvider::OpenAI;
        let json = serde_json::to_string(&provider).unwrap();
        assert_eq!(json, r#""openai""#);
        let deserialized: LlmProvider = serde_json::from_str(&json).unwrap();
        assert_eq!(deserialized, provider);
    }

    #[test]
    fn test_llm_provider_serde_all_variants() {
        for (json_str, expected) in [
            (r#""gemini""#, LlmProvider::Gemini),
            (r#""openai""#, LlmProvider::OpenAI),
            (r#""claude""#, LlmProvider::Claude),
        ] {
            let parsed: LlmProvider = serde_json::from_str(json_str).unwrap();
            assert_eq!(parsed, expected);
        }
    }

    #[test]
    fn test_get_api_key_env_var() {
        assert_eq!(get_api_key_env_var(LlmProvider::Gemini), "GEMINI_API_KEY");
        assert_eq!(get_api_key_env_var(LlmProvider::OpenAI), "OPENAI_API_KEY");
        assert_eq!(
            get_api_key_env_var(LlmProvider::Claude),
            "ANTHROPIC_API_KEY"
        );
    }

    #[test]
    fn test_get_model_env_var() {
        assert_eq!(get_model_env_var(LlmProvider::Gemini), "GEMINI_MODEL");
        assert_eq!(get_model_env_var(LlmProvider::OpenAI), "OPENAI_MODEL");
        assert_eq!(get_model_env_var(LlmProvider::Claude), "CLAUDE_MODEL");
    }

    // --- OpenAI request/response tests ---

    #[test]
    fn test_openai_request_serialization() {
        let request = build_openai_request(
            "gpt-6.3-astra".to_string(),
            "Hello, OpenAI!".to_string(),
            &LlmOptions::default(),
            None,
        );

        let json: serde_json::Value = serde_json::to_value(&request).unwrap();
        assert_eq!(json["model"], "gpt-6.3-astra");
        assert_eq!(json["messages"][0]["role"], "user");
        assert_eq!(json["messages"][0]["content"], "Hello, OpenAI!");
        // Optional knobs are omitted when unset; temperature is never sent.
        assert!(json.get("reasoning_effort").is_none());
        assert!(json.get("max_completion_tokens").is_none());
        assert!(json.get("temperature").is_none());
        assert!(json.get("max_tokens").is_none());
    }

    #[test]
    fn test_openai_request_with_effort_system_and_cap() {
        let options = LlmOptions {
            temperature: Some(0.3),
            system: Some("Be terse.".to_string()),
            effort: Some("medium".to_string()),
            max_tokens: Some(8000),
            ..Default::default()
        };
        let request = build_openai_request(
            "gpt-6.3-astra".to_string(),
            "Hi".to_string(),
            &options,
            None,
        );

        let json: serde_json::Value = serde_json::to_value(&request).unwrap();
        assert_eq!(json["messages"][0]["role"], "system");
        assert_eq!(json["messages"][0]["content"], "Be terse.");
        assert_eq!(json["messages"][1]["role"], "user");
        assert_eq!(json["reasoning_effort"], "medium");
        assert_eq!(json["max_completion_tokens"], 8000);
        assert!(json.get("temperature").is_none());
        assert!(json.get("max_tokens").is_none());
    }

    #[test]
    fn test_openai_response_deserialization_success() {
        let json = r#"{
            "choices": [{
                "message": {"content": "Hello from OpenAI!"}
            }]
        }"#;

        let response: OpenAIResponse = serde_json::from_str(json).unwrap();
        assert!(response.choices.is_some());
        assert!(response.error.is_none());

        let choices = response.choices.unwrap();
        assert_eq!(choices.len(), 1);
        assert_eq!(
            choices[0].message.content.as_deref(),
            Some("Hello from OpenAI!")
        );
    }

    #[test]
    fn test_openai_response_deserialization_error() {
        let json = r#"{
            "error": {"message": "Invalid API key"}
        }"#;

        let response: OpenAIResponse = serde_json::from_str(json).unwrap();
        assert!(response.choices.is_none());
        assert!(response.error.is_some());
        assert_eq!(response.error.unwrap().message, "Invalid API key");
    }

    // --- Claude request/response tests ---

    #[test]
    fn test_claude_request_serialization() {
        let request = ClaudeRequest {
            model: "claude-opus-4-8".to_string(),
            max_tokens: 4096,
            system: None,
            messages: vec![ClaudeMessage {
                role: "user".to_string(),
                content: "Hello, Claude!".to_string(),
            }],
            output_config: serde_json::json!({"effort": "high"}),
        };

        let json = serde_json::to_string(&request).unwrap();
        assert!(json.contains("claude-opus-4-8"));
        assert!(!json.contains("tool"));
        assert!(json.contains("Hello, Claude!"));
        assert!(json.contains("4096"));
        assert!(json.contains("max_tokens"));
        // system and temperature should be omitted when None
        assert!(!json.contains("system"));
        assert!(!json.contains("temperature"));
    }

    #[test]
    fn test_claude_request_never_sends_temperature() {
        // Regression: Opus 4.7+ rejects `temperature` with a 400. It must never
        // be serialized for Claude even when a caller sets one.
        let options = LlmOptions {
            temperature: Some(0.3),
            ..Default::default()
        };
        let request = build_claude_request(
            "claude-opus-4-8".to_string(),
            "Hi".to_string(),
            &options,
            None,
        );
        let json = serde_json::to_string(&request).unwrap();
        assert!(!json.contains("temperature"), "{json}");
    }

    #[test]
    fn test_claude_request_pins_effort() {
        // `options.effort` is an OpenAI knob; Claude stays at `high` and sees no temperature.
        let options = LlmOptions {
            effort: Some("low".to_string()),
            ..Default::default()
        };
        let request = build_claude_request(
            "claude-opus-4-8".to_string(),
            "Hi".to_string(),
            &options,
            None,
        );
        let json = serde_json::to_string(&request).unwrap();
        assert!(
            json.contains(r#""output_config":{"effort":"high"}"#),
            "{json}"
        );
        assert!(!json.contains("temperature"), "{json}");
    }

    #[test]
    fn test_build_claude_request_honors_max_tokens_override() {
        // Opus 5 adaptive thinking counts against max_tokens, so callers that
        // expect thinking must be able to raise the cap above the 4096 default.
        let options = LlmOptions {
            max_tokens: Some(16000),
            ..Default::default()
        };
        let request = build_claude_request(
            "claude-opus-5-6".to_string(),
            "Hi".to_string(),
            &options,
            None,
        );
        assert_eq!(request.max_tokens, 16000);
    }

    #[test]
    fn test_build_claude_request_default_max_tokens_when_none() {
        let options = LlmOptions::default();
        let request = build_claude_request(
            "claude-opus-4-8".to_string(),
            "Hi".to_string(),
            &options,
            None,
        );
        assert_eq!(request.max_tokens, 4096);
    }

    #[test]
    fn test_claude_response_deserialization_success() {
        let json = r#"{
            "content": [{"text": "Hello from Claude!"}]
        }"#;

        let response: ClaudeResponse = serde_json::from_str(json).unwrap();
        assert!(response.content.is_some());
        assert!(response.error.is_none());

        let content = response.content.unwrap();
        assert_eq!(content.len(), 1);
        assert_eq!(content[0].text.as_deref(), Some("Hello from Claude!"));
    }

    #[test]
    fn test_claude_response_deserialization_error() {
        let json = r#"{
            "error": {"message": "Rate limit exceeded"}
        }"#;

        let response: ClaudeResponse = serde_json::from_str(json).unwrap();
        assert!(response.content.is_none());
        assert!(response.error.is_some());
        assert_eq!(response.error.unwrap().message, "Rate limit exceeded");
    }

    #[test]
    fn test_claude_response_empty_content_block() {
        let json = r#"{
            "content": [{}]
        }"#;

        let response: ClaudeResponse = serde_json::from_str(json).unwrap();
        let content = response.content.unwrap();
        assert_eq!(content[0].text, None);
    }

    #[test]
    fn test_first_text_block_skips_leading_thinking_block() {
        // Opus 5 adaptive thinking: first block can be a thinking block with no text.
        let blocks = vec![
            ClaudeContentBlock { text: None },
            ClaudeContentBlock {
                text: Some("answer".to_string()),
            },
        ];
        assert_eq!(first_text_block(&blocks), Some("answer"));
    }

    #[test]
    fn test_first_text_block_none_when_no_text() {
        let blocks = vec![ClaudeContentBlock { text: None }];
        assert_eq!(first_text_block(&blocks), None);
    }

    // --- Structured output request/response shapes ---

    #[derive(Debug, Deserialize, JsonSchema, PartialEq)]
    struct Pick {
        index: usize,
        reason: Option<String>,
    }

    #[test]
    fn test_output_schema_name_and_strictness() {
        let schema = output_schema_for::<Pick>();
        assert_eq!(schema.name, "Pick");
        assert_eq!(schema.schema["additionalProperties"], false);
        assert_eq!(
            schema.schema["required"],
            serde_json::json!(["index", "reason"])
        );
        assert!(schema.schema.get("$schema").is_none());
        assert!(schema.schema.get("title").is_none());
    }

    #[test]
    fn test_openai_request_with_schema_sets_strict_response_format() {
        let schema = output_schema_for::<Pick>();
        let request = build_openai_request(
            "gpt-6.3-astra".to_string(),
            "Hi".to_string(),
            &LlmOptions::default(),
            Some(&schema),
        );
        let json = serde_json::to_value(&request).unwrap();
        assert_eq!(json["response_format"]["type"], "json_schema");
        assert_eq!(json["response_format"]["json_schema"]["name"], "Pick");
        assert_eq!(json["response_format"]["json_schema"]["strict"], true);
        assert_eq!(
            json["response_format"]["json_schema"]["schema"]["properties"]["index"]["type"],
            "integer"
        );
    }

    #[test]
    fn test_claude_request_with_schema_uses_json_outputs() {
        let schema = output_schema_for::<Pick>();
        let request = build_claude_request(
            "claude-opus-5-6".to_string(),
            "Hi".to_string(),
            &LlmOptions::default(),
            Some(&schema),
        );
        let json = serde_json::to_value(&request).unwrap();
        // Opus 5.5 rejects forced tool_choice with a 400.
        assert!(json.get("tools").is_none() && json.get("tool_choice").is_none());
        assert_eq!(json["output_config"]["effort"], "high");
        assert_eq!(json["output_config"]["format"]["type"], "json_schema");
        assert_eq!(json["output_config"]["format"]["schema"]["type"], "object");
    }

    #[test]
    fn test_claude_refusal_with_partial_text_is_not_a_reply() {
        let resp: ClaudeResponse = serde_json::from_str(
            r#"{"content":[{"type":"text","text":"{\"index\":"}],"stop_reason":"refusal","stop_details":{"category":"cyber"}}"#,
        )
        .unwrap();
        assert!(claude_no_content_error(&resp).contains(REFUSAL_MARKER));
    }

    #[test]
    fn test_openai_response_with_refusal_and_null_content_parses() {
        let resp: OpenAIResponse =
            serde_json::from_str(r#"{"choices":[{"message":{"content":null,"refusal":"No."}}]}"#)
                .unwrap();
        let msg = &resp.choices.unwrap()[0].message;
        assert_eq!(msg.content, None);
        assert_eq!(msg.refusal.as_deref(), Some("No."));
    }

    #[test]
    fn test_schema_mismatch_is_recognised_through_box() {
        let err: Box<dyn std::error::Error + Send + Sync> = Box::new(SchemaMismatch {
            detail: "missing field".into(),
            body: "{}".into(),
        });
        assert!(is_schema_mismatch(err.as_ref()));
        assert!(err.to_string().contains("missing field"));
        let other: Box<dyn std::error::Error + Send + Sync> = "timeout".into();
        assert!(!is_schema_mismatch(other.as_ref()));
    }

    // --- call_llm_typed behaviour (wiremock) ---

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_typed_openai_decodes_strict_reply() {
        use wiremock::matchers::{body_partial_json, method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/chat/completions"))
            .and(body_partial_json(serde_json::json!({
                "response_format": {"type": "json_schema", "json_schema": {"name": "Pick", "strict": true}}
            })))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "choices": [{"message": {"content": "{\"index\":2,\"reason\":\"deep\"}"}}]
            })))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("OPENAI_BASE_URL", server.uri()) };
        let result = call_llm_typed::<Pick>(
            &reqwest::Client::new(),
            LlmProvider::OpenAI,
            "key",
            "hi".to_string(),
            &opts_with_model("gpt-test"),
        )
        .await;
        unsafe { std::env::remove_var("OPENAI_BASE_URL") };

        let typed = result.unwrap();
        assert_eq!(
            typed.value,
            Pick {
                index: 2,
                reason: Some("deep".into())
            }
        );
        assert_eq!(typed.json, "{\"index\":2,\"reason\":\"deep\"}");
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_typed_claude_decodes_tool_input() {
        use wiremock::matchers::{body_partial_json, method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/messages"))
            .and(body_partial_json(
                serde_json::json!({"output_config": {"format": {"type": "json_schema"}}}),
            ))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "content": [{"type": "thinking", "thinking": ""},
                            {"type": "text", "text": "{\"index\": 4, \"reason\": null}"}],
                "stop_reason": "end_turn"
            })))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("CLAUDE_BASE_URL", server.uri()) };
        let result = call_llm_typed::<Pick>(
            &reqwest::Client::new(),
            LlmProvider::Claude,
            "key",
            "hi".to_string(),
            &opts_with_model("claude-test-model"),
        )
        .await;
        unsafe { std::env::remove_var("CLAUDE_BASE_URL") };

        let typed = result.unwrap();
        assert_eq!(
            typed.value,
            Pick {
                index: 4,
                reason: None
            }
        );
        let body: serde_json::Value = serde_json::from_str(&typed.json).unwrap();
        assert_eq!(body["index"], 4);
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_typed_claude_schema_enforcement_failed_is_schema_mismatch() {
        use wiremock::matchers::{method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/messages"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "content": [{"type": "text", "text": "{\"index\": 4, \"reason\": null}"}],
                "stop_reason": "schema_enforcement_failed"
            })))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("CLAUDE_BASE_URL", server.uri()) };
        let result = call_llm_typed::<Pick>(
            &reqwest::Client::new(),
            LlmProvider::Claude,
            "key",
            "hi".to_string(),
            &opts_with_model("claude-opus-5-6"),
        )
        .await;
        unsafe { std::env::remove_var("CLAUDE_BASE_URL") };

        let err = result.unwrap_err();
        assert!(is_schema_mismatch(err.as_ref()), "{err}");
        assert!(
            err.to_string().contains("schema_enforcement_failed"),
            "{err}"
        );
        assert_eq!(server.received_requests().await.unwrap().len(), 1);
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_typed_schema_mismatch_is_not_retried() {
        use wiremock::matchers::{method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/chat/completions"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "choices": [{"message": {"content": "{\"index\":\"two\"}"}}]
            })))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("OPENAI_BASE_URL", server.uri()) };
        let result = call_llm_typed::<Pick>(
            &reqwest::Client::new(),
            LlmProvider::OpenAI,
            "key",
            "hi".to_string(),
            &opts_with_model("gpt-test"),
        )
        .await;
        unsafe { std::env::remove_var("OPENAI_BASE_URL") };

        let err = result.unwrap_err();
        assert!(is_schema_mismatch(err.as_ref()), "{err}");
        assert_eq!(server.received_requests().await.unwrap().len(), 1);
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_typed_openai_refusal_is_permanent() {
        use wiremock::matchers::{method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/chat/completions"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "choices": [{"message": {"content": null, "refusal": "Not this."}}]
            })))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("OPENAI_BASE_URL", server.uri()) };
        let result = call_llm_typed::<Pick>(
            &reqwest::Client::new(),
            LlmProvider::OpenAI,
            "key",
            "hi".to_string(),
            &opts_with_model("gpt-test"),
        )
        .await;
        unsafe { std::env::remove_var("OPENAI_BASE_URL") };

        let err = result.unwrap_err();
        assert!(!is_schema_mismatch(err.as_ref()));
        assert!(err.to_string().contains("refusal"), "{err}");
        assert_eq!(server.received_requests().await.unwrap().len(), 1);
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_typed_gemini_requests_json_mode() {
        use wiremock::matchers::method;
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "candidates": [{"content": {"parts": [{"text": "{\"index\":1,\"reason\":null}"}]}}]
            })))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("GEMINI_BASE_URL", server.uri()) };
        let result = call_llm_typed::<Pick>(
            &reqwest::Client::new(),
            LlmProvider::Gemini,
            "key",
            "hi".to_string(),
            &opts_with_model("gemini-test-model"),
        )
        .await;
        unsafe { std::env::remove_var("GEMINI_BASE_URL") };

        assert_eq!(result.unwrap().value.index, 1);
        let requests = server.received_requests().await.unwrap();
        let body: serde_json::Value = serde_json::from_slice(&requests[0].body).unwrap();
        assert_eq!(
            body["generationConfig"]["responseMimeType"],
            "application/json"
        );
        assert!(body["generationConfig"].get("temperature").is_none());
    }

    // --- call_llm retry behaviour (wiremock) ---
    //
    // #[serial] because CLAUDE_BASE_URL / OPENAI_BASE_URL / GEMINI_BASE_URL are
    // process-global.

    fn claude_ok_body() -> serde_json::Value {
        serde_json::json!({"content": [{"type": "text", "text": "OK"}]})
    }

    fn opts_with_model(model: &str) -> LlmOptions {
        LlmOptions {
            model: Some(model.to_string()),
            max_tokens: Some(64),
            ..Default::default()
        }
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_retries_transient_503_then_succeeds() {
        use wiremock::matchers::{body_partial_json, method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        // First attempt: 503. The mock expires after one match so the retry
        // falls through to the success mock below.
        Mock::given(method("POST"))
            .and(path("/messages"))
            .respond_with(ResponseTemplate::new(503).set_body_string("overloaded"))
            .up_to_n_times(1)
            .with_priority(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/messages"))
            .and(body_partial_json(
                serde_json::json!({"model": "claude-test-model"}),
            ))
            .respond_with(ResponseTemplate::new(200).set_body_json(claude_ok_body()))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("CLAUDE_BASE_URL", server.uri()) };
        let result = call_llm(
            &reqwest::Client::new(),
            LlmProvider::Claude,
            "key",
            "hi".to_string(),
            &opts_with_model("claude-test-model"),
        )
        .await;
        unsafe { std::env::remove_var("CLAUDE_BASE_URL") };

        assert_eq!(result.unwrap(), "OK");
        assert_eq!(server.received_requests().await.unwrap().len(), 2);
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_gives_up_on_400() {
        use wiremock::matchers::{method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/messages"))
            .respond_with(ResponseTemplate::new(400).set_body_string("bad request"))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("CLAUDE_BASE_URL", server.uri()) };
        let result = call_llm(
            &reqwest::Client::new(),
            LlmProvider::Claude,
            "key",
            "hi".to_string(),
            &opts_with_model("claude-test-model"),
        )
        .await;
        unsafe { std::env::remove_var("CLAUDE_BASE_URL") };

        let err = result.unwrap_err().to_string();
        assert!(err.contains("400"), "{err}");
        assert_eq!(server.received_requests().await.unwrap().len(), 1);
    }

    fn openai_ok_body() -> serde_json::Value {
        serde_json::json!({
            "choices": [{"message": {"role": "assistant", "content": "OK"}}],
            "usage": {"prompt_tokens": 7, "completion_tokens": 1}
        })
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_openai_sends_reasoning_shape_and_parses_content() {
        use wiremock::matchers::{header, method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/chat/completions"))
            .and(header("Authorization", "Bearer key"))
            .respond_with(ResponseTemplate::new(200).set_body_json(openai_ok_body()))
            .expect(1)
            .mount(&server)
            .await;

        let options = LlmOptions {
            model: Some("gpt-test-model".to_string()),
            effort: Some("medium".to_string()),
            max_tokens: Some(8000),
            ..Default::default()
        };
        unsafe { std::env::set_var("OPENAI_BASE_URL", server.uri()) };
        let result = call_llm(
            &reqwest::Client::new(),
            LlmProvider::OpenAI,
            "key",
            "hi".to_string(),
            &options,
        )
        .await;
        unsafe { std::env::remove_var("OPENAI_BASE_URL") };

        assert_eq!(result.unwrap(), "OK");
        let requests = server.received_requests().await.unwrap();
        let body: serde_json::Value = serde_json::from_slice(&requests[0].body).unwrap();
        assert_eq!(body["model"], "gpt-test-model");
        assert_eq!(body["reasoning_effort"], "medium");
        assert_eq!(body["max_completion_tokens"], 8000);
        assert_eq!(body["messages"][0]["content"], "hi");
        assert!(body.get("temperature").is_none(), "{body}");
        assert!(body.get("top_p").is_none(), "{body}");
        assert!(body.get("max_tokens").is_none(), "{body}");
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_openai_retries_transient_503_then_succeeds() {
        use wiremock::matchers::{method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/chat/completions"))
            .respond_with(ResponseTemplate::new(503).set_body_string("overloaded"))
            .up_to_n_times(1)
            .with_priority(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .and(path("/chat/completions"))
            .respond_with(ResponseTemplate::new(200).set_body_json(openai_ok_body()))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("OPENAI_BASE_URL", server.uri()) };
        let result = call_llm(
            &reqwest::Client::new(),
            LlmProvider::OpenAI,
            "key",
            "hi".to_string(),
            &opts_with_model("gpt-test-model"),
        )
        .await;
        unsafe { std::env::remove_var("OPENAI_BASE_URL") };

        assert_eq!(result.unwrap(), "OK");
        assert_eq!(server.received_requests().await.unwrap().len(), 2);
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_openai_gives_up_on_400() {
        use wiremock::matchers::{method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/chat/completions"))
            .respond_with(ResponseTemplate::new(400).set_body_json(serde_json::json!({
                "error": {"message": "Unsupported parameter: 'temperature'"}
            })))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("OPENAI_BASE_URL", server.uri()) };
        let result = call_llm(
            &reqwest::Client::new(),
            LlmProvider::OpenAI,
            "key",
            "hi".to_string(),
            &opts_with_model("gpt-test-model"),
        )
        .await;
        unsafe { std::env::remove_var("OPENAI_BASE_URL") };

        let err = result.unwrap_err().to_string();
        assert!(err.contains("400"), "{err}");
        assert_eq!(server.received_requests().await.unwrap().len(), 1);
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_gemini_sends_temperature_and_parses_candidate() {
        use wiremock::matchers::{header, method, path};
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/v1beta/models/gemini-test-model:generateContent"))
            .and(header("x-goog-api-key", "key"))
            .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
                "candidates": [{"content": {"parts": [{"text": "OK"}]}}],
                "usageMetadata": {"promptTokenCount": 7, "candidatesTokenCount": 1}
            })))
            .expect(1)
            .mount(&server)
            .await;

        let options = LlmOptions {
            model: Some("gemini-test-model".to_string()),
            temperature: Some(0.3),
            ..Default::default()
        };
        unsafe { std::env::set_var("GEMINI_BASE_URL", server.uri()) };
        let result = call_llm(
            &reqwest::Client::new(),
            LlmProvider::Gemini,
            "key",
            "hi".to_string(),
            &options,
        )
        .await;
        unsafe { std::env::remove_var("GEMINI_BASE_URL") };

        assert_eq!(result.unwrap(), "OK");
        let requests = server.received_requests().await.unwrap();
        let body: serde_json::Value = serde_json::from_slice(&requests[0].body).unwrap();
        assert_eq!(body["contents"][0]["parts"][0]["text"], "hi");
        assert_eq!(body["generationConfig"]["temperature"], 0.3);
    }

    #[tokio::test]
    #[serial_test::serial]
    async fn test_call_llm_gemini_gives_up_on_400() {
        use wiremock::matchers::method;
        use wiremock::{Mock, MockServer, ResponseTemplate};

        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .respond_with(ResponseTemplate::new(400).set_body_string("bad request"))
            .expect(1)
            .mount(&server)
            .await;

        unsafe { std::env::set_var("GEMINI_BASE_URL", server.uri()) };
        let result = call_llm(
            &reqwest::Client::new(),
            LlmProvider::Gemini,
            "key",
            "hi".to_string(),
            &opts_with_model("gemini-test-model"),
        )
        .await;
        unsafe { std::env::remove_var("GEMINI_BASE_URL") };

        let err = result.unwrap_err().to_string();
        assert!(err.contains("400"), "{err}");
        assert_eq!(server.received_requests().await.unwrap().len(), 1);
    }
}
