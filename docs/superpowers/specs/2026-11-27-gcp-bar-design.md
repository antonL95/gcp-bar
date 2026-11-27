# GCP Bar Design Document

Working name: **GCP Bar** (proposed repository path: `~/Developer/gcp-bar`).

## Intent and Why

The goal is a small, open-source macOS menu bar application that gives a glanceable view of monthly Google Cloud Platform (GCP) spend and usage. It is inspired by the local CLI script `~/Developer/gcp-runners/scripts/usage.sh`, which estimates monthly Spot VM spend from Compute Engine operations, and generalizes that idea into a native GUI tool useful for any GCP user.

GCP does not expose a simple REST API for current month dollar spend without BigQuery Billing Export. At the same time, many users want immediate visibility into running VMs and monthly VM usage without waiting on billing export lag or setup. Combining both into a single lightweight menu bar app solves both needs: authoritative monthly spend across the entire billing account when BigQuery Billing Export is configured, and live Compute Engine activity plus estimated VM cost out of the box.

## Goals

- Provide a compact macOS menu bar readout showing current month GCP spend and active VM count.
- Support a hybrid data model per profile:
  - **Actual spend and usage via BigQuery Billing Export** (optional): net monthly spend (gross cost plus credits) across the **entire billing account** (matching the GCP Billing Console invoice, including account-level credits where `project.id` is null), broken down **per project** and **per service** with usage quantities for the selected calendar month (UTC).
  - **Live Compute Engine monitoring** (always available for the active profile's project): active VM count, list of currently running instances (name, zone, machine type, uptime), monthly VM minutes across completed and active VMs, and estimated Compute cost using a configurable hourly rate.
- Support a single active profile at a time, selectable from discovered `gcloud` CLI named configurations (`~/.config/gcloud/configurations/config_*`) or manually added Service Account profiles.
- Support both `gcloud` CLI authentication and Service Account JSON key authentication (so users do not have to re-authenticate periodically).
- Allow browsing the current month and previous calendar months from the popover.
- Refresh automatically on a configurable background interval, plus on-demand manual refresh.
- Ship as a clean, well-documented open-source project (MIT license, README with BigQuery Billing Export and read-only Service Account setup guides, unit tests, and CI).

## Non-Goals (v1)

- Monitoring or aggregating multiple profiles simultaneously.
- Budget threshold alerts or macOS user notifications.
- Built-in Google OAuth browser sign-in flow (avoids Google OAuth app verification for restricted `cloud-platform` scopes).
- Mutating GCP resources (the app is strictly read-only; no starting, stopping, or deleting VMs).
- Cross-platform support (macOS only).
- Forecasting, anomaly detection, or complex historical charts.

## Anti-Goals

- Heavy memory or CPU usage (no Electron, no embedded webview).
- Querying BigQuery frequently or broadly enough to incur meaningful BigQuery costs. Queries must filter by `invoice.month` and prune partitions so each refresh scans minimal data and stays well inside BigQuery's free tier.
- Logging or persisting GCP access tokens or Service Account private keys in plain text files or `UserDefaults`. Access tokens stay in memory only, and imported Service Account JSON keys are stored in the macOS Keychain.
- Breaking completely when BigQuery Billing Export is not configured. Compute-only mode must work cleanly with a non-intrusive hint to connect BigQuery in Settings.
- Hardcoding any personal GCP project IDs, billing datasets, or account emails in the repository.

## Constraints

- **Platform:** macOS 13 (Ventura) or later, supporting both Apple Silicon and Intel, using SwiftUI `MenuBarExtra(.window)`.
- **Stack:** Pure Swift and SwiftUI, built with Xcode / Swift Package Manager, with zero third-party dependencies unless clearly justified.
- **Auth and `gcloud` discovery:**
  - **Service Account JSON:** Users can import a Service Account JSON key file in Settings (creating a named profile or attaching it to an existing profile). The JSON key material is stored in the macOS Keychain (never in `UserDefaults` or plain text app data), and the app mints short-lived OAuth2 bearer tokens directly via RS256-signed JWT assertions exchanged at `https://oauth2.googleapis.com/token`. *(Design call: Keychain import rather than reading a loose file path on disk, so users can delete the downloaded JSON file safely.)*
  - **`gcloud` CLI:** GUI apps launched from Finder or LaunchServices do not inherit shell `PATH`. The app must locate `gcloud` across standard install paths (`/opt/homebrew/bin/gcloud`, `/usr/local/bin/gcloud`, `~/google-cloud-sdk/bin/gcloud`) and allow a custom path override in Settings, minting tokens via `gcloud auth print-access-token --configuration=<name>`.
- **Direct GCP REST APIs:** Using the minted bearer token, the app calls GCP REST endpoints directly over HTTPS using `URLSession`:
  - BigQuery Jobs Query API (`POST https://bigquery.googleapis.com/bigquery/v2/projects/{projectId}/queries`)
  - Compute Engine API (`GET https://compute.googleapis.com/compute/v1/projects/{projectId}/aggregated/instances` and `GET https://compute.googleapis.com/compute/v1/projects/{projectId}/aggregated/operations`)
- **Required GCP permissions (read-only):**
  - Compute: `compute.instances.list` and `compute.zoneOperations.list` (covered by `roles/compute.viewer`).
  - BigQuery (when configured): `bigquery.jobs.create` on the query project and `bigquery.tables.getData` on the billing export table.

## Approaches Considered

1. **Native Swift / SwiftUI (`MenuBarExtra`) + direct GCP REST APIs (Chosen)**
   - Uses SwiftUI `MenuBarExtra`, discovers `~/.config/gcloud/configurations/` and supports imported Service Account JSON keys (stored in macOS Keychain), mints short-lived tokens, and calls BigQuery and Compute Engine REST APIs directly via `URLSession`.
   - Trade-offs: Native macOS look and feel, small memory footprint (~15 to 30 MB), fast polling, easy unit testing with mocked HTTP responses, and clean distribution as a `.dmg` or Homebrew Cask. macOS only, which matches the goal.
2. **Native Swift / SwiftUI wrapping `gcloud` and `bq` CLI commands**
   - Same SwiftUI UI, but shells out to `gcloud` and `bq` on every refresh.
   - Trade-offs: Slightly less HTTP/auth code, but slow Python startup on every poll, requires `bq` on `PATH`, and brittle output parsing across CLI versions.
3. **Wails or Tauri (Go/Rust backend + web UI popover)**
   - Cross-platform tray app with an HTML/CSS popover.
   - Trade-offs: Potential Linux/Windows support later, but heavier webview memory footprint, requires a Node/frontend build toolchain, and feels less native in the macOS menu bar.

Approach 1 was chosen for native macOS performance, simplicity, testability, and zero OAuth verification overhead.

## Decided Behavior and UX

### Menu Bar Label
- Always stays pinned to the **current UTC month** and live active VMs, even when the user switches the popover to inspect a previous month. *(Design call)*
- When BigQuery Billing Export is configured for the active profile: displays actual current month net spend across the billing account (e.g. `$14.32`).
- When BigQuery is not configured (Compute-only mode): displays estimated current month Compute cost with an approximate prefix (e.g. `~$0.14`).
- When one or more VMs are currently running: appends the active VM count (e.g. `$14.32 · 2 VMs`).
- Shows a subtle loading or warning indicator when refreshing or when authentication needs attention.

### Popover Structure
- **Header:** Active profile dropdown (lists discovered `gcloud` configurations plus manually added Service Account profiles), month selector (`YYYY-MM`, defaults to current UTC month), manual refresh button, and Settings button.
- **Monthly Spend and Usage section (BigQuery):**
  - Displays total net spend across the entire billing account for the selected month (gross cost plus credits) and currency returned by BigQuery.
  - Provides a **By Project** breakdown (default) and a **By Service** breakdown (segmented toggle in the section header). *(Design call)*
    - **By Project:** lists each GCP project sorted by net spend descending, with expandable or inline service sub-rows and a dedicated row for account-level credits/adjustments (`project.id IS NULL`) when non-zero.
    - **By Service:** lists services across the account sorted by net spend descending, with primary usage quantity and unit (e.g. hours, GiB-months, requests), grouping long-tail tiny services into "Other" when appropriate.
  - If BigQuery export is not configured for the active profile, displays a compact inline prompt to configure a BigQuery Billing Export table in Settings.
- **Live Compute section (active profile's project):**
  - Displays active VM count and a compact list of currently running instances (name, zone, machine type, uptime). Running instances always reflect live state regardless of which month is selected in the popover.
  - Displays selected month's completed VM count, active VM count (for the current month), total VM minutes (with a 60-second minimum per VM, matching `usage.sh`), and estimated Compute cost using the profile's configured hourly rate.
- **Footer:** Last-refreshed relative timestamp, a link to open the GCP Billing Console in the default browser, and Quit.

### Profile Configuration and Settings
- **Auto-discovery and manual profiles:**
  - Scans `~/.config/gcloud/configurations/config_*` and parses `[core]` `project` and `account` so users can immediately select an existing `gcloud` configuration without re-entering project details.
  - Allows adding standalone profiles in Settings by importing a Service Account JSON key (reading `project_id` and `client_email` automatically from the JSON and storing the private key material in macOS Keychain), or attaching a Service Account key to an existing profile so it never prompts for re-login.
- **Per-profile settings** (non-secret metadata persisted locally in `UserDefaults` or Application Support JSON; Service Account key material stored in macOS Keychain):
  - Auth mode: `gcloud` configuration or imported Service Account JSON key (Keychain reference).
  - BigQuery Billing Export table reference (`project.dataset.table`, supporting both Standard and Detailed billing export schemas) and optional BigQuery query project ID (defaults to the profile's `project`).
  - Optional VM name prefix filter (blank includes all VMs; e.g. `ghr-` tracks only ephemeral GitHub runner VMs).
  - Estimated hourly rate in USD for Compute cost estimates (defaults to `$0.059`, editable per profile).
- **Global settings:**
  - Refresh intervals (default 15 minutes for BigQuery and 5 minutes for Compute).
  - Launch at login toggle (`SMAppService.mainApp`).
  - Optional custom `gcloud` binary path override.

### Error Handling and Auth States
- Compute and BigQuery fetches are independent: an error in one section (such as a missing BigQuery table or 403 permission error) displays inline in that section without blocking the other.
- Expired `gcloud` credentials display an inline "Re-authentication required" state with a one-click copy button for `gcloud auth login --configuration=<name>`.
- Invalid or revoked Service Account keys display an inline auth error with a shortcut to Settings to replace or remove the key.
- Network errors retain the last successful snapshot with a stale-data indicator rather than wiping the UI.

## What's Left to the Builder

- **Project structure:** Choose the cleanest SwiftPM / Xcode project layout (for example, a SwiftPM core library for models, config parsing, auth, and API clients tested via `swift test`, paired with a thin macOS app target).
- **Service Account JWT signing and Keychain:** Implement PKCS#8 PEM key parsing for `Security.framework` (`SecKeyCreateWithData`), RS256 JWT assertion signing, OAuth2 token exchange/caching, and macOS Keychain storage.
- **BigQuery SQL and schema handling:** Write the exact parameterized/safe SQL queries for GCP Standard and Detailed Billing Export tables (`invoice.month`, `project.id`, `project.name`, `service.description`, `cost`, `credits`, `usage.amount`, `usage.unit`, currency), including partition pruning to minimize scanned bytes.
- **Compute operations calculation:** Handle pagination across `aggregated/operations`, pairing `insert` and `delete` operations per instance, edge cases such as VMs created before the start of the selected month or still running across month boundaries, and Compute Engine operation retention limits.
- **Visual design and polish:** Exact SwiftUI spacing, typography, SF Symbols, light/dark mode styling, and Settings window layout.
- **Open-source packaging:** License file (MIT), README with setup instructions (BigQuery Billing Export and least-privilege Service Account setup), GitHub Actions workflow (`swift test` on macOS runner), and release packaging script (DMG / Homebrew Cask template).
