# Server-Side Brief Audio: Design

**Status:** Approved by Anton, 2027-01-01. Plan: [2027-01-01-server-brief-audio.md](../plans/2027-01-01-server-brief-audio.md)
**Outcome:** The daily job makes one audio file per brief. Every reader plays that file. The app holds no Google key.

## Today

- The app builds the speech text, calls Google Text-to-Speech with its own key, and caches the result on the phone.
- The voice is `en-US-Neural2-J` for everyone. Settings has no voice picker.
- The last 60 briefs average 2,790 spoken characters. 59 of them fit in one request and play as 32 kbps MP3.
- Longer briefs are split at every `.`, `?` and `!`, so `192.0.2.10` is read as `192. 0. 2. 10`.
- On-device speech runs only when no key is configured. If Google fails, the reader gets an error.

## Approaches

| | Where | For | Against |
|---|---|---|---|
| **A (recommended)** | GCP daily job | Uses the job's own service account, so there is no key to store. Audio exists before the API announces the brief. | Changes the pipeline and adds a few seconds to the run. |
| B | `pulse-api` on Hetzner | Pipeline stays as is. | Needs a Google credential on the server, plus a job queue, retries and file storage there. |
| C | `pulse-api` as a live proxy for the app | Smallest app change. | First listener waits. Still needs the credential on the server, and per-user limits. |

Google's long-audio API is not an option: it shuts down on 2027-01-28.

## Design

### Synthesis (daily-agent)

1. After the brief is uploaded and before it is posted to the API, build the speech text with the same rules as the app: key idea, why it matters, what to change, deep dive, markdown removed.
2. Call `text:synthesize` with the current voice, pitch 0 and speed 1.2, which is what the app's default setting sends today. Request uncompressed audio.
3. Split text over 4,500 bytes at paragraph or sentence ends, without altering it. This fixes the `192. 0. 2. 10` problem.
4. Store as FLAC (lossless) using `flacenc`, a pure-Rust, Apache-2.0 crate. Estimated size is 4 MB per brief, against about 0.6 MB for today's MP3.
5. Give up after 60 seconds. An audio failure logs a warning and never blocks the brief.
6. After the manifest is saved, fill in audio for any of the last 30 days that lack it, within a 2-minute limit. This backfills history over the first two nights and repairs failed ones: the project allows 10 requests a minute, so the job sends one every 7 seconds. It never rewrites a brief.

`--smoke` also makes one short synthesis call, so a missing permission fails the deploy check.

### Storage and access

- File: `audio/v3/{date}-{hash}.flac` in `tsvet01-agent-brain`. The hash is of the file itself, so a URL never changes content and a phone never gets a file that fails its check. The email notifier ignores this folder.
- The brief text is already public in this bucket, and the bucket can be listed. The audio would be equally public.
- The manifest entry and the API's brief list gain an optional `audio` object: `id`, `url`, `sha256`, `bytes`, `duration_seconds`, `voice`, `speed`.
- The API stores it in a new nullable `briefs.audio` column. It must stay out of `payload`: changing the payload creates a new brief version, which breaks feedback on that brief.
- Reconciliation copies `audio` from the manifest, including for dates already imported.
- The app reads `audio` from the list because it refreshes the list and caches brief text permanently.

### App

- **Play order:** cached file, then download, then on-device speech. The app accepts only HTTPS URLs in our bucket and checks size and `sha256` before caching.
- **Fallback:** no `audio`, offline, HTTP error, bad file, no data for 8 seconds, or not ready after 20 seconds. The player shows "On-device voice". A playlist continues instead of stopping. If the phone's audio output itself is unavailable, the current error stays.
- **Offline:** Settings → Offline audio (Off, 7 or 30 briefs; 7 by default, since 2 January 2027). The number is both what is downloaded and what is kept: the newest briefs first, then the files saved last. Downloads run on Wi-Fi while the app is open. Off keeps the last 20 played files and downloads nothing ahead. Offline, nothing is removed. Not chosen: a limit in MB, separate numbers to download and keep, a Wi-Fi switch.
- **Speech Rate:** kept and applied at playback, without changing pitch. The default plays the file untouched. The slider's range maps to 0.63x–1.25x of the file.
- **Voice Pitch:** slider removed. Shifting pitch on the phone would mean replacing the player that the playback-recovery work hardened, and would sound worse than the original voice.

### Older builds

They ignore the new field and keep using their key until it is revoked. After that they show an error and do not fall back, so revoke only once testers have moved to the new build.

## Cost

| | Per day | Per month | Free allowance |
|---|---|---|---|
| Synthesis, Neural2 at $16 per 1M characters | $0.045 | $1.34 | 1M characters; we use about 84,000 |
| Downloads, 20 readers | 80 MB | 2.4 GB | 100 GB |
| Storage | 4 MB | grows 1.5 GB a year | 5 GB |

Expected bill: **$0**, provided these allowances are not used up elsewhere on the billing account. The planned pool of 20 articles a day would cost about $11 a month for synthesis, which needs separate approval. Five a day stays free.

## Delivery

1. **Contract and API:** `audio` type, fixtures, migration, ingest, list, reconciliation. Tests cover replay, a changed brief, late audio and unchanged feedback identity.
2. **Daily job:** speech text, synthesis, FLAC, upload, repair, smoke check. The Rust and Swift text builders share test fixtures.
3. **App:** one PR for playback and key removal. Download, cache, fallback, rate, pitch slider removal. Tests cover each fallback case, offline replay and the playlist. Removes the key from `CloudTTSService`, `Info.plist`, `Secrets.xcconfig.example`, the TestFlight workflow and script, and `docs/testflight.md`. A test fails if the key name returns.
4. **Privacy policy** (added by PR 257, in `infra/hetzner/files/Caddyfile`): replace the sentence saying the phone sends the brief's text to Google, and update the "Last updated" date. New wording: the phone downloads the audio file from Google Cloud, without account details. Prepare it with 3, but merge it only after the older builds are expired: the page goes live on merge, and those builds still send text to Google.

Before a TestFlight build with 3: one real nightly run with audio, and Anton listens to it next to today's voice.

**Anton's steps** (agents do not touch GCP):

- After testers have the new build: expire the older TestFlight builds, merge the privacy policy change, delete the GitHub secret `GOOGLE_CLOUD_TTS_API_KEY`, then revoke the key.

## Not included

A different or selectable voice, downloading audio before the first play, streaming, private audio storage, and audio for the shadow brief.

## Decisions, approved 2027-01-01

1. Run synthesis in the daily job (approach A). This is a pipeline change.
2. Keep audio in the public bucket beside the brief text. Private audio would need a new bucket and a credential on the Hetzner server.
3. Remove the Voice Pitch slider.
