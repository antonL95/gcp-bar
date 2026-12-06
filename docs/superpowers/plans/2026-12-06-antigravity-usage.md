# Local Antigravity Usage Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fetch local Antigravity quota via `agy usage --json`, display Gemini remaining percentages in the menu bar whenever net GCP spend is `$0.00`, and render all model groups with reset countdowns in the popover.

**Architecture:** Add `AntigravityModels` and `AntigravityUsageClient` (backed by `ProcessRunning`) in `GCPBarCore`, wire polling and menu bar fallback into `MonitorStore` alongside `GlobalSettings` options, and add `AntigravitySectionView` to the SwiftUI popover and `SettingsView`.

**Tech Stack:** Swift 6, SwiftUI, AppKit, Foundation `Process`, XCTest.

**Spec:** `docs/superpowers/specs/2026-12-06-antigravity-usage-design.md`

## Global Constraints

- macOS 13+, Swift 6, zero third-party dependencies.
- Keep business logic, parsing, and polling in `GCPBarCore` and UI views in `GCPBar`.
- Do not write prose code comments anywhere in Swift source files.
- Keep `GlobalSettings` decoding backward-compatible with previously stored preferences.
- Hide the Antigravity UI and keep existing menu bar behavior unchanged when `agy` is not installed.

## Review Focus

- `agy` binary missing on the machine: client throws `.cliNotFound`, store sets `.unconfigured`, menu bar keeps `$0.00` or `GCP`, `menuBarNeedsAttention` stays `false`, popover hides the card.
- Disabled 5-hour bucket with omitted `reset_time` (and Gemini 5-hour disabled): decoding succeeds and Gemini menu bar label falls back to `W <pct>%`.
- Transient `agy` failure (non-zero exit, timeout, invalid JSON) after a successful load: store transitions to `.stale` preserving previous data, and `menuBarNeedsAttention` stays `false`.
- Credit-covered `$0.00` net spend (`grossCost > 0`, `totalNetCost == 0`) vs. `$0.01` net spend: menu bar shows Gemini quota at `$0.00` net and switches to `$0.01` once `totalNetCost > 0.005`.
- Past `reset_time` or fractional-second ISO-8601 timestamp: decoder parses fractional seconds and formatter returns `"resets soon"` with no negative intervals.

---

### Task 1: Antigravity Models and Reset Formatter

**Files:**
- Create: `Sources/GCPBarCore/Models/AntigravityModels.swift`
- Test: `Tests/GCPBarCoreTests/AntigravityModelsTests.swift`

**Interfaces:**
- Produces:
  - `public enum AntigravityQuotaWindow: Hashable, Codable, Sendable` (`case fiveHour`, `case weekly`, `case other(String)`)
  - `public struct AntigravityQuotaBucket: Identifiable, Equatable, Codable, Sendable` (`id`, `name`, `description`, `window`, `remainingFraction`, `resetTime`, `isDisabled`, `remainingPercent`)
  - `public struct AntigravityQuotaGroup: Identifiable, Equatable, Codable, Sendable` (`id`, `name`, `description`, `buckets`, `fiveHourBucket`, `weeklyBucket`)
  - `public struct AntigravityUsageSnapshot: Equatable, Codable, Sendable` (`description`, `groups`, `fetchedAt`, `geminiGroup`, `menuBarLabel`)
  - `public enum AntigravityResetFormatter` with `public static func format(resetTime: Date, now: Date, timeZone: TimeZone = .current, locale: Locale = Locale(identifier: "en_US_POSIX")) -> String`

- [ ] **Step 1: Write failing tests in `Tests/GCPBarCoreTests/AntigravityModelsTests.swift`**

Write tests verifying:
- `testMenuBarLabelUsesGeminiFiveHourAndWeeklyRemaining`: snapshot with Gemini (5h `0.794`, weekly `0.684`) and Claude/GPT (weekly `0.0`, 5h disabled) produces `"5h 79% · W 68%"`.
- `testMenuBarLabelOmitsDisabledFiveHourBucket`: Gemini 5h disabled (`isDisabled: true`), weekly `0.0` produces `"W 0%"`.
- `testRemainingPercentClampsOutOfRangeValues`: `-0.2` -> `0`, `1.4` -> `100`.
- `testResetFormatterFormatsMinutesHoursDaysAndPast`:
  - 45 minutes ahead -> `"resets in 45m (13:05)"` (fixed UTC clock + UTC timezone)
  - 1h 31m ahead -> `"resets in 1h 31m (13:51)"`
  - 6d 10h ahead -> `"resets in 6d 10h (Dec 12, 22:20)"`
  - past timestamp -> `"resets soon"`

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter AntigravityModelsTests`
Expected: FAIL because `AntigravityModels` types do not exist yet.

- [ ] **Step 3: Implement `Sources/GCPBarCore/Models/AntigravityModels.swift`**

Implement the structs, enum, `geminiGroup` lookup (case-insensitive `"gemini"` match on group name or bucket id prefix `"gemini-"`), `menuBarLabel`, and `AntigravityResetFormatter.format`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter AntigravityModelsTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/GCPBarCore/Models/AntigravityModels.swift Tests/GCPBarCoreTests/AntigravityModelsTests.swift
git commit -m "feat: add Antigravity quota models and reset formatter"
```

---

### Task 2: Antigravity CLI Usage Client

**Files:**
- Create: `Sources/GCPBarCore/Clients/AntigravityUsageClient.swift`
- Test: `Tests/GCPBarCoreTests/AntigravityUsageClientTests.swift`

**Interfaces:**
- Consumes: `ProcessRunning`, `ProcessOutput`, `ProcessRunnerError` from `AccessTokenProvider.swift`; `AntigravityUsageSnapshot`, `AntigravityQuotaGroup`, `AntigravityQuotaBucket`, `AntigravityQuotaWindow` from Task 1.
- Produces:
  - `public enum AntigravityUsageError: Error, Equatable, Sendable` (`cliNotFound`, `commandFailed(String)`, `invalidOutput(String)`, `timedOut(seconds: TimeInterval)`)
  - `public protocol AntigravityUsageFetching: Sendable` with `func fetchUsage(now: Date) async throws -> AntigravityUsageSnapshot`
  - `public struct AntigravityUsageClient: AntigravityUsageFetching` with `public static func resolveAgyPath(customPath: String?, fileManager: FileManager = .default) -> String?`

- [ ] **Step 1: Write failing tests in `Tests/GCPBarCoreTests/AntigravityUsageClientTests.swift`**

Write tests using a stub `ProcessRunning` verifying:
- `testParsesValidAgyUsageJSONWithDisabledBucketAndFractionalSeconds`: decodes full `agy usage --json` payload (both Gemini Models and Claude and GPT models, including omitted `reset_time` on `3p-5h` and a fractional-second ISO-8601 `reset_time`), asserts arguments `["usage", "--json"]`, bucket percentages, disabled flag, and parsed dates.
- `testThrowsCLINotFoundWhenExecutablePathIsNil`: returns `nil` from `executablePathProvider`, expects `AntigravityUsageError.cliNotFound`.
- `testThrowsCommandFailedOnNonZeroExit`: exit code `1` with stderr message throws `.commandFailed`.
- `testThrowsInvalidOutputOnMalformedJSON`: non-JSON stdout throws `.invalidOutput`.
- `testMapsProcessTimeoutToTimedOutError`: stub throws `ProcessRunnerError.timedOut(seconds: 30)`, expects `AntigravityUsageError.timedOut(seconds: 30)`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter AntigravityUsageClientTests`
Expected: FAIL because `AntigravityUsageClient` does not exist yet.

- [ ] **Step 3: Implement `Sources/GCPBarCore/Clients/AntigravityUsageClient.swift`**

Resolve `agy` from custom path (trimmed, non-empty), `~/.local/bin/agy`, `/opt/homebrew/bin/agy`, `/usr/local/bin/agy`. Run `["usage", "--json"]`, decode the JSON envelope (`status`, `command.data.description`, `command.data.groups`), parse ISO-8601 timestamps with and without fractional seconds, and return `AntigravityUsageSnapshot`.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter AntigravityUsageClientTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/GCPBarCore/Clients/AntigravityUsageClient.swift Tests/GCPBarCoreTests/AntigravityUsageClientTests.swift
git commit -m "feat: add Antigravity CLI usage client"
```

---

### Task 3: GlobalSettings and MonitorStore Integration

**Files:**
- Modify: `Sources/GCPBarCore/Models/Profile.swift:91-120`
- Modify: `Sources/GCPBarCore/Store/MonitorStore.swift`
- Test: `Tests/GCPBarCoreTests/MonitorStoreTests.swift`
- Test: `Tests/GCPBarCoreTests/ProfileStoreTests.swift`

**Interfaces:**
- Consumes: `AntigravityUsageFetching`, `AntigravityUsageClient`, `AntigravityUsageError`, `AntigravityUsageSnapshot` from Tasks 1 and 2.
- Produces:
  - `GlobalSettings.antigravityRefreshMinutes: Int` (default `5`)
  - `GlobalSettings.customAgyPath: String?` (default `nil`)
  - `MonitorStore.antigravityUsage: SectionState<AntigravityUsageSnapshot>`
  - Updated `MonitorStore.menuBarTitle` switching between Gemini quota (when net spend `<= 0.005`) and currency spend (when net spend `> 0.005`).

- [ ] **Step 1: Write failing tests in `Tests/GCPBarCoreTests/ProfileStoreTests.swift` and `Tests/GCPBarCoreTests/MonitorStoreTests.swift`**

Add tests verifying:
- `ProfileStoreTests`: decoding legacy `GlobalSettings` JSON without `antigravityRefreshMinutes` or `customAgyPath` defaults to `5` and `nil`, and round-tripping custom values works.
- `MonitorStoreTests`:
  - `testMenuBarShowsAntigravityQuotaWhenNetSpendIsZeroIncludingCreditCoveredMonth`: `grossCost: 42.50, creditsTotal: -42.50, totalNetCost: 0.0` + Gemini `79%` / `68%` -> `menuBarTitle == "5h 79% · W 68%"`, and with 1 running VM -> `"5h 79% · W 68% · 1 VM"`.
  - `testMenuBarSwitchesToCurrencyWhenNetSpendExceedsZero`: `totalNetCost: 0.01` + Gemini loaded -> `menuBarTitle == "$0.01"`.
  - `testMissingAgySetsUnconfiguredAndKeepsCurrencyMenuBar`: `AntigravityUsageError.cliNotFound` -> `antigravityUsage == .unconfigured`, `menuBarTitle == "$0.00"`, `menuBarNeedsAttention == false`.
  - `testAntigravityTransientErrorPreservesStaleDataWithoutAttentionIcon`: first load succeeds, second throws `.commandFailed("offline")` -> `antigravityUsage` is `.stale`, `menuBarNeedsAttention == false`, `menuBarTitle` still shows Gemini quota when net spend is `$0.00`.
  - `testAntigravityRefreshesEvenWithoutGCPProfiles`: `discoveredProfilesProvider: { [] }` + Gemini loaded -> `antigravityUsage` is `.loaded` and `menuBarTitle == "5h 79% · W 68%"`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter "MonitorStoreTests|ProfileStoreTests"`
Expected: FAIL because new `GlobalSettings` fields and `MonitorStore` properties/parameters do not exist yet.

- [ ] **Step 3: Update `Sources/GCPBarCore/Models/Profile.swift` and `Sources/GCPBarCore/Store/MonitorStore.swift`**

- Add `antigravityRefreshMinutes` (default `5`) and `customAgyPath` (default `nil`) to `GlobalSettings`.
- Add `antigravityUsage`, `antigravityClient` (defaulting to `AntigravityUsageClient` reading `profileStore.loadGlobalSettings().customAgyPath`), `antigravityPollingTask`, `refreshAntigravityUsage()` called from `refreshNow()` and polling, and updated `menuBarTitle` / `isRefreshing` in `MonitorStore`.
- Keep `menuBarNeedsAttention` strictly tied to GCP failures (`currentMonthBilling.isFailed || currentMonthCompute.isFailed`).

- [ ] **Step 4: Run full core test suite**

Run: `swift test`
Expected: PASS (all existing and new tests green).

- [ ] **Step 5: Commit**

```bash
git add Sources/GCPBarCore/Models/Profile.swift Sources/GCPBarCore/Store/MonitorStore.swift Tests/GCPBarCoreTests/MonitorStoreTests.swift Tests/GCPBarCoreTests/ProfileStoreTests.swift
git commit -m "feat: integrate Antigravity quota polling and zero-spend menu bar display"
```

---

### Task 4: Antigravity Popover Card and Settings UI

**Files:**
- Create: `Sources/GCPBar/Views/AntigravitySectionView.swift`
- Modify: `Sources/GCPBar/Views/PopoverView.swift`
- Modify: `Sources/GCPBar/Views/SettingsView.swift`

**Interfaces:**
- Consumes: `MonitorStore.antigravityUsage`, `AntigravityUsageSnapshot`, `AntigravityQuotaGroup`, `AntigravityQuotaBucket`, `AntigravityResetFormatter`, `GlobalSettings.antigravityRefreshMinutes`, `GlobalSettings.customAgyPath`.

- [ ] **Step 1: Create `Sources/GCPBar/Views/AntigravitySectionView.swift`**

Implement the card view matching `BillingSectionView` and `ComputeSectionView` styling (`.modernCard()`, `Color.primary.opacity(0.045)` inner container, `.monospacedDigit()`):
- Return `EmptyView()` for `.idle` and `.unconfigured`.
- Show `.loading(previous:)`, `.loaded(snapshot)`, `.stale(snapshot, errorMessage:)`, and `.failed(errorMessage:, _)`.
- Render each `AntigravityQuotaGroup` with its `name` and bucket rows:
  - Window title (`5-hour limit`, `Weekly limit`, or bucket `name`).
  - When `isDisabled`: show `"Disabled"` badge/text and muted subtitle `"Weekly limit reached"`.
  - Otherwise: show `"\(bucket.remainingPercent)% left"` with progress bar (`green` > 25%, `orange` 1 to 25%, `red` 0%) and formatted reset subtitle via `AntigravityResetFormatter.format(resetTime:now:)`.

- [ ] **Step 2: Wire `AntigravitySectionView` into `Sources/GCPBar/Views/PopoverView.swift`**

- Place `AntigravitySectionView(state: store.antigravityUsage)` between `BillingSectionView` and `ComputeSectionView` when a profile is active.
- When `store.activeProfile == nil`, still show `AntigravitySectionView(state: store.antigravityUsage)` inside the scroll view above or below `emptyProfilesState` when `antigravityUsage` is not `.idle` or `.unconfigured`.
- Include `store.antigravityUsage.value?.fetchedAt` in `lastUpdatedDate`.
- Trigger `refreshNow()` in `.onAppear` if `currentMonthCompute` is `.idle` or `antigravityUsage` is `.idle`.

- [ ] **Step 3: Add Antigravity controls to `Sources/GCPBar/Views/SettingsView.swift`**

- Add `antigravityRefreshMinutes` stepper (`1...60`, step `1`, label `"Antigravity"`) under **Refresh Intervals**.
- Add `Custom agy Path (optional)` text field (placeholder `"~/.local/bin/agy"`) under **System**.
- Sync both in `syncFromStore()` and persist them in `saveGeneralSettings()`.

- [ ] **Step 4: Build executable and run full test suite**

Run: `swift build && swift test`
Expected: Zero warnings/errors and all tests pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/GCPBar/Views/AntigravitySectionView.swift Sources/GCPBar/Views/PopoverView.swift Sources/GCPBar/Views/SettingsView.swift
git commit -m "feat: add Antigravity quota card to popover and settings"
```
