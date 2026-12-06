<div align="center">

<img src="docs/logo.png" alt="GCP Bar logo" width="96" />

# GCP Bar

**A lightweight, native macOS menu bar monitor for Google Cloud spending, credits, Compute Engine usage, and local Antigravity quota.**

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
- **Local Antigravity quota tracking:** Automatically reads local 5 hour and weekly quota from `agy usage --json` when the `agy` CLI is installed, showing all model groups with live reset countdowns in the popover. Whenever real money GCP spend is `$0.00` (including credit covered months), Gemini remaining quota appears in the menu bar and switches back to dollar spend as soon as real money billing starts. If `agy` is not installed, the section stays hidden.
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

### 4. Optional Antigravity Quota

If you use Antigravity locally, GCP Bar checks for the `agy` binary in `~/.local/bin/agy`, `/opt/homebrew/bin/agy`, and `/usr/local/bin/agy`. You can also set a custom `agy` path and refresh interval (default 5 minutes) under **Settings > General**. When `agy` is not installed, GCP Bar hides the Antigravity card and keeps standard GCP menu bar behavior.

## Privacy and Security

- **Strictly read only:** GCP Bar never creates, modifies, stops, or deletes any GCP resource.
- **No plaintext secrets:** Imported Service Account keys are stored in the macOS Keychain (`kSecAttrAccessibleAfterFirstUnlock`), never in `UserDefaults` or log files. OAuth access tokens stay in memory only.
- **Zero telemetry:** GCP Bar connects only to Google Cloud APIs (`oauth2.googleapis.com`, `bigquery.googleapis.com`, and `compute.googleapis.com`) and, when installed, runs `agy usage --json` locally.

## License

MIT. See [LICENSE](LICENSE).
