<div align="center">

<img src="docs/logo.png" alt="GCP Bar logo" width="96" />

# GCP Bar

**A lightweight, native macOS menu bar monitor for Google Cloud spending, credits, Compute Engine usage, and local Claude, Codex and Antigravity quotas.**

[![CI](https://github.com/antonL95/gcp-bar/actions/workflows/ci.yml/badge.svg)](https://github.com/antonL95/gcp-bar/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/antonL95/gcp-bar?display_name=tag)](https://github.com/antonL95/gcp-bar/releases/latest)
[![Platform](https://img.shields.io/badge/macOS-13%2B-black?logo=apple)](https://github.com/antonL95/gcp-bar/releases)
[![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

</div>

<p align="center">
  <img src="docs/screenshots/popover-dark.png" alt="GCP Bar dark mode popover showing credits and projects" width="320" />
  <img src="docs/screenshots/popover-light.png" alt="GCP Bar light mode popover showing spend by service" width="320" />
</p>

<p align="center">
  <img src="docs/screenshots/settings.png" alt="GCP Bar settings window" width="420" />
</p>

---

## Why GCP Bar

Keeping track of Google Cloud spend usually means opening the GCP Console or running ad hoc shell scripts. GCP Bar sits quietly in your macOS menu bar and gives you an instant view of what you have spent this month, how much your credits are covering, what you actually owe in real money, and which Compute Engine VMs are running right now.

Built in pure Swift and SwiftUI with zero third party dependencies and a native macOS Liquid Glass popover.

## Features

- **Real money vs. credits breakdown:** Displays **Billed (real money)**, **Gross usage**, and **Credits applied** across your entire GCP billing account, plus a breakdown of individual credits by name (such as Google AI subscription monthly credits and Free Tier).
- **Per project and per service views:** Toggle between **By Project** (with expandable service lists and account level credits) and **By Service** (with usage quantities and automatic grouping of small tail services into Other).
- **Automatic BigQuery discovery:** Scans your accessible BigQuery projects for `gcp_billing_export_v1_*` or `gcp_billing_export_resource_v1_*` tables automatically, so you do not have to copy and paste table names manually.
- **Monthly and one time credits tracker:** Optionally track a monthly recurring credit allowance (such as `$10/mo` or `$100/mo` AI subscription credits) or a one time grant (such as a `$300` free trial) with a live progress bar.
- **Live Compute Engine monitoring:** Works out of the box even before BigQuery Billing Export is enabled. Shows active VMs (machine type, zone, uptime), monthly VM minutes (with a 60 second minimum per VM and optional VM name prefix filter), and estimated Compute cost.
- **Weekly remaining** appears beside the cloud icon in narrow columns. Read the number under C for Claude, X for Codex and G for Gemini as the percentage left this week. Missing weekly windows take no space. The popover shows session and model limits, reset information and the running VM count in Compute Engine.
- **Current month spend** comes first when net billing exceeds `0.005`. The billing currency symbol sits above the rounded whole amount. Small charges that round to zero show `<1`, and large amounts use compact notation such as `1.2k`. If billing is unavailable, `~$` marks a Compute estimate. With no columns, the menu shows the formatted amount or `GCP`. Browsing earlier months leaves the menu on the current month.
- **No periodic re login:** Supports both auto discovered `gcloud` CLI configurations and read only Service Account JSON keys imported securely into the macOS Keychain.
- **Native macOS UX:** Left click the menu bar icon for the popover, right click for a native menu (Refresh, Settings, Billing Console, Quit), browse previous months while the menu bar stays pinned to the current UTC month, and enable Launch at Login.

## Installation

### Download DMG (recommended)

1. Download the latest `GCPBar-vX.Y.Z.dmg` from [GitHub Releases](https://github.com/antonL95/gcp-bar/releases/latest).
2. Open the `.dmg` and drag **GCP Bar** into **Applications**.
3. Launch **GCP Bar** from Applications.

> **Note on unsigned or fork builds:** Official releases signed with an Apple Developer ID open without warnings. If you install an unsigned build from a fork, clear the quarantine attribute once and open the app again:
> ```bash
> xattr -cr /Applications/GCPBar.app
> open /Applications/GCPBar.app
> ```

### Build from source

Requires macOS 13 (Ventura) or later and Swift 6 / Xcode.

```bash
git clone https://github.com/antonL95/gcp-bar.git
cd gcp-bar
swift test
./scripts/package-dmg.sh 0.1.0
open dist/GCPBar-0.1.0.dmg
```

## Setup

### 1. Authentication

GCP Bar supports two authentication methods and lets you switch between profiles directly from the popover:

#### Option A: Service Account JSON key (recommended, never expires)

1. In Google Cloud Console, create a Service Account (for example, `gcp-bar-reader`).
2. Grant read only IAM roles:
   - `roles/compute.viewer` (live VMs and monthly Compute Engine operations)
   - `roles/bigquery.jobUser` on the project running BigQuery queries (for Billing Export)
   - `roles/bigquery.dataViewer` on the BigQuery Billing Export dataset (for Billing Export)
3. Download a JSON key for that Service Account.
4. Open **GCP Bar > Settings > Profile**, click **Add Service Account Profile...** (or **Attach Service Account Key...** on an existing `gcloud` profile), and select the JSON file.
5. GCP Bar imports the key into your macOS Keychain. You can delete the downloaded JSON file afterward.

#### Option B: Existing `gcloud` CLI configurations

GCP Bar automatically discovers named configurations in `~/.config/gcloud/configurations/config_*` and mints short lived tokens via `gcloud auth print-access-token`. If your `gcloud` session expires, GCP Bar provides a one click button to copy the exact `gcloud auth login --configuration=...` command.

### 2. Enable BigQuery Billing Export

GCP does not expose a direct REST API for current month dollar spend across all services. To see actual billed spend, gross usage, and credits:

1. Open **Billing > Billing export** in the [Google Cloud Console](https://console.cloud.google.com/billing/export).
2. Enable **Standard usage cost** export to a BigQuery dataset (Detailed usage cost is also supported).
3. Wait a few hours for GCP to create the table and populate initial rows.
4. Click Refresh in GCP Bar. The export table is discovered automatically.

Queries filter by `invoice.month` and prune partitions on `_PARTITIONTIME`, keeping query scan volume minimal and well inside BigQuery's 1 TB monthly free tier.

### 3. Optional Credits Tracker

GCP does not expose remaining promotional or AI subscription credit balances via API. To track remaining credits visually:

1. Open **Settings > Profile > Credits Tracker**.
2. Choose **Monthly** (for recurring AI subscription credits such as `$10/mo` or `$100/mo`) or **One-time** (for a multi month grant with a `YYYY-MM-DD` start date).
3. Save. GCP Bar subtracts applied promotional credits from your allowance and shows what remains before real money billing starts.

### 4. Optional local quotas

Sign in with each CLI you use. Claude and Codex need an account with subscription limits. You can see quotas even without a Google Cloud profile.

1. Claude runs `claude -p "/usage" --output-format json --no-session-persistence --strict-mcp-config --settings '{"disableAllHooks":true}'` with input closed. GCP Bar accepts only a local usage result reporting zero turns. This check happens after the command runs. If the CLI reports a nonzero turn count, automatic Claude checks pause until you choose Refresh Now. The app never tries another prompt. Reset text appears as printed by the CLI.
2. Codex runs `codex app-server --stdio` and requests `account/rateLimits/read`. The card shows the reported windows, reset countdowns when available and any available credits without assuming a currency. A window with no duration appears as Limit and does not count toward weekly remaining.
3. Antigravity runs `agy usage --json` and shows model groups with reset countdowns.

In **Settings > General**, set an optional custom executable path for each tool. GCP Bar tries that path first, then searches `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin` in order. **Quota refresh** defaults to five minutes for all three tools. Missing tools stay hidden. If a check fails, the card marks the last reading as stale or shows an error if there is no previous reading. Only Google Cloud errors change the menu icon.

## Privacy and Security

- **Strictly read only:** GCP Bar never creates, modifies, stops, or deletes any GCP resource.
- **No plaintext secrets:** Imported Service Account keys are stored in the macOS Keychain (`kSecAttrAccessibleAfterFirstUnlock`), never in `UserDefaults` or log files. OAuth access tokens stay in memory only.
- **Local Compute history:** VM names, zones and run times stay on this Mac so monthly totals survive Google Cloud's short operation retention window. Totals are complete only from the first run and while the app runs at least every few days.
- **Zero telemetry.** GCP Bar sends no analytics. It contacts Google Cloud for monitoring and GitHub for update checks. Quota commands run locally and may contact their providers. Each CLI manages its own sign in and credentials.

## License

MIT. See [LICENSE](LICENSE).
