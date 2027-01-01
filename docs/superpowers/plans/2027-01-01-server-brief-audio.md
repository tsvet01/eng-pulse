# Server-Side Brief Audio Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The daily job makes one audio file per brief, every reader plays it, and the app holds no Google key.

**Architecture:** `pulse-core` owns the audio type and the speech text rules. `daily-agent` synthesizes, encodes and uploads, then records the file in the manifest. `pulse-api` copies that record into a `briefs.audio` column and serves it in the brief list. The app downloads and checks the file, and speaks on the phone if anything fails.

**Tech Stack:** Rust, Google `text:synthesize`, `flacenc` 0.5.1, sqlx and Postgres 18, Swift 5.9, AVFoundation, XCTest.

**Spec:** [2026-12-29-server-brief-audio-design.md](../specs/2026-12-29-server-brief-audio-design.md)

## Global Constraints

- Voice `en-US-Neural2-J`, speed 1.2, pitch 0, `LINEAR16` in, FLAC out. Never re-encode to a lossy format.
- Text over 4,500 bytes is split at paragraph or sentence ends, unaltered.
- At most one synthesis request every 7 seconds: the project limit is 10 a minute, shared with older app builds.
- Audio limits: 60 s for today's brief, 120 s for filling in older ones. Audio never fails the run.
- `audio` stays out of `payload`, and out of the history parity check.
- The app accepts only `https://storage.googleapis.com/tsvet01-agent-brain/audio/v3/{id}.flac`.
- On-device speech after 8 s without data or 20 s in total. If the phone's audio output is unavailable, the current error stays.
- Never call `TTSService.stop()` from a Combine observer.
- Comments short. No secrets in git. Agents do not deploy or merge. Auto-fix on, auto-merge off.

## Review Focus

- A brief is regenerated the same day without audio: the old audio must not play over the new text (Task 2).
- A login page or proxy answers the download with HTTP 200: the reader hears the on-device voice, and the page is not cached (Task 5).
- The reader switches briefs during a download: the first brief must not start speaking (Task 6).
- The audio record in a list is malformed: the brief list still loads (Task 5).
- A paragraph longer than the limit, or a multi-byte character at the cut: no crash and no lost words (Task 1).

## Pull requests

| PR | Tasks | Base |
|---|---|---|
| A. Contract and API | 1, 2 | `main` |
| B. Daily job | 3, 4 | A |
| C. App: playback and key removal | 5, 6, 7 | A (it reads A's fixtures) |
| D. Privacy policy | 8 | `main`; merge last |

The app work is one PR because Anton prefers one PR for everything on the phone.

---

### Task 1: Audio type, speech text and fixtures

**Files:** Create `libs/pulse-core/src/speech.rs`. Modify `libs/pulse-core/src/lib.rs`, `libs/pulse-core/Cargo.toml` (`regex = "1"`), `docs/contracts/README.md`. Generated: `docs/contracts/brief.json`, `docs/contracts/speech_text.json`.

**Interfaces (produces):**
- `pub struct BriefAudio { id: String, url: String, sha256: String, bytes: u64, duration_seconds: f64, voice: String, speed: f64 }`
- `impl BriefAudio { pub fn is_valid_for(&self, date: &str, bucket_root: &str) -> bool }`: `id` is `{date}-` plus 16 lowercase hex characters, `url` is `{bucket_root}audio/v3/{id}.flac`, `sha256` is 64 lowercase hex characters, `bytes` is 1 to 20 MiB, duration and speed are finite and above 0.
- `Brief.audio: Option<BriefAudio>`, omitted when `None`.
- `speech::speech_text(&InsightBrief) -> String`, `speech::split_speech(&str, usize) -> Vec<&str>`

- [ ] Tests first: `audio_is_valid_only_for_its_brief_and_bucket` (each field broken in turn), `brief_without_audio_omits_the_field`, `speech_text_matches_the_app_rules`, `split_keeps_every_word_and_ip_address` (`192.0.2.10` survives, joined words equal the input), `split_prefers_paragraph_then_sentence_then_space`, `split_handles_long_words_and_multibyte_text`. Run `cargo test -p pulse-core`; they fail to compile.
- [ ] Implement. The rules are `TextCleaner.cleaningRules` in the same order, applied to key idea, why it matters, what to change (when not empty) and deep dive, joined by blank lines.
- [ ] Add a `speech_text` fixture: a list of `{payload, text}` covering code blocks, headings, emphasis, links, images, lists, quotes, HTML, an IP address and a missing `what_to_change`. Add `audio` to the `brief` fixture.
- [ ] `cargo test -p pulse-core` passes. `cargo run -p pulse-core --bin fixtures` changes only the two files above. Commit.

### Task 2: API storage, list and history import

**Files:** Create `apps/pulse-api/migrations/0010_brief_audio.sql` (`ALTER TABLE briefs ADD COLUMN audio jsonb;`). Modify `src/db/briefs.rs`, `src/routes/{briefs,internal}.rs`, `src/history.rs`. Test `tests/{briefs,internal,history,feedback}.rs`.

**Interfaces:** consumes `BriefAudio`. Produces `BriefSummary.audio` in `GET /v1/feeds/{id}/briefs` and `Brief.audio` in `GET /v1/briefs/{slug}/{date}`, both omitted when absent, and `ImportReport.audio_updated: usize`.

- [ ] Tests first:
  - `audio_is_stored_listed_and_kept_on_replay`: post with audio, post the same brief without it, the list still has it.
  - `changed_brief_without_audio_clears_the_old_audio`
  - `invalid_audio_is_dropped_but_the_brief_is_stored`
  - `late_audio_keeps_feedback_identity_and_sends_nothing`: import, vote, import again with audio; the same `brief_id`, one publication, no new outbox row, and the vote is still readable and writable.
  - `import_without_audio_keeps_stored_audio`
- [ ] Ingest: `audio = coalesce(excluded.audio, case when briefs.payload = excluded.payload then briefs.audio end)`.
- [ ] History: copy the entry's audio after the parity check with `update … where audio is distinct from`. A missing or invalid record is skipped.
- [ ] `cargo test -p pulse-api` passes against Postgres 18. Run `./scripts/validate.sh --quick`. Commit, push, open PR A.

### Task 3: Synthesis and FLAC

**Files:** Create `apps/daily-agent/src/audio.rs`. Modify `apps/daily-agent/Cargo.toml` (`flacenc` without default features, `sha2`, `base64`, `token-source`).

**Interfaces (produces):**
- `Speech::connect() -> Result<Speech, AudioError>` using the job's own account, scope `cloud-platform`
- `Speech::synthesize(&self, text: &str) -> Result<Pcm, AudioError>`; `Pcm { sample_rate: u32, samples: Vec<i16> }`
- `encode(date: &str, bucket: &str, pcm: &Pcm) -> Result<(BriefAudio, Vec<u8>), AudioError>`

The file name uses a hash of the FLAC bytes, so a stored file never changes under its URL.

- [ ] Tests first, with `wiremock` and paused time: request body and bearer token; two-part text joined in order; 7 s between requests; 429 and 503 retried, 400 not; WAV with an extra chunk before `data`; non-PCM and truncated WAV rejected; FLAC decodes to the same samples (`flacenc` `decode` feature as a dev-dependency).
- [ ] Implement. `cargo test -p se-daily-agent audio` passes. Commit.

### Task 4: Pipeline, repair and smoke check

**Files:** Modify `apps/daily-agent/src/{main,manifest,api_client,audio}.rs`, `apps/daily-agent/README.md`.

**Interfaces:** `ManifestEntry.audio: Option<BriefAudio>`; `brief_for_api(.., audio: Option<BriefAudio>)`; `audio::publish(&Speech, &Client, bucket, date, &InsightBrief) -> Result<BriefAudio, AudioError>`; `audio::fill_missing(&Speech, &Client, bucket, &mut [ManifestEntry], today: NaiveDate) -> usize`.

- [ ] Tests first, with a mock storage server: a manifest keeps `audio` through a round trip; `fill_missing` takes newest first, skips V1 entries, entries with audio and dates over 30 days old, continues after one failure, keeps finished work when time runs out, and never uploads to `summaries/`.
- [ ] Publish today's audio after the brief upload and scoring, before the API post (60 s). Save the manifest. Then fill in older audio (120 s) and save the manifest again only if something was added.
- [ ] `--smoke` synthesizes one short phrase and reports a failure like the other checks.
- [ ] `./scripts/validate.sh --quick` passes. Commit, push, open PR B.

### Task 5: App model, download and cache

**Files:** Create `EngPulse/Pilot/BriefAudio.swift`, `EngPulse/Services/BriefAudioLoader.swift`, `EngPulseTests/BriefAudioLoaderTests.swift`, `PilotTests/BriefAudioTests.swift`. Modify `Models/Summary.swift`, `Pilot/PilotFeedReader.swift`, `EngPulseApp.swift` (`pilotSummary`), `Services/CacheService.swift`, `EngPulseTests/{AudioCacheTests,SpeechTextBuilderTests}.swift`, `project.pbxproj`. All under `apps/mobile-swift`.

**Interfaces (produces):** `struct BriefAudio: Codable, Hashable, Sendable` with `var isTrusted: Bool`; `Summary.audio`, `PilotBriefSummary.audio`; `CacheService.audioURL(for: BriefAudio) -> URL?`, `saveAudio(_: Data, for: BriefAudio) throws -> URL`, `removeAudio(for: BriefAudio)`; `BriefAudioLoader(session:).data(for: BriefAudio) async throws -> Data`.

- [ ] Tests first: the contract fixture decodes; a malformed record gives `nil` and the list still loads; other hosts, `http`, queries and path tricks are not trusted; wrong size, wrong hash and HTTP errors throw and cache nothing; the cache keeps the 20 newest files and removes audio left by older builds; Swift speech text equals `docs/contracts/speech_text.json`.
- [ ] Implement with an ephemeral `URLSession` and an 8 s request timeout. Commit.

### Task 6: Playback, fallback and rate

**Files:** Modify `Services/{TTSService,AudioPlayerService,LocalTTSService,NowPlayingService}.swift`, `Views/{ListenButton,TTSPlayerBarView,SettingsView}.swift`, `EngPulseTests/{TTSRecoveryTests,AudioPlayerRecoveryTests}.swift`.

**Interfaces:** `TTSService(cacheService:audioLoader:audioPlayer:localTTS:startupTimeout:audioTimeout:)`; `startSpeaking(_:audio:articleUrl:articleTitle:)`; `@Published private(set) var isUsingOnDeviceVoice`; `static func playbackRate(setting: Double, audioSpeed: Double) -> Double` = `(0.75 + (setting - 0.25) * 1.5) / audioSpeed`; `AudioPlayerService.play(from:rate:)`.

- [ ] Tests first, one for each fallback in the design (no audio, offline, HTTP error, bad file, 20 s limit), plus: cached replay makes no request; a playlist continues on the on-device voice; an unavailable output still shows the error; switching or stopping during a download starts nothing; retry after on-device speech tries the file again; rate 0.55 gives exactly 1.0, 0.25 gives 0.625 and 0.75 gives 1.25.
- [ ] Implement. Each player's events count only while it is the active one. "On-device voice" takes the place of the time labels, in the same small style.
- [ ] Remove the pitch slider. Commit.

### Task 7: Remove the key

**Files:** Delete `Services/CloudTTSService.swift`, `Models/TTSConfiguration.swift`. Modify `Info.plist`, `Info.plist.template`, `Secrets.xcconfig.example`, `project.pbxproj`, `.github/workflows/testflight.yml`, `scripts/prepare_testflight.py`, `scripts/tests/test_prepare_testflight.py`, `docs/testflight.md`.

- [ ] Test first: `test_app_and_release_files_hold_no_speech_key` scans tracked files under `apps/mobile-swift`, `.github/workflows` and `scripts` for the key names and Google's synthesis host. It fails today.
- [ ] Remove every use. `python3 -m unittest discover -s scripts/tests`, `swift test` and the full app tests pass. Play one brief in the simulator with a test file, and one without. Commit, push, open PR C.

### Task 8: Privacy policy

**Files:** Modify `infra/hetzner/files/Caddyfile`, and its test if one checks the text.

- [ ] Replace the Text-to-Speech item with: "**Google Cloud** also stores brief audio. When you play a brief, your phone downloads the file from Google, without your account details. Google may process this outside Europe." Set "Last updated" to the merge date. Open PR D as a draft that says: merge only after older TestFlight builds are expired.

## After merging

1. PR A, then PR B. The deploy's smoke check proves the job may use Text-to-Speech.
2. The next 06:00 UTC run adds today's audio and about 15 older ones; the rest follow the next night. Check the manifest and the API list.
3. Anton compares the new audio with today's voice, then PR C merges and a TestFlight build goes out.
4. Anton expires older builds, merges PR D, deletes the GitHub secret and revokes the key.
