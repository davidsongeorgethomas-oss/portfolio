#!/usr/bin/env python3
"""
ManageEngine Device Deletion
Deprovisions devices from MDM and removes from Agent tab via API.

Features:
- Instant device lookup via cache
- Agent tab removal via API (POST /api/1.4/som/computers/removecomputer)
- MDM deprovision via API (POST /api/v1/mdm/devices/actions/deprovision)
- ITAM auto-unassign
- Dry run by default
- Wipe options: Corporate (1) or Factory Reset (2)
"""

import os
import sys
import json
import requests
from typing import Optional, Dict, Tuple

# Add scripts directory to path
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPT_DIR)

from me_core import (
    log_info, log_success, log_warn, log_error, log_dry,
    ensure_cache, find_mdm_device, find_agent_device,
    load_config, get_access_token, deprovision_mdm_device,
)
from me_itam import unassign_asset

# Suppress SSL warnings
import urllib3
urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)

# =============================================================================
# AGENT TAB DELETION VIA API
# =============================================================================

def delete_from_agent_tab_api(resource_id: str, computer_name: str,
                               execute: bool = False) -> Tuple[str, str]:
    """Remove computer from Agent tab via API.

    Uses: POST /api/1.4/som/computers/removecomputer
    Payload: {"resourceids": ["<id>"]}

    Returns: (status, message)
        status: 'REMOVED', 'NOT_FOUND', 'FAILED', 'DRY_RUN'
    """
    if not resource_id:
        log_success(f"[Agent] Device {computer_name} not found (already removed or does not exist)")
        return ('NOT_FOUND', 'Device not in Agent tab')

    log_info(f"[Agent] Found {computer_name} (resource_id: {resource_id})")

    if not execute:
        log_dry(f"[Agent] Would remove {computer_name}")
        return ('DRY_RUN', 'Dry run - no action taken')

    # Execute removal via API
    log_info(f"[Agent] Removing {computer_name} via API...")

    try:
        config = load_config('agent')
        token = get_access_token(config, 'agent')

        url = f"{config['server_url']}/api/1.4/som/computers/removecomputer"
        headers = {
            'Authorization': f'Zoho-oauthtoken {token}',
            'Content-Type': 'application/json'
        }
        payload = {"resourceids": [str(resource_id)]}

        response = requests.post(url, headers=headers, json=payload, timeout=30)
        result = response.json()

        if result.get('status') == 'success':
            status_msg = result.get('message_response', {}).get('computers', {}).get('Status', 'Success')
            log_success(f"[Agent] {status_msg}")
            return ('REMOVED', status_msg)
        else:
            error_msg = result.get('message_response', {}).get('error', str(result))
            log_error(f"[Agent] Removal failed: {error_msg}")
            return ('FAILED', error_msg)

    except requests.exceptions.Timeout:
        log_error("[Agent] API timeout after 30 seconds")
        return ('FAILED', 'Timeout')
    except Exception as e:
        log_error(f"[Agent] API error: {e}")
        return ('FAILED', str(e))

# =============================================================================
# MAIN DELETE FUNCTION
# =============================================================================

def delete_device(serial: str, execute: bool = False, wipe_type: int = 2,
                  skip_mdm: bool = False, ticket: str = None,
                  location: str = None, wipe_reason: str = "auto") -> int:
    """Delete/deprovision a device from ManageEngine.

    Args:
        serial: Device serial number
        execute: If False, dry run only
        wipe_type: 1=Corporate wipe, 2=Factory reset
        skip_mdm: Skip MDM search (for Linux devices)
        ticket: Jira ticket key (e.g. 'GTSD-12345') to set on ITAM asset
        location: Location name (e.g. 'Atlanta') to set on ITAM asset
        wipe_reason: Wipe reason code ("2" supervised, "3" unsupervised, "auto" to detect from MDM)

    Returns:
        Exit code (0=success, 1=failure)
    """
    computer_name = f"GT-{serial}" if not serial.upper().startswith('GT-') else serial.upper()
    serial_clean = serial.upper().replace('GT-', '')

    # Detect platform from cache
    detected_platform = ''
    cache = ensure_cache(silent=True)

    if not skip_mdm:
        log_info("Detecting device platform...")
        agent_device = find_agent_device(serial_clean, cache)
        if agent_device:
            os_name = agent_device.get('os_name', '').lower()
            if 'linux' in os_name:
                detected_platform = 'linux'
                log_success("Detected: Linux device -> auto-skipping MDM")
                skip_mdm = True
            elif 'mac' in os_name:
                detected_platform = 'mac'
            elif 'windows' in os_name:
                detected_platform = 'windows'
            else:
                detected_platform = 'unknown'
        else:
            detected_platform = 'not_found'
            log_warn("Device not found in Agent tab")

    # Print header
    print()
    print("+" + "=" * 62 + "+")
    print("|" + " " * 15 + "ManageEngine Device Deletion" + " " * 19 + "|")
    print("+" + "=" * 62 + "+")
    print(f"|  Serial Number : {serial_clean:<43} |")
    print(f"|  Computer Name : {computer_name:<43} |")
    print(f"|  Platform      : {(detected_platform or 'manual'):<43} |")
    print(f"|  Wipe Type     : {wipe_type} ({'Corporate' if wipe_type == 1 else 'Factory Reset'}){'':>25} |")
    _wr_display = "auto (detect from supervision)" if wipe_reason == "auto" else wipe_reason
    print(f"|  Wipe Reason   : {_wr_display:<43} |")
    print(f"|  Mode          : {'EXECUTE' if execute else 'DRY RUN':<43} |")
    print(f"|  Skip MDM      : {'YES (Linux)' if skip_mdm else 'NO':<43} |")
    print("+" + "=" * 62 + "+")
    print()

    # Track results
    mdm_status = 'N/A'
    agent_status = 'N/A'

    # ==========================================================================
    # MDM TAB
    # ==========================================================================
    print("-" * 64)
    print("  MDM TAB (API)")
    print("-" * 64)

    if skip_mdm:
        log_info("[MDM] Skipped (Linux device)")
        mdm_status = 'SKIPPED'
    else:
        mdm_device = find_mdm_device(serial_clean, cache)

        if mdm_device:
            device_id = mdm_device.get('device_id')
            device_name = mdm_device.get('device_name')
            platform = mdm_device.get('platform_type')
            is_removed = mdm_device.get('is_removed')
            user_email = mdm_device.get('user', {}).get('user_email', 'N/A')

            is_supervised_raw = mdm_device.get('is_supervised')
            is_supervised = is_supervised_raw in [True, 'true', 'True', 'TRUE', 1, '1']
            model_name = (mdm_device.get('model') or mdm_device.get('product_name') or '').lower()
            is_pixel = 'pixel' in model_name

            if wipe_reason == "auto":
                if is_pixel and not is_supervised:
                    wipe_reason = "3"
                else:
                    wipe_reason = "2"
                log_info(f"[MDM] Auto-detected wipe_reason={wipe_reason} "
                         f"(model={model_name}, is_pixel={is_pixel}, "
                         f"is_supervised={is_supervised})")

            log_success("[MDM] Device found:")
            print(f"        +- Device ID   : {device_id}")
            print(f"        +- Device Name : {device_name}")
            print(f"        +- Platform    : {platform}")
            print(f"        +- User        : {user_email}")
            print(f"        +- Is Removed  : {is_removed}")
            print(f"        +- Is Supervised: {is_supervised}")

            is_removed_bool = is_removed in [True, 'true', 'True', 'TRUE', 1, '1']

            if is_removed_bool:
                log_warn("[MDM] Device already removed")
                mdm_status = 'ALREADY_REMOVED'
            elif execute:
                log_info(f"[MDM] Deprovisioning (wipe_type={wipe_type}, wipe_reason={wipe_reason})...")
                config = load_config('mdm')
                token = get_access_token(config, 'mdm')

                if deprovision_mdm_device(device_id, token, wipe_type, wipe_reason):
                    log_success("[MDM] Device deprovisioned")
                    mdm_status = 'DEPROVISIONED'
                else:
                    log_error("[MDM] Deprovision failed")
                    mdm_status = 'FAILED'
            else:
                log_dry(f"[MDM] Would deprovision {device_name} (ID: {device_id})")
                mdm_status = 'DRY_RUN'
        else:
            log_warn(f"[MDM] Device {serial_clean} not found in cache")
            mdm_status = 'NOT_FOUND'

    # ==========================================================================
    # AGENT TAB (API)
    # ==========================================================================
    print()
    print("-" * 64)
    print("  AGENT TAB (API)")
    print("-" * 64)

    # Get resource_id from cache
    agent_device = find_agent_device(serial_clean, cache)
    resource_id = agent_device.get('resource_id') if agent_device else None

    agent_status, agent_msg = delete_from_agent_tab_api(resource_id, computer_name, execute)

    # ==========================================================================
    # ITAM Platform
    # ==========================================================================
    print()
    print("-" * 64)
    print("  ITAM (Asset Management)")
    print("-" * 64)

    itam_status = 'N/A'

    if execute:
        try:
            itam_result = unassign_asset(serial_clean, ticket=ticket, location=location)
            if itam_result:
                itam_status = 'UNASSIGNED'
            else:
                itam_status = 'NOT_FOUND'
        except Exception as e:
            log_warn(f"[ITAM] Could not update: {e}")
            itam_status = 'SKIPPED'
    else:
        try:
            from me_itam import search_asset
            asset = search_asset(serial_clean)
            if asset:
                assigned_display = asset.get('assigned_to_name') or asset.get('assigned_to') or 'Unassigned'
                asset_id_short = asset['id'][:8] if asset.get('id') else 'N/A'
                log_dry(f"[ITAM] Would unassign {serial_clean} (ID: {asset_id_short}...) from {assigned_display}")
                log_dry(f"[ITAM] Would update lifecycle_status")
                itam_status = 'DRY_RUN'
            else:
                log_info(f"[ITAM] Asset {serial_clean} not in ITAM — no action needed")
                itam_status = 'NOT_FOUND'
        except Exception as e:
            log_warn(f"[ITAM] Could not check: {e}")
            itam_status = 'SKIPPED'

    # ==========================================================================
    # SUMMARY
    # ==========================================================================
    def status_icon(status):
        if status in ['DEPROVISIONED', 'REMOVED', 'SKIPPED', 'ALREADY_REMOVED', 'NOT_FOUND', 'UNASSIGNED']:
            return '\033[0;32m[+]\033[0m'
        elif status in ['DRY_RUN', 'EXISTS']:
            return '\033[0;35m[o]\033[0m'
        elif status == 'FAILED':
            return '\033[0;31m[X]\033[0m'
        else:
            return '[-]'

    print()
    print("+" + "=" * 62 + "+")
    print(f"|{'DELETION COMPLETE' if execute else 'DRY RUN COMPLETE':^62}|")
    print("+" + "=" * 62 + "+")
    print(f"|  MDM Status   : {status_icon(mdm_status)} {mdm_status:<42} |")
    print(f"|  Agent Status : {status_icon(agent_status)} {agent_status:<42} |")
    print(f"|  ITAM Status  : {status_icon(itam_status)} {itam_status:<42} |")
    if not execute:
        print("+" + "-" * 62 + "+")
        print("|" + " " * 8 + "Run with --execute to perform actual deletion" + " " * 8 + "|")
    print("+" + "=" * 62 + "+")
    print()

    # Return exit code
    if mdm_status == 'FAILED' or agent_status == 'FAILED':
        return 1
    return 0

# =============================================================================
# MAIN (for standalone use)
# =============================================================================

if __name__ == "__main__":
    import argparse

    parser = argparse.ArgumentParser(description="Delete/deprovision a device from ManageEngine")
    parser.add_argument('serial', help='Device serial number')
    parser.add_argument('--execute', action='store_true', help='Actually delete (default is dry run)')
    parser.add_argument('--wipe', type=int, choices=[1, 2], default=2,
                        help='Wipe type: 1=Corporate, 2=Factory reset (default)')
    parser.add_argument('--wipe-reason', default="auto",
                        help='Wipe reason code: 2=supervised, 3=unsupervised, auto=detect from MDM (default)')
    parser.add_argument('--skip-mdm', action='store_true', help='Skip MDM (for Linux devices)')

    args = parser.parse_args()

    sys.exit(delete_device(
        serial=args.serial,
        execute=args.execute,
        wipe_type=args.wipe,
        skip_mdm=args.skip_mdm,
        wipe_reason=args.wipe_reason,
    ))
