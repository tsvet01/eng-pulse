# iOS: plain-text UI that opens on the list

**Status:** approved by Anton on 2026-12-30. No app code changed yet.
**Mocks:** https://claude.ai/artifact/RQtfBXNqhjVEP4yXEVnpg1, bottom row "Chosen: opens on the list" (private link).
**Scope:** `apps/mobile-swift` only. No API, pipeline or CarPlay changes.

## Why

Anton found the old UI cleaner and asked for "clean, not busy, minimal and very fast". The app opens on the list, not on today's brief: "sometimes when day is missed it's more interesting to see yesterday".

Today the key idea starts about 61% of the way down the first reader screen (old UI: about 23%; mock: 13%). The feed gives every brief the same card and does not show which ones were read.

## Goals

- The list shows at a glance what is new and what was missed.
- The reader starts with the key idea. Sections are easy to tell apart.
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

## Look

One set of styles on every screen, named in `Theme.swift`. Anton asked on 1 January for as few fonts and styles as possible.

| Style | Size | Used for |
|---|---|---|
| Title | 20, semibold | The key idea |
| Heading | 17, semibold | Headings, the main button, a chosen word |
| Body | 17 | Article text, list titles, settings, buttons |
| Small | 13, grey | Labels, dates, hints |
| Code | 13, fixed-width | Code blocks |

- Dark mode is charcoal (`#18191B`), not navy. One dark and one light look, no themes to choose.
- Every page has the standard iOS header, and the page scrolls underneath it. Text starts right below it, on the same line on every page. Where the header has text of its own, the page fades out behind it.
- One font, the iPhone's own. Sizes follow the text size set on the iPhone.
- Settings and "Your interests" follow the reader: a small grey label, then plain rows. No cards or icon tiles.
- Settings fits on one screen: Account, Briefs (interests, alerts, speech rate), Storage, Admin, About. Account opens a page with "Sign out" and "Delete account". Only admins see Admin, which opens Invitations and Testing. Reordering one long page was considered: it stays long for admins and keeps "Delete account" among everyday settings.
- Technical depth is chosen like a rating: the chosen word is bold and coloured.
- One message layout for errors and empty screens, one filled button, one corner radius.
- `TextStyleTests` fails when a screen sets its own font, weight or colour.

## List

- Top bar: search and settings. The logo, app name and article count go.
- Every brief looks the same: the title, with a small dim line under it ("openwall.com · 30 Dec"). Newest first.
- Titles take at most two lines, three in larger text, with no limit in the accessibility sizes. Of the newest 120 titles, 19 need a third line and end with "…". The full title is in Info.
- Tried on Anton's phone on 31 December and dropped: day numbers beside the titles, month names between rows, and larger "Today" and "Yesterday" briefs.
- **A blue dot marks an unread brief.** It sits in the left margin beside the first line, so titles never move, and read titles keep their colour. Only the newest seven briefs can have a dot; otherwise a new account, or an old backlog, would show one on every row. VoiceOver says "Unread".
- Search: an icon beside settings opens a field in the same row, left of the buttons, so the list stays where it is. Results look like the list. Pull-down search (`.searchable`) was tried and dropped: from iOS 26 it is a floating bar at the bottom that is always visible, covers the list and sits where the player goes.
- Offline: one dim line above the list, as now.
- A failed refresh keeps the current list and shows "Couldn't refresh" on that line. Today a non-offline error empties it (`AppState.performPilotLoad`). Losing access still closes the reader. So does an account check that fails in an unrecognised way on reopening; that rule is deliberate and tested, and stays.

### Read marks

- A brief becomes read when its content appears in the reader. A failed load or CarPlay listening does not count.
- Keyed by date, one small file per account, stored beside the saved ratings. It survives Settings → Clear cache and is removed when the account is deleted.
- Kept on the phone only. After this update everything starts unread. The legacy build keeps no read marks, so it shows no dots.
- A missing or damaged file means "nothing read"; it never blocks the list.
- Legacy builds have no account, so everything stays bright.

## Reader

- Top bar: back · "openwall.com · 30 Dec", the same words as in the list · headphones · ••• (Info, Share, Open original).
- Admins can switch between the published and the shadow version under •••, and read the judge's notes in Info. The files are public and fetched straight from storage, so the API is not involved. Ratings and audio belong to the published version only.
- Order: "Key idea" (large), "Why it matters", "What to change", "Deep dive". Each has a small label, which is its VoiceOver heading.
- Each section has a small grey heading on its own line, also a VoiceOver heading. An empty section has no heading. No boxes, icons, coloured labels or capitals.
- Tried on Anton's phone on 31 December and dropped: run-in bold leads (they look the same as the deep dive's own bold phrases) and a soft box around "What to change".
- If the key idea is empty, show the article title there, without a label.
- "What to change" renders inline Markdown. Today it shows raw backticks. Names of code inside a sentence use the font of the sentence; only code blocks are fixed-width.
- End: only the two ratings. The original article is in the ••• menu, so there is no link, repeated title or next brief here.
- Ratings: words, not thumbs, as a small table: "Article: Useful / Not useful" and "Summary: Good / Poor". Large text gives each word its own line. Both stay: they are stored separately, and the [personal brief design](2026-10-18-personal-daily-brief-design.md) plans to learn different things from each. The chosen word is bold and coloured; tapping it again clears it. Words are dimmed while ratings sync.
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

Measured on 1 January in the simulator and against the live service, before the change:

| Step | Time |
|---|---|
| Opening a saved brief | 520 ms, of which the slide is 470 ms |
| One reply from the service | 220 ms, or 650 to 1,400 ms with a new connection |
| Renewing an expired sign-in (after an hour) | 360 to 620 ms |

1. **Opening and closing a page:** no animation either way, for briefs, Settings and the pages inside it. A slide and a fade were both tried and felt slower. The newest 30 briefs are downloaded one at a time and kept in memory, so the text is there in the first frame. Swiping back still follows the finger.
2. **Reopening the app:** the account and the feed are checked together, and the refresh uses the feed that was just confirmed. Two waits instead of four, with every access check kept. The account's own error decides, whichever reply comes first.
3. **Expired sign-in:** the connection to the service opens while the sign-in renews.
4. **List redraws:** `HomeView` observes `TTSService`, whose progress changes during playback. Only the player bar should observe it. Left for the player PR.

## Delivery

Four small PRs, each usable alone:

1. **Reader:** layout, menu, ratings, Markdown fix, delayed loading text.
2. **List:** rows, read marks, search, keep the list on errors.
3. **Player:** one-line bar.
4. **Resume:** two waits instead of four.

## Checks

- Unit tests: dates in other regions, calendars and time zones; read marks (saved, survive Clear cache, removed with the account, damaged file, separate accounts); a failed list request keeps the list; access loss still clears it; resume asks for feeds once; an account that needs an invite still gets the invite form; no rating error when offline with nothing unsent; the ratings take two lines at 375 pt and do not move when chosen; `PlaybackChrome` cases above.
- Simulator, dark and light, default and largest text: list, reader, player, search with pull-to-refresh.
- Before, from Anton's recording on 2026-12-30: opening the app from closed shows the saved list in about 0.3 s. A saved brief shows its text from the first frame of the slide. A brief not saved yet flashes loading text for about 0.1 s. Reopening to an updated list was not visible, because nothing new had arrived.
- On Anton's phone, before and after: time from tap to text for a saved brief, and from reopening to an updated list. In airplane mode, saved briefs open with no loading text.

## Considered and dropped

Running the account check and the refresh at the same time saves one more wait. It can show "contact the administrator" instead of the invite form, depending on which reply arrives first.

## Left to the builder

File and type names, exact spacing (follow the mocks), animation, and how the 300 ms delay is written.
