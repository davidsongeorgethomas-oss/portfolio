#!/bin/bash
#
# Auto-Resolve Monitor Tickets Script
# Handles monitor requests with ITAM integration
#
# Workflow:
#   1. Find new monitor tickets → Add SHI order comment
#   2. Track tickets waiting for service tag
#   3. When service tag found → Update/Create ITAM asset → Resolve
#
# Usage:
#   ./auto-resolve-monitors.sh              # Dry run (preview only)
#   ./auto-resolve-monitors.sh --execute    # Actually process tickets
#

set -euo pipefail

# Configuration
CLI_JIRA="/Users/davidsongeorgethomas/.claude/skills/cli-jira/bin/cli-jira-darwin-arm64"
CLI_WORKSPACE="/Users/davidsongeorgethomas/.claude/skills/cli-workspace/bin/cli-workspace-macos-arm64"
JIRA_BROWSE_URL="https://geotab.atlassian.net/browse"
MY_EMAIL="davidsongeorgethomas@geotab.com"

# Team members for round-robin distribution
TEAM_NAMES=("Davidson GeorgeThomas" "Teammate 2" "Teammate 3" "Teammate 4" "Teammate 5")
TEAM_IDS=("<ATLASSIAN_ACCOUNT_ID_1>" "<ATLASSIAN_ACCOUNT_ID_2>" "<ATLASSIAN_ACCOUNT_ID_3>" "<ATLASSIAN_ACCOUNT_ID_4>" "<ATLASSIAN_ACCOUNT_ID_5>")
TEAM_SIZE=5
ROTATION_STATE_FILE="/Users/davidsongeorgethomas/scripts/.team-rotation-index"

# ITAM Platform API Configuration
NEW_ITAM_URL="https://itam.geotab.com/api/v1"
NEW_ITAM_TOKEN=""

# BigQuery CLI for region check and VP lookup
BQ_CMD="/Users/davidsongeorgethomas/.cache/gia/tools/gcloud/552.0.0/google-cloud-sdk/bin/bq"
BQ_PROJECT="geotab-jira-raw"

# GCP Service Account key (persistent auth - no daily re-auth needed)
export GOOGLE_APPLICATION_CREDENTIALS="$HOME/eum-sa-key.json"

# Constant: Davidson's VP for IT approval
IT_VP_NAME="IT VP"
IT_VP_EMAIL="it-vp@example.com"

# Fixed values for monitors
MANUFACTURER="Dell"
MODEL="P3225DE"

# State tracking
STATE_FILE="/Users/davidsongeorgethomas/scripts/.monitor-tickets-state.json"
TARGET_STATUS="Resolve"

# Dry run by default
DRY_RUN=true
if [[ "${1:-}" == "--execute" ]]; then
    DRY_RUN=false
fi

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

log_info() { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[DRY-RUN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_step() { echo -e "${CYAN}[STEP]${NC} $1"; }

# Get current rotation index
get_rotation_index() {
    if [[ -f "$ROTATION_STATE_FILE" ]]; then
        cat "$ROTATION_STATE_FILE" 2>/dev/null || echo "0"
    else
        echo "0"
    fi
}

# Save rotation index
save_rotation_index() {
    echo "$1" > "$ROTATION_STATE_FILE"
}

# Get next team member and advance rotation
get_next_assignee() {
    local index=$(get_rotation_index)
    CURRENT_ASSIGNEE_NAME="${TEAM_NAMES[$index]}"
    CURRENT_ASSIGNEE_ID="${TEAM_IDS[$index]}"
    # Advance to next (will be saved after successful assignment)
    NEXT_ROTATION_INDEX=$(( (index + 1) % TEAM_SIZE ))
}

# ─── Learned keywords (self-learning from Process/Skip decisions) ────────────
LEARNED_FILE="/Users/davidsongeorgethomas/scripts/learned_keywords.json"
LEARNED_MONITOR_KEYWORDS=""
LEARNED_MONITOR_EXCLUSION_TITLES=()

load_learned_keywords() {
    if [[ -f "$LEARNED_FILE" ]]; then
        LEARNED_MONITOR_KEYWORDS=$(jq -r '.monitor_keywords // [] | join("|")' "$LEARNED_FILE" 2>/dev/null)
        LEARNED_MONITOR_EXCLUSION_TITLES=()
        while IFS= read -r line; do
            [[ -n "$line" ]] && LEARNED_MONITOR_EXCLUSION_TITLES+=("$line")
        done < <(jq -r '.monitor_exclusions // [] | .[]' "$LEARNED_FILE" 2>/dev/null)
        local kw_count=$(jq -r '.monitor_keywords // [] | length' "$LEARNED_FILE" 2>/dev/null)
        local ex_count=${#LEARNED_MONITOR_EXCLUSION_TITLES[@]}
        if [[ "$kw_count" -gt 0 || "$ex_count" -gt 0 ]]; then
            log_info "Loaded learned: ${kw_count} keywords, ${ex_count} exclusion titles"
        fi
    fi
}

# Check if a summary matches any learned exclusion title
matches_learned_monitor_exclusion() {
    local summary_clean=$(echo "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-zA-Z0-9 ]//g' | sed 's/  */ /g' | xargs)
    for title in "${LEARNED_MONITOR_EXCLUSION_TITLES[@]}"; do
        if [[ "$summary_clean" == "$title" ]]; then
            return 0
        fi
    done
    return 1
}

# BigQuery availability flag
BIGQUERY_AVAILABLE=true

# Run BigQuery query and return clean JSON (strips bq CLI warnings)
bq_query_json() {
    local query="$1"
    local bq_stderr=$(mktemp)
    local bq_output
    bq_output=$(CLOUDSDK_PYTHON_SITEPACKAGES=0 "$BQ_CMD" --project_id="$BQ_PROJECT" query \
        --use_legacy_sql=false --format=json "$query" 2>"$bq_stderr") || true
    if [[ ! "$bq_output" =~ ^\[ ]]; then
        local err=$(grep -v -E '^WARNING:|^To reinstall|^\$ gcloud|^This will also|^If you have|^the CLOUDSDK|^$' "$bq_stderr" | head -5)
        [[ -n "$err" ]] && echo -e "${RED}[ERROR]${NC} BigQuery error: $err" >&2
    fi
    rm -f "$bq_stderr"
    echo "$bq_output" | grep -v '^WARNING:' | grep '^\[' || true
}

# Function to check BigQuery connectivity
check_bigquery_auth() {
    log_info "Checking BigQuery connectivity..."
    local result=$(bq_query_json "SELECT 1 as test")

    if echo "$result" | grep -q 'test'; then
        log_success "BigQuery connection OK"
        return 0
    else
        log_error "BigQuery authentication failed!"
        BIGQUERY_AVAILABLE=false
        send_bigquery_alert "$result"
        return 1
    fi
}

# File to track last BigQuery alert (avoid spamming)
BIGQUERY_ALERT_FILE="/Users/davidsongeorgethomas/scripts/.bigquery-alert-sent"

# Function to send BigQuery auth failure alert (only once per day)
send_bigquery_alert() {
    local error_msg="$1"
    local timestamp=$(date "+%Y-%m-%d %H:%M:%S")
    local today=$(date "+%Y-%m-%d")

    # Check if alert already sent today
    if [[ -f "$BIGQUERY_ALERT_FILE" ]]; then
        local last_alert=$(cat "$BIGQUERY_ALERT_FILE")
        if [[ "$last_alert" == "$today" ]]; then
            log_info "BigQuery alert already sent today, skipping..."
            return
        fi
    fi

    # Mark alert as sent today
    echo "$today" > "$BIGQUERY_ALERT_FILE"

    local email_body="⚠️ BigQuery Authentication Failed

Time: ${timestamp}

The auto-resolve monitor script could not connect to BigQuery.
VP lookup functionality will be disabled for this run.

Tickets requiring VP approval (32-inch monitor policy) will be marked as FAILED.

Error details:
${error_msg}

To fix this, verify the SA key file exists at:
  ~/eum-sa-key.json

Then re-run the script.

----------------------------------------
This is an automated alert from the Auto-Resolve Monitor Tickets script.
"

    local subject="[ALERT] BigQuery Auth Failed - VP Lookup Disabled - ${timestamp}"

    log_info "Sending BigQuery auth failure alert..."

    # Write to alert log file (always works, even in non-interactive launchd)
    echo "[${timestamp}] BIGQUERY AUTH FAILED" >> "$HOME/scripts/logs/automation-alerts.log"
    echo "$email_body" >> "$HOME/scripts/logs/automation-alerts.log"
    echo "---" >> "$HOME/scripts/logs/automation-alerts.log"

    # macOS notification (works in launchd with Aqua session)
    osascript -e "display notification \"BigQuery auth failed — VP lookup disabled. Check ~/scripts/logs/automation-alerts.log\" with title \"Monitor Automation Alert\"" 2>/dev/null || true

    log_info "Alert written to ~/scripts/logs/automation-alerts.log"
}

# Function to send email notification
send_email_notification() {
    local new_count=${#NEW_TICKETS[@]}
    local completed_count=${#COMPLETED_TICKETS[@]}
    local failed_count=${#FAILED_TICKETS[@]}
    local timestamp=$(date "+%Y-%m-%d %H:%M:%S")

    if [[ $new_count -eq 0 && $completed_count -eq 0 && $failed_count -eq 0 ]]; then
        log_info "No tickets processed, skipping email notification."
        return
    fi

    # Build email body
    local email_body="Auto-Resolve Monitor Tickets - Execution Summary

Run Time: ${timestamp}

========================================
SUMMARY
========================================
New tickets processed: ${new_count}
Tickets completed (ITAM updated): ${completed_count}
Failed: ${failed_count}

"

    if [[ $new_count -gt 0 ]]; then
        email_body+="========================================
NEW TICKETS (Waiting for Service Tag)
========================================
"
        for i in "${!NEW_TICKETS[@]}"; do
            local ticket="${NEW_TICKETS[$i]}"
            local assignee="${NEW_TICKETS_ASSIGNEES[$i]:-Unknown}"
            email_body+="* ${ticket}
  Assigned to: ${assignee}
  Link: ${JIRA_BROWSE_URL}/${ticket}

"
        done
    fi

    if [[ $completed_count -gt 0 ]]; then
        email_body+="========================================
COMPLETED TICKETS (ITAM Updated)
========================================
"
        for entry in "${COMPLETED_TICKETS[@]}"; do
            local ticket="${entry%%:*}"
            local service_tag="${entry##*:}"
            email_body+="* ${ticket}: Service Tag ${service_tag}
  Link: ${JIRA_BROWSE_URL}/${ticket}

"
        done
    fi

    if [[ $failed_count -gt 0 ]]; then
        email_body+="========================================
FAILED TICKETS (Need Attention)
========================================
"
        for i in "${!FAILED_TICKETS[@]}"; do
            local ticket="${FAILED_TICKETS[$i]}"
            local reason="${FAILED_REASONS[$i]:-Unknown error}"
            email_body+="* ${ticket}
  Reason: ${reason}
  Link: ${JIRA_BROWSE_URL}/${ticket}

"
        done
    fi

    email_body+="
----------------------------------------
This is an automated notification from the Auto-Resolve Monitor Tickets script.
"

    local subject="[Auto-Resolve Monitors] ${new_count} New, ${completed_count} Completed - ${timestamp}"

    log_info "Sending notification..."

    # Write to alert log file (always works, even in non-interactive launchd)
    echo "[${timestamp}] ${subject}" >> "$HOME/scripts/logs/automation-alerts.log"
    echo "$email_body" >> "$HOME/scripts/logs/automation-alerts.log"
    echo "---" >> "$HOME/scripts/logs/automation-alerts.log"

    # macOS notification (works in launchd with Aqua session)
    osascript -e "display notification \"${new_count} new, ${completed_count} completed monitor tickets. Check logs for details.\" with title \"Monitor Automation\"" 2>/dev/null || true

    # Try cli-workspace email as best-effort (may fail in non-interactive mode)
    EMAIL_RESULT=$("$CLI_WORKSPACE" gmail send \
        --to "$MY_EMAIL" \
        --subject "$subject" \
        --body "$email_body" \
        --yes 2>&1) || {
        log_warn "Email notification failed (non-interactive mode) - alert logged to file"
    }

    log_success "Notification sent"
}

# Jira credentials - EUM Service Account from GCP Secret Manager
GCLOUD="/Users/davidsongeorgethomas/.cache/gia/tools/gcloud/552.0.0/google-cloud-sdk/bin/gcloud"
GCP_SECRET_PROJECT="it-operations"
JIRA_CLOUD_ID="dc21e3f3-9d9e-4770-9521-547cf492d2cc"
JIRA_API_GATEWAY="https://api.atlassian.com/ex/jira/${JIRA_CLOUD_ID}"

# Activate GCP service account for gcloud commands (Secret Manager access)
activate_gcp_service_account() {
    "$GCLOUD" auth activate-service-account --key-file="$GOOGLE_APPLICATION_CREDENTIALS" 2>/dev/null || {
        log_error "Failed to activate GCP service account"
        exit 1
    }
}

# Fetch service account credentials once at startup
fetch_service_account_creds() {
    log_info "Fetching EUM service account credentials from Secret Manager..."
    activate_gcp_service_account
    SA_EMAIL=$("$GCLOUD" secrets versions access latest --secret=eum-automation-jira-email --project="$GCP_SECRET_PROJECT" 2>/dev/null) || {
        log_error "Failed to fetch eum-automation-jira-email from Secret Manager"
        exit 1
    }
    SA_TOKEN=$("$GCLOUD" secrets versions access latest --secret=eum-automation-jira-api-token --project="$GCP_SECRET_PROJECT" 2>/dev/null) || {
        log_error "Failed to fetch eum-automation-jira-api-token from Secret Manager"
        exit 1
    }
    # Store as SA_* variables - do NOT export as JIRA_* to avoid overriding cli-jira's ~/jira.json auth
    export SA_EMAIL
    export SA_TOKEN
    log_success "Authenticated as EUM Service Account"
}

# ITAM Platform API token
ITAM_TOKEN_FILE="$HOME/.config/itam-api-token"

fetch_itam_token() {
    if [[ -f "$ITAM_TOKEN_FILE" ]]; then
        NEW_ITAM_TOKEN=$(cat "$ITAM_TOKEN_FILE" | tr -d '[:space:]')
        log_success "ITAM API token loaded from ~/.config/itam-api-token"
    else
        log_error "ITAM API token not found at $ITAM_TOKEN_FILE"
        exit 1
    fi
}

# Add Automation-IT label to ticket
add_automation_label() {
    local ticket_key="$1"
    log_info "Adding Automation-IT label..."
    local http_code
    http_code=$(curl -s --connect-timeout 10 --max-time 30 -o /dev/null -w "%{http_code}" -u "${SA_EMAIL}:${SA_TOKEN}" \
        -X PUT \
        "${JIRA_API_GATEWAY}/rest/api/2/issue/${ticket_key}" \
        -H "Content-Type: application/json" \
        -d '{"update": {"labels": [{"add": "Automation-IT"}]}}')
    if [[ "$http_code" != "204" && "$http_code" != "200" ]]; then
        log_error "Failed to add label on ${ticket_key}: HTTP ${http_code}"
        return 1
    fi
}

# Assign ticket via SA (so history shows EUM Automation Account, not personal account)
sa_assign_ticket() {
    local ticket_key="$1"
    local account_id="$2"
    local http_code
    http_code=$(curl -s --connect-timeout 10 --max-time 30 -o /dev/null -w "%{http_code}" -u "${SA_EMAIL}:${SA_TOKEN}" \
        -X PUT \
        "${JIRA_API_GATEWAY}/rest/api/2/issue/${ticket_key}/assignee" \
        -H "Content-Type: application/json" \
        -d "{\"accountId\": \"${account_id}\"}")
    if [[ "$http_code" != "204" && "$http_code" != "200" ]]; then
        log_error "Assignment failed for ${ticket_key}: HTTP ${http_code}"
        return 1
    fi
}

# Transition ticket via SA
sa_transition_ticket() {
    local ticket_key="$1"
    local transition_name="$2"
    local resolution="${3:-}"
    local extra_fields="${4:-}"

    # Get available transitions
    local response http_fetch_code
    response=$(curl -s --connect-timeout 10 --max-time 30 -w "\n%{http_code}" -u "${SA_EMAIL}:${SA_TOKEN}" \
        "${JIRA_API_GATEWAY}/rest/api/2/issue/${ticket_key}/transitions" \
        -H "Accept: application/json")
    http_fetch_code=$(echo "$response" | tail -1)
    local transitions=$(echo "$response" | sed '$d')

    if [[ "$http_fetch_code" != "200" ]]; then
        log_error "Failed to fetch transitions for ${ticket_key}: HTTP ${http_fetch_code}"
        return 1
    fi

    # Try exact match first, then case-insensitive contains match
    local transition_id=$(echo "$transitions" | jq -r ".transitions[] | select(.name == \"${transition_name}\") | .id" 2>/dev/null)

    if [[ -z "$transition_id" || "$transition_id" == "null" ]]; then
        # Fallback: case-insensitive match where transition name STARTS WITH the search term
        # e.g. "Resolve" matches "Resolve this issue" but NOT "Pending - Resolved"
        local search_lower=$(echo "$transition_name" | tr '[:upper:]' '[:lower:]')
        transition_id=$(echo "$transitions" | jq -r --arg name "$search_lower" \
            '.transitions[] | select((.name | ascii_downcase) | startswith($name)) | .id' 2>/dev/null | head -1)
    fi

    if [[ -z "$transition_id" || "$transition_id" == "null" ]]; then
        # Last resort: contains match (broadest)
        local search_lower=$(echo "$transition_name" | tr '[:upper:]' '[:lower:]')
        transition_id=$(echo "$transitions" | jq -r --arg name "$search_lower" \
            '.transitions[] | select((.name | ascii_downcase) | contains($name)) | .id' 2>/dev/null | head -1)
    fi

    if [[ -z "$transition_id" || "$transition_id" == "null" ]]; then
        log_error "No matching transition for '${transition_name}' on ${ticket_key}"
        return 1
    fi

    local payload
    if [[ -n "$resolution" && -n "$extra_fields" ]]; then
        payload="{\"transition\": {\"id\": \"${transition_id}\"}, \"fields\": {\"resolution\": {\"name\": \"${resolution}\"}, ${extra_fields}}}"
    elif [[ -n "$resolution" ]]; then
        payload="{\"transition\": {\"id\": \"${transition_id}\"}, \"fields\": {\"resolution\": {\"name\": \"${resolution}\"}}}"
    elif [[ -n "$extra_fields" ]]; then
        payload="{\"transition\": {\"id\": \"${transition_id}\"}, \"fields\": {${extra_fields}}}"
    else
        payload="{\"transition\": {\"id\": \"${transition_id}\"}}"
    fi

    local http_code
    http_code=$(curl -s --connect-timeout 10 --max-time 30 -o /dev/null -w "%{http_code}" -u "${SA_EMAIL}:${SA_TOKEN}" \
        -X POST \
        "${JIRA_API_GATEWAY}/rest/api/2/issue/${ticket_key}/transitions" \
        -H "Content-Type: application/json" \
        -d "$payload")

    if [[ "$http_code" != "204" && "$http_code" != "200" ]]; then
        log_error "Transition failed for ${ticket_key}: HTTP ${http_code}"
        return 1
    fi
}

# Post comment via v2 API (supports wiki markup formatting)
post_comment() {
    local ticket_key="$1"
    local comment_body="$2"
    local escaped_body=$(echo "$comment_body" | python3 -c 'import sys,json; print(json.dumps(sys.stdin.read())[1:-1])')
    local http_code
    http_code=$(curl -s --connect-timeout 10 --max-time 30 -o /dev/null -w "%{http_code}" -u "${SA_EMAIL}:${SA_TOKEN}" \
        -X POST \
        "${JIRA_API_GATEWAY}/rest/api/2/issue/${ticket_key}/comment" \
        -H "Content-Type: application/json" \
        -H "Accept: application/json" \
        -d "{\"body\": \"${escaped_body}\", \"properties\": [{\"key\": \"sd.public.comment\", \"value\": {\"internal\": false}}]}")
    if [[ "$http_code" != "201" && "$http_code" != "200" ]]; then
        log_error "Comment failed for ${ticket_key}: HTTP ${http_code}"
        return 1
    fi
}

# Backwards-compatible wrapper (called by curl functions)
# Jira API calls use service account (JIRA_EMAIL/JIRA_TOKEN)
get_jira_creds() {
    # Creds already fetched at startup, no-op
    :
}

# Get Equipment Choice (portal "Request Type") field — customfield_10367
get_equipment_choice() {
    local ticket_key="$1"
    local result=$(curl -s --connect-timeout 10 --max-time 30 -u "${SA_EMAIL}:${SA_TOKEN}" \
        "${JIRA_API_GATEWAY}/rest/api/3/issue/${ticket_key}?fields=customfield_10367" \
        -H "Accept: application/json")
    echo "$result" | jq -r '.fields.customfield_10367.value // ""'
}

# Initialize state file if it doesn't exist
init_state_file() {
    if [[ ! -f "$STATE_FILE" ]]; then
        echo '{"waiting_for_service_tag": {}, "waiting_for_approval": {}, "already_notified": {}}' > "$STATE_FILE"
    fi
    # Migrate old state file if needed
    if ! jq -e '.waiting_for_approval' "$STATE_FILE" > /dev/null 2>&1; then
        local tmp=$(mktemp)
        jq '. + {waiting_for_approval: {}}' "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
    fi
    # Migrate to add already_notified if needed
    if ! jq -e '.already_notified' "$STATE_FILE" > /dev/null 2>&1; then
        local tmp=$(mktemp)
        jq '. + {already_notified: {}}' "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
    fi
}

# Add ticket to waiting state
add_to_waiting() {
    local ticket_key="$1"
    local reporter_email="$2"
    local reporter_name="$3"
    local reporter_account_id="${4:-}"
    local timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

    local tmp=$(mktemp)
    jq --arg key "$ticket_key" \
       --arg email "$reporter_email" \
       --arg name "$reporter_name" \
       --arg account_id "$reporter_account_id" \
       --arg ts "$timestamp" \
       '.waiting_for_service_tag[$key] = {email: $email, name: $name, account_id: $account_id, added: $ts}' \
       "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}

# Remove ticket from waiting state
remove_from_waiting() {
    local ticket_key="$1"
    local tmp=$(mktemp)
    jq --arg key "$ticket_key" 'del(.waiting_for_service_tag[$key])' \
       "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}

# Check if ticket is in waiting state
is_waiting() {
    local ticket_key="$1"
    jq -e --arg key "$ticket_key" '.waiting_for_service_tag[$key] != null' "$STATE_FILE" > /dev/null 2>&1
}

# Get waiting tickets
get_waiting_tickets() {
    jq -r '.waiting_for_service_tag | keys[]' "$STATE_FILE" 2>/dev/null || echo ""
}

# Check if ticket has already been notified (skipped alert sent)
is_already_notified() {
    local ticket_key="$1"
    jq -e --arg key "$ticket_key" '.already_notified[$key] != null' "$STATE_FILE" > /dev/null 2>&1
}

# Add ticket to already notified list
add_to_notified() {
    local ticket_key="$1"
    local reason="$2"
    local timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

    local tmp=$(mktemp)
    jq --arg key "$ticket_key" \
       --arg reason "$reason" \
       --arg ts "$timestamp" \
       '.already_notified[$key] = {reason: $reason, notified: $ts}' \
       "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}

# Remove ticket from already notified (if it gets assigned/resolved elsewhere)
remove_from_notified() {
    local ticket_key="$1"
    local tmp=$(mktemp)
    jq --arg key "$ticket_key" 'del(.already_notified[$key])' \
       "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}

# ============================================
# Follow-up Reminder Functions (every 4 days)
# ============================================

FOLLOWUP_INTERVAL_DAYS=4

# Update the last follow-up date for a ticket
update_followup_date() {
    local ticket_key="$1"
    local timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

    local tmp=$(mktemp)
    jq --arg key "$ticket_key" \
       --arg ts "$timestamp" \
       '.waiting_for_service_tag[$key].last_followup = $ts' \
       "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}

# Check if ticket needs a follow-up (4 days since last contact)
needs_followup() {
    local ticket_key="$1"

    # Get last follow-up date, or fall back to added date
    local last_contact=$(jq -r --arg key "$ticket_key" \
        '.waiting_for_service_tag[$key].last_followup // .waiting_for_service_tag[$key].added // empty' \
        "$STATE_FILE")

    if [[ -z "$last_contact" ]]; then
        return 0  # No date found, needs follow-up
    fi

    # Convert to epoch seconds
    local last_epoch=$(date -j -f "%Y-%m-%dT%H:%M:%SZ" "$last_contact" "+%s" 2>/dev/null || \
                       date -j -f "%Y-%m-%dT%H:%M:%S" "${last_contact%Z}" "+%s" 2>/dev/null || echo "0")
    local now_epoch=$(date "+%s")

    # Calculate days difference
    local diff_seconds=$((now_epoch - last_epoch))
    local diff_days=$((diff_seconds / 86400))

    if [[ $diff_days -ge $FOLLOWUP_INTERVAL_DAYS ]]; then
        return 0  # Needs follow-up
    else
        return 1  # Too soon
    fi
}

# Get days since last contact for logging
get_days_waiting() {
    local ticket_key="$1"

    local added_date=$(jq -r --arg key "$ticket_key" \
        '.waiting_for_service_tag[$key].added // empty' \
        "$STATE_FILE")

    if [[ -z "$added_date" ]]; then
        echo "?"
        return
    fi

    local added_epoch=$(date -j -f "%Y-%m-%dT%H:%M:%SZ" "$added_date" "+%s" 2>/dev/null || \
                        date -j -f "%Y-%m-%dT%H:%M:%S" "${added_date%Z}" "+%s" 2>/dev/null || echo "0")
    local now_epoch=$(date "+%s")

    local diff_seconds=$((now_epoch - added_epoch))
    local diff_days=$((diff_seconds / 86400))

    echo "$diff_days"
}

# ============================================
# VP Approval Workflow State Functions
# Phases: 1=waiting_user_confirm, 2=waiting_reporter_vp, 3=waiting_assignee_vp, 4=waiting_service_tag
# ============================================

# Add ticket to VP approval workflow
add_to_approval_workflow() {
    local ticket_key="$1"
    local reporter_email="$2"
    local reporter_name="$3"
    local reporter_vp_name="$4"
    local reporter_vp_email="$5"
    local reporter_vp_account_id="$6"
    local phase="$7"
    local reporter_account_id="${8:-}"
    local timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

    local tmp=$(mktemp)
    jq --arg key "$ticket_key" \
       --arg email "$reporter_email" \
       --arg name "$reporter_name" \
       --arg account_id "$reporter_account_id" \
       --arg vp_name "$reporter_vp_name" \
       --arg vp_email "$reporter_vp_email" \
       --arg vp_id "$reporter_vp_account_id" \
       --arg phase "$phase" \
       --arg ts "$timestamp" \
       '.waiting_for_approval[$key] = {
           email: $email,
           name: $name,
           account_id: $account_id,
           reporter_vp_name: $vp_name,
           reporter_vp_email: $vp_email,
           reporter_vp_account_id: $vp_id,
           phase: $phase,
           updated: $ts
       }' \
       "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}

# Update ticket phase in approval workflow
update_approval_phase() {
    local ticket_key="$1"
    local new_phase="$2"
    local timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

    local tmp=$(mktemp)
    jq --arg key "$ticket_key" \
       --arg phase "$new_phase" \
       --arg ts "$timestamp" \
       '.waiting_for_approval[$key].phase = $phase | .waiting_for_approval[$key].updated = $ts' \
       "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}

# Remove ticket from approval workflow
remove_from_approval_workflow() {
    local ticket_key="$1"
    local tmp=$(mktemp)
    jq --arg key "$ticket_key" 'del(.waiting_for_approval[$key])' \
       "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}

# Get approval workflow tickets
get_approval_workflow_tickets() {
    jq -r '.waiting_for_approval | keys[]' "$STATE_FILE" 2>/dev/null || echo ""
}

# Get ticket phase
get_ticket_phase() {
    local ticket_key="$1"
    jq -r --arg key "$ticket_key" '.waiting_for_approval[$key].phase // empty' "$STATE_FILE" 2>/dev/null
}

# Get ticket approval info
get_ticket_approval_info() {
    local ticket_key="$1"
    jq -c --arg key "$ticket_key" '.waiting_for_approval[$key] // empty' "$STATE_FILE" 2>/dev/null
}

# Search Jira user by email to get account ID
get_jira_account_id() {
    local email="$1"
    get_jira_creds

    local result=$(curl -s --connect-timeout 10 --max-time 30 -u "${SA_EMAIL}:${SA_TOKEN}" \
        "${JIRA_API_GATEWAY}/rest/api/3/user/search?query=${email}" \
        -H "Accept: application/json")

    echo "$result" | jq -r '.[0].accountId // empty'
}

# Set approvers on ticket
set_ticket_approvers() {
    local ticket_key="$1"
    local approver_account_id="$2"
    get_jira_creds

    local http_code
    http_code=$(curl -s --connect-timeout 10 --max-time 30 -o /dev/null -w "%{http_code}" -u "${SA_EMAIL}:${SA_TOKEN}" \
        -X PUT \
        "${JIRA_API_GATEWAY}/rest/api/3/issue/${ticket_key}" \
        -H "Content-Type: application/json" \
        -d "{\"fields\": {\"customfield_10003\": [{\"accountId\": \"${approver_account_id}\"}]}}")
    if [[ "$http_code" != "204" && "$http_code" != "200" ]]; then
        log_error "Failed to set approvers on ${ticket_key}: HTTP ${http_code}"
        return 1
    fi
}

# Search ITAM for asset by serial number (returns asset_id UUID or empty)
search_itam_asset() {
    local service_tag="$1"

    local result=$(curl -s --connect-timeout 10 --max-time 30 \
        -H "X-API-Token: ${NEW_ITAM_TOKEN}" \
        -H "Accept: application/json" \
        "${NEW_ITAM_URL}/assets?search=${service_tag}&page_size=1")

    echo "$result" | jq -r '.items[0].asset_id // empty' 2>/dev/null
}

# Get current assignee email of an ITAM asset (returns email or empty)
get_itam_asset_assignee() {
    local asset_id="$1"

    local result=$(curl -s --connect-timeout 10 --max-time 30 \
        -H "X-API-Token: ${NEW_ITAM_TOKEN}" \
        -H "Accept: application/json" \
        "${NEW_ITAM_URL}/assets/${asset_id}")

    echo "$result" | jq -r '.current_assignment.user_email // .assigned_user_email // empty' 2>/dev/null
}

# Find VP for a person by traversing manager chain in BigQuery
# Returns: "VP Name|vp@email.com" or empty if not found
find_person_vp() {
    local email="$1"

    # Check if BigQuery is available
    if [[ "$BIGQUERY_AVAILABLE" != "true" ]]; then
        echo ""
        return
    fi

    local max_depth=10
    local current_email="$email"
    local depth=0

    while [[ $depth -lt $max_depth && -n "$current_email" ]]; do
        # Query BigQuery for this person's info
        local safe_current_email="${current_email//\'/\\\'}"
        local result=$(bq_query_json \
            "SELECT full_name, position, managers_email FROM \`geotab-jira-raw.JSM_Assets.People\` WHERE email = '${safe_current_email}' LIMIT 1")

        local position=$(echo "$result" | jq -r '.[0].position // ""' 2>/dev/null)
        local full_name=$(echo "$result" | jq -r '.[0].full_name // ""' 2>/dev/null)
        local managers_email=$(echo "$result" | jq -r '.[0].managers_email // ""' 2>/dev/null)

        # Check if this person is a VP (but not Associate VP)
        if echo "$position" | grep -qi "Vice President" && ! echo "$position" | grep -qi "Associate"; then
            echo "${full_name}|${current_email}"
            return
        fi

        # Move up to manager
        if [[ -z "$managers_email" || "$managers_email" == "null" ]]; then
            break
        fi
        current_email="$managers_email"
        depth=$((depth + 1))
    done

    # VP not found
    echo ""
}

# Get person's region from BigQuery
# Returns: "north_america", "europe", "apac", or "other"
get_person_region() {
    local email="$1"

    # Check if BigQuery is available
    if [[ "$BIGQUERY_AVAILABLE" != "true" ]]; then
        echo "unknown"
        return
    fi

    # Check if ANY row for this person has Canada/USA (handles duplicates with different values)
    local safe_email="${email//\'/\\\'}"
    local result=$(bq_query_json \
        "SELECT country_of_employment FROM \`geotab-jira-raw.JSM_Assets.People\` WHERE email = '${safe_email}' AND country_of_employment IN ('Geotab-Canada', 'Geotab-USA') LIMIT 1")

    # If we got a JSON array with results, they're in North America
    local country=$(echo "$result" | jq -r '.[0].country_of_employment // ""' 2>/dev/null)

    if [[ -n "$country" ]]; then
        echo "north_america"
    else
        echo "other"
    fi
}

# Check if person is in North America (eligible for SHI)
is_north_america() {
    local email="$1"
    local region=$(get_person_region "$email")
    [[ "$region" == "north_america" ]]
}

# Check if person is an intern (via position field in BigQuery)
# Returns: "true" or "false"
is_intern() {
    local email="$1"
    if [[ "$BIGQUERY_AVAILABLE" != "true" ]]; then
        echo "false"
        return
    fi
    local safe_email="${email//\'/\\\'}"
    local result
    result=$(bq_query_json \
        "SELECT position FROM \`geotab-jira-raw.JSM_Assets.People\` WHERE email = '${safe_email}' AND LOWER(position) LIKE '%intern%' LIMIT 1")
    local pos=$(echo "$result" | jq -r '.[0].position // ""' 2>/dev/null)
    if [[ -n "$pos" ]]; then
        echo "true"
    else
        echo "false"
    fi
}

# Generate comment for intern monitor request (ship from office, not SHI)
generate_intern_comment() {
    local reporter_id="$1"
    local greeting
    if [[ -z "$reporter_id" || "$reporter_id" == "null" ]]; then
        greeting="Hi there"
    else
        greeting="Hi [~accountId:${reporter_id}]"
    fi
    cat <<EOF
${greeting},

Please share your mailing address and cell phone number, we will send one from the office.

This is an automated comment.

Warm regards,
End User Management
EOF
}

# Get user's monitor info by email
# Returns: "none", "has_monitor" (with count), or "unknown"
get_user_monitor_info() {
    local email="$1"

    local result=$(curl -s --connect-timeout 10 --max-time 30 \
        -H "X-API-Token: ${NEW_ITAM_TOKEN}" \
        -H "Accept: application/json" \
        "${NEW_ITAM_URL}/users/${email}/assets")

    # Filter to deployed monitors only
    local monitors=$(echo "$result" | jq -r '[.[] | select(.asset_type == "monitor" and .lifecycle_status == "deployed")]' 2>/dev/null)
    local count=$(echo "$monitors" | jq -r 'length' 2>/dev/null)

    if [[ -z "$count" || "$count" -eq 0 ]]; then
        echo "none|0"
        return
    fi

    echo "has_monitor|${count}"
}

# Create new ITAM asset and assign to user
create_itam_asset() {
    local service_tag="$1"
    local user_email="$2"
    local ticket_key="$3"

    # Step 1: Create the asset
    local create_payload=$(cat <<EOF
{
    "asset_type": "monitor",
    "serial_number": "${service_tag}",
    "manufacturer": "${MANUFACTURER}",
    "model": "${MODEL}",
    "lifecycle_status": "deployed",
    "location": "Remote"
}
EOF
)

    local create_result=$(curl -s --connect-timeout 10 --max-time 30 \
        -H "X-API-Token: ${NEW_ITAM_TOKEN}" \
        -H "Accept: application/json" \
        -H "Content-Type: application/json" \
        -X POST \
        "${NEW_ITAM_URL}/assets" \
        -d "$create_payload")

    local new_id=$(echo "$create_result" | jq -r '.asset_id // empty' 2>/dev/null)
    if [[ -z "$new_id" ]]; then
        echo ""
        return
    fi

    # Step 2: Assign to user (ticket_number is required by ITAM API)
    local assign_payload="{\"user_email\": \"${user_email}\", \"assignment_reason\": \"other\", \"ticket_number\": \"${ticket_key}\"}"
    local assign_result=$(curl -s --connect-timeout 10 --max-time 30 \
        -H "X-API-Token: ${NEW_ITAM_TOKEN}" \
        -H "Accept: application/json" \
        -H "Content-Type: application/json" \
        -X POST \
        "${NEW_ITAM_URL}/assets/${new_id}/assign" \
        -d "$assign_payload")

    # Verify assignment succeeded
    local assigned_email=$(echo "$assign_result" | jq -r '.current_assignment.user_email // .assigned_user_email // empty' 2>/dev/null)
    if [[ -z "$assigned_email" ]]; then
        echo -e "${RED}[ERROR]${NC} ITAM assignment failed for ${service_tag}" >&2
    fi

    echo "$new_id"
}

# Assign existing ITAM asset to user
update_itam_asset() {
    local asset_id="$1"
    local user_email="$2"
    local ticket_key="${3:-}"

    local assign_payload="{\"user_email\": \"${user_email}\", \"assignment_reason\": \"other\", \"ticket_number\": \"${ticket_key}\"}"
    local result=$(curl -s --connect-timeout 10 --max-time 30 \
        -H "X-API-Token: ${NEW_ITAM_TOKEN}" \
        -H "Accept: application/json" \
        -H "Content-Type: application/json" \
        -X POST \
        "${NEW_ITAM_URL}/assets/${asset_id}/assign" \
        -d "$assign_payload")

    echo "$result" | jq -r '.asset_id // empty' 2>/dev/null
}

# Check if ticket is a genuine monitor REQUEST (not troubleshooting)
# Returns 0 (true) if it's a request, 1 (false) if it's troubleshooting/other
is_monitor_request() {
    local summary="$1"
    local description="$2"

    # Combine and convert to lowercase for matching
    local text=$(echo "$summary $description" | tr '[:upper:]' '[:lower:]')

    # TROUBLESHOOTING indicators - if found, it's NOT a request
    # These indicate the user already has a monitor and needs help
    local troubleshoot_patterns="not working|not connecting|won't connect|can't connect|cannot connect|doesn't work|does not work|broken|flickering|blurry|black screen|no display|no signal|disconnect|issue with|problem with|help with|trouble with|fix my|repair|replace broken|stopped working|not detected|not recognized|dual monitor issue|second monitor issue|external monitor issue|display issue|screen issue|hdmi issue|usb-c issue|dock issue|docking station"

    if echo "$text" | grep -qiE "$troubleshoot_patterns"; then
        return 1  # Not a request - it's troubleshooting
    fi

    # REQUEST indicators - if found (and no troubleshooting), it's a request
    local request_patterns="need a monitor|need monitor|need new monitor|request a monitor|request monitor|request for.*monitor|order a monitor|order monitor|new monitor|new.*monitor|want a monitor|want monitor|require a monitor|require monitor|monitor request|requesting a monitor|requesting monitor|additional monitor|extra monitor|another monitor|second monitor for home|monitor for home|monitor for remote|home office monitor|wfh monitor|work from home monitor|shi store|shi order|from.*shi|shi\.com|order.*shi|standard monitor|purchase.*monitor|monitor.*purchase|get a monitor|get monitor|dell.*monitor|monitor.*dell|new employee.*monitor|new hire.*monitor|onboarding.*monitor|monitor.*onboarding"

    if echo "$text" | grep -qiE "$request_patterns"; then
        return 0  # It's a request
    fi

    # Check learned keywords from feedback loop
    if [[ -n "$LEARNED_MONITOR_KEYWORDS" ]]; then
        if echo "$text" | grep -qiE "$LEARNED_MONITOR_KEYWORDS"; then
            return 0  # Matched learned keyword
        fi
    fi

    # If summary is just "monitor" or "need monitor" style (short request)
    if echo "$summary" | grep -qiE "^(need |request |request for |new |order )?(a |an? )?(standard |employee |hire )?(a )?monitor"; then
        return 0  # Simple request
    fi

    # Default: If we can't determine, assume NOT a request (safer)
    # Let manual handling deal with ambiguous tickets
    return 1
}

# Send email alert for confusing/skipped tickets (only once per ticket)
send_confusion_alert() {
    local ticket_key="$1"
    local reason="$2"
    local summary="$3"
    local timestamp=$(date "+%Y-%m-%d %H:%M:%S")

    # Check if we already notified about this ticket
    if is_already_notified "$ticket_key"; then
        log_info "  Already notified about ${ticket_key}, skipping duplicate email"
        return
    fi

    # Mark as notified before sending
    add_to_notified "$ticket_key" "$reason"

    local email_body="Monitor Automation - Ticket Skipped (Needs Review)

Time: ${timestamp}
Ticket: ${ticket_key}
Summary: ${summary}

Reason: ${reason}

Please review this ticket manually:
${JIRA_BROWSE_URL}/${ticket_key}

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
QUICK ACTIONS

✅ Process this ticket automatically:
http://localhost:8765/process?ticket=${ticket_key}

🚫 Keep as manual handling:
http://localhost:8765/skip?ticket=${ticket_key}
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

This alert is sent when the automation is unsure how to handle a ticket.
"

    "$CLI_WORKSPACE" gmail send \
        --to "$MY_EMAIL" \
        --subject "[Monitor Auto] Needs Review: ${ticket_key}" \
        --body "$email_body" \
        --yes 2>&1 || true
}

# Search SHI shipment emails for a monitor service tag for a given person
# Looks for "Shipment Notification" emails containing "monitor" and extracts SN: pattern
# Args: reporter_name (e.g. "Jane Doe")
# Returns: service tag (e.g. "FKLN984") or empty
check_shi_email_for_service_tag() {
    local reporter_name="$1"

    # Search for SHI shipment emails containing "monitor" in the last 60 days
    local email_ids
    email_ids=$("$CLI_WORKSPACE" gmail list \
        --subject "Shipment Notification" \
        --contains "monitor" \
        --all-labels \
        --days 60 \
        --output json \
        --limit 20 2>/dev/null) || {
        echo ""
        return
    }

    # Check if any results
    local count
    count=$(echo "$email_ids" | jq 'length' 2>/dev/null) || {
        echo ""
        return
    }

    if [[ "$count" -eq 0 ]]; then
        echo ""
        return
    fi

    # Split reporter name into parts for stricter matching
    # "John Smith" should match "John Smith" but not "Johnson" or "Smithers"
    local reporter_lower
    reporter_lower=$(echo "$reporter_name" | tr '[:upper:]' '[:lower:]')
    local first_name last_name
    first_name=$(echo "$reporter_lower" | awk '{print $1}')
    last_name=$(echo "$reporter_lower" | awk '{print $NF}')

    # Check each email for the reporter's name
    for email_id in $(echo "$email_ids" | jq -r '.[].id' 2>/dev/null); do
        # Check snippet first (fast check) - contains "Name Ship To:" pattern
        local snippet
        snippet=$(echo "$email_ids" | jq -r --arg id "$email_id" '.[] | select(.id == $id) | .snippet' 2>/dev/null)
        local snippet_lower
        snippet_lower=$(echo "$snippet" | tr '[:upper:]' '[:lower:]')

        # STRICT MATCH: Both first AND last name must appear as whole words
        # This prevents "John" matching "Johnson" or "Smith" matching "Smithers"
        if ! echo "$snippet_lower" | grep -qwi "$first_name"; then
            continue  # First name not found as whole word
        fi
        if ! echo "$snippet_lower" | grep -qwi "$last_name"; then
            continue  # Last name not found as whole word
        fi

        # Reporter found in snippet — get full raw email and extract SN
        local raw_body
        raw_body=$("$CLI_WORKSPACE" gmail raw "$email_id" 2>/dev/null) || continue

        # Extract SN: pattern (Dell service tags)
        local sn
        sn=$(echo "$raw_body" | grep -oE 'SN:[A-Z0-9]{7}' | head -1 | sed 's/SN://' ) || true

        if [[ -n "$sn" ]]; then
            echo "$sn"
            return
        fi
    done

    echo ""
}

# Extract service tag from text (7-character alphanumeric pattern)
# Dell service tags: 7 chars, uppercase + numbers, MUST contain at least one digit
extract_service_tag() {
    local text="$1"
    local tag=""

    # SAFETY: Skip comments that look like templates or examples
    # These patterns indicate the comment is instructional, not a real service tag
    if echo "$text" | grep -qiE "automated follow-up|automated reminder|e\.g\.,|for example|such as|like [A-Z]{3}[0-9]|example:|sample:|template|instructions"; then
        echo ""
        return
    fi

    # SAFETY: Skip comments that mention "order" instructions (initial IT comments)
    if echo "$text" | grep -qiE "please (place|submit|make) (an |your )?order|order from SHI|once you receive"; then
        echo ""
        return
    fi

    # Convert to uppercase for matching
    local upper_text=$(echo "$text" | tr '[:lower:]' '[:upper:]')

    # First try: Look for "service tag" followed by the code (most reliable)
    tag=$(echo "$upper_text" | grep -oE 'SERVICE TAG[: =-]*[A-Z0-9]{7}' | grep -oE '[A-Z0-9]{7}$' | head -1) || true

    # Second try: Look for standalone 7-char alphanumeric (Dell service tag pattern)
    # Must contain at least one digit AND at least one letter to avoid false matches
    if [[ -z "$tag" ]]; then
        # Find all 7-char alphanumeric patterns
        local candidates=$(echo "$upper_text" | grep -oE '\b[A-Z0-9]{7}\b') || true
        for candidate in $candidates; do
            # Must contain at least one digit AND at least one letter
            if [[ "$candidate" =~ [0-9] ]] && [[ "$candidate" =~ [A-Z] ]]; then
                # Exclude common words, examples, and placeholder patterns
                local excluded_patterns="MONITOR|PENDING|REQUEST|WAITING|APPROVE|EXAMPLE|ABC1234|XYZ1234|TEST123|SAMPLE1|1234567|ABCDEFG"
                if [[ ! "$candidate" =~ ^($excluded_patterns)$ ]]; then
                    tag="$candidate"
                    break
                fi
            fi
        done
    fi

    echo "$tag"
}

# Generate initial comment for monitor order (no existing monitor)
generate_initial_comment() {
    local reporter_id="$1"
    local greeting
    if [[ -z "$reporter_id" || "$reporter_id" == "null" ]]; then
        greeting="Hi there"
    else
        greeting="Hi [~accountId:${reporter_id}]"
    fi
    cat <<EOF
${greeting},

Please place an order for a monitor from [SHI|https://docs.google.com/document/d/1Rofe8OMu1DExSF5GU0lCOBxzJ917P6tYXk5aisjfMuw/edit?tab=t.0#heading=h.z27x8yefc1ly] using this ticket number.

Note: SHI's website may display items as backordered; however, please proceed with placing the order as the stock information may not be accurate.

Once you receive the monitor, please type the Service Tag in a comment (found on the back of the monitor, 7 characters like "B24P984").

Note: Please type it out rather than attaching a photo so we can process your request quickly.

This is an automated comment.

Warm regards,
End User Management
EOF
}

# Generate comment when user already has a 32" monitor
# Args: reporter_name, reporter_vp_name
generate_has_32inch_comment() {
    local reporter_id="$1"
    local reporter_vp_name="$2"
    local greeting
    if [[ -z "$reporter_id" || "$reporter_id" == "null" ]]; then
        greeting="Hi there"
    else
        greeting="Hi [~accountId:${reporter_id}]"
    fi

    cat <<EOF
${greeting},

Our records show that you already have a 32 inch monitor assigned to you in ITAM. As per the current IT standard, each user is entitled to one 32 inch monitor.

If you would like to request an additional monitor, a valid business justification and approval will be required from:

- Your Department VP
- IT VP, IT Department VP

Please let us know if you would like to proceed.

This is an automated comment.

Warm regards,
End User Management
EOF
}

# Generate completion comment
generate_completion_comment() {
    local reporter_id="$1"
    local service_tag="$2"
    local greeting
    if [[ -z "$reporter_id" || "$reporter_id" == "null" ]]; then
        greeting="Hi there"
    else
        greeting="Hi [~accountId:${reporter_id}]"
    fi
    cat <<EOF
${greeting},

The monitor (${service_tag}) has been registered in our asset management system and assigned to you.

It was a pleasure assisting you. If you have any further questions or issues, please feel free to reach out.

Thank you, and have a great day.

This is an automated comment.

Warm regards,
End User Management
EOF
}

# Generate comment to request VP approval (Phase 2 - Reporter's VP)
generate_request_reporter_vp_comment() {
    local vp_account_id="$1"
    local reporter_account_id="$2"
    local current_monitor="$3"

    cat <<EOF
Hi [~accountId:${vp_account_id}],

[~accountId:${reporter_account_id}] has requested an additional 32 inch monitor. As per policy, this requires VP approval.

Could you please review and approve this request if appropriate?

Thank you.

This is an automated comment.

Warm regards,
End User Management
EOF
}

# Generate comment to request Assignee's VP approval (Phase 3)
generate_request_assignee_vp_comment() {
    local reporter_account_id="$1"
    local it_vp_account_id="$2"

    cat <<EOF
Hi [~accountId:${it_vp_account_id}],

The reporter's VP has approved this request.

As the IT Department VP, could you please provide final approval for this additional 32 inch monitor request?

Requester: [~accountId:${reporter_account_id}]
Request: Additional 32 inch monitor (user already has one assigned)

Thank you.

This is an automated comment.

Warm regards,
End User Management
EOF
}

# Generate comment after both VPs approve (Phase 4)
generate_approved_order_comment() {
    local reporter_id="$1"
    local greeting
    if [[ -z "$reporter_id" || "$reporter_id" == "null" ]]; then
        greeting="Hi there"
    else
        greeting="Hi [~accountId:${reporter_id}]"
    fi

    cat <<EOF
${greeting},

Please place an order for a monitor from [SHI|https://docs.google.com/document/d/1Rofe8OMu1DExSF5GU0lCOBxzJ917P6tYXk5aisjfMuw/edit?tab=t.0#heading=h.z27x8yefc1ly] using this ticket number.

Note: SHI's website may display items as backordered; however, please proceed with placing the order as the stock information may not be accurate.

Once you receive the monitor, please type the Service Tag in a comment (found on the back of the monitor, 7 characters like "B24P984").

Note: Please type it out rather than attaching a photo so we can process your request quickly.

This is an automated comment.

Warm regards,
End User Management
EOF
}

# Arrays to track processed tickets
declare -a NEW_TICKETS=()
declare -a NEW_TICKETS_ASSIGNEES=()
declare -a COMPLETED_TICKETS=()
declare -a FAILED_TICKETS=()
declare -a FAILED_REASONS=()

# JQL to find new monitor tickets (unassigned, in team queue)
# Primary: Equipment Choice = "Monitor Request" (portal "Request Type" dropdown)
# Fallback: keyword matching for older/emailed tickets
# JQL to find monitor tickets — Equipment Choice only
JQL_NEW="project = GTSD AND assignee = empty AND resolution = EMPTY AND \"internal team[select list (cascading)]\" IN cascadeOption(19198, 19530) AND \"Equipment Choice\" = \"Monitor Request\" ORDER BY created ASC"

echo ""
echo "==========================================="
echo "  Auto-Resolve Monitor Tickets Script"
echo "==========================================="
echo ""

if $DRY_RUN; then
    log_warn "DRY RUN MODE - No changes will be made"
    log_warn "Run with --execute to actually process tickets"
    echo ""
fi

# Fetch GTSD service account credentials
fetch_service_account_creds

# Fetch ITAM Platform API token
fetch_itam_token
echo ""

# Initialize state file
init_state_file

# Check BigQuery connectivity for VP lookup (|| true so transient failures don't kill the run)
check_bigquery_auth || true
echo ""

# Load learned keywords from feedback loop
load_learned_keywords
echo ""

# ============================================
# PHASE 1: Process NEW monitor tickets
# ============================================
echo "==========================================="
log_step "PHASE 1: Finding new monitor tickets..."
echo "==========================================="

SEARCH_RESULT=$("$CLI_JIRA" search --jql "$JQL_NEW" --max 50 2>&1) || {
    log_error "Failed to search tickets: $SEARCH_RESULT"
    exit 1
}

TICKET_KEYS=$(echo "$SEARCH_RESULT" | jq -r '.issues[]?.key // empty' 2>/dev/null)

if [[ -z "$TICKET_KEYS" ]]; then
    log_info "No new monitor tickets found."
else
    TICKET_COUNT=$(echo "$TICKET_KEYS" | wc -l | tr -d ' ')
    log_info "Found ${TICKET_COUNT} new monitor ticket(s)"
    echo ""

    for TICKET_KEY in $TICKET_KEYS; do
        # Skip if already in waiting state (service tag)
        if is_waiting "$TICKET_KEY"; then
            log_info "${TICKET_KEY}: Already being tracked (waiting for service tag), skipping..."
            continue
        fi

        # Skip if already in approval workflow
        if [[ -n "$(get_ticket_phase "$TICKET_KEY")" ]]; then
            log_info "${TICKET_KEY}: Already in approval workflow, skipping..."
            continue
        fi

        echo "----------------------------------------"
        log_info "Processing NEW: ${TICKET_KEY}"

        # Get ticket details
        TICKET_DETAILS=$("$CLI_JIRA" issue "$TICKET_KEY" 2>&1) || {
            log_error "Failed to get details for ${TICKET_KEY}"
            FAILED_TICKETS+=("$TICKET_KEY")
            FAILED_REASONS+=("Could not fetch ticket details")
            continue
        }

        SUMMARY=$(echo "$TICKET_DETAILS" | jq -r '.fields.summary // .summary // "N/A"' 2>/dev/null)
        DESCRIPTION=$(echo "$TICKET_DETAILS" | jq -r '.fields.description // .description // ""' 2>/dev/null)

        # Get Equipment Choice + reporter via Jira API (cli-jira doesn't return these)
        TICKET_API=$(curl -s --connect-timeout 10 --max-time 30 -u "${SA_EMAIL}:${SA_TOKEN}" \
            "${JIRA_API_GATEWAY}/rest/api/3/issue/${TICKET_KEY}?fields=reporter,customfield_10367,customfield_10456" \
            -H "Accept: application/json")
        EQUIPMENT_CHOICE=$(echo "$TICKET_API" | jq -r '.fields.customfield_10367.value // ""' 2>/dev/null)
        REPORTER_NAME=$(echo "$TICKET_API" | jq -r '.fields.reporter.displayName // "there"' 2>/dev/null)
        REPORTER_EMAIL=$(echo "$TICKET_API" | jq -r '.fields.reporter.emailAddress // ""' 2>/dev/null)
        REPORTER_ACCOUNT_ID=$(echo "$TICKET_API" | jq -r '.fields.reporter.accountId // ""' 2>/dev/null)
        TICKET_LOCATION=$(echo "$TICKET_API" | jq -r '.fields.customfield_10456 // ""' 2>/dev/null)

        echo "  Summary: ${SUMMARY}"
        echo "  Reporter: ${REPORTER_NAME} (${REPORTER_EMAIL})"
        echo "  Location: ${TICKET_LOCATION:-Not set}"
        echo "  Equipment Choice: ${EQUIPMENT_CHOICE:-Not set}"

        # STEP 1: Check location FIRST — USA/Canada only
        REPORTER_REGION=$(get_person_region "$REPORTER_EMAIL")
        if [[ "$REPORTER_REGION" == "unknown" ]]; then
            log_info "  Could not determine region — skipping for manual handling"
            if ! $DRY_RUN; then
                send_confusion_alert "$TICKET_KEY" "Could not verify region for ${REPORTER_EMAIL}" "$SUMMARY"
            fi
            continue
        fi
        if [[ "$REPORTER_REGION" != "north_america" ]]; then
            log_info "  User is NOT in North America (${REPORTER_REGION}) - Skipping"
            continue
        fi

        # Safety gate: only process Equipment Choice = "Monitor Request"
        if [[ "$EQUIPMENT_CHOICE" != "Monitor Request" ]]; then
            log_info "  Skipping - Equipment Choice is '${EQUIPMENT_CHOICE:-Not set}' (not Monitor Request)"
            continue
        fi

        echo "  Description: ${DESCRIPTION:0:150}"
        echo "  Reporter: ${REPORTER_NAME} (${REPORTER_EMAIL})"

        # Sanity check: summary or description must mention monitor/display/screen
        # Users sometimes select wrong Equipment Choice (e.g. keyboard with "Monitor Request")
        COMBINED_LOWER=$(echo "$SUMMARY $DESCRIPTION" | tr '[:upper:]' '[:lower:]')
        if ! echo "$COMBINED_LOWER" | grep -qiE "monitor|display|screen|dell p3225"; then
            log_warn "  Equipment Choice = Monitor Request but no monitor keyword in summary/description — flagging for review"
            if ! $DRY_RUN; then
                send_confusion_alert "$TICKET_KEY" "Equipment Choice = Monitor Request but summary/description mentions no monitor (${SUMMARY})" "$SUMMARY"
            fi
            continue
        fi
        echo "  Equipment Choice: ${EQUIPMENT_CHOICE:-Not set}"

        # Check learned exclusions (full title match from Skip feedback)
        if [[ ${#LEARNED_MONITOR_EXCLUSION_TITLES[@]} -gt 0 ]]; then
            if matches_learned_monitor_exclusion "$SUMMARY"; then
                log_info "  Skipping - matched learned exclusion title"
                continue
            fi
        fi

        # Equipment Choice = "Monitor Request" is already confirmed by JQL + gate
        # Just log for awareness
        log_info "  Equipment Choice = Monitor Request — proceeding"

        # Check if user is an intern — interns get monitor shipped from office, not SHI
        IS_INTERN=$(is_intern "$REPORTER_EMAIL")
        if [[ "$IS_INTERN" == "true" ]]; then
            log_info "  User is an INTERN — shipping monitor from office (not SHI)"
            if $DRY_RUN; then
                log_warn "Would post intern comment and transition to Pending"
            else
                # Assign to team member
                get_next_assignee
                sa_assign_ticket "$TICKET_KEY" "$CURRENT_ASSIGNEE_ID" || true

                # Post intern comment
                COMMENT_TEXT=$(generate_intern_comment "$REPORTER_ACCOUNT_ID")
                post_comment "$TICKET_KEY" "$COMMENT_TEXT" || {
                    log_error "Failed to post intern comment on ${TICKET_KEY}"
                    FAILED_TICKETS+=("$TICKET_KEY")
                    FAILED_REASONS+=("Failed to post intern comment")
                    continue
                }

                # Add label
                add_automation_label "$TICKET_KEY" || true

                # Transition to Pending (waiting for address)
                sa_transition_ticket "$TICKET_KEY" "Pending" || true

                log_success "Processed GTSD intern ticket ${TICKET_KEY} — waiting for address"
                NEW_TICKETS+=("$TICKET_KEY")
                NEW_TICKETS_ASSIGNEES+=("$CURRENT_ASSIGNEE_NAME")
                save_rotation_index "$NEXT_ROTATION_INDEX"
            fi
            continue
        fi

        # Check for on-behalf and multi-monitor requests — these need manual handling
        COMBINED_TEXT_LOWER=$(echo "$SUMMARY $DESCRIPTION" | tr '[:upper:]' '[:lower:]')
        ON_BEHALF_PATTERNS="on behalf|for .* who joined|for .* new hire|for .* new employee|requesting for |request for .* employee|monitors for "
        MULTI_MONITOR_PATTERNS="2 monitors|two monitors|dual.monitor setup|multiple monitors|3 monitors|three monitors|dual monitor|dual screen"
        if echo "$COMBINED_TEXT_LOWER" | grep -qiE "$ON_BEHALF_PATTERNS"; then
            log_info "  ON-BEHALF request detected - requires manual handling (need to verify beneficiary)"
            if ! $DRY_RUN; then
                send_confusion_alert "$TICKET_KEY" "On-behalf monitor request - automation cannot determine beneficiary" "$SUMMARY"
            fi
            continue
        fi
        if echo "$COMBINED_TEXT_LOWER" | grep -qiE "$MULTI_MONITOR_PATTERNS"; then
            log_info "  MULTI-MONITOR request detected - requires manual handling (VP approval needed)"
            if ! $DRY_RUN; then
                send_confusion_alert "$TICKET_KEY" "Multi-monitor request - needs business justification and VP approval" "$SUMMARY"
            fi
            continue
        fi

        # Check if reporter already has monitors in ITAM
        MONITOR_INFO="none|0"
        if [[ -n "$REPORTER_EMAIL" ]]; then
            MONITOR_INFO=$(get_user_monitor_info "$REPORTER_EMAIL")
        fi
        MONITOR_STATUS="${MONITOR_INFO%%|*}"
        MONITOR_COUNT="${MONITOR_INFO##*|}"
        if [[ "$MONITOR_STATUS" == "has_monitor" ]]; then
            log_info "  Reporter has ${MONITOR_COUNT} existing monitor(s) in ITAM"
        fi

        # Get next team member for assignment
        get_next_assignee

        if $DRY_RUN; then
            log_warn "Would assign ticket to: ${CURRENT_ASSIGNEE_NAME}"
            case "$MONITOR_STATUS" in
                "32inch")
                    log_info "Looking up reporter's VP for approval workflow..."
                    VP_INFO=$(find_person_vp "$REPORTER_EMAIL")
                    if [[ -n "$VP_INFO" ]]; then
                        REPORTER_VP_NAME="${VP_INFO%%|*}"
                        log_info "  Reporter's VP: ${REPORTER_VP_NAME}"
                        log_warn "Would request approval from: ${REPORTER_VP_NAME} + ${IT_VP_NAME}"
                        log_warn "Would add POLICY comment (user already has 32\" monitor)"
                        log_warn "Would set to Pending (waiting for user response)"
                    else
                        log_error "Could not determine reporter's VP - would mark as FAILED"
                        FAILED_TICKETS+=("$TICKET_KEY")
                        FAILED_REASONS+=("Could not determine reporter's VP for approval workflow")
                        continue
                    fi
                    ;;
                "none")
                    log_warn "Would add SHI order comment"
                    log_warn "Would add to waiting state for service tag"
                    ;;
                *)
                    log_warn "Would SKIP - unexpected monitor status: ${MONITOR_STATUS}"
                    FAILED_TICKETS+=("$TICKET_KEY")
                    FAILED_REASONS+=("Unexpected monitor status: ${MONITOR_STATUS}")
                    continue
                    ;;
            esac
            NEW_TICKETS+=("$TICKET_KEY")
            NEW_TICKETS_ASSIGNEES+=("$CURRENT_ASSIGNEE_NAME")
        else
            # Assign to team member (round-robin)
            log_info "Assigning ticket to ${CURRENT_ASSIGNEE_NAME}..."
            ASSIGN_RESULT=$(sa_assign_ticket "$TICKET_KEY" "$CURRENT_ASSIGNEE_ID" 2>&1) || {
                log_error "Failed to assign ${TICKET_KEY}: $ASSIGN_RESULT"
                FAILED_TICKETS+=("$TICKET_KEY")
                FAILED_REASONS+=("Could not assign ticket")
                continue
            }

            # Generate appropriate comment based on existing monitor
            NEEDS_SERVICE_TAG=false
            NEEDS_APPROVAL_WORKFLOW=false
            case "$MONITOR_STATUS" in
                "32inch")
                    log_info "Looking up reporter's VP for approval workflow..."
                    VP_INFO=$(find_person_vp "$REPORTER_EMAIL")
                    if [[ -z "$VP_INFO" ]]; then
                        log_error "Could not determine reporter's VP - marking as FAILED"
                        FAILED_TICKETS+=("$TICKET_KEY")
                        FAILED_REASONS+=("Could not determine reporter's VP for approval workflow")
                        continue
                    fi
                    REPORTER_VP_NAME="${VP_INFO%%|*}"
                    REPORTER_VP_EMAIL="${VP_INFO##*|}"
                    log_info "  Reporter's VP: ${REPORTER_VP_NAME} (${REPORTER_VP_EMAIL})"

                    # Get VP's Jira account ID
                    REPORTER_VP_ACCOUNT_ID=$(get_jira_account_id "$REPORTER_VP_EMAIL")
                    if [[ -z "$REPORTER_VP_ACCOUNT_ID" ]]; then
                        log_error "Could not find VP's Jira account - marking as FAILED"
                        FAILED_TICKETS+=("$TICKET_KEY")
                        FAILED_REASONS+=("Could not find VP Jira account for ${REPORTER_VP_EMAIL}")
                        continue
                    fi

                    log_info "Adding policy comment (user has 32\" monitor)..."
                    COMMENT_TEXT=$(generate_has_32inch_comment "$REPORTER_ACCOUNT_ID" "$REPORTER_VP_NAME")
                    NEEDS_SERVICE_TAG=false
                    NEEDS_APPROVAL_WORKFLOW=true
                    ;;
                "none")
                    log_info "Adding SHI order comment..."
                    COMMENT_TEXT=$(generate_initial_comment "$REPORTER_ACCOUNT_ID")
                    NEEDS_SERVICE_TAG=true
                    NEEDS_APPROVAL_WORKFLOW=false
                    ;;
                *)
                    log_error "Unexpected monitor status: ${MONITOR_STATUS}"
                    FAILED_TICKETS+=("$TICKET_KEY")
                    FAILED_REASONS+=("Unexpected monitor status: ${MONITOR_STATUS}")
                    continue
                    ;;
            esac

            # Check if automation already commented on this ticket (prevent duplicates)
            EXISTING_AUTO_COMMENT=$("$CLI_JIRA" comment list "$TICKET_KEY" 2>&1 | jq -r '.comments[] | select(.author == "EUM Automation Account") | .id' 2>/dev/null | head -1) || true
            if [[ -n "$EXISTING_AUTO_COMMENT" ]]; then
                log_warn "  Automation already commented on ${TICKET_KEY} — skipping to prevent duplicate"
                # Recovery: if ticket was commented but not tracked (crash recovery), add to waiting now
                IN_WAITING=$(jq -r --arg key "$TICKET_KEY" '.waiting_for_service_tag[$key] // empty' "$STATE_FILE" 2>/dev/null)
                IN_APPROVAL=$(jq -r --arg key "$TICKET_KEY" '.waiting_for_approval[$key] // empty' "$STATE_FILE" 2>/dev/null)
                if [[ -z "$IN_WAITING" && -z "$IN_APPROVAL" ]]; then
                    log_warn "  Recovering orphaned ticket - adding to waiting state"
                    add_to_waiting "$TICKET_KEY" "$REPORTER_EMAIL" "$REPORTER_NAME" "$REPORTER_ACCOUNT_ID"
                fi
                continue
            fi

            # Add Automation-IT label
            add_automation_label "$TICKET_KEY"

            COMMENT_RESULT=$(post_comment "$TICKET_KEY" "$COMMENT_TEXT" 2>&1) || {
                log_error "Failed to comment on ${TICKET_KEY}: $COMMENT_RESULT"
                FAILED_TICKETS+=("$TICKET_KEY")
                FAILED_REASONS+=("Could not add comment")
                continue
            }

            # Transition to Pending with reason "Waiting on Internal Team"
            log_info "Setting status to Pending..."
            PENDING_RESULT=$(sa_transition_ticket "$TICKET_KEY" "Pending" "" "\"customfield_10339\": {\"id\": \"10698\"}" 2>&1) || {
                log_error "Failed to set pending status: $PENDING_RESULT"
                # Continue anyway - not critical
            }

            # Add to appropriate tracking state
            if [[ "$NEEDS_SERVICE_TAG" == "true" ]]; then
                add_to_waiting "$TICKET_KEY" "$REPORTER_EMAIL" "$REPORTER_NAME" "$REPORTER_ACCOUNT_ID"
                log_success "Processed ${TICKET_KEY} -> ${CURRENT_ASSIGNEE_NAME} - Now waiting for service tag"
            elif [[ "$NEEDS_APPROVAL_WORKFLOW" == "true" ]]; then
                add_to_approval_workflow "$TICKET_KEY" "$REPORTER_EMAIL" "$REPORTER_NAME" \
                    "$REPORTER_VP_NAME" "$REPORTER_VP_EMAIL" "$REPORTER_VP_ACCOUNT_ID" "waiting_user_confirm" "$REPORTER_ACCOUNT_ID"
                log_success "Processed ${TICKET_KEY} -> ${CURRENT_ASSIGNEE_NAME} - Added to VP approval workflow"
            else
                log_success "Processed ${TICKET_KEY} -> ${CURRENT_ASSIGNEE_NAME} - Waiting for user response on policy"
            fi
            NEW_TICKETS+=("$TICKET_KEY")
            NEW_TICKETS_ASSIGNEES+=("$CURRENT_ASSIGNEE_NAME")

            # Save rotation index after successful assignment
            save_rotation_index "$NEXT_ROTATION_INDEX"
        fi
    done
fi

echo ""

# ============================================
# PHASE 2: Check WAITING tickets for service tags
# ============================================
echo "==========================================="
log_step "PHASE 2: Checking waiting tickets for service tags..."
echo "==========================================="

WAITING_TICKETS=$(get_waiting_tickets)

if [[ -z "$WAITING_TICKETS" ]]; then
    log_info "No tickets waiting for service tags."
else
    WAITING_COUNT=$(echo "$WAITING_TICKETS" | wc -l | tr -d ' ')
    log_info "Checking ${WAITING_COUNT} waiting ticket(s)"
    echo ""

    for TICKET_KEY in $WAITING_TICKETS; do
        echo "----------------------------------------"
        log_info "Checking: ${TICKET_KEY}"

        # Get ticket info from state
        REPORTER_EMAIL=$(jq -r --arg key "$TICKET_KEY" '.waiting_for_service_tag[$key].email' "$STATE_FILE")
        REPORTER_NAME=$(jq -r --arg key "$TICKET_KEY" '.waiting_for_service_tag[$key].name' "$STATE_FILE")
        REPORTER_ACCOUNT_ID=$(jq -r --arg key "$TICKET_KEY" '.waiting_for_service_tag[$key].account_id // ""' "$STATE_FILE")

        # Get ticket status first
        TICKET_DETAILS=$("$CLI_JIRA" issue "$TICKET_KEY" 2>&1) || {
            log_warn "Failed to get ticket ${TICKET_KEY} - transient error, will retry next run"
            continue
        }

        CURRENT_STATUS=$(echo "$TICKET_DETAILS" | jq -r '.status // "Unknown"')
        SUMMARY=$(echo "$TICKET_DETAILS" | jq -r '.summary // "Monitor request"')

        # Skip if already resolved/closed
        if [[ "$CURRENT_STATUS" == "Resolved" || "$CURRENT_STATUS" == "Closed" ]]; then
            log_info "  Ticket already ${CURRENT_STATUS}, removing from tracking"
            remove_from_waiting "$TICKET_KEY"
            continue
        fi

        # Get comments
        COMMENTS=$("$CLI_JIRA" comment list "$TICKET_KEY" 2>&1) || {
            log_error "Failed to get comments for ${TICKET_KEY}"
            continue
        }

        # SAFETY: Only look for service tags in comments from the REPORTER (not IT staff)
        # This prevents automation comments or IT staff examples from being matched
        SERVICE_TAG=""
        while IFS= read -r comment_line; do
            COMMENT_AUTHOR=$(echo "$comment_line" | jq -r '.author // ""')
            COMMENT_TEXT=$(echo "$comment_line" | jq -r '.text // ""')
            COMMENT_AUTHOR_ID=$(echo "$comment_line" | jq -r '.author_account_id // ""')

            # Skip comments from IT team members (automation safety)
            IT_TEAM_IDS="<ATLASSIAN_ACCOUNT_ID_1>|<ATLASSIAN_ACCOUNT_ID_2>|<ATLASSIAN_ACCOUNT_ID_3>|<ATLASSIAN_ACCOUNT_ID_4>|<ATLASSIAN_ACCOUNT_ID_5>"
            if [[ "$COMMENT_AUTHOR_ID" =~ $IT_TEAM_IDS ]]; then
                continue  # Skip IT team comments
            fi

            # Skip Automation for Jira and EUM Automation Account comments
            if [[ "$COMMENT_AUTHOR" == "Automation for Jira" || "$COMMENT_AUTHOR" == "EUM Automation Account" ]]; then
                continue
            fi

            TAG=$(extract_service_tag "$COMMENT_TEXT")
            if [[ -n "$TAG" ]]; then
                SERVICE_TAG="$TAG"
                log_info "  Service tag found in comment by: ${COMMENT_AUTHOR}"
                break
            fi
        done < <(echo "$COMMENTS" | jq -c '.comments[]' 2>/dev/null)

        # If no service tag in comments, check SHI shipment emails
        if [[ -z "$SERVICE_TAG" ]]; then
            log_info "  No service tag in comments, checking SHI shipment emails..."
            EMAIL_TAG=$(check_shi_email_for_service_tag "$REPORTER_NAME")
            if [[ -n "$EMAIL_TAG" ]]; then
                SERVICE_TAG="$EMAIL_TAG"
                log_info "  Service tag found in SHI email: ${SERVICE_TAG}"
            fi
        fi

        if [[ -z "$SERVICE_TAG" ]]; then
            DAYS_WAITING=$(get_days_waiting "$TICKET_KEY")
            log_info "  No service tag found yet (waiting ${DAYS_WAITING} days) - will check again next run"
            continue
        fi

        log_info "  Found service tag: ${SERVICE_TAG}"

        TICKET_URL="${JIRA_BROWSE_URL}/${TICKET_KEY}"

        if $DRY_RUN; then
            # Check if asset exists
            ASSET_ID=$(search_itam_asset "$SERVICE_TAG")
            if [[ -n "$ASSET_ID" ]]; then
                # Check current assignee
                CURRENT_ASSIGNEE=$(get_itam_asset_assignee "$ASSET_ID")
                if [[ -n "$CURRENT_ASSIGNEE" && "$CURRENT_ASSIGNEE" != "$REPORTER_EMAIL" ]]; then
                    log_error "  WOULD STOP: Asset ${SERVICE_TAG} already assigned to ${CURRENT_ASSIGNEE} (mismatch!)"
                    continue
                fi
                log_warn "Would UPDATE existing asset (ID: ${ASSET_ID})"
            else
                log_warn "Would CREATE new asset for ${SERVICE_TAG}"
            fi
            log_warn "Would assign to ${REPORTER_EMAIL}, Status=Deployed, Location=Remote"
            log_warn "Would add completion comment"
            log_warn "Would resolve ticket with Resolution=Done"
            log_warn "Would remove from waiting state"
            COMPLETED_TICKETS+=("$TICKET_KEY:$SERVICE_TAG")
        else
            # Check if asset exists
            ASSET_ID=$(search_itam_asset "$SERVICE_TAG")

            if [[ -n "$ASSET_ID" ]]; then
                # SAFETY CHECK: Verify asset isn't already assigned to a DIFFERENT person
                CURRENT_ASSIGNEE=$(get_itam_asset_assignee "$ASSET_ID")
                if [[ -n "$CURRENT_ASSIGNEE" && "$CURRENT_ASSIGNEE" != "$REPORTER_EMAIL" ]]; then
                    # Asset is assigned to someone else! Do NOT auto-reassign
                    log_error "  SAFETY STOP: Asset ${SERVICE_TAG} is already assigned to ${CURRENT_ASSIGNEE}"
                    log_error "  This ticket reporter is ${REPORTER_EMAIL} - MISMATCH!"
                    send_confusion_alert "$TICKET_KEY" "Asset ${SERVICE_TAG} already assigned to different person (${CURRENT_ASSIGNEE})" "$SUMMARY"
                    FAILED_TICKETS+=("$TICKET_KEY")
                    FAILED_REASONS+=("Asset already assigned to different person")
                    continue
                fi

                # Update existing asset (either unassigned or already assigned to this person)
                log_info "  Updating existing asset (ID: ${ASSET_ID})..."
                UPDATE_RESULT=$(update_itam_asset "$ASSET_ID" "$REPORTER_EMAIL" "$TICKET_KEY")
                if [[ -z "$UPDATE_RESULT" ]]; then
                    log_error "  Failed to update asset"
                    FAILED_TICKETS+=("$TICKET_KEY")
                    FAILED_REASONS+=("Failed to update ITAM asset ${SERVICE_TAG}")
                    continue
                fi
                log_success "  Asset updated successfully"
            else
                # Create new asset
                log_info "  Creating new asset..."
                CREATE_RESULT=$(create_itam_asset "$SERVICE_TAG" "$REPORTER_EMAIL" "$TICKET_KEY")
                if [[ -z "$CREATE_RESULT" ]]; then
                    log_error "  Failed to create asset"
                    FAILED_TICKETS+=("$TICKET_KEY")
                    FAILED_REASONS+=("Failed to create ITAM asset for ${SERVICE_TAG}")
                    continue
                fi
                log_success "  Asset created (ID: ${CREATE_RESULT})"
            fi

            # VERIFY assignment before proceeding — never resolve without confirmed ITAM assignment
            VERIFY_RESULT=$(curl -s --connect-timeout 10 --max-time 30 \
                -H "X-API-Token: ${NEW_ITAM_TOKEN}" \
                -H "Accept: application/json" \
                "${NEW_ITAM_URL}/assets?search=${SERVICE_TAG}")
            VERIFIED_EMAIL=$(echo "$VERIFY_RESULT" | jq -r '.items[0].assigned_user_email // empty' 2>/dev/null)
            if [[ -z "$VERIFIED_EMAIL" ]]; then
                log_error "  ITAM assignment NOT confirmed for ${SERVICE_TAG} — will NOT resolve ticket"
                FAILED_TICKETS+=("$TICKET_KEY")
                FAILED_REASONS+=("ITAM asset created but assignment failed — manual fix needed")
                continue
            fi
            log_success "  ITAM assignment verified: ${VERIFIED_EMAIL}"

            # IMPORTANT: Remove from waiting state FIRST to prevent duplicate processing
            remove_from_waiting "$TICKET_KEY"
            log_info "  Removed from waiting state (prevents duplicate processing)"

            # Check if completion comment already posted (prevent duplicates)
            EXISTING_COMPLETION=$(echo "$COMMENTS" | jq -r '.comments[] | select(.author == "EUM Automation Account") | .text' | grep -i "has been registered" | head -1) || true
            if [[ -n "$EXISTING_COMPLETION" ]]; then
                log_info "  Completion comment already posted - skipping comment, just resolving"
            else
                # Add completion comment
                log_info "  Adding completion comment..."
                COMMENT_TEXT=$(generate_completion_comment "$REPORTER_ACCOUNT_ID" "$SERVICE_TAG")
                COMMENT_RESULT=$(post_comment "$TICKET_KEY" "$COMMENT_TEXT" 2>&1) || {
                    log_error "  Failed to add completion comment"
                }
            fi

            # Resolve ticket (try "Resolved", fall back to "Mark as done" for task tickets)
            log_info "  Resolving ticket..."
            RESOLVE_SUCCESS=false
            if sa_transition_ticket "$TICKET_KEY" "$TARGET_STATUS" "Done"; then
                RESOLVE_SUCCESS=true
            else
                log_warn "  Resolved transition not available, trying 'Mark as done' (task ticket)..."
                if sa_transition_ticket "$TICKET_KEY" "Mark as done" "Done"; then
                    RESOLVE_SUCCESS=true
                else
                    log_error "  Failed to resolve ticket (both 'Resolve' and 'Mark as done' transitions failed)"
                fi
            fi

            if $RESOLVE_SUCCESS; then
                log_success "Completed ${TICKET_KEY} with service tag ${SERVICE_TAG}"
                COMPLETED_TICKETS+=("$TICKET_KEY:$SERVICE_TAG")
            else
                FAILED_TICKETS+=("$TICKET_KEY")
                FAILED_REASONS+=("Ticket commented and ITAM updated but resolve transition failed")
            fi
        fi
    done
fi

echo ""

# ============================================
# PHASE 3: Process VP Approval Workflow
# ============================================
echo "==========================================="
log_step "PHASE 3: Processing VP approval workflow..."
echo "==========================================="

APPROVAL_TICKETS=$(get_approval_workflow_tickets)

if [[ -z "$APPROVAL_TICKETS" ]]; then
    log_info "No tickets in VP approval workflow."
else
    APPROVAL_COUNT=$(echo "$APPROVAL_TICKETS" | wc -l | tr -d ' ')
    log_info "Checking ${APPROVAL_COUNT} ticket(s) in approval workflow"
    echo ""

    for TICKET_KEY in $APPROVAL_TICKETS; do
        echo "----------------------------------------"
        log_info "Checking: ${TICKET_KEY}"

        # Get approval info from state
        APPROVAL_INFO=$(get_ticket_approval_info "$TICKET_KEY")
        if [[ -z "$APPROVAL_INFO" || "$APPROVAL_INFO" == "null" ]]; then
            log_error "  No approval info found for ${TICKET_KEY} - removing from tracking"
            remove_from_approval_workflow "$TICKET_KEY"
            continue
        fi
        CURRENT_PHASE=$(echo "$APPROVAL_INFO" | jq -r '.phase')
        REPORTER_EMAIL=$(echo "$APPROVAL_INFO" | jq -r '.email')
        REPORTER_NAME=$(echo "$APPROVAL_INFO" | jq -r '.name')
        REPORTER_ACCOUNT_ID=$(echo "$APPROVAL_INFO" | jq -r '.account_id // ""')
        REPORTER_VP_NAME=$(echo "$APPROVAL_INFO" | jq -r '.reporter_vp_name')
        REPORTER_VP_EMAIL=$(echo "$APPROVAL_INFO" | jq -r '.reporter_vp_email')
        REPORTER_VP_ACCOUNT_ID=$(echo "$APPROVAL_INFO" | jq -r '.reporter_vp_account_id')

        log_info "  Current phase: ${CURRENT_PHASE}"

        # Get ticket status
        TICKET_DETAILS=$("$CLI_JIRA" issue "$TICKET_KEY" 2>&1) || {
            log_error "Failed to get ticket ${TICKET_KEY}, removing from tracking"
            remove_from_approval_workflow "$TICKET_KEY"
            continue
        }

        CURRENT_STATUS=$(echo "$TICKET_DETAILS" | jq -r '.status // "Unknown"')

        # Skip if already resolved/closed
        if [[ "$CURRENT_STATUS" == "Resolved" || "$CURRENT_STATUS" == "Closed" ]]; then
            log_info "  Ticket already ${CURRENT_STATUS}, removing from tracking"
            remove_from_approval_workflow "$TICKET_KEY"
            continue
        fi

        # Get latest comments
        COMMENTS=$("$CLI_JIRA" comment list "$TICKET_KEY" 2>&1) || {
            log_error "Failed to get comments for ${TICKET_KEY}"
            continue
        }

        case "$CURRENT_PHASE" in
            "waiting_user_confirm")
                # Check if user said "yes, proceed"
                # Check for user confirmation - accept various natural responses
                # Matches: yes, sure, go ahead, proceed, ok, okay, please, confirm, approved, do it, let's go, etc.
                # Filter out IT team and EUM SA — only accept confirmation from the reporter/customer
                USER_CONFIRMED=$(echo "$COMMENTS" | jq -r '.comments[] | select(.author_account_id != "<ATLASSIAN_ACCOUNT_ID_1>" and .author_account_id != "<ATLASSIAN_ACCOUNT_ID_2>" and .author_account_id != "<ATLASSIAN_ACCOUNT_ID_3>" and .author_account_id != "<ATLASSIAN_ACCOUNT_ID_4>" and .author_account_id != "<ATLASSIAN_ACCOUNT_ID_5>" and .author_account_id != "<ATLASSIAN_ACCOUNT_ID_6>" and .author != "Automation for Jira") | .text' | grep -iE "^(yes|yeah|yep|sure|ok|okay|go ahead|proceed|confirm|approved|do it|let'?s go|i agree|i confirm|please proceed|yes please|go for it)" | head -1) || true

                if [[ -n "$USER_CONFIRMED" ]]; then
                    log_info "  User confirmed - proceeding to Reporter's VP approval"

                    if $DRY_RUN; then
                        log_warn "Would transition to 'Waiting for approval'"
                        log_warn "Would add ${REPORTER_VP_NAME} as approver"
                        log_warn "Would update phase to waiting_reporter_vp"
                    else
                        # Transition to Waiting for approval
                        sa_transition_ticket "$TICKET_KEY" "Waiting for approval" 2>&1 || log_warn "  Transition to 'Waiting for approval' failed (may already be in that status)"

                        # Set approver
                        set_ticket_approvers "$TICKET_KEY" "$REPORTER_VP_ACCOUNT_ID"

                        # Check for existing VP request comment before posting (prevent duplicates)
                        EXISTING_VP_REQUEST=$(echo "$COMMENTS" | jq -r '.comments[] | select(.author == "EUM Automation Account") | .text' | grep -i "requires.*approval" | head -1) || true
                        if [[ -z "$EXISTING_VP_REQUEST" ]]; then
                            COMMENT_TEXT=$(generate_request_reporter_vp_comment "$REPORTER_VP_ACCOUNT_ID" "$REPORTER_ACCOUNT_ID" "P3225DE")
                            if ! post_comment "$TICKET_KEY" "$COMMENT_TEXT" 2>&1; then
                                log_error "  Failed to post VP approval comment — not updating phase"
                                continue
                            fi
                        else
                            log_info "  VP request comment already posted, skipping duplicate"
                        fi

                        # Update phase
                        update_approval_phase "$TICKET_KEY" "waiting_reporter_vp"

                        log_success "  Moved to waiting_reporter_vp phase"
                    fi
                else
                    log_info "  Still waiting for user confirmation"
                fi
                ;;

            "waiting_reporter_vp")
                # Check if Reporter's VP actually posted an approval comment
                # Look for approval keywords from the VP's account ID specifically
                VP_APPROVAL_COMMENT=$(echo "$COMMENTS" | jq -r --arg vp_id "$REPORTER_VP_ACCOUNT_ID" \
                    '.comments[] | select(.author_account_id == $vp_id) | .text' | \
                    grep -iE "^(yes|yeah|yep|sure|ok|okay|approved|approve|go ahead|proceed|confirm|i approve|lgtm|looks good|agreed|accept)" | head -1) || true

                if [[ -n "$VP_APPROVAL_COMMENT" ]]; then
                    log_info "  Reporter's VP approved (comment: '${VP_APPROVAL_COMMENT:0:30}...') - proceeding to IT VP approval"

                    # Get IT VP's account ID
                    ASSIGNEE_VP_ACCOUNT_ID=$(get_jira_account_id "$IT_VP_EMAIL")
                    if [[ -z "$ASSIGNEE_VP_ACCOUNT_ID" ]]; then
                        log_error "  Failed to get IT VP account ID for ${IT_VP_EMAIL}"
                        continue
                    fi

                    if $DRY_RUN; then
                        log_warn "Would transition to 'Waiting for approval'"
                        log_warn "Would add ${IT_VP_NAME} as approver"
                        log_warn "Would update phase to waiting_assignee_vp"
                    else
                        # Transition to Waiting for approval
                        sa_transition_ticket "$TICKET_KEY" "Waiting for approval" 2>&1 || log_warn "  Transition to 'Waiting for approval' failed (may already be in that status)"

                        # Set approver (IT VP)
                        set_ticket_approvers "$TICKET_KEY" "$ASSIGNEE_VP_ACCOUNT_ID"

                        # Check for existing IT VP request comment before posting (prevent duplicates)
                        EXISTING_ITVP_REQUEST=$(echo "$COMMENTS" | jq -r '.comments[] | select(.author == "EUM Automation Account") | .text' | grep -i "IT VP" | head -1) || true
                        if [[ -z "$EXISTING_ITVP_REQUEST" ]]; then
                            COMMENT_TEXT=$(generate_request_assignee_vp_comment "$REPORTER_ACCOUNT_ID" "$ASSIGNEE_VP_ACCOUNT_ID")
                            if ! post_comment "$TICKET_KEY" "$COMMENT_TEXT" 2>&1; then
                                log_error "  Failed to post IT VP approval comment — not updating phase"
                                continue
                            fi
                        else
                            log_info "  IT VP request comment already posted, skipping duplicate"
                        fi

                        # Update phase
                        update_approval_phase "$TICKET_KEY" "waiting_assignee_vp"

                        log_success "  Moved to waiting_assignee_vp phase"
                    fi
                else
                    log_info "  Still waiting for Reporter's VP (${REPORTER_VP_NAME}) approval comment"
                fi
                ;;

            "waiting_assignee_vp")
                # Check if IT VP (IT VP) actually posted an approval comment
                IT_VP_ACCOUNT_ID=$(get_jira_account_id "$IT_VP_EMAIL")
                IT_VP_APPROVAL_COMMENT=$(echo "$COMMENTS" | jq -r --arg vp_id "$IT_VP_ACCOUNT_ID" \
                    '.comments[] | select(.author_account_id == $vp_id) | .text' | \
                    grep -iE "^(yes|yeah|yep|sure|ok|okay|approved|approve|go ahead|proceed|confirm|i approve|lgtm|looks good|agreed|accept)" | head -1) || true

                if [[ -n "$IT_VP_APPROVAL_COMMENT" ]]; then
                    log_info "  IT VP approved (comment: '${IT_VP_APPROVAL_COMMENT:0:30}...') - telling user to order"

                    if $DRY_RUN; then
                        log_warn "Would add order comment"
                        log_warn "Would set to Pending"
                        log_warn "Would move to waiting_service_tag phase"
                    else
                        # Add comment telling user to order
                        COMMENT_TEXT=$(generate_approved_order_comment "$REPORTER_ACCOUNT_ID")
                        post_comment "$TICKET_KEY" "$COMMENT_TEXT" 2>&1 || true

                        # Transition to Pending
                        sa_transition_ticket "$TICKET_KEY" "Pending" "" "\"customfield_10339\": {\"id\": \"10698\"}" 2>&1 || true

                        # Move to waiting_for_service_tag (use existing tracking)
                        add_to_waiting "$TICKET_KEY" "$REPORTER_EMAIL" "$REPORTER_NAME" "$REPORTER_ACCOUNT_ID"
                        remove_from_approval_workflow "$TICKET_KEY"

                        log_success "  Both VPs approved - now waiting for service tag"
                    fi
                else
                    log_info "  Still waiting for IT VP (${IT_VP_NAME}) approval comment"
                fi
                ;;

            *)
                log_warn "  Unknown phase: ${CURRENT_PHASE}"
                ;;
        esac
    done
fi

echo ""
echo "==========================================="
echo "  Summary"
echo "==========================================="

if $DRY_RUN; then
    log_warn "DRY RUN - No changes were made"
    echo ""
    echo "New tickets that would be processed: ${#NEW_TICKETS[@]}"
    echo "Tickets that would be completed: ${#COMPLETED_TICKETS[@]}"
    echo ""
    log_info "To execute, run: $0 --execute"
else
    echo "New tickets processed: ${#NEW_TICKETS[@]}"
    echo "Tickets completed: ${#COMPLETED_TICKETS[@]}"
    if [[ ${#FAILED_TICKETS[@]} -gt 0 ]]; then
        log_error "Failed: ${#FAILED_TICKETS[@]} ticket(s)"
    fi

    # Send email notification
    echo ""
    send_email_notification
fi

echo ""
