# GCP Bar

A lightweight, native macOS menu bar application for monitoring monthly Google Cloud Platform (GCP) spend and Compute Engine usage.

## Features

- **Whole account monthly spend via BigQuery Billing Export:** Shows gross usage, credits applied, and net billed spend (real money) across your entire GCP billing account, with a toggle between **By Project** (including account level credits and expandable service rows) and **By Service** (with usage quantities).
- **Optional remaining credits tracker:** Enter your starting credit grant amount and grant start date in Profile Settings to estimate remaining credits by subtracting credits applied in BigQuery since that date.
- **Live Compute Engine monitoring:** Works out of the box even before BigQuery Billing Export is configured. Displays currently running VMs, monthly VM minutes (with a 60 second minimum per VM and optional VM name prefix filter), and estimated monthly Compute cost.
- **No periodic re-login with Service Account keys:** Supports both auto discovered `gcloud` CLI configurations and imported read only Service Account JSON keys (stored in macOS Keychain, never in `UserDefaults`).
- **Month browsing with pinned menu bar:** Switch to previous calendar months in the popover while keeping the menu bar pinned to the current UTC month and live active VMs.
- **Native macOS app:** Pure Swift and SwiftUI (`MenuBarExtra`, macOS 13+), low memory footprint, and zero third party dependencies.

## Requirements

- macOS 13 (Ventura) or later
- Swift 6 / Xcode (when building from source)
- Either a read only GCP Service Account JSON key (recommended) or the `gcloud` CLI

## Build and Run

```bash
git clone https://github.com/antonL95/gcp-bar.git
cd gcp-bar
swift test
./scripts/bundle-app.sh
open dist/GCPBar.app
```

To install into Applications:

```bash
cp -R dist/GCPBar.app /Applications/
```

## Setup

### 1. Authentication (Service Account recommended)

To avoid periodic `gcloud` session expiry, create a read only Service Account in GCP:

1. Create a Service Account in your GCP project (for example, `gcp-bar-reader`).
2. Grant only the read only roles you need:
   - `roles/compute.viewer` (for live VMs and monthly Compute Engine operations)
   - `roles/bigquery.jobUser` on the project that runs BigQuery queries (optional, for Billing Export)
   - `roles/bigquery.dataViewer` on the BigQuery Billing Export dataset (optional, for Billing Export)
3. Download a JSON key for the Service Account.
4. Open GCP Bar Settings, click **Add Service Account Profile...** (or **Attach Service Account Key...** on an existing `gcloud` profile), and select the JSON file.
5. GCP Bar imports the key into macOS Keychain. You can delete the downloaded JSON file afterward.

If you prefer `gcloud` CLI authentication, GCP Bar automatically discovers named configurations in `~/.config/gcloud/configurations/config_*`.

### 2. BigQuery Billing Export (optional)

GCP does not expose a direct REST endpoint for current month dollar spend across all services. To see actual billed spend:

1. Open **Billing > Billing export** in the Google Cloud Console.
2. Enable **Standard usage cost** (or **Detailed usage cost**) export to a BigQuery dataset.
3. Copy the full table name in the form `project_id.dataset_id.gcp_billing_export_v1_XXXXXX`.
4. Paste it into **Settings > Profile > BigQuery Billing Export** and save.

Queries filter by `invoice.month` and prune partitions on `usage_start_time`, keeping scan volume minimal and well inside BigQuery's 1 TB monthly free tier.

## License

MIT. See [LICENSE](LICENSE).
