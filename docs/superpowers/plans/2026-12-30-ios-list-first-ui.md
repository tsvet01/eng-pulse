# iOS List-First Plain-Text UI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The iOS app opens on a plain list that shows what was missed, briefs read as plain text from the key idea, and reopening updates the list after two network waits instead of four.

**Architecture:** Screen decisions (labels, rows, search, rating messages, player states) move into small pure types with unit tests; SwiftUI views only draw them. Loading moves out of `DetailView` into `ReaderModel`. Read marks are one JSON file per account beside the saved ratings. `TTSService` and the API are not changed.

**Tech Stack:** Swift 5.9, SwiftUI, iOS 17.0+, XCTest. No new dependencies.

**Spec:** [2026-12-30-ios-list-first-ui-design.md](../specs/2026-12-30-ios-list-first-ui-design.md). Exact spacing: the "Chosen" mocks linked there.

## Global Constraints

- `apps/mobile-swift` only. No API, pipeline or CarPlay changes. `TTSService` does not change.
- Unread titles use `Color.onSurface`, read titles `Color.onSurfaceVariant`. Only the colour changes.
- Tap targets are at least 44×44 pt. Every screen works in dark and light, at default and largest text.
- Losing access still closes the reader. An unrecognised account-check failure on reopening still closes it (`testRefreshRejectionAndUnexpectedStatusNeverBecomeOfflineAdmission`).
- Never call `TTSService.stop()` from a Combine observer; only from a user's tap or `invalidate()`.
- Comments short and general. No secrets in git: `Secrets.xcconfig` and `EngPulse/GoogleService-Info.plist` stay ignored.
- Four PRs, in order. PR 2 was started while PR 1 was open, so it is based on PR 1's branch and moves to `main` once PR 1 merges. Turn on Auto-fix for each. Never turn on auto-merge.
- Agents do not deploy. Anton merges and starts TestFlight.

## Review Focus

- The sign-in expired while the app was closed: the person sees the sign-in screen with "Please sign in again.", not "Your account changed." (Task 10).
- A phone west of UTC in the evening already has tomorrow's brief: the label is its date, never "Today" (Task 7).
- The keyboard adds a space after a search word: results do not disappear (Task 7).
- A saved brief is damaged: the reader says so, still links the original, and the brief stays unread (Task 2).
- A title contains Markdown characters (`__init__`, `*`): it appears exactly as written (Task 1).

## Commands

Run from `apps/mobile-swift`. A and B do not depend on each other, so run them at the same time. Repeat only the last line of B with `-only-testing:` while working; run both in full before each PR.

```bash
# Once per checkout (both files are ignored by git)
cp GoogleService-Info.plist.ci EngPulse/GoogleService-Info.plist && touch Secrets.xcconfig
```

```bash
# A: package tests (EngPulse/Pilot), about 10 s
swift test --scratch-path /tmp/ep-spm
```

```bash
# B: app tests
export X="-scheme EngPulse -sdk iphonesimulator -derivedDataPath /tmp/ep-dd CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=YES CODE_SIGNING_ALLOWED=YES SUPABASE_PUBLISHABLE_KEY=public-test-placeholder"
xcodebuild build-for-testing ${=X} -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.4'
xcodebuild test-without-building ${=X} -destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.4' -only-testing:EngPulseTests/BriefTextTests
```

Baseline on 2026-12-30: A 130 tests, B 107 tests, all passing.

**Looking at screens.** Two simulator builds:

- *No login:* the legacy build shows real public briefs. Add `PILOT_AUTH_ENABLED=NO PRODUCT_BUNDLE_IDENTIFIER=org.tsvetkov.EngPulseSwift` to a plain `build` with its own `-derivedDataPath /tmp/ep-legacy`. It needs an `API_KEY` of the right shape in the ignored plist (`A` followed by 38 zeros), or Firebase stops the app. Restore the CI placeholder afterwards. It has no read marks or account ratings. Tap "Don't Allow" for notifications.
- *Signed in:* the normal build with the ignored `Secrets.xcconfig` copied from the main checkout. Anton signs in once in the simulator; the session stays there.

**New Swift files** need four entries in `EngPulse.xcodeproj/project.pbxproj` (build file, file reference, group, sources). Copy the pattern of `PilotFeedbackView.swift` for the app and `PlaybackChromeTests.swift` for tests. Files in `EngPulse/Pilot` and `PilotTests` also build in the Swift package without an entry. `xcodebuild` creates `EngPulse.xcodeproj/project.xcworkspace/`; do not commit it.

## Files

| File | Responsibility | Task |
|---|---|---|
| Create `EngPulse/Views/BriefText.swift` | Brief sections as styled text | 1 |
| Create `EngPulse/Views/ReaderModel.swift` | Loads one brief, reports when it is shown | 2 |
| Create `EngPulse/Views/DelayedProgress.swift` | Loading text after 300 ms | 2 |
| Modify `EngPulse/Pilot/PilotFeedback.swift`, `EngPulse/Views/PilotFeedbackView.swift` | When a rating needs a message; two rating lines | 3 |
| Create `EngPulse/Views/ReaderEnd.swift`, `EngPulse/Views/ListenButton.swift` | End of brief; headphones button | 4 |
| Create `EngPulse/Pilot/PilotReadStore.swift` | Read dates on disk | 5 |
| Modify `EngPulse/EngPulseApp.swift` (`AppState`), `EngPulse/AppServices.swift` | Read marks, failed refresh, resume | 5, 6, 10 |
| Create `EngPulse/Views/BriefList.swift` | Which rows and labels the list shows; search | 7 |
| Modify `EngPulse/Views/HomeView.swift`; delete `EngPulse/Views/SkeletonView.swift` | Draws the list | 7 |
| Modify `EngPulse/Views/TTSPlayerBarView.swift` | One-line player | 8, 9 |
| Modify `EngPulse/Pilot/PilotAccountModel.swift`, `PilotFeedReader.swift` | Account and feeds together; feed ID passed on | 10 |

---

## PR 1: Reader

Branch: the current one. This PR also carries the spec and this plan.

- [ ] **Before starting:** ask Anton for a screen recording of the current app: open a saved brief, leave the app for a minute, reopen it. It is the "before" for the times in the spec's Checks.

### Task 1: Brief sections as text

> Changed on 31 December: `paragraphs` became `sections`, with headings and a box around "What to change". The design doc has the current layout.

**Files:** Create `EngPulse/Views/BriefText.swift`, `EngPulseTests/BriefTextTests.swift`. Modify `InsightBriefView.swift`, `MarkdownContentView.swift`, `Theme.swift`, `DetailView.swift` (call site).

**Interfaces — Produces:**

```swift
enum BriefText {
    static func inline(_ markdown: String) -> AttributedString          // moved from MarkdownContentView.inlineMarkdown
    static func headline(_ brief: InsightBrief, title: String) -> AttributedString
    static func paragraphs(_ brief: InsightBrief) -> [AttributedString] // why it matters, then what to change
}
struct InsightBriefView: View { let brief: InsightBrief; let title: String }
extension DesignTokens { static let pagePadding: CGFloat = 24 }
```

- [ ] **Step 1: Write failing tests** in `BriefTextTests`. `text(_:)` means `String(value.characters)`.

```swift
func testWhatToChangeShowsCodeWithoutBackticks() {
    let last = BriefText.paragraphs(brief(why: "W.", change: "Upgrade to `7.4`.")).last!
    XCTAssertEqual(text(last), "What to change. Upgrade to 7.4.")
    XCTAssertTrue(last.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true && text(AttributedString(last[$0.range])) == "7.4" })
}
func testOnlyTheLeadInIsBold()               // first run "Why it matters." has .stronglyEmphasized; the body run has not
func testEmptySectionsAreSkipped()           // why "" and change nil → []; why "W." and change "  " → one paragraph
func testEmptyKeyIdeaFallsBackToTheTitle()   // keyIdea " \n", title "Why __init__ and a * b" → exactly that title
func testKeyIdeaIsUsedWhenPresent()
```

- [ ] **Step 2: Run them.** Expected: build fails, `BriefText` not found.
- [ ] **Step 3: Implement `BriefText`.** The title fallback is not parsed as Markdown. Body text goes through `inline`. `MarkdownContentView.inlineMarkdown` becomes `Text(BriefText.inline(text))`.
- [ ] **Step 4: Rewrite `InsightBriefView`:** headline in `.system(.title2, design: .serif, weight: .semibold)` with `.isHeader`, then the paragraphs in `.body` with line spacing 5, then `MarkdownContentView(content: brief.deepDive)`. Spacing 16, plus 6 under the headline. Delete `SectionCard`. In `MarkdownContentView` use spacing 16, and `Color.onSurface` where body and headings use `.primary`, so the deep dive matches the text above it.
- [ ] **Step 5: Run `BriefTextTests` and `MarkdownRendererTests`.** Expected: pass.
- [ ] **Step 6: Commit** `feat(ios): show brief sections as plain text`

### Task 2: Loading without a flash

**Files:** Create `EngPulse/Views/ReaderModel.swift`, `EngPulse/Views/DelayedProgress.swift`, `EngPulseTests/ReaderModelTests.swift`. Modify `DetailView.swift`.

**Interfaces — Produces:**

```swift
@MainActor final class ReaderModel: ObservableObject {
    enum Phase: Equatable { case loading, shown, unreadable, failed(String) }
    @Published private(set) var phase: Phase                 // starts .loading
    private(set) var content: String?                        // raw text, for speech
    private(set) var brief: InsightBrief?
    private(set) var feedbackContext: PilotFeedbackContext?
    init(summary: Summary, onShown: @escaping () -> Void = {},
         load: @escaping (Summary) async throws -> PilotBriefContent)
    func load() async
}
struct DelayedProgress: View { let text: String }            // nothing for 300 ms, then spinner and text
```

- [ ] **Step 1: Write failing tests** with an injected loader.

```swift
func testShownBriefIsReportedOnce()                // load() twice → phase .shown, onShown called once, loader called once
func testFailedLoadIsNotReportedAndCanBeRetried()  // URLError(.timedOut) → .failed("Request timed out. Please try again."), onShown 0; then success → .shown, 1
func testOtherFailuresUseTheConnectionMessage()    // URLError(.notConnectedToInternet) → "Unable to load content. Check your connection."
func testDamagedBriefIsUnreadableAndNotReported()  // content "{" → .unreadable, onShown 0
func testLeavingDuringALoadShowsNoError()          // cancel while the loader waits → .loading, onShown 0
```

- [ ] **Step 2: Run them.** Expected: build fails, `ReaderModel` not found.
- [ ] **Step 3: Implement both types.** Keep the existing `ArticleContentLoader.LoadError` messages. `load()` returns at once when already shown.
- [ ] **Step 4: Use them in `DetailView`:** it holds `@StateObject` `ReaderModel` (loader: `ArticleContentLoader.loadDocument` with the given cache) and drops its own loading state. `.loading` → `DelayedProgress(text: "Loading…")`. `.failed` and `.unreadable` → article title as the heading, then the existing message; "Try Again" only for `.failed`. Remove the old-Markdown branch; those briefs no longer reach the list.
- [ ] **Step 5: Run `ReaderModelTests`.** Expected: pass.
- [ ] **Step 6: Commit** `feat(ios): open saved briefs without a loading message`

### Task 3: Quiet ratings

**Files:** Modify `EngPulse/Pilot/PilotFeedback.swift`, `EngPulse/Views/PilotFeedbackView.swift`. Test: `PilotTests/PilotFeedbackTests.swift`.

**Interfaces — Produces:**

```swift
struct PilotFeedbackNotice: Equatable { let message: String; let canRetry: Bool }
extension PilotFeedbackModel { func notice(for context: PilotFeedbackContext) -> PilotFeedbackNotice? }
```

First match wins:

| Situation | Message | Retry |
|---|---|---|
| Rating on this brief has `conflict` | Changed on another device. Choose again. | no |
| Rating on this brief has `migrationConflicts` | existing "Older ratings disagree…" text | no |
| Rating on this brief is pending and its last sync failed | Not sent yet. Saved on this phone. | yes |
| Older dated rating or storage error | existing text | yes |
| Older ratings on other briefs disagree | existing text | no |
| Anything else, including a failed refresh with nothing unsent | none | – |

- [ ] **Step 1: Write failing tests** using `make(_:)` and `FeedbackTransport`.

```swift
func testOfflineWithNothingUnsentShowsNoNotice()          // refresh fails with .notConnectedToInternet → nil; same for a context without identity
func testOfflineWithAnOlderSentRatingShowsNoNotice()      // saved dated record, nothing pending, offline → nil
func testUnsentRatingOffersRetryOnlyAfterAFailedSync()    // after set → nil; after failed synchronize → ("Not sent yet. Saved on this phone.", true)
func testConflictAsksToChooseAgainWithoutRetry()          // → ("Changed on another device. Choose again.", false); after a new choice → nil
func testOlderUnsentRatingKeepsItsMessage()               // pending dated record that cannot be matched → existing text, true
```

- [ ] **Step 2: Run A with `--filter PilotFeedbackTests`.** Expected: build fails, `notice` not found.
- [ ] **Step 3: Implement `notice(for:)`.** Move the "older ratings" part of `error(for:)` into a private function used by both; keep `error(for:)`, existing tests rely on it. In the `migrateLegacy` catch, set `errors[date]` only when that dated record has something pending or in conflict, or cannot be read.
- [ ] **Step 4: Run them again.** Expected: pass, with every older feedback test unchanged.
- [ ] **Step 5: Rewrite `PilotFeedbackView`:** two lines, "Good pick" (`.selection`) and "Good summary" (`.brief`), `.subheadline` in `onSurfaceVariant`, thumbs on the right, chosen thumb filled in `accentColor`. Tapping it again clears it; the Undo button, card, headings and status text go. Thumbs at 0.5 opacity and disabled while syncing. Below: the notice, or the existing could-not-save text (Retry only when the brief could not be matched). Keep the 30-second loop and the `feedback.*` identifiers. VoiceOver: "Good pick: yes", "Good pick: no", plus the selected trait.
- [ ] **Step 6: Commit** `feat(ios): show rating messages only when something needs attention`

### Task 4: Reader screen

**Files:** Create `EngPulse/Views/ReaderEnd.swift`, `EngPulse/Views/ListenButton.swift`, `EngPulseTests/ReaderNavigationTests.swift`. Modify `DetailView.swift`, `Summary.swift`, `HomeView.swift` (call site).

**Interfaces — Consumes:** `ReaderModel`, `InsightBriefView`, `PilotFeedbackView`. **Produces:**

```swift
extension Summary {
    var originalHost: String?                          // full host, leading "www." removed
    func olderBrief(in all: [Summary]) -> Summary?     // first with an earlier date; `all` is newest first
}
struct ListenButton: View { let summary: Summary; let content: String? }
struct ReaderEnd<Ratings: View>: View {            // title and link, ratings, older brief
    let summary: Summary
    let older: Summary?
    @ViewBuilder let ratings: () -> Ratings
}
```

- [ ] **Step 1: Write failing tests.**

```swift
func testOriginalHostKeepsTheWholeSiteName()  // www.openwall.com → "openwall.com"; blog.cloudflare.com → "blog.cloudflare.com"; nil URL → nil
func testOlderBriefSkipsAMissingDay()         // [30, 28, 27], from 30 → 28; from 27 → nil
func testOlderBriefSurvivesAListUpdate()      // same date, changed title and score → still finds the older one
```

- [ ] **Step 2: Run them.** Expected: build fails. **Step 3: Implement both functions. Step 4: Run again.** Expected: pass.
- [ ] **Step 5: Build the screen.** Top bar: `"\(source) · \(day and short month)"` in `.footnote`, `onSurfaceVariant`; `ListenButton`; a `Menu` (`ellipsis`, label "More") with Info, Share, Open original. The last two appear only with an original link. `ListenButton` shows `headphones`, is disabled without content or while preparing, and keeps today's toggle action and VoiceOver labels. End: title with "Read the original on \(originalHost)" as one link (plain title without one), ratings, older brief as one row with a chevron. Side padding `DesignTokens.pagePadding`. Delete `articleHeader`, `articleActions`, `ArticleNavigation` and the "Resume m:ss" button. `HomeView` passes the full `summaries`, not the filtered ones. The legacy build keeps `FeedbackWidget` in the ratings place. The player panel stays until PR 3.
- [ ] **Step 6: Run A and B in full.** Expected: pass.
- [ ] **Step 7: Look at it** in the no-login build on iOS 26.4 and 18.4: dark, light, largest text; a brief with code in "What to change"; menu items; the older brief after opening from a search. In the signed-in build: both ratings, airplane mode with a saved brief (no loading text, no rating error).
- [ ] **Step 8: Commit** `feat(ios): start the reader with the key idea`, then open PR 1 with dark, light and largest-text screenshots.

---

## PR 2: List

### Task 5: Read marks

**Files:** Create `EngPulse/Pilot/PilotReadStore.swift`, `PilotTests/PilotReadStoreTests.swift`. Modify `EngPulseApp.swift`, `AppServices.swift`, `HomeView.swift`, `DetailView.swift`. Test: `EngPulseTests/PilotReaderIntegrationTests.swift`.

**Interfaces — Produces:**

```swift
struct PilotReadStore {
    let file: URL                                       // root/identity/user/read-briefs.json, root = the feedback root
    init(root: URL, identity: UUID, user: UUID)
    func load() -> Set<String>                          // missing or damaged → []; invalid dates dropped
    func save(_ dates: Set<String>) throws              // atomic
}
// AppState: init gains `readStore: PilotReadStore? = nil`
@Published private(set) var readDates: Set<String>      // loaded in init, so the first list is already right
func isRead(_ summary: Summary) -> Bool
func markRead(_ summary: Summary)                       // no-op without a store or after invalidate()
```

- [ ] **Step 1: Write failing tests.**

```swift
// PilotReadStoreTests
func testReadDatesSurviveARestart()
func testDamagedFileMeansNothingRead()                  // "not json" → []; the next save works
func testAccountsDoNotShareReadMarks()
// PilotReaderIntegrationTests
func testReadMarksSurviveClearCache()
func testReadMarkAfterSignOutIsNotWritten()             // markRead after context.invalidate() → file unchanged
func testLegacyListHasNoReadMarks()                     // AppState() → markRead then isRead is false
```

  Extend `testDeletingAnAccountRemovesOnlyItsSavedFiles`: a read mark saved before deletion is gone after it.
- [ ] **Step 2: Run them.** Expected: build fails, `PilotReadStore` not found.
- [ ] **Step 3: Implement,** and create the store in `PilotReaderContext.init` with the feedback root. `DetailView` takes `onShown: () -> Void = {}` and gives it to `ReaderModel`; `HomeView` passes `{ summariesStore.markRead(summary) }`.
- [ ] **Step 4: Run A and `PilotReaderIntegrationTests`.** Expected: pass.
- [ ] **Step 5: Commit** `feat(ios): remember which briefs were read`

### Task 6: A failed refresh keeps the list

**Files:** Modify `EngPulseApp.swift` (`performPilotLoad`). Test: `PilotReaderIntegrationTests.swift` (its `context` helper takes a transport).

**Interfaces — Produces:** `@Published private(set) var didRefreshFail: Bool` on `AppState`.

- [ ] **Step 1: Write failing tests.**

```swift
func testUnreadableListReplyKeepsTheList()     // good load, then "not-json" → same summaries, didRefreshFail true, isOffline false, errorMessage nil
func testNextGoodRefreshClearsTheMessage()     // → didRefreshFail false
func testFailedFirstLoadStillShowsTheError()   // nothing saved → summaries empty, errorMessage set, didRefreshFail false
func testLostAccessStillEmptiesTheList()       // 403 on the list request → summaries empty, reader.isActive false
```

- [ ] **Step 2: Run them.** Expected: the first two fail.
- [ ] **Step 3: Implement.** In the catch: empty the list when `reader.isActive` is false; otherwise set `didRefreshFail` if there is a list, or `errorMessage` if there is not. Change `didRefreshFail` only when a result arrives, so the line does not blink during a refresh.
- [ ] **Step 4: Run them again.** Expected: pass. **Step 5: Commit** `fix(ios): keep the list when a refresh fails`

### Task 7: The list

**Files:** Create `EngPulse/Views/BriefList.swift`, `EngPulseTests/BriefListTests.swift`. Modify `HomeView.swift`, `Summary.swift` (drop unused `cleanSnippet`), `README.md`. Delete `SkeletonView.swift`.

**Interfaces — Consumes:** `isRead`, `didRefreshFail`, `DelayedProgress`. **Produces:**

```swift
enum BriefListItem: Identifiable, Equatable {
    case large(Summary, label: String)
    case month(String, id: String)                      // id "month-2026-11"
    case row(Summary, day: String, spokenDate: String)
    static func items(for summaries: [Summary], searching: Bool, now: Date,
                      timeZone: TimeZone = .current, locale: Locale = .current) -> [BriefListItem]
    static func matching(_ query: String, in summaries: [Summary]) -> [Summary]
}
```

- [ ] **Step 1: Write failing tests** with `en_GB`, `Europe/London`, now = 30 Dec 2026 09:00 unless stated.

```swift
func testTodayAndYesterdayAreLargeAndTheRestAreRows()  // 30, 29, 28 → large "Today", large "Yesterday", row "28" spoken "28 December"
func testMissingDayShowsItsDate()                      // 30, 28, 27 → "Today", "28 December", row "27"
func testBeforeTodaysBriefArrives()                    // 29, 28 → "Yesterday", "28 December"
func testLabelsChangeAtMidnight()                      // 30 Dec: 23:59 → "Today"; 00:01 next day → "Yesterday"
func testTomorrowsBriefShowsItsDate()                  // America/Los_Angeles, 29 Dec 22:30, brief 30 → "30 December"
func testMonthNameAppearsOnceWhenTheMonthChanges()     // 2 Dec, 1 Dec, 30 Nov, 29 Nov → month "November" once, before 30
func testSearchResultsAreRowsUnderAMonth()             // searching → no large; month before the first row
func testSearchIgnoresSurroundingSpacesAndCase()       // "rust " finds "Rust ownership explained"; "  " returns everything
func testSearchStillMatchesPreviewAndSource()
func testNoneAndOneBrief()                             // [] → []; one → one large
```

- [ ] **Step 2: Run them.** Expected: build fails. **Step 3: Implement.** Compare and format with the Gregorian calendar in the given time zone, so another phone calendar cannot shift dates. An unreadable date is shown as it is. **Step 4: Run again.** Expected: pass.
- [ ] **Step 5: Rebuild `HomeView`.**
  - Large: label `.subheadline` in `onSurfaceVariant`, title `.system(.title2, design: .serif, weight: .semibold)`, 6 between, 24 below.
  - Row: day in `.subheadline.monospacedDigit()`, 30 wide, 12 gap, title `.system(.body, design: .serif)`, 11 above and below, first baselines aligned. At accessibility sizes the day sits above the title. The whole row is tappable.
  - VoiceOver: date and title, value "Read" when read.
  - One dim line above the list: "Offline · Showing saved articles" or "Couldn’t refresh".
  - Rows are in search form when the trimmed query is not empty.
  - Top bar: settings only. `.searchable(text:placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search")`. No results: `ContentUnavailableView.search(text:)`.
  - `now` is state, updated on `UIApplication.significantTimeChangeNotification` (midnight, time-zone change, first open after either).
  - First load without a saved list: `DelayedProgress(text: "Loading…")`.
  - Delete the cards, article count, logo, search field, playback label, and unused `LoadingView`.
- [ ] **Step 6: Try search with pull-to-refresh** in the no-login build on iOS 18.4 and 26.4: search is hidden on opening, pull a little (search appears), pull far (refresh runs), search then pull, cancel. If any of these fails, replace the drawer with a search icon beside settings (`isPresented:` form of `.searchable`) and say so in the PR.
- [ ] **Step 7: Look at it** in dark, light and largest text. In the signed-in build: open a brief, go back, it is dim and nothing moved; relaunch, still dim.
- [ ] **Step 8: Update `README.md`:** the list, search and read marks replace the stale "Model Filter" text.
- [ ] **Step 9: Run A and B in full, commit** `feat(ios): show missed briefs on a plain list`, open PR 2 with screenshots.

---

## PR 3: Player

### Task 8: One-line bar

**Files:** Modify `TTSPlayerBarView.swift`, `DetailView.swift`, `HomeView.swift`. Test: `PlaybackChromeTests.swift`.

**Interfaces — Produces:**

```swift
struct PlaybackChrome: Equatable {
    var title: String
    var opensArticle: Bool
    static func forArticle(onScreenURL: String, onScreenTitle: String, playingURL: String?, playingTitle: String?,
                           state: TTSState, canOpenPlaying: Bool) -> PlaybackChrome?
    static func forLibrary(playingURL: String?, playingTitle: String?, state: TTSState,
                           canOpenArticle: Bool, canRetry: Bool = false) -> PlaybackChrome?
}
```

When the bar appears does not change; only what it says does.

- [ ] **Step 1: Rewrite `PlaybackChromeTests`** for the two fields, one per case in the spec's Player table:

```swift
func testThisBriefHasNoLink()                  // playing a on a → ("Article A", false), also when stopped (finished or failed)
func testAnotherBriefIsNamedAndOpens()         // playing, paused, loading a on b → ("Article A", true)
func testAnotherBriefOutsideTheListIsNotALink()// canOpenPlaying false → ("Article A", false)
func testStoppedAudioDoesNotFollowToAnotherBrief() // → nil
func testListShowsActiveOrRetryableAudio()     // playing → ("Article A", true); stopped + canRetry → same; stopped → nil; no URL → nil
func testMissingTitleUsesTheAppName()          // → "Eng Pulse"
```

- [ ] **Step 2: Run them.** Expected: build fails. **Step 3: Implement.**
- [ ] **Step 4: Rebuild the bar:** 56 high at default text, capsule on `containerHigh`, 16 from the sides. Title (one line, a button when `opensArticle`, hint "Opens the brief"), elapsed time in `.footnote.monospacedDigit()`, back 15, play/pause (spinner while preparing), stop, 2-pt progress line at the bottom edge. With the phone's own voice there is no time to seek, so elapsed time and back 15 are hidden. At accessibility sizes the title sits above the controls.
- [ ] **Step 5: Run `PlaybackChromeTests` and `TTSRecoveryTests`.** Expected: pass. **Step 6: Commit** `feat(ios): one-line player`

### Task 9: Playback does not redraw the list

**Files:** Modify `TTSPlayerBarView.swift` (add `PlayerBar`), `HomeView.swift`, `DetailView.swift`.

**Interfaces — Produces:**

```swift
struct PlayerBar: View {                      // error banner and bar; the only observer besides ListenButton
    enum Place { case list, article(Summary) }
    let place: Place
    let summaries: [Summary]
    let onOpen: (Summary) -> Void
}
```

- [ ] **Step 1: Move** the banner, bar and chrome logic from both screens into `PlayerBar`. `HomeViewContent` and `DetailView` no longer mention `TTSService`. `HomeView` gives both an `onOpen` that appends to the navigation path.
- [ ] **Step 2: Check redraws.** Temporarily add `let _ = Self._printChanges()` to both bodies, play audio for 10 s in the signed-in build (cloud voice). Do it before and after the move. Expected after: no lines while playing. Remove it.
- [ ] **Step 3: Check every case in the spec's Player table** by hand, plus lock-screen forward 15, a failed start in airplane mode, and headphones on brief B while A plays.
- [ ] **Step 4: Run A and B in full, commit** `perf(ios): keep playback updates inside the player`, open PR 3 with screenshots.

---

## PR 4: Resume

### Task 10: Two waits instead of four

**Files:** Modify `PilotAccountModel.swift`, `PilotFeedReader.swift`, `EngPulseApp.swift`, `AppServices.swift`, `PilotSignInView.swift`. Test: `PilotTests/TestSupport.swift`, `PilotAccountTests.swift`, `PilotPushTests.swift`, `PilotReaderTests.swift`, `PilotReaderIntegrationTests.swift`.

**Interfaces — Produces:**

```swift
@discardableResult func restore() async -> UUID?                                   // PilotAccountModel: feed ID confirmed just now, else nil
func engineeringBriefs(session: PilotSession, feedID: UUID? = nil) async throws -> [PilotBriefSummary]
func summaries(feedID: UUID? = nil) async throws -> (items: [PilotBriefSummary], offline: Bool)  // PilotFeedReader
func refreshSummaries(feedID: UUID? = nil) async                                   // AppState
func resume() async                                                                // AppServices: restore, refresh, sync ratings
```

- [ ] **Step 1: Make test replies independent of request order,** with the app code unchanged. Add `RoutedTransport` to `TestSupport` (replies queued per last path component: `me`, `feeds`, `briefs`, `users`, …) and `respond(path:status:body:)` plus cancellation support to `PausedTransport`. Convert every test that calls `restore()`, `verifyCode` or Apple sign-in. Assertions stay the same. Run A. Expected: pass. Commit `test(ios): answer account requests by path`.
- [ ] **Step 2: Write failing tests.**

```swift
// PilotAccountTests
func testAccountAndFeedsAreRequestedTogether()       // both requests arrive before any reply; restore() returns the feed ID
func testInviteIsAskedForWhicheverReplyComesFirst()  // me 403 invite_required, feeds 403; both orders → .needsInvite
func testExpiredSignInAsksToSignInAgainInAnyOrder()  // renewal refused; both orders → .signedOut, PilotError.signInRequired message, one renewal request
func testOfflineRestoreReturnsNoFeed()               // → nil, .admitted from the saved account
// PilotReaderTests
func testKnownFeedSkipsTheFeedsRequest()             // paths == ["/v1/feeds/<id>/briefs"]
func testKnownFeedStillLosesAccess()                 // 404 "membership" → .accessDenied, reader inactive
// PilotReaderIntegrationTests
func testResumeAsksForFeedsOnce()                    // resume() → "me" and "feeds" in either order, then "briefs"; three requests before ratings
```

- [ ] **Step 3: Run them.** Expected: the new ones fail.
- [ ] **Step 4: Implement.** In `admission`, start the feeds request with `async let`, then await the account, then the feeds, so the account's error decides. Both requests share one sign-in renewal and only the first to fail sees `signInRequired`; the other sees `sessionChanged`. So when the account request fails with `sessionChanged` and the feeds request failed with `signInRequired`, report `signInRequired`. `acceptInvite` already has the user and does not change. A refresh that joins one already running ignores the feed ID. `PilotEntryView` calls `services.resume()` when the app becomes active.
- [ ] **Step 5: Run A and B in full.** Expected: pass, including `testRefreshRejectionAndUnexpectedStatusNeverBecomeOfflineAdmission` and `testReaderRevocationCannotBeUndoneByAnInFlightAdmissionRefresh`.
- [ ] **Step 6: Commit** `perf(ios): refresh the list sooner on reopening`, open PR 4.
- [ ] **Step 7: After Anton installs it,** ask for the same screen recording as before PR 1, compare both times frame by frame, and record them in the spec under Checks.

## Decisions made here

- Key idea and "Why it matters" also render inline Markdown, so backticks cannot appear there either.
- While searching, a month name comes before the first result, because a day number alone is ambiguous.
- The grey placeholder cards shown on the very first launch are replaced by the 300 ms rule.
- The bar hides back 15 for the phone's own voice, which cannot seek.
- iOS 17 is supported but not installed on this Mac, so the oldest version checked is 18.4.
