#!/bin/bash
#
# Auto-Resolve Peripheral Tickets Script (Team Distribution)
# Finds peripheral tickets in GTSD, distributes among team, comments, and resolves.
# Sends a Gmail notification with summary after processing.
#
# Usage:
#   ./auto-resolve-peripherals-team.sh              # Dry run (preview only)
#   ./auto-resolve-peripherals-team.sh --execute    # Actually process tickets
#

set -euo pipefail

# Configuration
CLI_JIRA="/Users/davidsongeorgethomas/.claude/skills/cli-jira/bin/cli-jira-darwin-arm64"
CLI_WORKSPACE="/Users/davidsongeorgethomas/.claude/skills/cli-workspace/bin/cli-workspace-macos-arm64"
BQ_CMD="/Users/davidsongeorgethomas/.cache/gia/tools/gcloud/552.0.0/google-cloud-sdk/bin/bq"
BQ_PROJECT="geotab-jira-raw"
TARGET_STATUS="Resolve"

# GCP Service Account key (persistent auth - no daily re-auth needed)
export GOOGLE_APPLICATION_CREDENTIALS="$HOME/eum-sa-key.json"
MY_EMAIL="davidsongeorgethomas@geotab.com"
JIRA_BROWSE_URL="https://geotab.atlassian.net/browse"

# Team members for round-robin
TEAM_NAMES=("Davidson GeorgeThomas" "Teammate 2" "Teammate 3" "Teammate 4" "Teammate 5")
TEAM_IDS=("<ATLASSIAN_ACCOUNT_ID_1>" "<ATLASSIAN_ACCOUNT_ID_2>" "<ATLASSIAN_ACCOUNT_ID_3>" "<ATLASSIAN_ACCOUNT_ID_4>" "<ATLASSIAN_ACCOUNT_ID_5>")
TEAM_SIZE=5
STATE_FILE="/Users/davidsongeorgethomas/scripts/.team-rotation-index"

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
NC='\033[0m' # No Color

log_info() { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[DRY-RUN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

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

# Backwards-compatible wrapper (called by curl functions)
get_jira_creds() {
    # Creds already fetched at startup, no-op
    :
}

# Get ticket Location field via API (cli-jira doesn't return custom fields)
get_ticket_location() {
    local ticket_key="$1"
    get_jira_creds

    local result=$(curl -s --connect-timeout 10 --max-time 30 -u "${SA_EMAIL}:${SA_TOKEN}" \
        "${JIRA_API_GATEWAY}/rest/api/3/issue/${ticket_key}?fields=customfield_10456,customfield_10367,reporter" \
        -H "Accept: application/json")

    # Cache full result for Equipment Choice extraction without extra API call
    _LAST_TICKET_API_RESULT="$result"
    echo "$result" | jq -r '.fields.customfield_10456 // ""'
}

# Get Equipment Choice (portal "Request Type") field — customfield_10367
get_equipment_choice() {
    local ticket_key="$1"
    if [[ -n "${_LAST_TICKET_API_RESULT:-}" ]]; then
        echo "$_LAST_TICKET_API_RESULT" | jq -r '.fields.customfield_10367.value // ""'
    else
        get_jira_creds
        local result=$(curl -s --connect-timeout 10 --max-time 30 -u "${SA_EMAIL}:${SA_TOKEN}" \
            "${JIRA_API_GATEWAY}/rest/api/3/issue/${ticket_key}?fields=customfield_10367" \
            -H "Accept: application/json")
        echo "$result" | jq -r '.fields.customfield_10367.value // ""'
    fi
}

# Get reporter email via API
get_reporter_email() {
    local ticket_key="$1"
    get_jira_creds

    local result=$(curl -s --connect-timeout 10 --max-time 30 -u "${SA_EMAIL}:${SA_TOKEN}" \
        "${JIRA_API_GATEWAY}/rest/api/3/issue/${ticket_key}?fields=reporter" \
        -H "Accept: application/json")

    echo "$result" | jq -r '.fields.reporter.emailAddress // ""'
}

# ─── Learned keywords (self-learning from Process/Skip decisions) ────────────
LEARNED_FILE="/Users/davidsongeorgethomas/scripts/learned_keywords.json"
LEARNED_PERIPHERAL_KEYWORDS=""
LEARNED_PERIPHERAL_EXCLUSION_TITLES=()

load_learned_keywords() {
    if [[ -f "$LEARNED_FILE" ]]; then
        # Keywords: pipe-separated for grep pattern matching
        LEARNED_PERIPHERAL_KEYWORDS=$(jq -r '.peripheral_keywords // [] | join("|")' "$LEARNED_FILE" 2>/dev/null)
        # Exclusions: full titles stored as array, matched against cleaned summary
        LEARNED_PERIPHERAL_EXCLUSION_TITLES=()
        while IFS= read -r line; do
            [[ -n "$line" ]] && LEARNED_PERIPHERAL_EXCLUSION_TITLES+=("$line")
        done < <(jq -r '.peripheral_exclusions // [] | .[]' "$LEARNED_FILE" 2>/dev/null)
        local kw_count=$(jq -r '.peripheral_keywords // [] | length' "$LEARNED_FILE" 2>/dev/null)
        local ex_count=${#LEARNED_PERIPHERAL_EXCLUSION_TITLES[@]}
        if [[ "$kw_count" -gt 0 || "$ex_count" -gt 0 ]]; then
            log_info "Loaded learned: ${kw_count} keywords, ${ex_count} exclusion titles"
        fi
    fi
}

# Check if a summary matches any learned exclusion title
matches_learned_exclusion() {
    local summary_clean=$(echo "$1" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-zA-Z0-9 ]//g' | sed 's/  */ /g' | xargs)
    for title in "${LEARNED_PERIPHERAL_EXCLUSION_TITLES[@]}"; do
        if [[ "$summary_clean" == "$title" ]]; then
            return 0  # exact match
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
    # If bq failed, log the error for debugging
    if [[ ! "$bq_output" =~ ^\[ ]]; then
        local err=$(grep -v -E '^WARNING:|^To reinstall|^\$ gcloud|^This will also|^If you have|^the CLOUDSDK|^$' "$bq_stderr" | head -5)
        [[ -n "$err" ]] && echo -e "${RED}[ERROR]${NC} BigQuery error: $err" >&2
    fi
    rm -f "$bq_stderr"
    echo "$bq_output" | grep -v '^WARNING:' | grep '^\[' || true
}

# Check BigQuery connectivity
check_bigquery_auth() {
    log_info "Checking BigQuery connectivity..."
    local result=$(bq_query_json "SELECT 1 as test")

    if echo "$result" | grep -q 'test'; then
        log_success "BigQuery connection OK"
        return 0
    else
        log_error "BigQuery authentication failed - will rely on ticket Location field only"
        BIGQUERY_AVAILABLE=false
        return 1
    fi
}

# Get person's region from BigQuery
# Returns: "north_america" or "other"
get_person_region() {
    local email="$1"

    # If BigQuery not available, return unknown
    if [[ "$BIGQUERY_AVAILABLE" != "true" ]]; then
        echo "unknown"
        return
    fi

    local safe_email="${email//\'/\\\'}"
    local result=$(bq_query_json \
        "SELECT country_of_employment FROM \`geotab-jira-raw.JSM_Assets.People\` WHERE email = '${safe_email}' LIMIT 1")

    local country=$(echo "$result" | jq -r '.[0].country_of_employment // ""' 2>/dev/null)

    # Only Canada and USA are eligible for SHI
    case "$country" in
        "Geotab-Canada"|"Geotab-USA")
            echo "north_america"
            ;;
        *)
            echo "other"
            ;;
    esac
}

# Check if ticket location is North America based on Location field
# Location format: "US-CityName-X", "CA-CityName-X", "ES-Madrid-4", etc.
# Returns: "north_america", "other", or "unknown"
get_ticket_location_region() {
    local location="$1"

    # Empty, null, or "Not set" location - unknown (fallback to BigQuery)
    if [[ -z "$location" || "$location" == "null" || "$location" == "Not set" ]]; then
        echo "unknown"
        return
    fi

    # Check for North America indicators (prefix, Remote-USA, Remote-Canada, etc.)
    case "$location" in
        US-*|CA-*|Remote-USA*|Remote-US*|Remote-Canada*|Remote-CA*)
            echo "north_america"
            ;;
        Remote-*)
            # Remote with other country - not NA
            echo "other"
            ;;
        *)
            # Unknown format - check if it contains USA/Canada
            if echo "$location" | grep -qiE "USA|United States|Canada"; then
                echo "north_america"
            else
                echo "other"
            fi
            ;;
    esac
}

# Check if user/ticket is eligible for SHI (North America only)
# Returns 0 (true) if eligible, 1 (false) if not
is_eligible_for_processing() {
    local reporter_email="$1"
    local ticket_location="$2"

    # Check ticket location first (faster, no API call)
    local ticket_region=$(get_ticket_location_region "$ticket_location")
    if [[ "$ticket_region" == "other" ]]; then
        log_info "  Ticket location '${ticket_location}' is NOT North America - Skipping"
        return 1
    fi

    # Check user's region via BigQuery
    local user_region=$(get_person_region "$reporter_email")
    if [[ "$user_region" == "other" ]]; then
        log_info "  User is NOT in North America (Canada/USA) - Skipping"
        return 1
    fi

    # If both are unknown, skip to be safe
    if [[ "$ticket_region" == "unknown" && "$user_region" == "unknown" ]]; then
        log_info "  Could not determine region - Skipping for manual handling"
        return 1
    fi

    return 0
}

# Arrays to track processed tickets for email notification
declare -a PROCESSED_TICKETS=()
declare -a PROCESSED_SUMMARIES=()
declare -a PROCESSED_ASSIGNEES=()
declare -a FAILED_TICKETS=()
declare -a FAILED_REASONS=()

# Function to send email notification
send_email_notification() {
    local processed_count=${#PROCESSED_TICKETS[@]}
    local failed_count=${#FAILED_TICKETS[@]}
    local timestamp=$(date "+%Y-%m-%d %H:%M:%S")

    if [[ $processed_count -eq 0 && $failed_count -eq 0 ]]; then
        log_info "No tickets processed, skipping email notification."
        return
    fi

    # Build email body
    local email_body="Auto-Resolve Peripheral Tickets (Team) - Execution Summary

Run Time: ${timestamp}

========================================
SUMMARY
========================================
Successfully Processed: ${processed_count} ticket(s)
Failed: ${failed_count} ticket(s)

"

    if [[ $processed_count -gt 0 ]]; then
        email_body+="========================================
RESOLVED TICKETS
========================================
"
        for i in "${!PROCESSED_TICKETS[@]}"; do
            local ticket="${PROCESSED_TICKETS[$i]}"
            local summary="${PROCESSED_SUMMARIES[$i]}"
            local assignee="${PROCESSED_ASSIGNEES[$i]}"
            email_body+="* ${ticket}: ${summary}
  Assigned to: ${assignee}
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
This is an automated notification from the Auto-Resolve Peripheral Tickets (Team) script.
"

    local subject="[Auto-Resolve Team] ${processed_count} Peripheral Ticket(s) Resolved - ${timestamp}"

    log_info "Sending notification..."

    # Write to alert log file (always works, even in non-interactive launchd)
    echo "[${timestamp}] ${subject}" >> "$HOME/scripts/logs/automation-alerts.log"
    echo "$email_body" >> "$HOME/scripts/logs/automation-alerts.log"
    echo "---" >> "$HOME/scripts/logs/automation-alerts.log"

    # macOS notification (works in launchd with Aqua session)
    osascript -e "display notification \"${processed_count} peripheral ticket(s) resolved. Check logs for details.\" with title \"Peripheral Automation\"" 2>/dev/null || true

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

# Send a "Needs Review" alert for tickets that matched description only — too risky to auto-process
send_confusion_alert() {
    local ticket_key="$1"
    local summary="$2"
    local reason="$3"
    local timestamp=$(date "+%Y-%m-%d %H:%M:%S")

    local subject="[Peripheral Automation] Needs Review: ${ticket_key}"
    local email_body="Peripheral Automation - Ticket Needs Review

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
This alert is sent when the summary has no peripheral keyword — matched description only."

    echo "[${timestamp}] NEEDS REVIEW: ${ticket_key} — ${reason}" >> "$HOME/scripts/logs/automation-alerts.log"

    osascript -e "display notification \"${ticket_key}: ${reason}\" with title \"Peripheral Automation - Needs Review\"" 2>/dev/null || true

    "$CLI_WORKSPACE" gmail send \
        --to "$MY_EMAIL" \
        --subject "$subject" \
        --body "$email_body" \
        --yes 2>/dev/null || true
}

# JQL to find peripheral tickets — Equipment Choice only
# Primary: Peripherals (auto-process)
# Secondary: Audio/Video, Non-Standard (process only if peripheral keywords found in summary/description)
JQL="project = GTSD AND assignee = empty AND resolution = EMPTY AND \"internal team[select list (cascading)]\" IN cascadeOption(19198, 19530) AND (\"Equipment Choice\" = Peripherals OR \"Equipment Choice\" = \"Audio/Video In Office Equipment\" OR \"Equipment Choice\" = \"Non-Standard IT Equipment\") ORDER BY created ASC"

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

# Set component via SA
sa_set_component() {
    local ticket_key="$1"
    local component_name="$2"
    local http_code
    http_code=$(curl -s --connect-timeout 10 --max-time 30 -o /dev/null -w "%{http_code}" -u "${SA_EMAIL}:${SA_TOKEN}" \
        -X PUT \
        "${JIRA_API_GATEWAY}/rest/api/2/issue/${ticket_key}" \
        -H "Content-Type: application/json" \
        -d "{\"update\": {\"components\": [{\"set\": [{\"name\": \"${component_name}\"}]}]}}")
    if [[ "$http_code" != "204" && "$http_code" != "200" ]]; then
        log_error "Set component failed for ${ticket_key}: HTTP ${http_code}"
        return 1
    fi
}

# Transition ticket via SA
sa_transition_ticket() {
    local ticket_key="$1"
    local transition_name="$2"
    local resolution="${3:-}"

    # First get available transitions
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
    if [[ -n "$resolution" ]]; then
        payload="{\"transition\": {\"id\": \"${transition_id}\"}, \"fields\": {\"resolution\": {\"name\": \"${resolution}\"}}}"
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

# Comment template (reporter will be dynamically inserted)
generate_comment() {
    local reporter_id="$1"
    local greeting
    if [[ -z "$reporter_id" || "$reporter_id" == "null" ]]; then
        greeting="Hi there"
    else
        greeting="Hi [~accountId:${reporter_id}]"
    fi
    cat <<EOF
${greeting},

Please place an order for the peripheral device from [SHI|https://docs.google.com/document/d/1Rofe8OMu1DExSF5GU0lCOBxzJ917P6tYXk5aisjfMuw/edit?tab=t.0#heading=h.z27x8yefc1ly] using this ticket number.

Note: SHI's website may show items as backordered; however, please proceed with placing the order, as the stock information may not always be accurate.

Once the order is placed, kindly share the order ID here for reference.

This is an automated comment.

Warm regards,
End User Management
EOF
}

echo ""
echo "=========================================="
echo "  Auto-Resolve Peripheral Tickets (Team)"
echo "=========================================="
echo ""

if $DRY_RUN; then
    log_warn "DRY RUN MODE - No changes will be made"
    log_warn "Run with --execute to actually process tickets"
    echo ""
fi

log_info "Team members in rotation:"
for i in "${!TEAM_NAMES[@]}"; do
    echo "  $((i+1)). ${TEAM_NAMES[$i]}"
done
echo ""

# Fetch GTSD service account credentials
fetch_service_account_creds
echo ""

# Check BigQuery connectivity (don't exit on failure)
check_bigquery_auth || true
echo ""

# Load learned keywords from feedback loop
load_learned_keywords
echo ""

log_info "Searching for peripheral tickets..."
log_info "JQL: ${JQL}"
echo ""

# Search for matching tickets
SEARCH_RESULT=$("$CLI_JIRA" search --jql "$JQL" --max 100 2>&1) || {
    log_error "Failed to search tickets: $SEARCH_RESULT"
    exit 1
}

# Parse ticket keys from JSON response
TICKET_KEYS=$(echo "$SEARCH_RESULT" | jq -r '.issues[]?.key // empty' 2>/dev/null)

if [[ -z "$TICKET_KEYS" ]]; then
    log_info "No matching peripheral tickets found."
    exit 0
fi

# Count tickets
TICKET_COUNT=$(echo "$TICKET_KEYS" | wc -l | tr -d ' ')
log_info "Found ${TICKET_COUNT} peripheral ticket(s) to process:"
echo ""

# Get starting rotation index (validate it's a number within bounds)
CURRENT_INDEX=0
if [[ -f "$STATE_FILE" ]]; then
    CURRENT_INDEX=$(cat "$STATE_FILE" 2>/dev/null || echo "0")
    # Validate: must be an integer within 0..TEAM_SIZE-1
    if ! [[ "$CURRENT_INDEX" =~ ^[0-9]+$ ]] || [[ "$CURRENT_INDEX" -ge "$TEAM_SIZE" ]]; then
        log_warn "Invalid rotation index '${CURRENT_INDEX}', resetting to 0"
        CURRENT_INDEX=0
    fi
fi
log_info "Starting rotation at: ${TEAM_NAMES[$CURRENT_INDEX]}"
echo ""

# Process each ticket
PROCESSED=0
FAILED=0

for TICKET_KEY in $TICKET_KEYS; do
    echo "----------------------------------------"
    log_info "Processing: ${TICKET_KEY}"

    # Get current team member
    ASSIGNEE_NAME="${TEAM_NAMES[$CURRENT_INDEX]}"
    ASSIGNEE_ID="${TEAM_IDS[$CURRENT_INDEX]}"

    # Get ticket details (include reporter field)
    TICKET_DETAILS=$("$CLI_JIRA" issue "$TICKET_KEY" --fields reporter 2>&1) || {
        log_error "Failed to get details for ${TICKET_KEY}"
        FAILED_TICKETS+=("$TICKET_KEY")
        FAILED_REASONS+=("Could not fetch ticket details")
        FAILED=$((FAILED + 1))
        continue
    }

    # Extract basic info from cli-jira response
    REPORTER_NAME=$(echo "$TICKET_DETAILS" | jq -r '.fields.reporter.displayName // .reporter.displayName // "there"' 2>/dev/null)
    REPORTER_ACCOUNT_ID=$(echo "$TICKET_DETAILS" | jq -r '.fields.reporter.accountId // .reporter.accountId // ""' 2>/dev/null)
    SUMMARY=$(echo "$TICKET_DETAILS" | jq -r '.summary // "N/A"' 2>/dev/null)
    CURRENT_STATUS=$(echo "$TICKET_DETAILS" | jq -r '.status // "Unknown"' 2>/dev/null)

    # Clear cached API result from previous iteration
    _LAST_TICKET_API_RESULT=""

    # Get Location and Reporter email via API (cli-jira doesn't return these)
    REPORTER_EMAIL=$(get_reporter_email "$TICKET_KEY")
    TICKET_LOCATION=$(get_ticket_location "$TICKET_KEY")

    DESCRIPTION=$(echo "$TICKET_DETAILS" | jq -r '.description // ""' 2>/dev/null)

    # Get Equipment Choice (portal "Request Type") — cached from get_ticket_location call
    EQUIPMENT_CHOICE=$(get_equipment_choice "$TICKET_KEY")
    MATCHED_BY_EQUIPMENT_CHOICE=false
    if [[ "$EQUIPMENT_CHOICE" == "Peripherals" ]]; then
        MATCHED_BY_EQUIPMENT_CHOICE=true
    fi

    echo "  Summary: ${SUMMARY}"
    echo "  Description: ${DESCRIPTION:0:150}"
    echo "  Reporter: ${REPORTER_NAME} (${REPORTER_EMAIL})"
    echo "  Location: ${TICKET_LOCATION:-Not specified}"
    echo "  Current Status: ${CURRENT_STATUS}"
    echo "  Equipment Choice: ${EQUIPMENT_CHOICE:-Not set}"

    # STEP 1 (per workflow): Check location FIRST — USA/Canada only
    # Skip non-NA tickets before any other checks — no point flagging Madrid tickets
    if ! is_eligible_for_processing "$REPORTER_EMAIL" "$TICKET_LOCATION"; then
        continue
    fi

    # Equipment Choice gate
    PERIPHERAL_DEVICE_KEYWORDS="keyboard|mouse|mice|headset|headphone|charger|adapter|adaptor|peripheral|webcam|dongle|docking station|usb-c hub|hub|logitech|poly"
    if [[ "$EQUIPMENT_CHOICE" == "Peripherals" ]]; then
        log_info "  Equipment Choice = Peripherals — proceeding"
    elif [[ "$EQUIPMENT_CHOICE" == "Audio/Video In Office Equipment" || "$EQUIPMENT_CHOICE" == "Non-Standard IT Equipment" ]]; then
        # Extra caution: only process if summary/description has peripheral keywords
        COMBINED_CHECK=$(echo "$SUMMARY $DESCRIPTION" | tr '[:upper:]' '[:lower:]')
        if echo "$COMBINED_CHECK" | grep -qiE "$PERIPHERAL_DEVICE_KEYWORDS"; then
            log_info "  Equipment Choice = '${EQUIPMENT_CHOICE}' + peripheral keyword found — proceeding with caution"
        else
            log_info "  Equipment Choice = '${EQUIPMENT_CHOICE}' but no peripheral keyword — skipping"
            continue
        fi
    else
        log_info "  Skipping - Equipment Choice is '${EQUIPMENT_CHOICE:-Not set}' (not a peripheral type)"
        continue
    fi

    # Build combined text for content validation
    COMBINED_TEXT=$(echo "$SUMMARY $DESCRIPTION" | tr '[:upper:]' '[:lower:]')

    # ZERO: Check learned exclusions (full title match from Skip feedback)
    if [[ ${#LEARNED_PERIPHERAL_EXCLUSION_TITLES[@]} -gt 0 ]]; then
        if matches_learned_exclusion "$SUMMARY"; then
            log_info "  Skipping - matched learned exclusion title"
            continue
        fi
    fi

    # PRE-CHECK: Skip non-SHI items and return/handover requests
    # These are NOT peripheral orders even if Equipment Choice = Peripherals
    NON_SHI_ITEMS="yubikey|yubi key|duo token|duo fob|duo login|2fa device|2fa token|badge|access card|security token|fob"
    RETURN_PATTERNS="return my|returning|send back|hand back|give back|drop off|want to return"
    if echo "$COMBINED_TEXT" | grep -qiE "$NON_SHI_ITEMS"; then
        log_info "  Skipping - non-SHI item (YubiKey/DUO/badge/token) — not a peripheral order"
        continue
    fi
    if echo "$COMBINED_TEXT" | grep -qiE "$RETURN_PATTERNS"; then
        log_info "  Skipping - return/handover request, not a new order"
        continue
    fi

    # FIRST: Always skip software/app troubleshooting tickets — NOT hardware replacement requests
    # NOTE: Do NOT add generic patterns like "not working" or "stopped working" here —
    # those are often legitimate replacement requests ("my headset stopped working, need a new one")
    # Only add patterns that clearly indicate software/config/app issues, not broken hardware
    TROUBLESHOOTING_PATTERNS="ringcentral|ring central|teams audio|zoom audio|google meet audio|webex audio|audio settings|sound settings|driver issue|driver update|firmware update|bluetooth pairing|pair my|re-pair|unpairing|callers can't hear|caller cannot hear|dropping calls|call quality|echo in calls|static in calls|on behalf of"
    if echo "$COMBINED_TEXT" | grep -qiE "$TROUBLESHOOTING_PATTERNS"; then
        log_info "  Skipping - software/app troubleshooting, not a new peripheral order"
        continue
    fi

    # SECOND: Always skip facilities/infrastructure/office issues - no override possible
    FACILITIES_PATTERNS="power supply|power outlet|power socket|electrical outlet|wall outlet|desk power|broken prong|prong stuck|prong in|electrical shock|electrician|outlet repair|socket repair|power strip broke|surge protector broke|won't turn on|won't power on|not turning on|not powering|power issue|no power|missing power|at desk|desk lamp|office chair|standing desk|sit.stand|furniture|hvac|air conditioning|plumbing|lighting|light bulb|ceiling|carpet|door lock|badge reader|access card|elevator|parking|kitchen|fridge|microwave|coffee machine|water cooler|restroom|bathroom|cleaning|janitorial|maintenance request|facilities|raspberry pi|network switch|poe switch|ethernet cable|signal booster|port not working|port not functioning|broken port|repair my mac|repair my laptop|repair.*macbook|replace my mac|replace my laptop|fix my mac|fix my laptop|arrange for a replacement|arrange for a repair"
    if echo "$COMBINED_TEXT" | grep -qiE "$FACILITIES_PATTERNS"; then
        log_info "  Skipping - facilities/infrastructure issue, not a peripheral request"
        continue
    fi

    # THIRD: Standard exclusion filter with SUMMARY-based peripheral override
    # If the SUMMARY mentions an excluded device, ALWAYS skip — the ticket is primarily about that device
    # Override only applies when the exclusion match is in the DESCRIPTION only and SUMMARY has a peripheral keyword
    EXCLUDE_PATTERNS="ipad|iphone|macbook|mac mini|mac pro|mac studio|laptop|monitor|display|desktop|imac|apple watch|airpod|printer|software license|software request|sd card|micro sd|usb drive|flash drive|thumb drive|hard drive|ssd|storage device|speaker|microphone|event equipment|event setup|projector|av equipment|renting|rental|chromebook|chrome book|swap.*mac|swap.*laptop|swap.*computer"
    PERIPHERAL_KEYWORDS="keyboard|mouse|mice|headset|headphone|charger|adapter|adaptor|peripheral|webcam|dongle|docking station|usb-c hub|logitech brio|hub"
    # Append learned keywords from feedback loop
    if [[ -n "$LEARNED_PERIPHERAL_KEYWORDS" ]]; then
        PERIPHERAL_KEYWORDS="${PERIPHERAL_KEYWORDS}|${LEARNED_PERIPHERAL_KEYWORDS}"
    fi
    SUMMARY_LOWER=$(echo "$SUMMARY" | tr '[:upper:]' '[:lower:]')
    if echo "$COMBINED_TEXT" | grep -qiE "$EXCLUDE_PATTERNS"; then
        if echo "$SUMMARY_LOWER" | grep -qiE "$EXCLUDE_PATTERNS"; then
            if echo "$SUMMARY_LOWER" | grep -qiE "$PERIPHERAL_KEYWORDS"; then
                if $MATCHED_BY_EQUIPMENT_CHOICE; then
                    # Equipment Choice = Peripherals AND summary has peripheral keyword — trust it
                    log_info "  Equipment Choice = Peripherals overrides exclusion — treating as peripheral"
                else
                    # No Equipment Choice, ambiguous summary (e.g. "laptop keyboard") — send for review
                    log_warn "  Ambiguous — summary has both excluded and peripheral keywords. Sending for review."
                    if ! $DRY_RUN; then
                        send_confusion_alert "$TICKET_KEY" "$SUMMARY" "Summary mentions both a non-peripheral device and a peripheral keyword — please verify if this is a peripheral order."
                    fi
                    continue
                fi
            else
                log_info "  Skipping - summary indicates non-peripheral device (iPad/laptop/monitor/etc.)"
                continue
            fi
        fi
        # Exclusion only in description — check if SUMMARY has a peripheral keyword to override
        if ! echo "$SUMMARY_LOWER" | grep -qiE "$PERIPHERAL_KEYWORDS"; then
            log_info "  Skipping - not a peripheral request (matched exclusion in description, no peripheral in summary)"
            continue
        fi
        # Summary has peripheral keyword + exclusion only in description → process (e.g., "Need a keyboard" with "for my iPad" in description)
    fi

    # FOURTH: Summary confidence check
    # If the summary has NO peripheral keyword, the ticket was caught by description or Equipment Choice only.
    if ! echo "$SUMMARY_LOWER" | grep -qiE "$PERIPHERAL_KEYWORDS"; then
        if $MATCHED_BY_EQUIPMENT_CHOICE; then
            # Equipment Choice = Peripherals but summary has no peripheral keyword
            # High confidence from request type — process but log for awareness
            log_info "  Equipment Choice = Peripherals, summary has no keyword — trusting request type"
        else
            # No Equipment Choice match AND no summary keyword — too risky
            log_warn "  Summary has no peripheral keyword — matched description only. Sending for review."
            send_confusion_alert "$TICKET_KEY" "$SUMMARY" "Summary contains no peripheral keyword — matched on description only. Please verify this is a peripheral request before processing."
            continue
        fi
    fi

    # CONFLICT CHECK: Equipment Choice says Peripherals but summary indicates a different device type
    if $MATCHED_BY_EQUIPMENT_CHOICE; then
        CONFLICT_PATTERNS="ipad|iphone|macbook|laptop|monitor|display|desktop|imac|chromebook|printer"
        if echo "$SUMMARY_LOWER" | grep -qiE "$CONFLICT_PATTERNS"; then
            log_warn "  CONFLICT: Equipment Choice = Peripherals but summary mentions non-peripheral device. Sending for manual review."
            send_confusion_alert "$TICKET_KEY" "$SUMMARY" "Equipment Choice = Peripherals but summary mentions a non-peripheral device (${SUMMARY}). Please verify before processing."
            continue
        fi
    fi

    echo "  Will assign to: ${ASSIGNEE_NAME}"

    if $DRY_RUN; then
        log_warn "Would assign to: ${ASSIGNEE_NAME}"
        log_warn "Would add comment mentioning: @${REPORTER_NAME}"
        log_warn "Would transition to: ${TARGET_STATUS}"
        PROCESSED=$((PROCESSED + 1))
    else
        # Safety: Re-check ticket state to prevent race conditions
        CURRENT_TICKET_STATE=$("$CLI_JIRA" issue "$TICKET_KEY" 2>&1) || true
        CURRENT_ASSIGNEE_CHECK=$(echo "$CURRENT_TICKET_STATE" | jq -r '.assignee // empty' 2>/dev/null)
        CURRENT_RESOLUTION_CHECK=$(echo "$CURRENT_TICKET_STATE" | jq -r '.resolution // empty' 2>/dev/null)
        if [[ -n "$CURRENT_ASSIGNEE_CHECK" && "$CURRENT_ASSIGNEE_CHECK" != "null" ]]; then
            log_warn "  Ticket ${TICKET_KEY} already assigned to ${CURRENT_ASSIGNEE_CHECK} — skipping"
            continue
        fi
        if [[ -n "$CURRENT_RESOLUTION_CHECK" && "$CURRENT_RESOLUTION_CHECK" != "null" && "$CURRENT_RESOLUTION_CHECK" != "Unresolved" ]]; then
            log_warn "  Ticket ${TICKET_KEY} already resolved — skipping"
            continue
        fi

        # Safety: Check if automation already commented on this ticket (prevent duplicates)
        EXISTING_AUTO_COMMENT=$("$CLI_JIRA" comment list "$TICKET_KEY" 2>&1 | jq -r '.comments[] | select(.author == "EUM Automation Account") | .id' 2>/dev/null | head -1) || true
        if [[ -n "$EXISTING_AUTO_COMMENT" ]]; then
            log_warn "  Automation already commented on ${TICKET_KEY} — skipping to prevent duplicate"
            continue
        fi

        # Step 1: Assign to team member (via SA so history shows EUM Automation Account)
        log_info "Assigning to ${ASSIGNEE_NAME}..."
        ASSIGN_RESULT=$(sa_assign_ticket "$TICKET_KEY" "$ASSIGNEE_ID" 2>&1) || {
            log_error "Failed to assign ${TICKET_KEY}: $ASSIGN_RESULT"
            FAILED_TICKETS+=("$TICKET_KEY")
            FAILED_REASONS+=("Could not assign to ${ASSIGNEE_NAME}")
            FAILED=$((FAILED + 1))
            continue
        }

        # Step 2: Set component to Peripherals (via SA)
        log_info "Setting component to Peripherals..."
        COMPONENT_RESULT=$(sa_set_component "$TICKET_KEY" "Peripherals" 2>&1) || {
            log_error "Failed to set component on ${TICKET_KEY}: $COMPONENT_RESULT"
            # Continue anyway - component is not critical
        }

        # Step 3: Add Automation-IT label (via SA)
        add_automation_label "$TICKET_KEY"

        # Step 4: Add comment (via SA, v2 API for wiki markup support)
        log_info "Adding comment..."
        COMMENT_TEXT=$(generate_comment "$REPORTER_ACCOUNT_ID")
        COMMENT_RESULT=$(post_comment "$TICKET_KEY" "$COMMENT_TEXT" 2>&1) || {
            log_error "Failed to comment on ${TICKET_KEY}: $COMMENT_RESULT"
            FAILED_TICKETS+=("$TICKET_KEY")
            FAILED_REASONS+=("Could not add comment")
            FAILED=$((FAILED + 1))
            continue
        }

        # Step 5: Transition to Resolved (or "Mark as done" for task tickets) (via SA)
        log_info "Transitioning to ${TARGET_STATUS}..."
        sa_transition_ticket "$TICKET_KEY" "$TARGET_STATUS" "Done" || {
            log_warn "Resolved transition not available, trying 'Mark as done' (task ticket)..."
            sa_transition_ticket "$TICKET_KEY" "Mark as done" "Done" || {
                log_error "Failed to transition ${TICKET_KEY}"
                FAILED_TICKETS+=("$TICKET_KEY")
                FAILED_REASONS+=("Could not transition to Resolved or Mark as done")
                FAILED=$((FAILED + 1))
                continue
            }
        }

        log_success "Successfully processed ${TICKET_KEY} -> ${ASSIGNEE_NAME}"
        PROCESSED_TICKETS+=("$TICKET_KEY")
        PROCESSED_SUMMARIES+=("$SUMMARY")
        PROCESSED_ASSIGNEES+=("$ASSIGNEE_NAME")
        PROCESSED=$((PROCESSED + 1))
        # Move to next team member only on success (round-robin)
        CURRENT_INDEX=$(( (CURRENT_INDEX + 1) % TEAM_SIZE ))
    fi
done

# Save rotation index
if ! $DRY_RUN; then
    echo "$CURRENT_INDEX" > "$STATE_FILE"
fi

echo ""
echo "=========================================="
echo "  Summary"
echo "=========================================="
if $DRY_RUN; then
    log_warn "DRY RUN - ${PROCESSED} ticket(s) would be processed"
    echo ""
    log_info "To execute, run: $0 --execute"
else
    log_success "Processed: ${PROCESSED} ticket(s)"
    if [[ $FAILED -gt 0 ]]; then
        log_error "Failed: ${FAILED} ticket(s)"
    fi

    # Send email notification
    echo ""
    send_email_notification
fi
echo ""
