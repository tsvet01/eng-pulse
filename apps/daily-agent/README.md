# daily-agent

Runs once a day (Cloud Run Job, 06:00 UTC). Loads `config/sources.json`, fetches recent articles, shortlists by headline then picks one by content (Claude), writes the V3 Insight Brief (Claude Opus 5.6, GPT-6.3 Astra as fallback) to `summaries/v3/<date>.json`, scores it with a GPT-6.3 Astra judge (`gpt-6.3-astra`, OpenAI) into `eval-v3/<date>.json`, speaks it into `audio/v3/<date>-<hash>.flac` (Google Text-to-Speech, voice `en-US-Neural2-J`), and appends one entry to `manifest.json`. A speech failure only warns: each run then spends up to 2 minutes adding audio to briefs from the last 30 days that lack it, newest first.

```
cargo run -p se-daily-agent               # real run against GCS_BUCKET
cargo run -p se-daily-agent -- --smoke    # one tiny call per provider and one spoken phrase, no side effects (deploy gate)
cargo run -p se-daily-agent -- --date 2026-09-10   # backfill one day
cargo test -p se-daily-agent
```

| Env | Required | Default |
|---|---|---|
| `ANTHROPIC_API_KEY` | yes | |
| `OPENAI_API_KEY` | yes (judge, fallback writer) | |
| `GEMINI_API_KEY` | no | optional; unused by the daily run, only adds a `gemini` check to `--smoke` |
| `GCS_BUCKET` | no | `tsvet01-agent-brain` |
| `CLAUDE_MODEL`, `OPENAI_MODEL`, `GEMINI_MODEL` | no | see `libs/llm-client` |
| `SHADOW_MODEL` | no | when set, a second brief is generated with that model and judged pairwise against production (`eval-v3` gets `pairwise_winner`). Skipped when it equals the model that wrote the brief. Currently `gpt-6.3-astra` in production (set by CI at deploy) |
| `PULSE_API_URL`, `PIPELINE_SERVICE_TOKEN` | no | when both are set, the day's brief is also posted to `POST /internal/briefs` (dual-write); a failure only warns. `--smoke` then also checks `/healthz` |
| `RUST_LOG` | no | `info` |

Speech has no key: it uses the job's own Google account. The project allows 10 speech requests a minute, so the job sends at most one every 7 seconds.

Limits: articles under 200 chars are skipped, over 50,000 chars are truncated; HTTP timeout 60 s. Prompts live in `src/prompts.rs`; their wording is a tuned production artifact, change it only with an eval note. Deploy happens from CI on merge to `main` (`deploy-agents`), which also runs the smoke gate.
