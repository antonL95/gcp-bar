# Claude and Codex Usage in GCP Bar

## Intent and Why
GCP Bar already tracks local Antigravity quota. The same person also runs Claude Code and Codex on subscriptions with weekly limits, and wants all three visible in one place. The menu bar item must stay narrow, because a wide item gets pushed behind the overflow arrows of the macOS menu bar and the app effectively disappears.

## Goals, Non-Goals, and Anti-Goals
- **Goals:**
  - Fetch Claude Code subscription limits and Codex rate limits locally, through each tool's own CLI.
  - Show a Claude card and a Codex card in the popover, next to the Antigravity card, with every window the tool returns, percent remaining, progress bars and reset information.
  - Replace the menu bar text with a compact stacked column image that shows weekly percent remaining for Claude, Codex and Gemini.
  - Show GCP spend as one more column, only when real money is being spent.
- **Non-Goals:**
  - Five hour limits in the menu bar. They appear in the popover only.
  - The running VM count in the menu bar. It stays in the Compute Engine card.
  - Historical usage, per profile usage, token cost estimates.
  - A refactor of the billing or compute code.
- **Anti-Goals:**
  - Reading, storing or refreshing Claude or Codex credentials. No Keychain access, no private HTTP endpoints, no browser sessions.
  - Generating model turns to obtain usage numbers.
  - Error banners or warning icons for people who do not have `claude` or `codex` installed.
  - Showing a wrong number. When output cannot be parsed, show a failure state, never zero.

## Constraints
- Pure Swift and SwiftUI, zero third party dependencies, same `GCPBarCore` and `GCPBar` split as today.
- No code comments.
- Fetching and parsing live in `GCPBarCore` behind protocols, unit tested with mock process runners, like `AntigravityUsageClient`.
- A missing CLI maps to the `unconfigured` section state and hides the card.

## Approaches Considered

### Codex
1. **`codex app-server` over stdio, request `account/rateLimits/read` (Selected).** Documented JSON-RPC style protocol, structured response, about 0.65 seconds per read on this Mac, no model turn, Codex owns login and token renewal.
2. **Direct call to the private ChatGPT usage endpoint (Rejected).** GCP Bar would need to read and refresh Codex tokens.
3. **Rate limit snapshots in Codex session files (Rejected).** Stale whenever Codex is idle and mixed with private prompt history.

### Claude
1. **`claude -p "/usage" --output-format json` and parse the limit lines (Selected).** Verified on Claude Code 2.1.352: zero model turns, zero cost, about 4 seconds with hooks and MCP servers disabled. Undocumented human text, so the parser must be lenient and fail closed.
2. **Private OAuth usage endpoint with the Keychain token (Rejected).** Keychain prompts for a third party app, and Anthropic's credential rules forbid third party apps handling those tokens. GCP Bar is public.
3. **Status line helper that records limits (Rejected).** Edits the user's Claude settings, only updates during activity, no per model limits.

### Menu bar
1. **Stacked columns drawn as one image (Selected by the user).** Provider letter on top, number below.
2. **Single line text such as `C62 X80 G68` (Rejected).** About twice as wide.
3. **Mini meters without numbers (Rejected).** No exact figure without opening the popover.

## Design Decisions

### User decided
- Menu bar uses stacked columns.
- Menu bar shows weekly remaining only. Five hour limits are popover only.
- The running VM count leaves the menu bar.
- GCP spend is one more column, in the currency GCP billing reports, shown only under the existing real money condition (net spend above `0.005`).
- Data sources are the two selected approaches above.
- Planning and implementation are done by Codex agents in Solo.

### Fetching Claude usage
- Command: `claude -p "/usage" --output-format json --no-session-persistence --strict-mcp-config --settings '{"disableAllHooks":true}'`, stdin closed, a neutral working directory outside any project, bounded timeout (builder call, suggested 20 seconds).
- Resolve `claude` from an optional custom path in Settings, then `~/.local/bin/claude`, `/opt/homebrew/bin/claude`, `/usr/local/bin/claude`.
- Accept the result only when the JSON envelope has `local_command` equal to `usage` and `num_turns` equal to `0`. Anything else is a failure. Never retry with a different prompt.
- Parse lines of the `result` text that match the limit shape, for example:

  ```
  Current session: 31% used · resets Aug 25, 2:29pm (America/Los_Angeles)
  Current week (all models): 4% used · day 1 of 7 · resets Dec 25 at 3am (Europe/Prague)
  Current week (Fable): 3% used · resets Dec 25 at 3am (Europe/Prague)
  ```

  Each line gives a label, a percent used and an optional reset text. Remaining is `100 - used`, clamped to `0...100`. Segments between the percent and the reset text (such as `day 1 of 7`) are ignored. All other lines of the result (the usage insights) are ignored.
- The account used for verification returned no `Current session` line. Windows are optional. Show whatever comes back.
- Model names in `Current week (<name>)` are dynamic. Do not hardcode a list.
- Reset text is displayed as the CLI printed it. It is not parsed into a `Date` (builder call, see below).
- A result with no recognisable limit line is a failure state (for example API key users without a subscription).

### Fetching Codex usage
- Run `codex app-server --stdio`, neutral working directory, bounded timeout (suggested 10 seconds). One JSON object per line, LF terminated, no `Content-Length`, no `jsonrpc` field:

  ```json
  {"id":1,"method":"initialize","params":{"clientInfo":{"name":"gcp_bar","title":"GCP Bar","version":"<app version>"}}}
  {"method":"initialized"}
  {"id":2,"method":"account/rateLimits/read","params":{"excludeResetCreditDetails":true}}
  ```

  Wait for the `id` 1 response before sending the next two lines. Match replies by `id`, ignore notifications, then close stdin and reap the process. On an invalid params error, retry once without `params`.
- The existing `FoundationProcessRunner` sets stdin to the null device, so this needs a new injectable runner that can write to stdin and read stdout line by line.
- Resolve `codex` from an optional custom path in Settings, then `~/.local/bin/codex`, `/opt/homebrew/bin/codex`, `/usr/local/bin/codex`.
- Prefer `result.rateLimitsByLimitId["codex"]`, fall back to `result.rateLimits`.
- Identify windows by `windowDurationMins` (`300` is five hours, `10080` is weekly), never by the `primary` or `secondary` position. The account used for verification returned a weekly `primary` and no `secondary`. Other durations get an honest label derived from the duration.
- Remaining is `100 - usedPercent`, clamped. `resetsAt` is Unix seconds and may be absent.
- Show the credits balance in the card when `credits.hasCredits` is true (`balance` is a nullable string, `unlimited` a boolean). Do not attach a currency.
- An error response (logged out, API key login without a ChatGPT plan) is a failure state.

The full research, including response examples and failure modes, is in the Solo scratchpads "Research: Claude usage source" and "Research: Codex usage source" in project 40.

### Menu bar
Sketch, cloud icon first, then one column per available source:

```
☁  €    C   X   G
   12   62  80  68
```

- Column order: spend, Claude (`C`), Codex (`X`), Gemini (`G`).
- Claude number: remaining of `Current week (all models)`. Codex number: remaining of the weekly window. Gemini number: remaining of the weekly bucket of the Gemini group, as today.
- A source with no weekly value (CLI missing, failed with no previous value, no weekly window) takes no space.
- Spend column: appears only when net spend is above `0.005`. Top row is the currency symbol of the billing currency, bottom row the amount in whole units. When billing is unavailable and the compute estimate is used, the top row is `~$`, matching today's `~` prefix.
- No percent signs, no separators, no VM count.
- When no column is available, fall back to today's text behaviour (`GCP`, or the formatted amount).
- The warning icon rule is unchanged: GCP failures only. A Claude or Codex failure never changes the icon.
- Decide the column content in `GCPBarCore` as testable data (a list of label and value pairs). Draw it in `StatusBarController`.

### Popover and Settings
- Order of cards: Billing, Claude, Codex, Antigravity, Compute Engine. Without an active profile: Claude, Codex, Antigravity, then the empty profiles state.
- Each card follows the Antigravity card: one row per window with name, percent remaining, colour coded progress bar and reset information, plus loading, stale and failed states.
- Settings, General tab: optional custom path for `claude` and for `codex`, next to the existing `agy` path.

## Builder Calls (not decided by the user, open to correction)
- One shared refresh interval for all three quota sources. The existing `antigravityRefreshMinutes` setting keeps its storage key for backward compatibility and is relabelled in Settings so it clearly covers Claude, Codex and Antigravity.
- Claude reset text is shown verbatim instead of being parsed into a date, because the format has no year, a variable time format and a named time zone.
- Low quota colouring in the menu bar columns reuses the thresholds of the Antigravity card progress bars, if it can be done while keeping correct rendering in light and dark menu bars. If not, the columns stay monochrome.
- Large spend amounts are abbreviated so the column stays about two to four characters wide (for example `1.2k`).
- Whether Claude, Codex and Antigravity share provider neutral quota types or keep separate models is left to the builder. Prefer the smaller change. Do not rename existing Antigravity types only for symmetry.
- Each source gets its own generation counter and polling task, following the race guards already in `refreshAntigravityUsage`.

## Left to the Builder
- Exact drawing metrics and fonts of the column image, within the width goal: three quota columns should be no wider than today's `5h 79% · W 68%` text.
- Timeouts, backoff after repeated failures, and how the Codex stdio runner is structured.
- README updates for the new cards, menu bar layout and settings.
