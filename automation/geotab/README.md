# Geotab IT automations

Source code for the automations I built as an IT Support Specialist (intern) at Geotab, September 2025 to May 2026. They turned recurring service-desk work (equipment requests, device offboarding, asset records) into scheduled or one-command jobs.

> **Read this first**
> * This code was written for Geotab's internal environment: its Jira Service Management project (GTSD), its ManageEngine Endpoint Central and MDM tenants, its ITAM platform, BigQuery tables and Google Cloud project. **It will not run anywhere else as is.** It is published to show how the automations were designed.
> * **No credentials are stored in these files.** Every secret is loaded at run time from local config files or Google Secret Manager (see [Credentials](#credentials-and-security)).
> * Colleagues' names, email addresses and Atlassian account IDs have been replaced with placeholders such as `Teammate 2` and `<ATLASSIAN_ACCOUNT_ID_3>`. The log of real ticket decisions in `learned_keywords.json` has been emptied.
> * `me_cli.py` imports two modules that are not in this folder, `me_check.py` (agent compliance check) and `me_assign.py` (staged device assignment). The `check`, `assign` and `staged` commands need them.

---

## At a glance

| Automation | Files | What it does | How it runs |
|---|---|---|---|
| **ManageEngine toolkit** (`me`) | `me_cli.py`, `me_core.py`, `me_delete.py`, `me_itam.py`, `me_remote_execute.py`, `me_bigquery.py` | Device lookup, compliance checks, end-to-end offboarding (wipe, remove, unassign), ITAM asset records and remote PowerShell, all from one command | On demand from the terminal |
| **Peripheral ticket automation** | `auto-resolve-peripherals-team.sh` | Finds peripheral request tickets, checks eligibility, assigns them round-robin, posts the SHI ordering comment, labels and resolves them, and emails a summary | Every 5 minutes, weekdays 07:00–16:55 (launchd) |
| **Monitor ticket automation** | `auto-resolve-monitors.sh` | Same intake as peripherals, plus VP approval for large monitors, waiting for the shipment's service tag, creating the ITAM asset and resolving | Every 5 minutes, weekdays 07:00–16:55 (launchd) |
| **Action server** | `monitor_action_server.py`, `learned_keywords.json` | One-click "Process" or "Skip" buttons in the review emails; learns from each decision | Local HTTP server on `localhost:8765` |
| **`hw` wrapper** | `hw.sh` | One command for both ticket automations: status, execute, rotation, staged tickets, logs | On demand |
| **Schedules** | `com.geotab.auto-resolve-*.plist` | macOS launchd jobs for the two ticket automations | Loaded with `launchctl` |

---

## 1. ManageEngine toolkit (`me`)

A Python command-line tool that wraps the ManageEngine **Endpoint Central** (agent) API, the ManageEngine **MDM** API and Geotab's **ITAM** API, so device work that used to mean clicking through three consoles becomes one command.

### Commands

```text
me check <device> [--detailed] [--json]      Agent compliance check (needs me_check.py)
me delete <serial> [--execute]               Deprovision one device (dry run by default)
   [--wipe 1|2] [--wipe-reason auto|2|3] [--skip-mdm] [--ticket GTSD-n] [--location City]
me delete-by-email <email> [--execute]       Find and deprovision every device for a person
   [--wipe 1|2] [--include-removed] [--ticket GTSD-n] [--location City]
me assign <serial> <email> [--execute]       Assign a staged device to a user (needs me_assign.py)
me staged [--search s] [--limit n]           List staged devices
me scan <device>                             Trigger an inventory scan
me info <device>                             Open device info in the browser
me itam search <serial>                      Look up an asset in ITAM
me itam person <email>                       Look up a person's ITAM key
me itam assign <serial> <email> --type ...   Create or assign an ITAM asset
me itam unassign <serial>                    Clear the user, set status "Inventory - Used"
me cache --refresh                           Rebuild the local device cache
me setup [--type agent|mdm]                  Store OAuth client details
me setup-session                             Save a browser session for assign
```

### Offboarding flow: `me delete-by-email`

This is the end-to-end offboarding command used by the offboarding automation.

```text
leaver's email
   │
   ├─► MDM cache          → every phone, tablet and Mac enrolled to that user
   ├─► ITAM API           → every asset assigned to that person (including monitors etc.)
   │
   └─► merge unique serials, show one table: Serial | Type | Details | Source (MDM / MDM+ITAM / ITAM only)
          │
          ├── dry run (default): print what would happen and stop
          └── --execute: for each device run delete_device():
                 1. MDM:    deprovision with the chosen wipe
                            (1 = corporate wipe, 2 = factory reset; wipe reason
                            auto-detected from supervision status and model)
                 2. Agent:  remove the computer from Endpoint Central
                            (POST /api/1.4/som/computers/removecomputer)
                 3. ITAM:   unassign the asset, set lifecycle "Inventory - Used",
                            record the ticket and location
          └── summary: succeeded / failed per device, non-zero exit code on any failure
```

Design choices:

* **Dry run by default.** Nothing changes until `--execute` is added, and an interactive prompt asks for the wipe type if it was not given.
* **Platform aware.** Linux machines skip the MDM step automatically; already-removed devices are reported, not re-wiped.
* **Three systems, one result.** Each system's status (DEPROVISIONED, REMOVED, UNASSIGNED, NOT_FOUND, FAILED) is shown separately, so a partial failure is obvious.

### Remote execution: `me_remote_execute.py`

Runs PowerShell on a managed Windows machine through the Endpoint Central API:

1. Create a custom-script **template** (`POST /dcapi/configuration/windows/customScript?persistAs=template`)
2. **Deploy** it to the target computer (`POST /api/1.3/configuration/deploytemplate`)
3. **Poll** execution status and read the output (`GET /api/1.3/configurations/executionstatus`)
4. **Clean up** the template and configuration

By default all commands are combined into **one batched script and one deployment (about 30 seconds)**. If that fails it falls back to one deployment per command (2 to 3 minutes).

### Shared core: `me_core.py`

* **OAuth 2.0 refresh-token flow** against Zoho accounts for both the agent and MDM APIs; tokens are refreshed automatically.
* **Device cache** (`~/.config/manage-engine/device_cache.json`, 24-hour expiry) built with **10 parallel workers** per API, so lookups are instant.
* **Required security agents** used by the compliance check: CrowdStrike Falcon, ManageEngine UEMS, Geotab MyAgent, osquery and Duo.
* Batch MDM deprovisioning, installed-software and start-up-item queries, inventory scan triggers.

### BigQuery: `me_bigquery.py`

Cross-checks a host against the security-agent tracking table and the endpoint device table, so the compliance check does not rely on one source. Queries run through a CLI with a 30-second timeout and never crash the caller.

### ITAM: `me_itam.py`

Search, create, assign, unassign and update the lifecycle of assets in Geotab's ITAM platform. Normalises asset types and locations, and attaches the Jira ticket to each change. Uses an API token read from `~/.config/itam-api-token`.

---

## 2. Peripheral ticket automation

`auto-resolve-peripherals-team.sh` — keyboards, mice, headsets, chargers, adapters and webcams.

```text
every 5 min (weekdays 07:00–16:55)
  │
  ├─ authenticate: GCP service account → Jira credentials from Google Secret Manager
  ├─ find new peripheral tickets in GTSD (JQL, "Equipment Choice" field)
  │
  └─ for each ticket
        ├─ skip non-SHI items (YubiKeys, Duo tokens, badges) and return/handover requests
        ├─ skip anything matching a learned exclusion keyword
        ├─ eligibility: requester must be in North America
        │     (region from BigQuery; ticket location as fallback: US-*, CA-*, Remote-USA, ...)
        ├─ assign to the next teammate (round-robin rotation)
        ├─ post the comment that explains how to order from SHI
        ├─ add the "Automation-IT" label, set the component, transition to resolved
        │
  └─ email a summary of everything processed (Gmail), and a "needs review" alert
     with Process / Skip buttons for anything the script was unsure about
```

## 3. Monitor ticket automation

`auto-resolve-monitors.sh` — monitor requests, which need an asset record and sometimes approval.

```text
new monitor ticket
  ├─ safety gate: "Equipment Choice" must be "Monitor Request" (users sometimes pick the wrong type)
  ├─ assign round-robin and post the SHI ordering comment
  ├─ 32-inch monitors: look up the requester's VP in BigQuery and run an approval workflow
  │
  └─ waiting for service tag
        ├─ watch for the "Shipment Notification" email and extract the serial number
        ├─ follow up with the requester every 4 days while waiting
        └─ when the service tag arrives:
              create or update the asset in ITAM, link the ticket, resolve
```

State (tickets waiting for a service tag, waiting for approval, already notified) is kept in a JSON file and edited with `jq`. If BigQuery authentication fails, the script sends an alert email and a macOS notification and marks VP-approval tickets as failed rather than guessing.

## 4. Action server and learned keywords

`monitor_action_server.py` is a small local HTTP server (`localhost:8765`):

| Route | Action |
|---|---|
| `/process?ticket=GTSD-…` | Post the SHI comment, assign, and queue the ticket (resolve immediately for peripherals) |
| `/skip?ticket=GTSD-…` | Mark the ticket as manual so the automation will not alert again |
| `/health` | Health check |

Every Process or Skip decision is fed back into `learned_keywords.json`: words from the ticket summary become new match keywords or exclusions, so the automation needs fewer human decisions over time.

## 5. `hw.sh`

```text
hw.sh peripherals status|execute
hw.sh monitors    status|execute
hw.sh all         status|execute
hw.sh rotation    # who is next in each rotation
hw.sh staged      # monitor tickets waiting for a service tag or approval
hw.sh logs        # recent logs for both automations
```

## 6. Schedules

`com.geotab.auto-resolve-peripherals.plist` and `com.geotab.auto-resolve-monitors.plist` are macOS launchd jobs. Each defines a `StartCalendarInterval` entry for every 5 minutes from 07:00 to 16:55, Monday to Friday, sets `PATH`, `HOME` and `GOOGLE_APPLICATION_CREDENTIALS`, and writes standard output and errors to log files.

```bash
launchctl load ~/Library/LaunchAgents/com.geotab.auto-resolve-peripherals.plist
```

---

## Credentials and security

| Secret | Where it lives at run time |
|---|---|
| Jira service account email and API token | Google Secret Manager (`gcloud secrets versions access`), fetched by a GCP service account |
| ManageEngine OAuth client ID, secret and refresh token | `~/.config/manage-engine/config.json` and `mdm_config.json` (created by `me setup`) |
| ITAM API token | `~/.config/itam-api-token` |
| GCP service account key | Path in `GOOGLE_APPLICATION_CREDENTIALS` (set in the launchd plist) |

Safety practices used throughout:

* Destructive actions are **dry run by default** and need an explicit `--execute`.
* Every API call has a timeout, and every failure is reported per system instead of stopping silently.
* Automation-touched tickets get an `Automation-IT` label so they can be audited.
* Uncertain tickets are sent to a human (review email) instead of being guessed.

## Requirements (original environment)

macOS, Python 3 with `requests`, `bash`, `jq`, `curl`, the Google Cloud SDK, Geotab's internal BigQuery and Workspace CLIs, and access to the Geotab Jira, ManageEngine, ITAM and GCP tenants.
