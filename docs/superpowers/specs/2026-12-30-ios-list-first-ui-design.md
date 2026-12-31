# iOS: plain-text UI that opens on the list

**Status:** approved by Anton on 2026-12-30. No app code changed yet.
**Mocks:** https://claude.ai/artifact/RQtfBXNqhjVEP4yXEVnpg1, bottom row "Chosen: opens on the list" (private link).
**Scope:** `apps/mobile-swift` only. No API, pipeline or CarPlay changes.

## Why

Anton found the old UI cleaner and asked for "clean, not busy, minimal and very fast". The app opens on the list, not on today's brief: "sometimes when day is missed it's more interesting to see yesterday".

Today the key idea starts about 61% of the way down the first reader screen (old UI: about 23%; mock: 13%). The feed gives every brief the same card and does not show which ones were read.

## Goals

- The list shows at a glance what is new and what was missed.
- The reader starts with the key idea. Sections are easy to tell apart; only the action has a box.
- A saved brief opens without a loading message.
- Reopening the app updates the list after two waits on the network, not four. A sign-in older than about an hour adds one renewal, as today.

Not goals: changing brief content, ranking, multiple briefs per day, syncing read marks between devices, a new light palette, or who the app lets in.

It fails if a missed brief is hard to spot, if audio recovery gets worse, or if a failed list request empties the list.

## Approaches

| | Trade-off |
|---|---|
| A. Old cards, tidied | Closest to the old look; about 5 briefs per screen, sections still boxed |
| **B. Plain text, opens on the list** | Least on screen; titles must carry the choice, since snippets go |
| C. Plain text, opens on today's brief | One tap less each morning; hides a missed day |

Anton ruled out C by choosing the list. B over A is Claude's proposal: it keeps the reader recommended with C, and Anton can still ask for A's feed.

## List

- Top bar: search and settings. The logo, app name and article count go.
- The two newest briefs are large and equal in size. Older ones are one row each: day number, title.
- Label on the large ones: "Today" or "Yesterday" when the brief's date matches the phone's calendar, otherwise the date ("28 December").
- A dim month name separates rows when the month changes.
- **Unread is bright, read is dim.** Only the colour changes, so rows never move. VoiceOver says "Read". Existing colours: `onSurface` and `onSurfaceVariant` (at least 5.7:1 contrast in both themes).
- Search: an icon beside settings opens a field at the top. Results are plain rows. Pull-down search (`.searchable`) was tried and dropped: from iOS 26 it is a floating bar at the bottom that is always visible, covers the list and sits where the player goes.
- Offline: one dim line above the list, as now.
- A failed refresh keeps the current list and shows "Couldn't refresh" on that line. Today a non-offline error empties it (`AppState.performPilotLoad`). Losing access still closes the reader. So does an account check that fails in an unrecognised way on reopening; that rule is deliberate and tested, and stays.
- At accessibility text sizes the day number sits above the title.

### Read marks

- A brief becomes read when its content appears in the reader. A failed load or CarPlay listening does not count.
- Keyed by date, one small file per account, stored beside the saved ratings. It survives Settings → Clear cache and is removed when the account is deleted.
- Kept on the phone only. After this update everything starts unread.
- A missing or damaged file means "nothing read"; it never blocks the list.
- Legacy builds have no account, so everything stays bright.

## Reader

- Top bar: back · "Openwall · 30 Dec" · headphones · ••• (Info, Share, Open original).
- Order: key idea (large serif, the VoiceOver heading), "Why it matters", "What to change", "Deep dive".
- Each section has a small grey heading on its own line, also a VoiceOver heading. Only "What to change" sits in a soft box, because it is the part to act on. An empty section has no heading or box. No icons, coloured labels or capitals.
- Anton chose this from three options on 31 December, after finding the first version's sections unclear on the phone. That version used run-in bold leads, which look the same as the deep dive's own bold phrases.
- If the key idea is empty, show the article title there.
- "What to change" renders inline Markdown. Today it shows raw backticks.
- End: article title with "Read the original on openwall.com", the two ratings, the next older brief. The link shows the full site name, because the short one turns `blog.cloudflare.com` into "Blog". The top bar keeps the short one. The next brief comes from the full list, even after a search.
- Ratings: "Good pick" and "Good summary", one line each. Both stay: they are stored separately, and the [personal brief design](2026-10-18-personal-daily-brief-design.md) plans to learn different things from each. Tapping a chosen thumb clears it. Thumbs are dimmed while ratings sync.
- Rating messages appear only when something needs attention: a rating not sent yet after a failed sync (with Retry), a conflict (choose again), or a rating that could not be saved. A failed refresh with nothing unsent stays silent, so reading offline shows no error. Messages about older unsent ratings stay as they are.
- Loading text appears only after 300 ms, the rule the launch screen already uses.
- The legacy build keeps its ratings widget. Old Markdown briefs no longer reach the list in either build, so they need no work.

## Player

One line in place of the panel: title, elapsed time, back 15, play/pause, stop, with a thin progress line. Reader and list use the same bar.

| Case | Behaviour |
|---|---|
| Preparing audio | Spinner in place of play |
| This brief finished | Bar stays, play replays it |
| Another brief is playing | Bar names it; tapping the title opens it; the headphones button starts the brief on screen |
| Playback failed, retry possible | Bar stays with play; error banner as now |

Forward 15 leaves the bar and stays on the lock screen. The "Resume m:ss" label goes; the headphones button already resumes from the saved position. The playing label on list rows goes, since the bar shows it. `TTSService` does not change.

## Speed

Causes were read in code, not timed.

1. Loading flash: `DetailView.loadFullContent` shows loading before it checks the disk. On Anton's phone the disk is fast enough to hide this for saved briefs; other briefs flash it. Fixed by the 300 ms rule.
2. Resume: `PilotEntryView` waits for `restore()` (account, then feeds), and the refresh then asks for feeds again before the briefs. Make the account and feeds requests together, handle the account's error first, and pass the feed ID to the refresh that follows. Two waits instead of four, with every access check kept and in the same order. A cold start shows the saved list first, as now. Pull-to-refresh does not change.
3. List redraws: `HomeView` observes `TTSService`, whose progress changes during playback. Only the player bar should observe it.

Prefetch stays at five briefs.

## Delivery

Four small PRs, each usable alone:

1. **Reader:** layout, menu, ratings, Markdown fix, delayed loading text.
2. **List:** rows, labels, read marks, search, keep the list on errors.
3. **Player:** one-line bar.
4. **Resume:** two waits instead of four.

## Checks

- Unit tests: labels across midnight, month and a missing day; read marks (saved, survive Clear cache, removed with the account, damaged file, separate accounts); a failed list request keeps the list; access loss still clears it; resume asks for feeds once; an account that needs an invite still gets the invite form; no rating error when offline with nothing unsent; the next brief ignores search; `PlaybackChrome` cases above.
- Simulator, dark and light, default and largest text: list, reader, player, search with pull-to-refresh.
- Before, from Anton's recording on 2026-12-30: opening the app from closed shows the saved list in about 0.3 s. A saved brief shows its text from the first frame of the slide. A brief not saved yet flashes loading text for about 0.1 s. Reopening to an updated list was not visible, because nothing new had arrived.
- On Anton's phone, before and after: time from tap to text for a saved brief, and from reopening to an updated list. In airplane mode, saved briefs open with no loading text.

## Considered and dropped

Running the account check and the refresh at the same time saves one more wait. It can show "contact the administrator" instead of the invite form, depending on which reply arrives first.

## Left to the builder

File and type names, exact spacing (follow the mocks), animation, and how the 300 ms delay is written.
