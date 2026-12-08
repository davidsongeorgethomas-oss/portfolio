#!/bin/bash
#
# Peripheral Pro - Unified IT Hardware Automation
# Handles both peripherals and monitors in one interface
#

set -euo pipefail

PERIPHERALS_SCRIPT="$HOME/scripts/auto-resolve-peripherals-team.sh"
MONITORS_SCRIPT="$HOME/scripts/auto-resolve-monitors.sh"
PERIPHERALS_ROTATION="$HOME/scripts/.team-rotation-index"
MONITORS_ROTATION="$HOME/scripts/.monitor-team-rotation-index"
MONITORS_STATE="$HOME/scripts/.monitor-tickets-state.json"
PERIPHERALS_LOG="$HOME/scripts/logs/auto-resolve-peripherals.log"
MONITORS_LOG="$HOME/scripts/logs/auto-resolve-monitors.log"

TEAM_NAMES=("Davidson GeorgeThomas" "Teammate 2" "Teammate 3" "Teammate 4" "Teammate 5")

show_help() {
    cat << 'EOF'
Peripheral Pro - IT Hardware Automation

Usage: hw.sh <module> <command>

Modules:
  peripherals   - Keyboards, mice, headsets, chargers, adapters, webcams
  monitors      - Monitor requests with ITAM integration
  all           - Both modules

Commands:
  status        - Dry run: show what would be processed
  execute       - Actually process tickets

Other Commands:
  hw.sh rotation    - Show team rotation for both modules
  hw.sh staged      - Show monitor tickets in progress (waiting for service tag/approval)
  hw.sh logs        - Show recent logs for both modules
  hw.sh help        - Show this help

Examples:
  hw.sh peripherals status    # Check peripheral queue
  hw.sh monitors execute      # Process monitor tickets
  hw.sh all status            # Check both queues
  hw.sh rotation              # See who's next
  hw.sh staged                # Monitor tickets awaiting action
EOF
}

cmd_peripherals() {
    local action="${1:-status}"
    case "$action" in
        status|run)
            echo "=== Peripheral Tickets Queue (Dry Run) ==="
            "$PERIPHERALS_SCRIPT"
            ;;
        execute)
            echo "=== Processing Peripheral Tickets ==="
            "$PERIPHERALS_SCRIPT" --execute
            ;;
        *)
            echo "Unknown action: $action (use status or execute)"
            exit 1
            ;;
    esac
}

cmd_monitors() {
    local action="${1:-status}"
    case "$action" in
        status|run)
            echo "=== Monitor Tickets Queue (Dry Run) ==="
            "$MONITORS_SCRIPT"
            ;;
        execute)
            echo "=== Processing Monitor Tickets ==="
            "$MONITORS_SCRIPT" --execute
            ;;
        *)
            echo "Unknown action: $action (use status or execute)"
            exit 1
            ;;
    esac
}

cmd_all() {
    local action="${1:-status}"
    echo "=========================================="
    echo "  PERIPHERAL PRO - Full Status Check"
    echo "=========================================="
    echo ""
    cmd_peripherals "$action"
    echo ""
    echo "=========================================="
    echo ""
    cmd_monitors "$action"
}

cmd_rotation() {
    echo "=== Team Rotation Status ==="
    echo ""

    # Peripherals rotation
    if [[ -f "$PERIPHERALS_ROTATION" ]]; then
        local p_idx=$(cat "$PERIPHERALS_ROTATION")
        echo "PERIPHERALS: Index $p_idx → ${TEAM_NAMES[$p_idx]}"
    else
        echo "PERIPHERALS: Index 0 → ${TEAM_NAMES[0]} (default)"
    fi

    # Monitors rotation
    if [[ -f "$MONITORS_ROTATION" ]]; then
        local m_idx=$(cat "$MONITORS_ROTATION")
        echo "MONITORS:    Index $m_idx → ${TEAM_NAMES[$m_idx]}"
    else
        echo "MONITORS:    Index 0 → ${TEAM_NAMES[0]} (default)"
    fi

    echo ""
    echo "Full rotation order:"
    for i in "${!TEAM_NAMES[@]}"; do
        echo "  $i. ${TEAM_NAMES[$i]}"
    done
}

cmd_staged() {
    echo "=== Monitor Tickets In Progress ==="
    echo ""

    if [[ -f "$MONITORS_STATE" ]]; then
        local waiting_tags=$(jq -r '.waiting_for_service_tag | keys[]' "$MONITORS_STATE" 2>/dev/null || echo "")
        local waiting_approval=$(jq -r '.waiting_for_approval | keys[]' "$MONITORS_STATE" 2>/dev/null || echo "")

        echo "Waiting for Service Tag:"
        if [[ -n "$waiting_tags" ]]; then
            echo "$waiting_tags" | while read ticket; do
                local name=$(jq -r ".waiting_for_service_tag[\"$ticket\"].name // \"Unknown\"" "$MONITORS_STATE")
                local added=$(jq -r ".waiting_for_service_tag[\"$ticket\"].added // \"Unknown\"" "$MONITORS_STATE")
                echo "  - $ticket: $name (since ${added:0:10})"
            done
        else
            echo "  (none)"
        fi

        echo ""
        echo "Waiting for VP Approval:"
        if [[ -n "$waiting_approval" ]]; then
            echo "$waiting_approval" | while read ticket; do
                local name=$(jq -r ".waiting_for_approval[\"$ticket\"].name // \"Unknown\"" "$MONITORS_STATE")
                local phase=$(jq -r ".waiting_for_approval[\"$ticket\"].phase // \"Unknown\"" "$MONITORS_STATE")
                echo "  - $ticket: $name (phase: $phase)"
            done
        else
            echo "  (none)"
        fi

        echo ""
        local notified_count=$(jq '.already_notified | length' "$MONITORS_STATE" 2>/dev/null || echo "0")
        echo "Already Notified (skipped): $notified_count ticket(s)"
    else
        echo "No state file found."
    fi
}

cmd_logs() {
    echo "=== Recent Automation Logs ==="
    echo ""
    echo "--- Peripherals (last 20 lines) ---"
    if [[ -f "$PERIPHERALS_LOG" ]]; then
        tail -20 "$PERIPHERALS_LOG"
    else
        echo "(no log file)"
    fi

    echo ""
    echo "--- Monitors (last 20 lines) ---"
    if [[ -f "$MONITORS_LOG" ]]; then
        tail -20 "$MONITORS_LOG"
    else
        echo "(no log file)"
    fi
}

# Main
case "${1:-help}" in
    peripherals|p)
        cmd_peripherals "${2:-status}"
        ;;
    monitors|m)
        cmd_monitors "${2:-status}"
        ;;
    all|a)
        cmd_all "${2:-status}"
        ;;
    rotation|r)
        cmd_rotation
        ;;
    staged|s)
        cmd_staged
        ;;
    logs|l)
        cmd_logs
        ;;
    help|--help|-h)
        show_help
        ;;
    *)
        echo "Unknown command: $1"
        echo ""
        show_help
        exit 1
        ;;
esac
