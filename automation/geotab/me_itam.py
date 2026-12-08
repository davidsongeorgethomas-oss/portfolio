#!/usr/bin/env python3
"""
ITAM Platform API Module
========================
Search, create, and assign assets in the new ITAM Platform.

API: https://itam.geotab.com/api/v1
Auth: X-API-Token from ~/.config/itam-api-token

Standalone CLI:
    python3 me_itam.py search <serial>
    python3 me_itam.py person <email>
    python3 me_itam.py assign <serial> <email> --type Laptop --manufacturer Apple --model "MacBook Pro 14" [--ticket GTSD-12345]
    python3 me_itam.py unassign <serial> [--ticket GTSD-12345] [--location Atlanta]
"""

import argparse
import json
import os
import sys
import requests

# =============================================================================
# CONFIGURATION
# =============================================================================

ITAM_BASE_URL = "https://itam.geotab.com/api/v1"
TOKEN_FILE = os.path.expanduser("~/.config/itam-api-token")

# Asset type normalization (input -> API value)
ASSET_TYPE_MAP = {
    "laptop": "laptop",
    "desktop": "desktop",
    "phone": "phone",
    "mobile phone": "phone",
    "monitor": "monitor",
    "headset": "headset",
    "keyboard": "keyboard",
    "mouse": "mouse",
    "charger": "charger",
    "adapter": "adapter",
    "webcam": "webcam",
}

# Valid assignment reasons
VALID_ASSIGNMENT_REASONS = ["loaner", "new_hire", "other", "replacement", "transfer", "upgrade"]

# Location name -> normalized value
LOCATION_MAP = {
    "adelaide": "Adelaide - Australia",
    "atlanta": "Atlanta - United States",
    "denver": "Denver - WeWork",
    "aachen": "Aachen - Germany",
    "las vegas": "Las Vegas - United States",
    "madrid": "Madrid - Spain",
    "oakville": "Oakville - Canada",
    "shi canada": "SHI Warehouse - Canada",
    "shi usa": "SHI Warehouse - USA",
    "singapore": "Singapore - Singapore",
    "waterloo": "Waterloo - Canada",
    "high wycombe": "High Wycombe - UK",
    "shi uk": "SHI Warehouse - UK",
    "shi eu": "SHI Warehouse - EU",
    "remote": "Remote",
}

# =============================================================================
# OUTPUT HELPERS
# =============================================================================

def _ok(msg):
    print(f"\033[0;32m[OK]\033[0m   {msg}")

def _warn(msg):
    print(f"\033[0;33m[WARN]\033[0m {msg}")

def _error(msg):
    print(f"\033[0;31m[ERR]\033[0m  {msg}")

def _info(msg):
    print(f"\033[0;34m[INFO]\033[0m {msg}")

# =============================================================================
# AUTHENTICATION
# =============================================================================

def _get_token():
    """Read Bearer token from ~/.config/itam-api-token."""
    if not os.path.exists(TOKEN_FILE):
        _error(f"Token file not found: {TOKEN_FILE}")
        _error("Create ~/.config/itam-api-token with your API token")
        return None

    with open(TOKEN_FILE, 'r') as f:
        token = f.read().strip()

    if not token:
        _error("Token file is empty")
        return None

    return token

# =============================================================================
# API HELPER
# =============================================================================

def _itam_request(method, endpoint, payload=None, params=None):
    """Make authenticated request to ITAM API. Returns parsed JSON or None."""
    token = _get_token()
    if not token:
        return None

    url = f"{ITAM_BASE_URL}/{endpoint.lstrip('/')}"
    headers = {
        "X-API-Token": token,
        "Accept": "application/json",
        "Content-Type": "application/json",
    }

    try:
        resp = requests.request(
            method=method,
            url=url,
            headers=headers,
            json=payload,
            params=params,
            timeout=30,
        )

        if resp.status_code == 401:
            _error("ITAM auth failed — check ~/.config/itam-api-token")
            return None

        if resp.status_code == 404:
            return None  # Not found is a valid response, not an error

        if resp.status_code >= 400:
            _error(f"ITAM API error {resp.status_code}: {resp.text[:200]}")
            return None

        # Handle empty response
        if not resp.text:
            return {}

        return resp.json()

    except requests.exceptions.RequestException as e:
        _error(f"ITAM request failed: {e}")
        return None

# =============================================================================
# LOCATION RESOLVER
# =============================================================================

def resolve_location(location_str):
    """Resolve a location name to its normalized ITAM value.

    Accepts: city name (e.g. 'Atlanta'), partial match (e.g. 'atl'),
    or full location string.
    Returns normalized location string or None.
    """
    if not location_str:
        return None

    loc = location_str.strip()

    # Already a full location string
    if " - " in loc:
        return loc

    # Exact match (case-insensitive)
    loc_lower = loc.lower()
    if loc_lower in LOCATION_MAP:
        return LOCATION_MAP[loc_lower]

    # Partial match
    for name, value in LOCATION_MAP.items():
        if loc_lower in name:
            return value

    return None

# =============================================================================
# SEARCH FUNCTIONS
# =============================================================================

def search_asset(serial):
    """Search ITAM for an asset by serial number.

    Returns dict with asset_id, serial_number, and other fields, or None if not found.
    """
    result = _itam_request("GET", "/assets", params={"search": serial, "page_size": 1})

    if not result:
        return None

    items = result.get('items', [])
    if not items:
        return None

    asset = items[0]

    # Map to legacy format for compatibility
    return {
        'id': asset.get('asset_id'),
        'object_key': asset.get('asset_id'),  # Use asset_id as key
        'serial': asset.get('serial_number'),
        'asset_type': asset.get('asset_type'),
        'manufacturer': asset.get('manufacturer'),
        'model': asset.get('model'),
        'status': asset.get('lifecycle_status'),
        'location': asset.get('location'),
        'assigned_to': asset.get('assigned_user_email'),
        'assigned_to_name': asset.get('assigned_user_name'),
        'raw': asset,
    }


def search_person(email):
    """Check if a user exists by fetching their assets.

    For compatibility with old code. Returns email if user exists, None otherwise.
    The new API doesn't have a separate person lookup - users exist if they have assets
    or can be assigned assets.
    """
    # In the new API, we don't need to look up person_key
    # Just return the email as the identifier
    # The API will validate on assign
    return email


def find_assets_by_person(email):
    """Find all assets assigned to a user by email.

    Args:
        email: User's email address

    Returns:
        List of dicts: [{serial, asset_type, manufacturer, model, object_key, status}, ...]
        Empty list if none found.
    """
    result = _itam_request("GET", f"/users/{email}/assets")

    if not result:
        return []

    # Handle if result is a list directly or has an items key
    items = result if isinstance(result, list) else result.get('items', result.get('assets', []))

    assets = []
    for item in items:
        assets.append({
            'serial': item.get('serial_number', ''),
            'object_key': item.get('asset_id', ''),
            'asset_type': item.get('asset_type', 'Unknown'),
            'manufacturer': item.get('manufacturer', 'Unknown'),
            'model': item.get('model', 'Unknown'),
            'status': item.get('lifecycle_status', 'Unknown'),
        })

    return assets


# =============================================================================
# CREATE / UPDATE
# =============================================================================

def create_asset(serial, user_email, asset_type, manufacturer, model, ticket_url=None, location="Remote"):
    """Create a new asset in ITAM.

    Args:
        serial: Serial number
        user_email: Email of user to assign (can be None for unassigned)
        asset_type: Asset type (e.g. 'Laptop', 'Monitor')
        manufacturer: Manufacturer name
        model: Model name
        ticket_url: Optional Jira ticket URL
        location: Location (default: Remote)

    Returns:
        New asset_id or None on failure.
    """
    # Normalize asset type
    asset_type_normalized = ASSET_TYPE_MAP.get(asset_type.lower(), asset_type.lower())

    # Resolve location
    location_resolved = resolve_location(location) or "Remote"

    payload = {
        "asset_type": asset_type_normalized,
        "serial_number": serial,
        "manufacturer": manufacturer,
        "model": model,
        "lifecycle_status": "deployed",
        "location": location_resolved,
    }

    # Add ticket if provided
    if ticket_url:
        payload["ticket_url"] = ticket_url

    result = _itam_request("POST", "/assets", payload)
    if not result:
        return None

    asset_id = result.get('asset_id')

    # If user_email provided, assign the asset
    if asset_id and user_email:
        assign_result = _itam_request("POST", f"/assets/{asset_id}/assign", {
            "user_email": user_email,
            "assignment_reason": "other",
        })
        if not assign_result:
            _warn(f"Asset created but assignment failed for {user_email}")

    return asset_id


def update_asset(asset_id, user_email, ticket_url=None, reason="other"):
    """Assign an existing asset to a user.

    Args:
        asset_id: Asset UUID
        user_email: Email of user to assign
        ticket_url: Optional Jira ticket URL (not used in new API assign)
        reason: Assignment reason (default: 'other')

    Returns:
        asset_id on success, None on failure.
    """
    if reason not in VALID_ASSIGNMENT_REASONS:
        reason = "other"

    payload = {
        "user_email": user_email,
        "assignment_reason": reason,
    }

    result = _itam_request("POST", f"/assets/{asset_id}/assign", payload)
    if result is None:
        return None

    return asset_id


def update_asset_lifecycle(serial, lifecycle_status, ticket=None):
    """Update an asset's lifecycle status and optionally set ticket number.

    Args:
        serial: Asset serial number
        lifecycle_status: New status (e.g. 'on_hold', 'deployed', 'inventory_used', 'retired')
        ticket: Optional Jira ticket key (e.g. 'GTSD-12345')

    Returns:
        Result dict or None on failure.
    """
    _info(f"Searching ITAM for asset: {serial}")
    asset = search_asset(serial)

    if not asset:
        _warn(f"Asset {serial} not found in ITAM — skipping status update")
        return None

    asset_id = asset['id']
    current_status = asset.get('status', 'Unknown')

    payload = {"new_status": lifecycle_status}
    if ticket:
        payload["jira_ticket_number"] = ticket

    result = _itam_request("PUT", f"/assets/{asset_id}/status", payload)

    if result is None:
        _error(f"Failed to update status for {serial}")
        return None

    _ok(f"Asset {serial}: {current_status} → {lifecycle_status}")
    if ticket:
        _info(f"Ticket number set: {ticket}")

    return {
        'action': 'status_updated',
        'asset_id': asset_id,
        'serial': serial,
        'old_status': current_status,
        'new_status': lifecycle_status,
    }


def unassign_asset(serial, ticket=None, location=None):
    """Return an asset: unassign from user and set status to inventory_used.

    Uses POST /assets/{id}/return which handles both unassign + status change
    in a single API call. Requires ticket_number.

    Args:
        serial: Asset serial number
        ticket: Jira ticket key (e.g. 'GTSD-12345') — required by API
        location: Location name (e.g. 'Atlanta') — currently unused by return endpoint

    Returns:
        Result dict or None on failure.
    """
    _info(f"Searching ITAM for asset: {serial}")
    asset = search_asset(serial)

    if not asset:
        _warn(f"Asset {serial} not found in ITAM — skipping ITAM update")
        return None

    asset_id = asset['id']
    assigned_to = asset.get('assigned_to', 'Unknown')

    _ok(f"Asset {serial} found (ID: {asset_id[:8]}...)")

    # Build return payload — ticket_number is required
    payload = {"ticket_number": ticket or "offboarding"}

    # Call return endpoint (unassigns + sets inventory_used)
    result = _itam_request("POST", f"/assets/{asset_id}/return", payload)

    if result is None:
        _error(f"Failed to return ITAM asset {serial}")
        return None

    _ok(f"Asset {serial} returned (unassigned from {assigned_to}, set to inventory_used)")
    if ticket:
        _info(f"Reference ticket: {ticket}")

    return {
        'action': 'unassigned',
        'asset_id': asset_id,
        'object_key': asset_id,
        'previous_user': assigned_to,
        'serial': serial,
    }


# =============================================================================
# ORCHESTRATOR
# =============================================================================

def assign_asset(serial, email, asset_type, manufacturer, model, ticket_url=None):
    """
    Full assignment flow:
      1. Search for existing asset by serial
      2. Update if exists, create if not

    Returns result dict or None on failure.
    """
    # Build ticket URL if ticket key provided (not a full URL)
    if ticket_url and not ticket_url.startswith("http"):
        ticket_url = f"https://geotab.atlassian.net/browse/{ticket_url}"

    # Search for existing asset
    _info(f"Searching for asset: {serial}")
    asset = search_asset(serial)

    if asset:
        # Update existing
        _ok(f"Asset {serial} found (ID: {asset['id'][:8]}...)")
        result_id = update_asset(asset['id'], email, ticket_url)
        if result_id:
            _ok(f"Asset {serial} assigned to {email}")
            print(f"       Action: Updated existing asset")
            return {
                'action': 'updated',
                'asset_id': result_id,
                'object_key': result_id,
                'person_key': email,
                'serial': serial,
            }
        else:
            _error(f"Failed to assign asset {serial}")
            return None
    else:
        # Create new
        _warn(f"Asset {serial} not found in ITAM — creating")
        result_id = create_asset(serial, email, asset_type, manufacturer, model, ticket_url)
        if result_id:
            _ok(f"Asset {serial} created and assigned to {email}")
            print(f"       Type: {asset_type} | Manufacturer: {manufacturer} | Model: {model}")
            print(f"       Action: Created new asset")
            return {
                'action': 'created',
                'asset_id': result_id,
                'object_key': result_id,
                'person_key': email,
                'serial': serial,
            }
        else:
            _error(f"Failed to create asset {serial}")
            return None


# =============================================================================
# CLI INTERFACE
# =============================================================================

def cli_search(args):
    """CLI handler for 'search' command."""
    asset = search_asset(args.serial)
    if not asset:
        _warn(f"Asset {args.serial} not found in ITAM")
        return 1

    _ok(f"Asset {args.serial} found")
    print(f"       Asset ID:     {asset['id']}")
    print(f"       Serial:       {asset.get('serial', 'N/A')}")
    print(f"       Asset Type:   {asset.get('asset_type', 'N/A')}")
    print(f"       Manufacturer: {asset.get('manufacturer') or 'N/A'}")
    print(f"       Model:        {asset.get('model') or 'N/A'}")
    print(f"       Status:       {asset.get('status') or 'N/A'}")
    assigned = asset.get('assigned_to')
    assigned_name = asset.get('assigned_to_name')
    if assigned:
        print(f"       Assigned To:  {assigned_name or assigned}")
    else:
        print(f"       Assigned To:  Unassigned")
    print(f"       Location:     {asset.get('location') or 'N/A'}")

    return 0


def cli_person(args):
    """CLI handler for 'person' command — list assets for a user."""
    assets = find_assets_by_person(args.email)

    if not assets:
        _warn(f"No assets found for: {args.email}")
        return 1

    _ok(f"Found {len(assets)} asset(s) for {args.email}")
    for a in assets:
        atype = (a['asset_type'] or 'unknown')
        serial = (a['serial'] or 'N/A')
        mfr = (a['manufacturer'] or '')
        model = (a['model'] or '')
        status = (a['status'] or '')
        print(f"       [{atype:12}] {serial:15} — {mfr} {model} ({status})")

    return 0


def cli_assign(args):
    """CLI handler for 'assign' command."""
    result = assign_asset(
        serial=args.serial,
        email=args.email,
        asset_type=args.type,
        manufacturer=args.manufacturer,
        model=args.model,
        ticket_url=args.ticket,
    )
    return 0 if result else 1


def cli_unassign(args):
    """CLI handler for 'unassign' command."""
    result = unassign_asset(
        serial=args.serial,
        ticket=getattr(args, 'ticket', None),
        location=getattr(args, 'location', None),
    )
    return 0 if result else 1


def cli_update_status(args):
    """CLI handler for 'update-status' command."""
    result = update_asset_lifecycle(
        serial=args.serial,
        lifecycle_status=args.status,
        ticket=getattr(args, 'ticket', None),
    )
    return 0 if result else 1


def main():
    parser = argparse.ArgumentParser(
        prog='me_itam',
        description='ITAM Platform - Search, create, assign, and unassign assets',
    )

    subparsers = parser.add_subparsers(dest='command', help='Available commands')

    # SEARCH
    search_parser = subparsers.add_parser('search', help='Search for an asset by serial number')
    search_parser.add_argument('serial', help='Asset serial number')

    # PERSON (list assets for user)
    person_parser = subparsers.add_parser('person', help='List assets assigned to a user')
    person_parser.add_argument('email', help='User email address')

    # ASSIGN
    assign_parser = subparsers.add_parser('assign', help='Assign asset to a user (create or update)')
    assign_parser.add_argument('serial', help='Asset serial number')
    assign_parser.add_argument('email', help='User email address')
    assign_parser.add_argument('--type', required=True, help='Asset type (e.g. Laptop, Monitor, Headset)')
    assign_parser.add_argument('--manufacturer', required=True, help='Manufacturer (e.g. Apple, Dell, Lenovo)')
    assign_parser.add_argument('--model', required=True, help='Model name (e.g. MacBook Pro 14, Latitude 5420)')
    assign_parser.add_argument('--ticket', help='Jira ticket key (e.g. GTSD-12345) or full URL')

    # UNASSIGN
    unassign_parser = subparsers.add_parser('unassign', help='Unassign asset from user')
    unassign_parser.add_argument('serial', help='Asset serial number')
    unassign_parser.add_argument('--ticket', help='Jira ticket key for reference')
    unassign_parser.add_argument('--location', help='New location (e.g. Atlanta, Remote)')

    # UPDATE-STATUS
    status_parser = subparsers.add_parser('update-status', help='Update asset lifecycle status')
    status_parser.add_argument('serial', help='Asset serial number')
    status_parser.add_argument('--status', required=True,
                                help='New lifecycle status (on_hold, deployed, inventory_used, retired)')
    status_parser.add_argument('--ticket', help='Jira ticket key to set on asset')

    args = parser.parse_args()

    if not args.command:
        parser.print_help()
        return 0

    handlers = {
        'search': cli_search,
        'person': cli_person,
        'assign': cli_assign,
        'unassign': cli_unassign,
        'update-status': cli_update_status,
    }

    return handlers[args.command](args)


if __name__ == '__main__':
    sys.exit(main())
