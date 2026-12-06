# Local Antigravity Usage in GCP Bar

## Intent and Why
Track local Antigravity quota (5-hour and weekly limits with next reset times) directly in GCP Bar. When real-money GCP spend for the current month is `$0.00` (including months covered by credits), surface Gemini quota remaining in the menu bar instead of `$0.00`. When real-money spend rises above `$0.00`, return the menu bar to showing dollar spend while keeping Antigravity usage visible inside the popover.

## Goals, Non-Goals, and Anti-Goals
- **Goals:**
  - Fetch local Antigravity quota via `agy usage --json` through `ProcessRunning`.
  - Show Gemini remaining percentages (`5h 79% · W 68%`) in the menu bar when net GCP spend is `$0.00` (preserving the `· N VMs` suffix when VMs are running).
  - Show a dedicated Antigravity Quota card in the popover between Billing and Compute Engine, displaying all returned model groups (Gemini Models, Claude and GPT models), remaining percentages, color-coded progress bars, disabled state, and reset countdowns with local timestamps.
  - Refresh on a dedicated polling timer (default 5 minutes, configurable in Settings > General) and on manual Refresh Now.
  - Support an optional custom `agy` binary path in Settings > General.
- **Non-Goals:**
  - Per-profile or historical-month Antigravity usage (quota is local to the machine and always reflects current state).
  - Direct calls to Antigravity backend APIs or reading internal CLI caches.
- **Anti-Goals:**
  - Showing error banners or warning icons to GCP Bar users who do not have `agy` installed. When `agy` is missing, hide the Antigravity card and keep existing menu bar behavior unchanged.

## Constraints
- Pure Swift and SwiftUI with zero third-party dependencies, matching existing `GCPBarCore` / `GCPBar` separation.
- No code comments (follow repository and user Swift style).
- Must degrade cleanly on machines without `agy` installed.

## Approaches Considered
1. **Invoke `agy usage --json` via `ProcessRunning` (Selected):** Reuses the existing `FoundationProcessRunner` pattern from `GCloudTokenProvider`, relies on the CLI's structured JSON contract, inherits `agy`'s own authentication, and is unit-testable with a mock `ProcessRunning`.
2. **Read local Antigravity files or call internal backend endpoints (Rejected):** Quota is served from Google's backend behind `agy`'s internal auth. Reverse-engineering internal storage or endpoints would be brittle across CLI updates.

## Design Decisions
- **User-decided:**
  - Menu bar displays remaining percentages for Gemini only (`5h X% · W Y%`, or `W Y%` when 5h is disabled).
  - "Spend is 0" means net (real-money) spend is `<= $0.005` (credit-covered `$0.00` months still show Antigravity in the bar). Once net spend exceeds `$0.005`, the menu bar switches to dollar spend.
  - Popover displays both Gemini Models and Claude and GPT models with 5-hour and weekly limits and next reset times.
- **Builder calls:**
  - Place the Antigravity card between Billing and Compute Engine in a fixed order.
  - Resolve `agy` from custom path (if set), then `~/.local/bin/agy`, `/opt/homebrew/bin/agy`, `/usr/local/bin/agy`.
  - Keep `menuBarNeedsAttention` driven by GCP failures only so an `agy` failure does not override the GCP status icon.
  - Default Antigravity refresh interval to 5 minutes in `GlobalSettings` (backward-compatible decoding).
  - Format reset times with a compact relative countdown plus local time (e.g., `resets in 1h 31m (13:51)` when under 24 hours, or `resets in 6d 10h (Dec 12, 22:51)` when 24 hours or more).
