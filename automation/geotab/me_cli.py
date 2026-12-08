#!/usr/bin/env python3
"""
Unified ManageEngine Tool (UMT)
Single entry point for all ManageEngine operations.

Commands:
    me check <device>                    Check agent compliance
    me delete <serial>                   Deprovision/delete device (dry run)
    me delete <serial> --execute         Actually delete
    me delete-by-email <email>           List all MDM devices for email (dry run)
    me delete-by-email <email> --execute Deprovision all devices for email
    me assign <serial> <email>           Assign staged device to user (dry run)
    me assign <serial> <email> --execute Actually assign
    me staged                            List staged devices
    me scan <device>                     Trigger inventory scan
    me info <device>                     Show device info (browser)
    me itam search <serial>              Search ITAM for an asset
    me itam person <email>               Look up ITAM person key
    me itam assign <serial> <email> ...  Assign/create asset in ITAM
    me itam unassign <serial>            Unassign asset (clear user, set Inventory - Used)
    me cache --refresh                   Rebuild device cache
    me setup                             Configure OAuth credentials
    me setup-session                     Save browser session for assign
"""

import argparse
import sys
import os

# Add scripts directory to path for imports
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPT_DIR)

from me_core import (
    log_info, log_success, log_warn, log_error, log_dry,
    ensure_cache, build_full_cache, get_cache_age,
    find_device, find_agent_device, find_mdm_devices_by_email,
    load_config, save_config, get_access_token,
    trigger_scan, deprovision_mdm_devices_batch,
    CONFIG_DIR, AGENT_CONFIG_FILE
)

# =============================================================================
# INTERACTIVE HELPERS
# =============================================================================

def prompt_wipe_type():
    """Prompt user to select wipe type interactively."""
    print()
    print("Select wipe type:")
    print("  [1] Corporate Wipe  — revokes MDM profile only")
    print("  [2] Factory Reset   — complete device wipe")
    print()
    while True:
        choice = input("Enter choice (1 or 2): ").strip()
        if choice in ('1', '2'):
            return int(choice)
        print("Invalid choice. Please enter 1 or 2.")

# =============================================================================
# CHECK COMMAND
# =============================================================================

def cmd_check(args):
    """Check agent compliance for a device."""
    from me_check import check_device, print_detailed_report

    cache = ensure_cache(silent=args.json)

    results = []
    for device_name in args.devices:
        result = check_device(device_name, cache, output_json=args.json)
        if result:
            results.append(result)

            if args.detailed and not args.json and len(args.devices) == 1:
                print_detailed_report(result)

    if args.json:
        import json
        from datetime import datetime
        output = {
            'checked_at': datetime.now().isoformat(),
            'total_checked': len(results),
            'compliant': sum(1 for r in results if r.get('compliant')),
            'non_compliant': sum(1 for r in results if not r.get('compliant')),
            'results': results
        }
        print(json.dumps(output, indent=2))
    elif len(args.devices) > 1:
        compliant = sum(1 for r in results if r.get('compliant'))
        print(f"\nSummary: {compliant}/{len(results)} compliant")

    # Exit code: 0 if all compliant, 1 if any non-compliant
    non_compliant = sum(1 for r in results if not r.get('compliant'))
    return 1 if non_compliant > 0 else 0

# =============================================================================
# DELETE COMMAND
# =============================================================================

def cmd_delete(args):
    """Deprovision/delete a device from ManageEngine."""
    from me_delete import delete_device

    wipe_type = args.wipe
    if wipe_type is None and args.execute and not args.skip_mdm:
        wipe_type = prompt_wipe_type()
    elif wipe_type is None:
        wipe_type = 2  # Default for dry run display

    return delete_device(
        serial=args.serial,
        execute=args.execute,
        wipe_type=wipe_type,
        skip_mdm=args.skip_mdm,
        ticket=args.ticket,
        location=args.location,
        wipe_reason=args.wipe_reason,
    )

# =============================================================================
# DELETE-BY-EMAIL COMMAND
# =============================================================================

def cmd_delete_by_email(args):
    """Deprovision all devices associated with an email address.

    Searches BOTH MDM cache and ITAM linked assets to find all devices,
    then deletes each one via me_delete (MDM + Agent + ITAM).
    """
    from me_delete import delete_device
    from me_itam import search_person, find_assets_by_person

    email = args.email
    execute = args.execute
    ticket = args.ticket
    location = args.location
    wipe_type = args.wipe
    if wipe_type is None and execute:
        wipe_type = prompt_wipe_type()
    elif wipe_type is None:
        wipe_type = 2  # Default for dry run display

    # Load cache
    cache = ensure_cache(silent=False)

    # =========================================================================
    # DISCOVERY: Search both MDM and ITAM
    # =========================================================================

    # 1. Search MDM devices by email
    log_info(f"Searching MDM devices for: {email}")
    mdm_devices = find_mdm_devices_by_email(email, cache, include_removed=args.include_removed)
    mdm_serials = set()
    for d in mdm_devices:
        sn = d.get('serial_number', '')
        if sn and sn != 'N/A':
            mdm_serials.add(sn.upper())

    # 2. Search ITAM for linked assets
    itam_assets = []
    itam_serials = set()
    log_info(f"Searching ITAM for assets assigned to: {email}")
    try:
        person_key = search_person(email)
        if person_key:
            log_success(f"ITAM Person found: {person_key}")
            itam_assets = find_assets_by_person(person_key)
            for a in itam_assets:
                sn = a.get('serial', '')
                if sn:
                    itam_serials.add(sn.upper())
            if itam_assets:
                log_success(f"ITAM Assets found: {len(itam_assets)}")
            else:
                log_info("No ITAM assets found")
        else:
            log_info(f"No ITAM person record for {email}")
    except Exception as e:
        log_warn(f"ITAM search failed: {e}")

    # 3. Merge unique serials from both sources
    all_serials = mdm_serials | itam_serials
    itam_only = itam_serials - mdm_serials
    mdm_only = mdm_serials - itam_serials
    both = mdm_serials & itam_serials

    if not all_serials and not mdm_devices:
        log_warn(f"No devices found for: {email}")
        return 0

    # Print header
    print()
    print("+" + "=" * 72 + "+")
    print("|" + " " * 15 + "Devices for User Email (MDM + ITAM)" + " " * 22 + "|")
    print("+" + "=" * 72 + "+")
    print(f"|  Email: {email:<62} |")
    print(f"|  MDM Devices: {len(mdm_devices):<56} |")
    print(f"|  ITAM Assets: {len(itam_assets):<56} |")
    print(f"|  Unique Serials: {len(all_serials):<52} |")
    print(f"|  Mode: {'EXECUTE' if execute else 'DRY RUN':<63} |")
    print(f"|  Wipe Type: {wipe_type} ({'Corporate' if wipe_type == 1 else 'Factory Reset'}){'':>43} |")
    print("+" + "=" * 72 + "+")
    print()

    # Display combined device table
    print("-" * 84)
    print(f"| {'#':>2} | {'Serial':<15} | {'Type':<12} | {'Details':<25} | {'Source':<12} |")
    print("-" * 84)

    device_list = []  # [{serial, source, details, ...}]
    seen = set()
    idx = 0

    # MDM devices first
    for d in mdm_devices:
        sn = d.get('serial_number', 'N/A')
        sn_upper = sn.upper() if sn != 'N/A' else ''
        is_removed = d.get('is_removed') in [True, 'true', 'True', 'TRUE', 1, '1']
        platform = d.get('platform_type', 'N/A')[:12]
        device_name = d.get('device_name', 'N/A')[:25]
        source = 'MDM+ITAM' if sn_upper in itam_serials else 'MDM'

        idx += 1
        status_str = ' (removed)' if is_removed else ''
        print(f"| {idx:>2} | {sn:<15} | {platform:<12} | {device_name:<25} | {source:<12} |")
        if sn_upper and sn_upper not in seen and not is_removed:
            device_list.append({'serial': sn, 'source': source})
            seen.add(sn_upper)

    # ITAM-only assets (not in MDM)
    for a in itam_assets:
        sn = a.get('serial', '')
        if sn.upper() in seen or sn.upper() in mdm_serials:
            continue
        asset_type = a.get('asset_type', 'Unknown')[:12]
        detail = f"{a.get('manufacturer','?')} {a.get('model','?')}"[:25]
        idx += 1
        print(f"| {idx:>2} | {sn:<15} | {asset_type:<12} | {detail:<25} | {'ITAM only':<12} |")
        device_list.append({'serial': sn, 'source': 'ITAM only'})
        seen.add(sn.upper())

    print("-" * 84)
    print()

    if not device_list:
        log_success("All devices are already removed/deprovisioned")
        return 0

    if not execute:
        log_dry(f"Would delete {len(device_list)} device(s) from all systems (MDM + Agent + ITAM)")
        print()
        print("+" + "-" * 72 + "+")
        print("|" + " " * 15 + "Run with --execute to perform actual deletion" + " " * 12 + "|")
        print("+" + "-" * 72 + "+")
        print()
        return 0

    # =========================================================================
    # EXECUTE: Delete each device via me_delete (3-system)
    # =========================================================================
    print("=" * 74)
    print(f"  DELETING {len(device_list)} DEVICE(S)")
    print("=" * 74)
    print()

    success_count = 0
    fail_count = 0

    for item in device_list:
        serial = item['serial']
        print(f"--- Deleting: {serial} ({item['source']}) ---")
        exit_code = delete_device(
            serial=serial,
            execute=True,
            wipe_type=wipe_type,
            ticket=ticket,
            location=location,
            wipe_reason=args.wipe_reason,
        )
        if exit_code == 0:
            success_count += 1
        else:
            fail_count += 1
        print()

    # Summary
    print("+" + "=" * 72 + "+")
    print(f"|{'DELETE-BY-EMAIL COMPLETE':^72}|")
    print("+" + "=" * 72 + "+")
    print(f"|  Email:     {email:<59} |")
    print(f"|  Succeeded: \033[0;32m{success_count}\033[0m{'':<59} |")
    if fail_count:
        print(f"|  Failed:    \033[0;31m{fail_count}\033[0m{'':<59} |")
    print("+" + "=" * 72 + "+")
    print()

    return 1 if fail_count else 0

# =============================================================================
# ASSIGN COMMAND
# =============================================================================

def cmd_assign(args):
    """Assign a staged device to a user."""
    from me_assign import assign_staged_device

    return assign_staged_device(
        serial=args.serial,
        user_email=args.email,
        execute=args.execute,
        device_type=args.type,
        legacy=getattr(args, 'legacy', False)
    )

# =============================================================================
# STAGED COMMAND
# =============================================================================

def cmd_staged(args):
    """List staged devices."""
    from me_assign import list_staged_devices

    return list_staged_devices(
        search_term=args.search,
        limit=args.limit
    )

# =============================================================================
# SCAN COMMAND
# =============================================================================

def cmd_scan(args):
    """Trigger inventory scan for a device."""
    cache = ensure_cache(silent=True)

    device = find_agent_device(args.device, cache)

    if not device:
        log_error(f"Device not found: {args.device}")
        return 1

    resource_id = device.get('resource_id')
    comp_name = device.get('resource_name') or device.get('computer_name')

    log_info(f"Triggering scan for {comp_name} (ID: {resource_id})...")

    if trigger_scan(resource_id):
        log_success(f"Scan triggered for {comp_name}")
        return 0
    else:
        log_error("Scan trigger failed")
        return 1

# =============================================================================
# INFO COMMAND
# =============================================================================

def cmd_info(args):
    """Show device info via browser automation."""
    import subprocess

    script_path = os.path.join(SCRIPT_DIR, 'me_device_info.sh')

    if not os.path.exists(script_path):
        log_error("Device info script not found")
        return 1

    result = subprocess.run([script_path, args.device], capture_output=False)
    return result.returncode

# =============================================================================
# ITAM COMMAND
# =============================================================================

def cmd_itam(args):
    """ITAM Platform operations."""
    from me_itam import search_asset, search_person, assign_asset, unassign_asset
    from me_itam import cli_search, cli_person, cli_assign, cli_unassign

    if not args.itam_command:
        print("Usage: me itam {search,person,assign,unassign} ...")
        return 1

    if args.itam_command == 'search':
        return cli_search(args)
    elif args.itam_command == 'person':
        return cli_person(args)
    elif args.itam_command == 'assign':
        return cli_assign(args)
    elif args.itam_command == 'unassign':
        return cli_unassign(args)
    else:
        print(f"Unknown ITAM command: {args.itam_command}")
        return 1

# =============================================================================
# CACHE COMMAND
# =============================================================================

def cmd_cache(args):
    """Manage device cache."""
    if args.refresh:
        log_info("Force rebuilding cache...")
        build_full_cache(silent=False)
        return 0
    else:
        # Show cache status
        age = get_cache_age()
        if age:
            log_info(f"Cache age: {age}")
            cache = ensure_cache(silent=True)
            agent_count = len(cache.get('agent_devices', {}))
            mdm_count = len(cache.get('mdm_devices', {}))
            log_info(f"Agent devices: {agent_count} entries")
            log_info(f"MDM devices: {mdm_count} entries")
        else:
            log_warn("No cache found. Run: me cache --refresh")
        return 0

# =============================================================================
# SETUP COMMAND
# =============================================================================

def cmd_setup(args):
    """Configure OAuth credentials."""
    import json

    print("\n" + "=" * 60)
    print("  ManageEngine OAuth Setup")
    print("=" * 60)

    if args.type == 'agent' or args.type == 'both':
        print("\n[Agent/Endpoint Central Configuration]")
        print("Get credentials from: https://api-console.zoho.com/")
        print()

        config = {}
        if os.path.exists(AGENT_CONFIG_FILE):
            with open(AGENT_CONFIG_FILE, 'r') as f:
                config = json.load(f)

        config['server_url'] = input(f"Server URL [{config.get('server_url', 'https://endpointcentral.manageengine.com')}]: ").strip() or config.get('server_url', 'https://endpointcentral.manageengine.com')
        config['auth_url'] = 'https://accounts.zoho.com/oauth/v2/token'
        config['client_id'] = input(f"Client ID [{config.get('client_id', '')}]: ").strip() or config.get('client_id', '')
        config['client_secret'] = input(f"Client Secret [{config.get('client_secret', '')}]: ").strip() or config.get('client_secret', '')
        config['refresh_token'] = input(f"Refresh Token [{config.get('refresh_token', '')}]: ").strip() or config.get('refresh_token', '')

        save_config(config, 'agent')
        log_success("Agent configuration saved")

        # Test token
        try:
            token = get_access_token(config, 'agent', silent=False, force_refresh=True)
            log_success("Token refresh successful")
        except:
            log_warn("Token refresh failed - check credentials")

    if args.type == 'mdm' or args.type == 'both':
        print("\n[MDM Configuration]")
        print("Get credentials from: https://api-console.zoho.com/")
        print()

        mdm_config_file = os.path.join(CONFIG_DIR, 'mdm_config.json')
        config = {}
        if os.path.exists(mdm_config_file):
            with open(mdm_config_file, 'r') as f:
                config = json.load(f)

        config['server_url'] = 'https://mdm.manageengine.com'
        config['auth_url'] = 'https://accounts.zoho.com/oauth/v2/token'
        config['client_id'] = input(f"Client ID [{config.get('client_id', '')}]: ").strip() or config.get('client_id', '')
        config['client_secret'] = input(f"Client Secret [{config.get('client_secret', '')}]: ").strip() or config.get('client_secret', '')
        config['refresh_token'] = input(f"Refresh Token [{config.get('refresh_token', '')}]: ").strip() or config.get('refresh_token', '')

        save_config(config, 'mdm')
        log_success("MDM configuration saved")

    print("\nSetup complete! Run 'me cache --refresh' to build the device cache.")
    return 0

# =============================================================================
# SETUP-SESSION COMMAND
# =============================================================================

def find_node():
    """Find the Node.js binary, checking common locations."""
    import shutil
    candidates = [
        os.path.expanduser("~/.local/nodejs/bin/node"),
        os.path.expanduser("~/.cache/gia/runtime/*/node/bin/node"),
    ]

    # Check explicit paths
    for path in candidates:
        if '*' in path:
            import glob
            matches = sorted(glob.glob(path), reverse=True)
            if matches:
                return matches[0]
        elif os.path.exists(path):
            return path

    # Fall back to PATH
    node = shutil.which('node')
    if node:
        return node

    return None


def cmd_setup_session(args):
    """Save Playwright browser session for MDM and EndpointCentral."""
    import subprocess

    node = find_node()
    if not node:
        log_error("Node.js not found. Install Node.js 18+ or check ~/.local/nodejs/bin/node")
        return 1

    # Use the API script for MDM session (preferred)
    api_script = os.path.join(SCRIPT_DIR, 'me_assign_api.js')
    if os.path.exists(api_script):
        log_info("Opening browser for MDM login...")
        log_info("Login via SSO. Session will be saved automatically once dashboard loads.")
        result = subprocess.run(
            [node, api_script, 'save-session'],
            capture_output=False
        )
        return result.returncode

    # Fallback to legacy headless script
    assign_script = os.path.join(SCRIPT_DIR, 'me_assign_headless.js')
    if not os.path.exists(assign_script):
        log_error("No assign script found")
        return 1

    log_info("Opening browser for EndpointCentral login...")
    log_info("Login via SSO, then press Enter in the terminal to save the session.")

    result = subprocess.run(
        [node, assign_script, 'save-session'],
        capture_output=False
    )
    return result.returncode

# =============================================================================
# MAIN
# =============================================================================

def main():
    parser = argparse.ArgumentParser(
        prog='me',
        description='Unified ManageEngine Tool (UMT) - Device management and compliance checking',
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  me check GT-LAPTOP001                     Check agent compliance
  me check GT-PC1 GT-PC2 -d                 Check multiple devices (detailed)
  me delete SERIAL123                       Dry run - show what would be deleted
  me delete SERIAL123 --execute             Actually delete the device
  me delete-by-email user@geotab.com        List all MDM devices for user
  me delete-by-email user@geotab.com --execute  Deprovision all user devices
  me assign PC19RD56 john@geotab.com        Dry run - show staged device assignment
  me assign PC19RD56 john@geotab.com --execute  Assign staged device to user
  me staged                                 List staged devices
  me scan GT-LAPTOP001                      Trigger inventory scan
  me itam search ABC123                     Search ITAM for asset
  me itam person user@geotab.com            Look up person key in ITAM
  me itam assign SN123 user@geotab.com --type Laptop --manufacturer Dell --model "Latitude 5420"
  me cache --refresh                        Rebuild device cache
  me setup                                  Configure OAuth credentials
"""
    )

    subparsers = parser.add_subparsers(dest='command', help='Available commands')

    # CHECK command
    check_parser = subparsers.add_parser('check', help='Check agent compliance')
    check_parser.add_argument('devices', nargs='+', help='Device name(s) or serial number(s)')
    check_parser.add_argument('-d', '--detailed', action='store_true', help='Show detailed report')
    check_parser.add_argument('--json', action='store_true', help='Output as JSON')

    # DELETE command
    delete_parser = subparsers.add_parser('delete', help='Deprovision/delete device')
    delete_parser.add_argument('serial', help='Device serial number')
    delete_parser.add_argument('--execute', action='store_true', help='Actually delete (default is dry run)')
    delete_parser.add_argument('--wipe', type=int, choices=[1, 2], default=None,
                               help='Wipe type: 1=Corporate, 2=Factory reset (prompts if not specified)')
    delete_parser.add_argument('--wipe-reason', default="auto",
                               help='Wipe reason code: 2=supervised, 3=unsupervised, auto=detect from MDM (default)')
    delete_parser.add_argument('--skip-mdm', action='store_true', help='Skip MDM (for Linux devices)')
    delete_parser.add_argument('--ticket', help='Jira ticket key (e.g. GTSD-12345) to set on ITAM asset')
    delete_parser.add_argument('--location', help='Location name (e.g. Atlanta) to set on ITAM asset')

    # DELETE-BY-EMAIL command
    delete_email_parser = subparsers.add_parser('delete-by-email',
                                                 help='Deprovision all MDM devices for a user email')
    delete_email_parser.add_argument('email', help='User email address')
    delete_email_parser.add_argument('--execute', action='store_true',
                                      help='Actually deprovision (default is dry run)')
    delete_email_parser.add_argument('--wipe', type=int, choices=[1, 2], default=None,
                                      help='Wipe type: 1=Corporate, 2=Factory reset (prompts if not specified)')
    delete_email_parser.add_argument('--wipe-reason', default="auto",
                                      help='Wipe reason code: 2=supervised, 3=unsupervised, auto=detect from MDM (default)')
    delete_email_parser.add_argument('--include-removed', action='store_true',
                                      help='Include already-removed devices in listing')
    delete_email_parser.add_argument('--ticket', help='Jira ticket key (e.g. GTSD-12345) to set on ITAM assets')
    delete_email_parser.add_argument('--location', help='Location name (e.g. Atlanta) to set on ITAM assets')

    # ASSIGN command
    assign_parser = subparsers.add_parser('assign', help='Assign staged device to user')
    assign_parser.add_argument('serial', help='Device serial number')
    assign_parser.add_argument('email', help='New user email (@geotab.com)')
    assign_parser.add_argument('--execute', action='store_true', help='Actually assign (default is dry run)')
    assign_parser.add_argument('--type', choices=['windows', 'mac', 'ios'], help='Device type')
    assign_parser.add_argument('--legacy', action='store_true', help='Use old UI automation instead of API')

    # STAGED command
    staged_parser = subparsers.add_parser('staged', help='List staged devices')
    staged_parser.add_argument('--search', help='Search filter')
    staged_parser.add_argument('--limit', type=int, default=25, help='Max devices to show')

    # SCAN command
    scan_parser = subparsers.add_parser('scan', help='Trigger inventory scan')
    scan_parser.add_argument('device', help='Device name or serial number')

    # INFO command
    info_parser = subparsers.add_parser('info', help='Show device info (browser)')
    info_parser.add_argument('device', help='Device name or serial number')

    # ITAM command
    itam_parser = subparsers.add_parser('itam', help='ITAM Platform operations')
    itam_subparsers = itam_parser.add_subparsers(dest='itam_command', help='ITAM sub-commands')

    # ITAM SEARCH
    itam_search = itam_subparsers.add_parser('search', help='Search for an asset by serial/name')
    itam_search.add_argument('serial', help='Asset serial number or name')

    # ITAM PERSON
    itam_person = itam_subparsers.add_parser('person', help='Look up a person by email')
    itam_person.add_argument('email', help='Person email address')

    # ITAM ASSIGN
    itam_assign = itam_subparsers.add_parser('assign', help='Assign asset to person (create or update)')
    itam_assign.add_argument('serial', help='Asset serial number')
    itam_assign.add_argument('email', help='Person email address')
    itam_assign.add_argument('--type', required=True, help='Asset type (Laptop, Monitor, Headset, etc.)')
    itam_assign.add_argument('--manufacturer', required=True, help='Manufacturer (Apple, Dell, Lenovo, etc.)')
    itam_assign.add_argument('--model', required=True, help='Model name (MacBook Pro 14, Latitude 5420, etc.)')
    itam_assign.add_argument('--ticket', help='Jira ticket key (GTSD-12345) or full URL')

    # ITAM UNASSIGN
    itam_unassign = itam_subparsers.add_parser('unassign', help='Unassign asset (clear user, set Inventory - Used)')
    itam_unassign.add_argument('serial', help='Asset serial number')

    # CACHE command
    cache_parser = subparsers.add_parser('cache', help='Manage device cache')
    cache_parser.add_argument('--refresh', action='store_true', help='Force rebuild cache')

    # SETUP command
    setup_parser = subparsers.add_parser('setup', help='Configure OAuth credentials')
    setup_parser.add_argument('--type', choices=['agent', 'mdm', 'both'], default='both',
                              help='Which API to configure')

    # SETUP-SESSION command
    subparsers.add_parser('setup-session', help='Save browser session for staged device assignment')

    args = parser.parse_args()

    if not args.command:
        parser.print_help()
        return 0

    # Route to command handler
    handlers = {
        'check': cmd_check,
        'delete': cmd_delete,
        'delete-by-email': cmd_delete_by_email,
        'assign': cmd_assign,
        'staged': cmd_staged,
        'scan': cmd_scan,
        'info': cmd_info,
        'cache': cmd_cache,
        'setup': cmd_setup,
        'setup-session': cmd_setup_session,
        'itam': cmd_itam,
    }

    handler = handlers.get(args.command)
    if handler:
        return handler(args)
    else:
        parser.print_help()
        return 1

if __name__ == '__main__':
    sys.exit(main())
